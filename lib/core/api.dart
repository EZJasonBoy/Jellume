import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';
import 'package:http/http.dart' as http;

import 'client_identity.dart';
import '../l10n/strings.dart';
import 'models.dart';
import 'network_policy.dart';
import 'network_proxy.dart';
import 'subtitles.dart';

import 'http_transport.dart';
export 'http_transport.dart' show ApiException, Cancelled, RequestScope;

/// A rejected sign-in has no expired saved session. Keep the HTTP status
/// without passing server response text to the UI.
final class LoginException extends ApiException {
  const LoginException(super.status);

  String get message => switch (status) {
    401 => '登录失败，请检查用户名和密码（HTTP 401）',
    403 => '服务器拒绝登录，请检查账号权限或设备授权（HTTP 403）',
    429 => '登录请求过于频繁，请稍后再试（HTTP 429）',
    _ => super.toString(),
  };

  @override
  String toString() => message;
}

String readableError(Object error, [AppStrings strings = AppStrings.source]) {
  if (error is LoginException) return strings.text(error.message);
  if (error is ApiException) {
    return strings.text(
      error.status == 401 || error.status == 403
          ? '登录已失效或没有访问权限，请重新登录（HTTP {0}）'
          : '服务器请求失败（HTTP {0}），请重试',
      [error.status],
    );
  }
  return strings.text(switch (error) {
    TimeoutException() => '连接超时，请检查网络后重试',
    FormatException() => error.message,
    Cancelled() => '操作已取消',
    _ => '连接失败，请检查服务器地址和网络后重试',
  });
}

const httpWarning =
    '连接到 {0} 时，账号、密码、登录令牌、播放地址和媒体内容可能被截获。建议改用 HTTPS。是否仅在本机允许此连接使用 HTTP？';
const davHttpWarning =
    '备份文件已加密，但连接到 {0} 时，WebDAV 账号和密码可能被截获。建议改用 HTTPS。是否继续？';

// This syntax-only parser also handles inactive legacy records in backups.
// Network callers must apply the appropriate service policy before use.
Uri parseStoredAddress(String value) {
  final raw = value.trim();
  final uri = Uri.tryParse(raw.contains('://') ? raw : 'https://$raw');
  if (uri == null ||
      !['http', 'https'].contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.hasQuery) {
    throw const FormatException(invalidServerAddressMessage);
  }
  return uri;
}

Uri normalizeAddress(
  String value, {
  String? newProtocol,
  bool stripWebPath = false,
}) {
  final uri = parseStoredAddress(value);
  if (isBlockedHttpAddress(value)) {
    throw const FormatException(httpPolicyMessage);
  }
  return _normalizePath(uri, newProtocol, stripWebPath);
}

/// Parses a login form, without granting permission to send credentials.
Uri mediaServerAddress(
  String value, {
  String? newProtocol,
  bool stripWebPath = false,
}) {
  final uri = parseStoredAddress(value);
  if (uri.scheme == 'http' && !canConfirmMediaHttp(value)) {
    throw const FormatException(invalidServerAddressMessage);
  }
  return _normalizePath(uri, newProtocol, stripWebPath);
}

Uri _normalizePath(Uri uri, String? newProtocol, bool stripWebPath) {
  // Only media login entries are copied from /web. WebDAV and custom danmaku
  // endpoints may legitimately contain that directory and must retain it.
  var path = stripWebPath
      ? uri.path.replaceFirst(
          RegExp(r'/web(?:/.*)?$', caseSensitive: false),
          '',
        )
      : uri.path;
  path = path.replaceAll(RegExp(r'/+$'), '');
  if (newProtocol == 'emby' &&
      !RegExp(r'/(emby|mediabrowser)$', caseSensitive: false).hasMatch(path)) {
    path += '/emby';
  }
  return uri.replace(path: path);
}

