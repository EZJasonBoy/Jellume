import 'dart:convert';

import '../l10n/strings.dart';
import 'network_policy.dart';

typedef Json = Map<String, dynamic>;

enum StrmPlaybackMode { auto, serverOnly, directOnly }

const defaultModuleSetting = 'defaultModule';

// IDs are stored in preferences and backups. Only the UI uses enum order.
enum AppModule {
  home(homeId, '首页'),
  servers(1, '服务器'),
  search(2, '搜索'),
  history(3, '观看记录'),
  settings(4, '设置');

  const AppModule(this.id, this.title);
  final int id;
  final String title;

  static const homeId = 0;

  static AppModule fromSettings(Json settings) {
    final id = settings[defaultModuleSetting];
    return values.firstWhere((module) => module.id == id, orElse: () => home);
  }
}

const defaultWifiBitrateSetting = 'defaultWifiBitrate';
const defaultCellularBitrateSetting = 'defaultCellularBitrate';
const networkSetting = 'network';
const customUserAgentSetting = 'customUserAgent';
const customClientSetting = 'customClient';
const customDeviceSetting = 'customDevice';
const customVersionSetting = 'customVersion';

const forwardCacheSetting = 'playerForwardCacheMiB';
const backCacheSetting = 'playerBackCacheMiB';

// Older mobile versions split one budget, with at most 512 MiB for seeking back.
bool migrateCacheSettings(Json values) {
  final total = values['playerCacheSizeMB'];
  if (values.containsKey(forwardCacheSetting) ||
      values.containsKey(backCacheSetting) ||
      total is! int ||
      total < 1 ||
      total > 8192) {
    return false;
  }
  final back = (total / 4).round().clamp(1, 512);
  values[forwardCacheSetting] = (total - back).clamp(1, 8192);
  values[backCacheSetting] = back;
  return true;
}

const tvForwardCacheSetting = 'tvForwardCacheMiB';
const tvBackCacheSetting = 'tvBackCacheMiB';
const tvForwardCacheDefault = 128;
const tvBackCacheDefault = 32;

const accentPresets = [
  0xffffffff,
  0xff0a84ff,
  0xff30b0c7,
  0xff34c759,
  0xffbf5af2,
  0xffff6482,
  0xffff453a,
  0xff7d7aff,
];

const defaultAppSettings = <String, dynamic>{
  'accentColor': 0xffffffff,
  'themeMode': 'system',
  'language': 'system',
  defaultModuleSetting: AppModule.homeId,
  customUserAgentSetting: '',
  customClientSetting: '',
  customDeviceSetting: '',
  customVersionSetting: '',
  'showFolderTime': false,
  'previewTimePercent': 10,
  'preferEmbeddedCover': true,
  'sortFoldersSeparately': false,
  'thumbnailFill': true,
  'showPreviewImage': true,
  'libraryCoverSource': 'server',
  'showPlayProgress': true,
  'showMediaDuration': true,
  'showNewBadge': true,
  'showHdrBadge': true,
  'showResolution': false,
  'simplifyResolution': true,
  'resumeFromLastPosition': true,
  'smartContinuation': true,
  'rewindSeconds': 15,
  'forwardSeconds': 15,
  'playerCacheSizeMB': 150,
  forwardCacheSetting: 128,
  backCacheSetting: 32,
  tvForwardCacheSetting: tvForwardCacheDefault,
  tvBackCacheSetting: tvBackCacheDefault,
  defaultWifiBitrateSetting: 0,
  defaultCellularBitrateSetting: 0,
  'autoHideControlsSeconds': 3,
  'autoFullscreenOnPlay': false,
  'showSkipButtons': false,
  'skipSegmentButton': false,
  'showSwitchMediaButton': true,
  'showScreenshotButton': true,
  'subtitlesInMenu': false,
  'danmakuInMenu': false,
  'pipInMenu': false,
  'swipeSeekSecondsPerScreen': 120,
  'longPressLeftRate': 0.5,
  'longPressRightRate': 2.0,
  'preferHwDecode': true,
  'preferDirectMediaCodec': true,
  'screenshotFormat': 'jpg',
  'rememberAudioTrack': true,
  'preferredAudioLanguage': 'auto',
  'rememberSubtitle': true,
  'preferredSubtitleLanguage': 'auto',
  'externalSubtitleRule': 'sameFolderSameName',
  'danmakuEnabled': false,
  'danmakuSource': 'server',
  'danmakuApiUrl': '',
  networkSetting: false,
  'danmakuOpacity': 0.85,
  'danmakuFontSize': 24,
  'danmakuArea': 0.5,
  'danmakuDuration': 8.0,
  'danmakuOffset': 0.0,
};

