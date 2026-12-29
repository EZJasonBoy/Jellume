import 'models.dart';
import 'subtitles.dart';

final _remoteUrl = RegExp(r'^https?://', caseSensitive: false);
final _filePath = RegExp(
  r'^(?:\\|[a-z]:[/\\]|(?:smb|file):)',
  caseSensitive: false,
);

bool _isStrm(String path) => path.toLowerCase().endsWith('.strm');

bool isRemoteOrStrmPath(String path) =>
    _remoteUrl.hasMatch(path) || _isStrm(path);

bool isLocalStrmPath(String path) =>
    !_remoteUrl.hasMatch(path) && _isStrm(path);

// Jellyfin may put a filesystem path in DeliveryUrl. In particular, parsing
// a Windows UNC path as a URL would turn the share host into an authority.
bool _isSidecarPath(String delivery, String path) {
  if (_remoteUrl.hasMatch(delivery)) return false;
  if (_filePath.hasMatch(delivery)) return true;
  if (path.isEmpty || _remoteUrl.hasMatch(path)) return false;
  final local = Uri.tryParse(path);
  final target = Uri.tryParse(delivery);
  return local != null &&
      target != null &&
      !target.hasQuery &&
      target.path == local.path &&
      (!target.hasAuthority || target.authority == local.authority);
}

/// A stream from PlaybackInfo, before URL resolution or authentication.
final class SubtitleStream {
  SubtitleStream(this._data);

  final Json _data;
  late final int? _index = switch (_data['Index']) {
    int index when index >= 0 => index,
    _ => null,
  };
  late final bool? _external = switch (_data['IsExternal']) {
    bool value => value,
    _ => null,
  };
  late final String? _format = switch (string(_data['Codec']).toLowerCase()) {
    'subrip' || 'srt' || 'mov_text' => 'srt',
    'webvtt' || 'vtt' => 'vtt',
    'ass' => 'ass',
    'ssa' => 'ssa',
    _ => null,
  };

  String get _delivery => string(_data['DeliveryUrl']);
  String get _path => string(_data['Path']);

  bool matches(
    String videoPath,
    String rule, {
    required bool includeEmbedded,
    required bool extractEmbedded,
    required Set<String>? supportedFormats,
  }) {
    final selected = switch (_external) {
      true => matchesExternalSubtitleRule(videoPath, _path, rule),
      false => includeEmbedded && (extractEmbedded || _delivery.isNotEmpty),
      // An unclassified stream can only use a server-supplied URL.
      null => _delivery.isNotEmpty,
    };
    return selected &&
        (supportedFormats == null || supportedFormats.contains(_format));
  }

  String? address(String itemId, String sourceId, {required bool jellyfin}) {
    final delivery = _delivery;
    final needsEndpoint =
        delivery.isEmpty ||
        (jellyfin && _external == true && _isSidecarPath(delivery, _path));
    if (!needsEndpoint) return delivery;
    if (_index == null || _format == null || sourceId.isEmpty) return null;
    return '/Videos/${Uri.encodeComponent(itemId)}/${Uri.encodeComponent(sourceId)}'
        '/Subtitles/$_index/0/Stream.$_format';
  }

  ServerSubtitle toServerSubtitle(Uri uri) {
    final language = string(_data['Language']);
    return ServerSubtitle(
      index: _index,
      isExternal: _external,
      title: string(_data['DisplayTitle'], string(_data['Title'], language)),
      language: language,
      uri: uri,
    );
  }
}