class MediaApi {
  final Server server;
  final ClientIdentity identity;
  MediaApi(this.server, {this.identity = const ClientIdentity(), this._client});

  String get userAgent => identity.userAgent;

  late final String artworkAccount = base64Url.encode(
    const DartSha256()
        .hashSync(
          utf8.encode(
            jsonEncode([
              server.address,
              server.id,
              server.userId,
              server.token,
            ]),
          ),
        )
        .bytes,
  );
  http.Client? _client;
  http.Client get client => _client ??= AppNetwork.client();
  void close() {
    _client?.close();
    _client = null;
  }

  Uri mediaResourceTarget(Uri next, {bool authenticate = true}) {
    final token = server.token;
    if ((authenticate && next.origin == base.origin) ||
        token.isEmpty ||
        !next.hasQuery) {
      return next;
    }
    // Proxies may echo the original query. Preserve raw CDN signatures,
    // including repeated keys, plus signs and the order of escaped values.
    final parts = next.query.split('&');
    final kept = parts.where((part) {
      final split = part.indexOf('=');
      if (split < 0) return true;
      final value = part.substring(split + 1);
      return value != token &&
          _tryDecodeQuery(value) != token &&
          _tryDecodeComponent(value) != token;
    }).toList();
    if (kept.length == parts.length) return next;
    return next.replace(query: kept.join('&'));
  }