Json object(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
List<Json> objects(Object? value) =>
    value is List ? value.whereType<Map>().map(object).toList() : <Json>[];
String string(Object? value, [String fallback = '']) =>
    value is String ? value : fallback;
double number(Object? value, [double fallback = 0]) =>
    value is num && value.isFinite ? value.toDouble() : fallback;

// Numbering is optional metadata: an absent/invalid index is not episode 0.
int? _mediaIndex(Object? value) {
  if (value is String) return _mediaIndex(int.tryParse(value.trim()));
  if (value is! num ||
      !value.isFinite ||
      value < 0 ||
      value != value.truncate()) {
    return null;
  }
  return value.toInt();
}

class Server {
  final String id, name, address, protocol, userId, userName, token, deviceId;
  final bool authorizationOnly;
  final bool importedSession;
  final bool _pendingHttp;
  final MediaHttpApproval? httpApproval;
  final String version, remoteServerId, clientName;
  const Server({
    required this.id,
    required this.name,
    required this.address,
    required this.protocol,
    required this.userId,
    required this.userName,
    required this.token,
    required this.deviceId,
    this.authorizationOnly = false,
    this.importedSession = false,
    bool needsHttpConsent = false,
    this.version = '',
    this.remoteServerId = '',
    this.clientName = '',
  }) : _pendingHttp = needsHttpConsent,
       httpApproval = null;

  // A display name change does not invalidate work for this login.
  bool sameLogin(Server? other) =>
      other != null &&
      id == other.id &&
      address == other.address &&
      userId == other.userId &&
      token == other.token &&
      identical(httpApproval, other.httpApproval);

  bool get isHttp => Uri.tryParse(address.trim())?.scheme == 'http';
  // A previous release could write a bare httpApproved flag. That flag is
  // never sufficient to unlock a hostname or public IP, even after an edit.
  String get _httpBinding => jsonEncode([id, protocol, address, userId]);
  bool get hasHttpException => httpApproval?.active == true;
  bool get blockedHttp => !hasHttpException && isBlockedHttpAddress(address);
  bool get needsHttpConsent => _pendingHttp || blockedHttp;

  // Consent is local to this saved connection and never exported in backups.
  factory Server.fromStorage(Json j) {
    final address = string(j['address']);
    final server = Server.fromJson(
      j,
      needsHttpConsent:
          Uri.tryParse(address.trim())?.scheme == 'http' &&
          !isBlockedHttpAddress(address) &&
          j['httpApproved'] != true,
    );
    if (j['httpApprovedFor'] is String &&
        j['httpApprovedFor'] == server._httpBinding &&
        server.blockedHttp &&
        canConfirmMediaHttp(address)) {
      return server.approveHttp();
    }
    return server;
  }

  // A label-only edit keeps the exact grant used by ongoing media requests.
  // A new login or restore must go through its own consent flow.
  Server renamed(String label) => Server._read(
    {...toStorageJson(), 'name': label},
    needsHttpConsent: _pendingHttp,
    httpApproval: httpApproval,
  );

  Server revokeHttp() =>
      Server.fromJson(toStorageJson(), needsHttpConsent: true);

  Server approveHttp() {
    if (!canConfirmMediaHttp(address)) {
      throw const FormatException(invalidServerAddressMessage);
    }
    return Server._read(
      toStorageJson(),
      httpApproval: isBlockedHttpAddress(address)
          ? MediaHttpApproval(Uri.parse(address.trim()))
          : null,
    );
  }

  factory Server.fromJson(Json j, {bool needsHttpConsent = false}) =>
      Server._read(j, needsHttpConsent: needsHttpConsent);

  Server._read(Json j, {bool needsHttpConsent = false, this.httpApproval})
    : _pendingHttp = needsHttpConsent,
      id = string(j['id']),
      name = string(j['name']),
      address = string(j['address']),
      protocol = string(j['protocol'], 'jellyfin'),
      userId = string(j['userId']),
      userName = string(j['userName']),
      token = string(j['token']),
      deviceId = string(j['deviceId']),
      authorizationOnly = j['authorizationOnly'] == true,
      importedSession = j['importedSession'] == true,
      version = string(j['version']),
      remoteServerId = string(j['remoteServerId']),
      clientName = string(j['clientName']);

  Json toJson() => {
    'id': id,
    'name': name,
    'address': address,
    'protocol': protocol,
    'userId': userId,
    if (userName.isNotEmpty) 'userName': userName,
    'token': token,
    'deviceId': deviceId,
    'authorizationOnly': authorizationOnly,
    if (version.isNotEmpty) 'version': version,
    if (remoteServerId.isNotEmpty) 'remoteServerId': remoteServerId,
    if (clientName.isNotEmpty) 'clientName': clientName,
  };
  String get label => protocol == 'emby' ? 'Emby' : 'Jellyfin';
  Json toStorageJson() => {
    ...toJson(),
    if (importedSession) 'importedSession': true,
    if (isHttp && !needsHttpConsent)
      if (hasHttpException)
        'httpApprovedFor': _httpBinding
      else
        'httpApproved': true,
  };
}

class MediaItem {
  final Json data;
  final ({int? season, int? episode})? latestWatchedEpisode;
  MediaItem(this.data, {this.latestWatchedEpisode});
  factory MediaItem.fromJson(Object? json) => MediaItem(object(json));
  String get id => string(data['Id']);
  String get name => localizedName(AppStrings.source);
  String localizedName(AppStrings strings) =>
      string(data['Name'], strings.text('未命名媒体'));
  String get type => string(data['Type']);
  String get collectionType => string(data['CollectionType']);
  String get overview => string(data['Overview']);
  String get seriesId => string(data['SeriesId']);
  String get seriesName => string(data['SeriesName']);
  String get parentId => string(data['ParentId']);
  String get seasonId {
    final season = string(data['SeasonId']);
    if (season.isNotEmpty) return season;
    // An episode may sit directly under the series.
    final parent = parentId;
    return parent == seriesId ? '' : parent;
  }

  int get year => number(data['ProductionYear']).toInt();
  double get rating => number(data['CommunityRating']);
  int get ticks {
    final runtime = _mediaIndex(data['RunTimeTicks']) ?? 0;
    return runtime > 0
        ? runtime
        : _mediaIndex(sources.firstOrNull?['RunTimeTicks']) ?? 0;
  }

  Duration get duration => Duration(microseconds: ticks ~/ 10);
  late final Json userData = Map.unmodifiable(object(data['UserData']));
  int get positionTicks => _mediaIndex(userData['PlaybackPositionTicks']) ?? 0;
  bool get favorite => userData['IsFavorite'] == true;
  bool get played => userData['Played'] == true;
  double get progress =>
      number(
        userData['PlayedPercentage'],
        ticks > 0 ? positionTicks / ticks * 100 : 0,
      ).clamp(0, 100) /
      100;
  late final List<Json> sources = List.unmodifiable(
    objects(data['MediaSources'])
        .map((row) => Map<String, dynamic>.unmodifiable(row)),
  );
  late final List<Json> people = List.unmodifiable(
    objects(data['People'])
        .map((row) => Map<String, dynamic>.unmodifiable(row)),
  );
  late final List<Json> chapters = List.unmodifiable(
    objects(data['Chapters'])
        .map((row) => Map<String, dynamic>.unmodifiable(row)),
  );
  List<String> get genres => (data['Genres'] is List)
      ? (data['Genres'] as List).whereType<String>().toList()
      : [];
  bool get isSeries => type == 'Series';
  bool get isContainer => [
    'BoxSet',
    'Folder',
    'CollectionFolder',
    'MusicAlbum',
    'MusicArtist',
    'Season',
    'Genre',
    'Tag',
  ].contains(type);
  bool get isEpisode => type == 'Episode';
  bool get isAvailableEpisode =>
      isEpisode &&
      data['LocationType'] != 'Virtual' &&
      data['IsMissing'] != true &&
      data['IsVirtualItem'] != true;
  int? get episodeNumber => _mediaIndex(data['IndexNumber']);
  int? get seasonNumber => _mediaIndex(data['ParentIndexNumber']);
  String get episodeSummary => localizedEpisodeSummary(AppStrings.source);
  String localizedEpisodeSummary(
    AppStrings strings, {
    bool includeSeason = false,
  }) {
    final position = _localizedEpisodePosition(
      strings,
      includeSeason ? seasonNumber : null,
      episodeNumber,
    );
    final parts = [
      if (seriesName.isNotEmpty) seriesName,
      if (position.isNotEmpty) position,
    ];
    return parts.isEmpty ? localizedName(strings) : parts.join(' · ');
  }

  String localizedWatchHistoryProgress(AppStrings strings) {
    final latest = latestWatchedEpisode;
    if (latest == null) return '';
    final position = _localizedEpisodePosition(
      strings,
      latest.season,
      latest.episode,
    );
    return position.isEmpty ? '' : strings.text('观看到{0}', [position]);
  }

  static String _localizedEpisodePosition(
    AppStrings strings,
    int? season,
    int? episode,
  ) => switch ((season, episode)) {
    (final season?, final episode?) => strings.text('第{0}季第{1}集', [
      season,
      episode,
    ]),
    (final season?, null) => strings.text('第{0}季', [season]),
    (null, final episode?) => strings.text('第{0}集', [episode]),
    (null, null) => '',
  };

  String get displayTitle => localizedDisplayTitle(AppStrings.source);
  String localizedDisplayTitle(AppStrings strings) {
    if (!isEpisode) return localizedName(strings);
    return [
      if (seriesName.isNotEmpty) seriesName,
      [
        if (episodeCode.isNotEmpty) episodeCode,
        localizedName(strings),
      ].join(' '),
    ].join(' · ');
  }

  String get episodeCode => [
    if (seasonNumber != null) 'S${seasonNumber.toString().padLeft(2, '0')}',
    if (episodeNumber != null) 'E${episodeNumber.toString().padLeft(2, '0')}',
  ].join();

  String get subtitle => localizedSubtitle(AppStrings.source);
  String localizedSubtitle(AppStrings strings) => [
    if (year > 0) '$year',
    if (isEpisode && episodeNumber != null)
      strings.text('第 {0} 集', [episodeNumber]),
    if (duration.inMinutes > 0) strings.text('{0} 分钟', [duration.inMinutes]),
  ].join(' · ');
  MediaItem withUserData(Json patch) => MediaItem({
    ...data,
    'UserData': {...userData, ...patch},
  }, latestWatchedEpisode: latestWatchedEpisode);
}

class MediaPage {
  final List<MediaItem> items;
  final int? total;
  final int rawCount;
  final bool? hasMore;
  MediaPage(this.items, this.total, {int? rawCount, this.hasMore})
    : rawCount = rawCount ?? items.length;
  factory MediaPage.parse(Object? value) {
    final json = object(value);
    final list = value is List ? value : json['Items'];
    if (list is! List) throw const FormatException('服务器返回的媒体列表无效');
    return MediaPage(
      list.map(MediaItem.fromJson).where((x) => x.id.isNotEmpty).toList(),
      json['TotalRecordCount'] is num
          ? number(json['TotalRecordCount']).toInt()
          : null,
      rawCount: list.length,
    );
  }
}

String libraryTypes(MediaItem item) => switch (item.collectionType) {
  _ when item.type == 'MusicAlbum' => 'Audio',
  'movies' => 'Movie',
  'tvshows' => 'Series',
  'boxsets' => 'BoxSet',
  'music' => 'MusicAlbum',
  'musicvideos' => 'MusicVideo',
  'homevideos' => 'Video',
  _ =>
    item.type == 'BoxSet'
        ? 'Movie,Series,BoxSet'
        : 'Movie,Series,BoxSet,MusicAlbum,Video',
};

String clockTime(Duration duration) {
  final s = duration.inSeconds.clamp(0, 359999);
  return '${s >= 3600 ? '${s ~/ 3600}:' : ''}${((s % 3600) ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}

String prettyJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);
