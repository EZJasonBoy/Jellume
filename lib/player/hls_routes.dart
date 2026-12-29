import 'dart:async';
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
    Uri Function(Uri) sanitize, {
    MediaHttpApproval? approvedServer,
  }) async {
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
      checkHttpPolicy(uri, approvedServer: approvedServer);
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

bool isRangeInterruption(Object error) =>
    error is TimeoutException ||
    error is SocketException ||
    error is HttpException;

/// Static files and HLS segments must not become a second, unchecked playlist
/// when a server returns the wrong MIME type. Inspect across chunk boundaries.
Stream<List<int>> rejectNestedPlaylist(Stream<List<int>> source) =>
    PlaylistProbe().check(source);

// A second "<!--" cannot occur inside an XML comment. Treating it as text
// would let a replacement MPD use its own comment to close a previous one.
final _xmlProlog = RegExp(
  r'(?:<\?.*?\?>|<!--(?:[^-]|-(?!-))*-->)\s*',
  dotAll: true,
);
final _dashRoot = RegExp(r'<MPD[\s/>]');

/// One logical range can span several HTTP responses. Keep unresolved bytes
/// across short reads, but also check each new response for a replacement.
class PlaylistProbe {
  static const _maxProbe = 512;
  static const _decoder = Utf8Decoder(allowMalformed: true);
  final _prefix = <int>[];
  final _starts = <int>[];
  int _received = 0;
  int get received => _received;
  int get pending => _prefix.length;

  // The requested bytes can be complete even when the HTTP stream was cut.
  List<int> finish() => _release(complete: true);

  // Count the current response at the input, before holding a split signature.
  Stream<List<int>> check(
    Stream<List<int>> source, {
    int? expectedBytes,
    bool Function()? allowInterruptedEnd,
  }) async* {
    _received = 0;
    if (_starts.isEmpty || _starts.last != pending) _starts.add(pending);
    var limit = pending < 16 ? 16 : _maxProbe;
    try {
      await for (final chunk in source) {
        _received += chunk.length;
        if (expectedBytes != null && _received > expectedBytes) {
          throw const FormatException('Oversized media range');
        }
        if (_starts.isEmpty) {
          yield chunk;
          continue;
        }
        var offset = 0;
        while (offset < chunk.length && _starts.isNotEmpty) {
          final count = (chunk.length - offset).clamp(0, limit - pending);
          _prefix.addAll(chunk.getRange(offset, offset + count));
          offset += count;
          if (pending < limit) break;
          final bytes = _release(complete: false);
          if (bytes.isNotEmpty) yield bytes;
          limit = _maxProbe;
        }
        if (offset < chunk.length) yield chunk.sublist(offset);
      }
    } catch (error) {
      // A chunked response may lose its terminator after the last byte.
      // Only a live, complete range can use the normal prefix check below.
      if (_received != expectedBytes ||
          !isRangeInterruption(error) ||
          allowInterruptedEnd?.call() != true) {
        rethrow;
      }
    }
    if (pending > 0) {
      final bytes = expectedBytes == null || _received == expectedBytes
          ? finish()
          : _release(complete: false);
      if (bytes.isNotEmpty) yield bytes;
    }
  }

  List<int> _release({required bool complete}) {
    final count = _safeLength(complete);
    if (count == 0) return const [];
    final bytes = _prefix.sublist(0, count);
    _prefix.removeRange(0, count);
    _starts.removeWhere((start) => start < count);
    for (var i = 0; i < _starts.length; i++) {
      _starts[i] -= count;
    }
    return bytes;
  }

  int _safeLength(bool complete) {
    String? previousRoot;
    for (final start in _starts) {
      final text = _decoder.convert(_prefix, start).trimLeft();
      final root = _xmlRoot(text);
      // Compare suffixes after skipping complete prologs. A longer suffix
      // still starts inside a comment or PI. A fresh prolog that ends at
      // the same root needs its own full probe window.
      if (previousRoot != null && root.length > previousRoot.length) continue;
      final incomplete = _checkPrefix(text, root);
      if (!complete && incomplete && pending - start < _maxProbe) {
        return start;
      }
      // A replacement playlist can contain its own comment terminator.
      // Only an XML document can establish context for the next response.
      previousRoot =
          root.isEmpty || (root.startsWith('<') && !root.startsWith('</'))
          ? root
          : null;
    }
    return pending;
  }
}

String _xmlRoot(String text) {
  var offset = 0;
  while (true) {
    final markup = _xmlProlog.matchAsPrefix(text, offset);
    if (markup == null) return text.substring(offset);
    offset = markup.end;
  }
}

bool _checkPrefix(String text, String root) {
  const hls = '#EXTM3U';
  if (text.startsWith(hls) || _dashRoot.matchAsPrefix(root) != null) {
    throw const FormatException();
  }
  // A split UTF-8 BOM or whitespace decodes as one replacement character.
  return root == '\ufffd' ||
      hls.startsWith(text) ||
      '<MPD'.startsWith(root) ||
      '<!--'.startsWith(root) ||
      root.startsWith('<!--') ||
      root.startsWith('<?');
}
