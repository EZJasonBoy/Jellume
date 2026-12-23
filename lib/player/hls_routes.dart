import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/network_policy.dart';

typedef HlsRoute = ({Uri uri, bool playlist});

/// Paths are session-local capabilities. Never expose signed upstream URLs to
/// the decoder or accept arbitrary URLs from the loopback client.
class HlsRoutes {
  final _paths = <HlsRoute, String>{};
  final _routes = <String, HlsRoute>{};
  HlsRoute? operator [](String path) => _routes[path];

  static final _attribute = RegExp(r'([:,])URI="([^"]+)"(?=,|$)');
  static final _uriKey = RegExp(r'URI\s*=', caseSensitive: false);
  static final _suffix = RegExp(r'\.[A-Za-z0-9]{1,8}$');
  static const _playlists = {
    '#EXT-X-MEDIA',
    '#EXT-X-I-FRAME-STREAM-INF',
    '#EXT-X-IMAGE-STREAM-INF',
    '#EXT-X-RENDITION-REPORT',
  };

  Future<Uint8List> rewrite(
    HttpClientResponse response,
    Uri base,
    String prefix,
    Uri Function(Uri) sanitize,
  ) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 20))) {
      if (bytes.length + chunk.length > 4 * 1024 * 1024) {
        throw const FormatException();
      }
      bytes.add(chunk);
    }

    String register(String value, bool playlist) {
      if (value.isEmpty || value.length > 16384 || value.contains(r'{$')) {
        throw const FormatException();
      }
      final resolved = base.resolve(value);
      if (!{'http', 'https'}.contains(resolved.scheme) ||
          resolved.host.isEmpty ||
          resolved.userInfo.isNotEmpty) {
        throw const FormatException();
      }
      final uri = sanitize(resolved);
      checkHttpPolicy(uri);
      final lower = uri.path.toLowerCase();
      playlist = playlist || lower.endsWith('.m3u8') || lower.endsWith('.m3u');
      final route = (uri: uri, playlist: playlist);
      return _paths.putIfAbsent(route, () {
        if (_routes.length >= 32768) throw const FormatException();
        final suffix = playlist
            ? '.m3u8'
            : _suffix.firstMatch(uri.path)?[0] ?? '';
        final path = '/$prefix/${_routes.length}$suffix';
        _routes[path] = route;
        return path;
      });
    }

    final lines = const LineSplitter().convert(utf8.decode(bytes.takeBytes()));
    if (lines.isEmpty || lines.first != '#EXTM3U') {
      throw const FormatException();
    }
    final output = StringBuffer();
    var variant = false;
    for (var line in lines) {
      if (line.contains('\x00')) throw const FormatException();
      line = line.trim();
      if (line.isEmpty) continue;
      if (!line.startsWith('#')) {
        line = register(line, variant);
        variant = false;
      } else {
        final tag = line.split(':').first;
        if (tag == '#EXT-X-STREAM-INF') variant = true;
        // Refuse steering, variable substitution and unrecognized URI syntax.
        if (tag == '#EXT-X-CONTENT-STEERING' ||
            tag == '#EXT-X-DEFINE' ||
            _uriKey.hasMatch(line.replaceAll(_attribute, ''))) {
          throw const FormatException();
        }
        line = line.replaceAllMapped(_attribute, (match) {
          final path = register(match[2]!, _playlists.contains(tag));
          return '${match[1]}URI="$path"';
        });
      }
      output.writeln(line);
    }
    return utf8.encode(output.toString());
  }
}

bool hasPlaylistMime(HttpHeaders headers) {
  final type = headers.contentType?.mimeType ?? '';
  return type.contains('mpegurl') || type == 'application/dash+xml';
}

/// Static files and HLS segments must not become a second, unchecked playlist
/// when a server returns the wrong MIME type. Inspect across chunk boundaries.
Stream<List<int>> rejectNestedPlaylist(Stream<List<int>> source) async* {
  final prefix = <int>[];
  const maxProbe = 512;
  var limit = 16;
  var checked = false;
  await for (final chunk in source) {
    if (checked) {
      yield chunk;
      continue;
    }
    var count = 0;
    while (count < chunk.length && !checked) {
      prefix.add(chunk[count++]);
      if (prefix.length < limit) continue;
      // Only a possible XML prolog or split signature needs a longer probe.
      final incomplete = _checkPrefix(prefix);
      if (incomplete && limit < maxProbe) {
        limit = maxProbe;
      } else {
        checked = true;
      }
    }
    if (!checked) continue;
    yield prefix;
    if (chunk.length > count) yield chunk.sublist(count);
  }
  if (!checked && prefix.isNotEmpty) {
    _checkPrefix(prefix);
    yield prefix;
  }
}

final _xmlProlog = RegExp(r'(?:<\?.*?\?>|<!--.*?-->)\s*', dotAll: true);
final _dashRoot = RegExp(r'<MPD[\s/>]');

/// Reject a playlist and return true only if more bytes could reveal one.
bool _checkPrefix(List<int> bytes) {
  const hls = '#EXTM3U';
  final text = utf8.decode(bytes, allowMalformed: true).trimLeft();
  var offset = 0;
  while (true) {
    final markup = _xmlProlog.matchAsPrefix(text, offset);
    if (markup == null) break;
    offset = markup.end;
  }
  if (text.startsWith(hls) || _dashRoot.matchAsPrefix(text, offset) != null) {
    throw const FormatException();
  }
  final root = text.substring(offset);
  return hls.startsWith(text) ||
      '<MPD'.startsWith(root) ||
      '<!--'.startsWith(root) ||
      root.startsWith('<!--') ||
      root.startsWith('<?');
}