  static String? _tryDecodeQuery(String value) {
    try {
      return Uri.decodeQueryComponent(value);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static String? _tryDecodeComponent(String value) {
    try {
      return Uri.decodeComponent(value);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  Map<String, String> resourceHeaders(Uri target) =>
      target.hasAuthority &&
          target.scheme == base.scheme &&
          target.host == base.host &&
          target.port == base.port &&
          target.userInfo.isEmpty
      ? headers
      : const {};
  late final Uri base = _baseAddress();

  Uri _baseAddress() {
    if (server.needsHttpConsent) {
      throw const FormatException(mediaHttpConsentMessage);
    }
    return Uri.parse(server.address);
  }

  MediaHttpApproval? get approvedHttpServer => server.httpApproval;
  String get uid => Uri.encodeComponent(server.userId);
  static const fields =
      'Overview,PrimaryImageAspectRatio,DateCreated,MediaSources,MediaStreams,Chapters,ChildCount,RecursiveItemCount,SeriesName,People,Genres,Tags,Studios,ProviderIds';
  Json get authFields => {
    if (server.userId.isNotEmpty) 'UserId': server.userId,
    'Client': identity.client,
    'Device': identity.device,
    'DeviceId': server.deviceId,
    'Version': identity.version,
    if (server.token.isNotEmpty) 'Token': server.token,
  };
  Map<String, String> get headers {
    final auth =
        'MediaBrowser ${authFields.entries.map((e) => '${e.key}="${Uri.encodeComponent(e.value.toString())}"').join(', ')}';
    return {
      'Accept': '*/*',
      'Content-Type': 'application/json',
      'User-Agent': userAgent,
      if (server.protocol != 'emby' || server.authorizationOnly)
        'Authorization': auth,
      if (!server.authorizationOnly) 'X-Emby-Authorization': auth,
      if (!server.authorizationOnly && server.token.isNotEmpty)
        'X-Emby-Token': server.token,
    };
  }

  Uri url(String path, [Json params = const {}]) {
    final joined = base.replace(
      path:
          '${base.path.replaceAll(RegExp(r'/+$'), '')}/${path.replaceFirst(RegExp(r'^/+'), '')}',
    );
    return joined.replace(
      queryParameters: {
        ...joined.queryParameters,
        for (final e in params.entries)
          if (e.value != null && e.value != '') e.key: '${e.value}',
      },
    );
  }

  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async {
    return utf8.decode(
      await readHttpBytes(
        client,
        url(path, params),
        approvedServer: approvedHttpServer,
        method: method,
        body: body == null ? null : jsonEncode(body),
        headers: headers,
        scope: scope,
        redirects: redirects,
        limit: maxBytes,
        sizeError: '服务器响应过大',
        addressError: '服务器重定向过多',
        apiRedirectErrors: true,
      ),
    );
  }

  Future<Object?> get(
    String path, {
    Json params = const {},
    RequestScope? scope,
  }) async {
    final text = await request('GET', path, params: params, scope: scope);
    return text.isEmpty ? null : jsonDecode(text);
  }

  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    final text = await request(
      'POST',
      path,
      body: body,
      params: params,
      scope: scope,
    );
    return text.isEmpty ? null : jsonDecode(text);
  }

  Future<Json> login(
    String username,
    String password,
    RequestScope scope,
  ) async {
    final Json result;
    try {
      result = object(
        await post(
          '/Users/AuthenticateByName',
          body: {'Username': username, 'Pw': password, 'Password': password},
          scope: scope,
        ),
      );
    } on ApiException catch (error) {
      if (const {401, 403, 429}.contains(error.status)) {
        throw LoginException(error.status);
      }
      rethrow;
    }
    if (string(object(result['User'])['Id']).trim().isEmpty ||
        string(result['AccessToken']).trim().isEmpty) {
      throw const FormatException('服务器登录响应无效');
    }
    return result;
  }

  Future<bool> allowsVideoTranscoding(RequestScope scope) async {
    if (server.userId.isEmpty || server.token.isEmpty) return false;
    final user = object(await get('/Users/$uid', scope: scope));
    return identical(
      object(user['Policy'])['EnableVideoPlaybackTranscoding'],
      true,
    );
  }

  Future<MediaPage> views(RequestScope scope) async => MediaPage.parse(
    await get(
      '/Users/$uid/Views',
      params: {'IncludeHidden': false, 'Fields': fields},
      scope: scope,
    ),
  );
  Future<MediaPage> query(Json params, RequestScope scope) async =>
      MediaPage.parse(
        await get(
          '/Users/$uid/Items',
          params: {
            'Recursive': true,
            'EnableTotalRecordCount': true,
            'ImageTypeLimit': 1,
            'Fields': fields,
            ...params,
          },
          scope: scope,
        ),
      );

  Future<MediaPage> watchHistory(
    int offset,
    int limit,
    RequestScope scope, {
    String? seriesId,
  }) async {
    final page = await query({
      'StartIndex': offset,
      'Limit': limit,
      'IncludeItemTypes': seriesId == null ? 'Movie,Episode' : 'Episode',
      'ParentId': ?seriesId,
      'Filters': 'IsPlayed',
      'EnableUserData': true,
      'SortBy': 'DatePlayed',
      'SortOrder': 'Descending',
    }, scope);
    if (seriesId != null) return page;

    final seriesIds = {
      for (final item in page.items)
        if (item.isEpisode && item.seriesId.trim().isNotEmpty) item.seriesId,
    };
    final seriesById = <String, MediaItem>{};
    if (seriesIds.isNotEmpty) {
      try {
        final series = await query({
          'Ids': seriesIds.join(','),
          'IncludeItemTypes': 'Series',
          'Limit': seriesIds.length,
          'Fields': '',
          'EnableImageTypes': 'Primary',
          'EnableUserData': false,
          'EnableTotalRecordCount': false,
        }, scope);
        for (final item in series.items) {
          if (item.isSeries && seriesIds.contains(item.id)) {
            seriesById[item.id] = item;
          }
        }
      } on Exception {
        // Series metadata is optional. The episode still supplies history
        // and artwork when its series is unavailable.
        scope.check();
      }
    }

    // The first occurrence of a series is its latest watched episode.
    MediaItem seriesEntry(MediaItem item) {
      if (!item.isEpisode || item.seriesId.trim().isEmpty) return item;
      final series = seriesById[item.seriesId];
      final year = series != null && series.year > 0
          ? series.year
          : DateTime.tryParse(string(series?.data['PremiereDate']))?.year;
      final seriesTag = string(object(series?.data['ImageTags'])['Primary']);
      final primaryTag = seriesTag.isNotEmpty
          ? seriesTag
          : string(item.data['SeriesPrimaryImageTag']);
      return MediaItem(
        {
          'Id': item.seriesId,
          'Type': 'Series',
          'Name': string(series?.data['Name'], item.seriesName),
          'ProductionYear': ?year,
          if (primaryTag.isNotEmpty) 'ImageTags': {'Primary': primaryTag},
        },
        latestWatchedEpisode: (
          season: item.seasonNumber,
          episode: item.episodeNumber,
        ),
      );
    }

    return MediaPage(
      page.items.map(seriesEntry).toList(),
      page.total,
      rawCount: page.rawCount,
      hasMore:
          page.hasMore ??
          (page.total != null
              ? offset + page.rawCount < page.total!
              : page.rawCount >= limit),
    );
  }

  Future<MediaPage> resume(int start, RequestScope scope) async =>
      MediaPage.parse(
        await get(
          '/Users/$uid/Items/Resume',
          params: {
            'StartIndex': start,
            'Limit': 24,
            'Recursive': true,
            'MediaTypes': 'Video',
            'Fields': fields,
          },
          scope: scope,
        ),
      );
  Future<MediaPage> nextUp(int start, RequestScope scope) async =>
      MediaPage.parse(
        await get(
          '/Shows/NextUp',
          params: {
            'UserId': server.userId,
            'StartIndex': start,
            'Limit': 24,
            'Fields': fields,
          },
          scope: scope,
        ),
      );
  Future<MediaItem> item(String id, RequestScope scope) async =>
      MediaItem.fromJson(
        await get(
          '/Users/$uid/Items/${Uri.encodeComponent(id)}',
          params: {'Fields': fields},
          scope: scope,
        ),
      );
  Future<MediaPage> seasons(String id, RequestScope scope) async =>
      MediaPage.parse(
        await get(
          '/Shows/${Uri.encodeComponent(id)}/Seasons',
          params: {'UserId': server.userId, 'Fields': fields},
          scope: scope,
        ),
      );
  static const episodePageSize = 24;

  Future<MediaPage> episodes(
    String id,
    String? season,
    int offset,
    RequestScope scope,
  ) async => MediaPage.parse(
    await get(
      '/Shows/${Uri.encodeComponent(id)}/Episodes',
      params: {
        'UserId': server.userId,
        'SeasonId': season,
        'StartIndex': offset,
        'Limit': episodePageSize,
        'EnableTotalRecordCount': true,
        'Fields': 'Overview,PrimaryImageAspectRatio,SeriesName,ProviderIds',
      },
      scope: scope,
    ),
  );
  Future<MediaPage> queueEpisodes(
    String id,
    int offset,
    RequestScope scope,
  ) async => MediaPage.parse(
    await get(
      '/Shows/${Uri.encodeComponent(id)}/Episodes',
      params: {
        'UserId': server.userId,
        'StartIndex': offset,
        'Limit': 100,
        'EnableTotalRecordCount': true,
        'Fields': 'SeriesName,ProviderIds',
        'EnableImages': false,
      },
      scope: scope,
    ),
  );

  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage.parse(
    await get(
      '/Items/${Uri.encodeComponent(id)}/Similar',
      params: {'UserId': server.userId, 'Fields': fields, 'Limit': limit},
      scope: scope,
    ),
  );
  Future<void> favorite(String id, bool value, RequestScope scope) async {
    await request(
      value ? 'POST' : 'DELETE',
      '/Users/$uid/FavoriteItems/${Uri.encodeComponent(id)}',
      scope: scope,
    );
  }

  Future<void> played(String id, bool value, RequestScope scope) async {
    await request(
      value ? 'POST' : 'DELETE',
      '/Users/$uid/PlayedItems/${Uri.encodeComponent(id)}',
      scope: scope,
    );
  }

  Future<Json> filters(String parent, String types, RequestScope scope) async {
    final params = {
      'UserId': server.userId,
      'ParentId': parent,
      'IncludeItemTypes': types,
    };
    if (server.protocol != 'emby') {
      return object(await get('/Items/Filters', params: params, scope: scope));
    }
    Future<List<String>> names(String path) async {
      final values = <String>{};
      var offset = 0;
      while (true) {
        final result = await get(
          path,
          params: {
            ...params,
            'Recursive': true,
            'EnableImages': false,
            'Limit': 100,
            'StartIndex': offset,
          },
          scope: scope,
        );
        final rows = result is List ? result : object(result)['Items'];
        if (rows is! List) throw const FormatException('服务器筛选信息无效');
        final before = values.length;
        for (final row in rows) {
          final name = row is Map ? row['Name'] : row;
          if (name is String || name is num) values.add('$name');
        }
        offset += rows.length;
        if (values.length == before ||
            rows.length < 100 ||
            (object(result)['TotalRecordCount'] is num &&
                offset >= number(object(result)['TotalRecordCount']))) {
          break;
        }
      }
      return values.toList();
    }

    final paths = [
      types == 'MusicAlbum' || types == 'Audio' ? '/MusicGenres' : '/Genres',
      '/Tags',
      '/Years',
    ];
    final results = await Future.wait(
      paths.map((p) async {
        try {
          return (await names(p), null);
        } catch (e) {
          return (<String>[], e);
        }
      }),
    );
    final errors = results.map((r) => r.$2).whereType<Object>();
    for (final error in errors) {
      if (error is! ApiException || ![404, 405, 501].contains(error.status)) {
        throw error;
      }
    }
    if (errors.isNotEmpty) {
      return object(await get('/Items/Filters', params: params, scope: scope));
    }
    return {
      'Genres': results[0].$1,
      'Tags': results[1].$1,
      'Years': results[2].$1,
    };
  }

  String image(
    String id,
    String type, {
    String? tag,
    int width = 600,
    int? index,
  }) => url(
    '/Items/${Uri.encodeComponent(id)}/Images/$type${index == null ? '' : '/$index'}',
    {'maxWidth': width, 'quality': 90, 'tag': tag},
  ).toString();
  String? artwork(MediaItem item, [String type = 'Primary', int width = 600]) {
    final tags = object(item.data['ImageTags']);
    if (type == 'Backdrop') {
      if (item.data['BackdropImageTags'] is List &&
          (item.data['BackdropImageTags'] as List).isNotEmpty) {
        return image(
          item.id,
          type,
          tag: '${(item.data['BackdropImageTags'] as List).first}',
          width: width,
          index: 0,
        );
      }
      final parent = string(item.data['ParentBackdropItemId']);
      if (parent.isNotEmpty) return image(parent, type, width: width, index: 0);
    }
    final tag = string(tags[type]);
    if (tag.isNotEmpty) {
      return image(item.id, type, tag: tag, width: width);
    }
    if (type == 'Logo') {
      final parent = string(item.data['ParentLogoItemId']);
      if (parent.isNotEmpty) {
        return image(
          parent,
          type,
          tag: string(item.data['ParentLogoImageTag']),
          width: width,
        );
      }
    }
    if (type == 'Thumb') {
      if (item.isEpisode) {
        final primary = string(tags['Primary']);
        if (primary.isNotEmpty) {
          return image(item.id, 'Primary', tag: primary, width: width);
        }
      }
      return artwork(item, 'Backdrop', width) ??
          artwork(item, 'Primary', width);
    }
    if (type == 'Primary' &&
        string(item.data['SeriesPrimaryImageTag']).isNotEmpty &&
        item.seriesId.isNotEmpty) {
      return image(
        item.seriesId,
        'Primary',
        tag: item.data['SeriesPrimaryImageTag'],
        width: width,
      );
    }
    return null;
  }

  /// Export pixels bypass the thumbnail cache and use same-origin authentication.
  Future<Uint8List?> posterBytes(MediaItem item, RequestScope scope) async {
    final address = artwork(item, 'Primary', 720);
    if (address == null) return null;
    final target = Uri.parse(address);
    return readHttpBytes(
      client,
      target,
      approvedServer: approvedHttpServer,
      scope: scope,
      headers: resourceHeaders(target),
      limit: 20 * 1024 * 1024,
      sizeError: '海报下载失败',
      addressError: '海报下载失败',
      requireOk: true,
      timeout: const Duration(seconds: 20),
    );
  }

  static final _remoteUrl = RegExp(r'^https?://', caseSensitive: false);

  bool isRemoteOrStrmJellyfinSource(Json source) =>
      server.protocol == 'jellyfin' &&
      (source['IsRemote'] == true ||
          _remoteUrl.hasMatch(string(source['Path'])) ||
          string(source['Path']).toLowerCase().endsWith('.strm'));

  // Jellyfin can replace a STRM path with its remote playback URL. A URL
  // cannot identify the directory containing the original sidecar files.
  String subtitleMatchingPath(String itemId, Json source, String itemPath) {
    final path = string(source['Path']);
    if (!isRemoteOrStrmJellyfinSource(source)) return path;
    if (!_remoteUrl.hasMatch(path) && path.toLowerCase().endsWith('.strm')) {
      return path;
    }
    // Alternate versions may have different filenames and directories.
    if (source['Id'] == itemId &&
        !_remoteUrl.hasMatch(itemPath) &&
        itemPath.toLowerCase().endsWith('.strm')) {
      return itemPath;
    }
    // Missing paths defer to the server's association, unless disabled.
    return '';
  }

  // A sidecar's filesystem path is not a relative HTTP route. In particular,
  // Uri.parse treats the host of a Windows UNC path as a URI authority.
  String _subtitleDelivery(Json stream) {
    final value = string(stream['DeliveryUrl']);
    if (value.isEmpty ||
        server.protocol != 'jellyfin' ||
        stream['IsExternal'] != true ||
        _remoteUrl.hasMatch(value)) {
      return value;
    }
    if (value.startsWith('\\') ||
        RegExp(r'^(?:[a-z]:[/\\]|(?:smb|file):)', caseSensitive: false)
            .hasMatch(value)) {
      return '';
    }
    final path = string(stream['Path']);
    if (path.isEmpty || _remoteUrl.hasMatch(path)) return value;
    final local = Uri.tryParse(path);
    final delivery = Uri.tryParse(value);
    if (local != null &&
        delivery != null &&
        !delivery.hasQuery &&
        delivery.path == local.path &&
        (!delivery.hasAuthority || delivery.authority == local.authority)) {
      return '';
    }
    return value;
  }

  List<ServerSubtitle> serverSubtitles(
    String itemId,
    Json source, {
    String rule = 'sameFolderSameName',
    String itemPath = '',
    bool includeEmbedded = false,
    bool extractEmbedded = false,
    Set<String>? supportedFormats,
  }) {
    const formats = {
      'subrip': 'srt',
      'srt': 'srt',
      'webvtt': 'vtt',
      'vtt': 'vtt',
      'ass': 'ass',
      'ssa': 'ssa',
      'mov_text': 'srt',
    };
    final videoPath = subtitleMatchingPath(itemId, source, itemPath);
    final result = <ServerSubtitle>[];
    for (final stream in objects(source['MediaStreams'])) {
      final delivery = _subtitleDelivery(stream);
      final isExternal = stream['IsExternal'];
      if (stream['Type'] != 'Subtitle' ||
          (isExternal == false && !includeEmbedded) ||
          (isExternal != true &&
              delivery.isEmpty &&
              !(extractEmbedded && isExternal == false)) ||
          (isExternal == true &&
              !matchesExternalSubtitleRule(
                videoPath,
                string(stream['Path']),
                rule,
              ))) {
        continue;
      }
      final rawIndex = stream['Index'];
      final index = rawIndex is int && rawIndex >= 0 ? rawIndex : null;
      final format = formats[string(stream['Codec']).toLowerCase()];
      if (supportedFormats != null && !supportedFormats.contains(format)) {
        continue;
      }
      final sourceId = string(source['Id']);
      if (delivery.isEmpty &&
          (index == null || format == null || sourceId.isEmpty)) {
        continue;
      }
      final address = delivery.isNotEmpty
          ? delivery
          : '/Videos/${Uri.encodeComponent(itemId)}/${Uri.encodeComponent(sourceId)}/Subtitles/$index/0/Stream.$format';
      final Uri subtitle;
      try {
        subtitle = resolveMedia(address, authenticate: false);
      } on FormatException {
        // A rejected external track must not prevent video playback.
        continue;
      }
      result.add(
        ServerSubtitle(
          index: index,
          isExternal: isExternal is bool ? isExternal : null,
          title: string(
            stream['DisplayTitle'],
            string(stream['Title'], string(stream['Language'])),
          ),
          language: string(stream['Language']),
          uri: subtitle,
        ),
      );
    }
    return result;
  }

  /// Fetch subtitles through our cancellable HTTP client, rather than mpv's
  /// media connection (which may carry unrelated RequiredHttpHeaders).
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async {
    return readHttpBytes(
      client,
      address,
      approvedServer: approvedHttpServer,
      scope: scope,
      mediaResource: (target: mediaResourceTarget, headers: resourceHeaders),
      limit: 16 * 1024 * 1024,
      sizeError: '字幕文件过大',
      addressError: '字幕加载失败，请重试',
      requireOk: true,
    );
  }

  /// Only same-server URLs may receive this server's token. External URLs retain
  /// their own query and are never granted our account credentials.
  Uri resolveMedia(String input, {bool authenticate = true}) {
    final parsed = Uri.parse(input);
    Uri resolved;
    if (parsed.hasScheme || input.startsWith('//')) {
      resolved = base.resolve(input);
    } else if (base.path.isNotEmpty &&
        (parsed.path == base.path || parsed.path.startsWith('${base.path}/'))) {
      resolved = base.replace(path: parsed.path, query: parsed.query);
    } else {
      var path = parsed.path;
      if (RegExp(
        r'/(emby|mediabrowser)$',
        caseSensitive: false,
      ).hasMatch(base.path)) {
        path = path.replaceFirst(
          RegExp(r'^/(emby|mediabrowser)(?=/|$)', caseSensitive: false),
          '',
        );
      }
      // HLS URLs can contain signed escapes or repeated codec options. Keep
      // the server's original query when adding our reverse-proxy prefix.
      resolved = url(path).replace(query: parsed.query);
    }
    if (!['http', 'https'].contains(resolved.scheme) ||
        resolved.host.isEmpty ||
        resolved.userInfo.isNotEmpty) {
      throw const FormatException('媒体地址协议无效');
    }
    checkHttpPolicy(resolved, approvedServer: approvedHttpServer);
    if (authenticate &&
        resolved.origin == base.origin &&
        server.token.isNotEmpty &&
        !resolved.queryParameters.keys.any(
          (k) =>
              ['api_key', 'apikey', 'x-emby-token'].contains(k.toLowerCase()),
        )) {
      final token = Uri.encodeQueryComponent(server.token);
      resolved = resolved.replace(
        query:
            '${resolved.query.isEmpty ? '' : '${resolved.query}&'}api_key=$token',
      );
    }
    return resolved;
  }
}
