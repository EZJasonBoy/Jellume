import 'package:media_kit/media_kit.dart';

import '../core/models.dart';
import '../core/series_preferences.dart';
import '../core/subtitles.dart';

sealed class SubtitleChoice {}

// Only wait leaves the preference pending for the next track list.
enum UnchangedSubtitle implements SubtitleChoice { wait, keep }

final class NativeSubtitleChoice implements SubtitleChoice {
  final SubtitleTrack track;
  const NativeSubtitleChoice(this.track);
}

final class ServerSubtitleChoice implements SubtitleChoice {
  final ServerSubtitle track;
  final bool background;
  const ServerSubtitleChoice(this.track, {this.background = false});
}

bool _isTrack(String id) => id != 'auto' && id != 'no';

/// Resolves one player track list against its source. Server delivery options
/// are only needed for some preferences and can be expensive to construct.
class TrackSelection {
  final Json? source;
  final Tracks tracks;
  final bool usesSourceTracks;
  final Map<String, int> serverSubtitleIndices;
  final List<ServerSubtitle> Function() _serverSubtitles;
  late final _server = _serverSubtitles();
  late final _streams = objects(source?['MediaStreams']);
  late final _audio = tracks.audio.where((t) => _isTrack(t.id)).toList();
  late final _subtitles = tracks.subtitle.where((t) => _isTrack(t.id));

  TrackSelection(
    this.source,
    this.tracks, {
    required this.usesSourceTracks,
    required this.serverSubtitleIndices,
    required this._serverSubtitles,
  });

  static Iterable<Json> indexedAudio(Json? media) =>
      objects(media?['MediaStreams'])
          .where((s) => s['Type'] == 'Audio' && s['Index'] is int);

  Json? streamAt(String type, int? index) => index == null
      ? null
      : _streams
            .where((s) => s['Type'] == type && s['Index'] == index)
            .firstOrNull;

  // mpv numbers the embedded tracks of each type separately, starting at 1.
  Json? sourceStream(String type, String trackId) {
    final ordinal = int.tryParse(trackId);
    if (ordinal == null || ordinal < 1) return null;
    return _streams
        .where((s) => s['Type'] == type && s['IsExternal'] != true)
        .elementAtOrNull(ordinal - 1);
  }

  Json? embeddedSubtitleStream(SubtitleTrack track) {
    if (!usesSourceTracks ||
        track.data ||
        track.uri ||
        serverSubtitleIndices.containsKey(track.id)) {
      return null;
    }
    final stream = sourceStream('Subtitle', track.id);
    return stream?['IsExternal'] == false ? stream : null;
  }

  TrackFeatures audioFeatures(AudioTrack track) => TrackFeatures(
    track.language,
    track.title,
    stream: track.id.startsWith('server:')
        ? streamAt('Audio', int.tryParse(track.id.substring(7)))
        : usesSourceTracks
        ? sourceStream('Audio', track.id)
        : null,
  );

  TrackFeatures serverFeatures(ServerSubtitle track) => TrackFeatures(
    track.language,
    track.title,
    stream: streamAt('Subtitle', track.index),
    external: track.isExternal,
  );

  TrackFeatures nativeFeatures(SubtitleTrack track) => TrackFeatures(
    track.language,
    track.title,
    stream: embeddedSubtitleStream(track),
  );

  bool get hasAudio => _audio.isNotEmpty;

  // A language fallback must still allow automatic TrueHD recovery.
  ({AudioTrack track, bool pinned})? chooseAudio({
    required String? pinnedId,
    required TrackFeatures? series,
    required String language,
  }) {
    final pinned =
        _audio.where((t) => t.id == pinnedId).firstOrNull ??
        series?.match(_audio, audioFeatures);
    if (pinned != null) return (track: pinned, pinned: true);
    if (language == 'auto') return null;
    final preferred = language.toLowerCase();
    for (final track in _audio) {
      final label = '${track.language} ${track.title}'.toLowerCase();
      if (label.contains(preferred)) {
        return (track: track, pinned: false);
      }
    }
    return null;
  }

  SubtitleChoice? matchSeasonSubtitle(TrackFeatures saved) {
    // Score both kinds together so a tie across sources remains ambiguous.
    final options = <({SubtitleChoice choice, TrackFeatures features})>[
      for (final track in _subtitles)
        if (!track.uri && !track.data)
          (
            choice: NativeSubtitleChoice(track),
            features: nativeFeatures(track),
          ),
      for (final track in _server)
        (choice: ServerSubtitleChoice(track), features: serverFeatures(track)),
    ];
    return saved.match(options, (option) => option.features)?.choice;
  }

  SubtitleChoice chooseSubtitle({
    required String? saved,
    required bool remember,
    required String language,
    required String activeId,
    required bool remoteOrStrm,
    required bool serverOnly,
  }) {
    final remembered = remember ? saved : null;
    late final nativeMatch = _subtitles
        .where((track) => matchesSubtitleLanguage(_label(track), language))
        .firstOrNull;
    if (remoteOrStrm &&
        (remembered == null || remembered == 'auto') &&
        language != 'off' &&
        (language == 'auto' ? !_isTrack(activeId) : nativeMatch == null)) {
      final sidecar = _automaticSidecar(language);
      if (sidecar != null) {
        return ServerSubtitleChoice(sidecar, background: true);
      }
    }
    if (serverOnly) return _avPlayerSubtitle(remembered, language);

    // Wait for mpv to enumerate tracks unless the stored ID or setting can
    // be handled without a native track list.
    if (remembered?.startsWith('server:') != true &&
        remembered != 'no' &&
        language != 'off' &&
        _subtitles.isEmpty) {
      return UnchangedSubtitle.wait;
    }
    if (remembered != null) return _rememberedSubtitle(remembered);
    if (language == 'off') return NativeSubtitleChoice(SubtitleTrack.no());
    if (language == 'auto' || nativeMatch == null) {
      return UnchangedSubtitle.keep;
    }
    return NativeSubtitleChoice(nativeMatch);
  }

  ServerSubtitleChoice? _delivered(String? id) {
    if (id == null || !id.startsWith('server:')) return null;
    final track = _server.where((t) => t.preference == id).firstOrNull;
    return track == null ? null : ServerSubtitleChoice(track);
  }

  // AVPlayer starts without subtitles and honors off before any saved ID.
  SubtitleChoice _avPlayerSubtitle(String? id, String language) {
    if (id == 'no' || language == 'off') return UnchangedSubtitle.keep;
    final delivered = _delivered(id);
    if (delivered != null) return delivered;
    if (language != 'auto') {
      for (final track in _server) {
        if (_matchesLanguage(track, language)) {
          return ServerSubtitleChoice(track);
        }
      }
    }
    return UnchangedSubtitle.keep;
  }

  SubtitleChoice _rememberedSubtitle(String id) {
    final delivered = _delivered(id);
    if (delivered != null) return delivered;
    // Older builds saved downloaded copies of embedded streams as server:N.
    final index = id.startsWith('server:')
        ? int.tryParse(id.substring(7))
        : null;
    for (final track in tracks.subtitle) {
      if (track.id == id ||
          (index != null && embeddedSubtitleStream(track)?['Index'] == index)) {
        return NativeSubtitleChoice(track);
      }
    }
    return index == null ? UnchangedSubtitle.keep : UnchangedSubtitle.wait;
  }

  ServerSubtitle? _automaticSidecar(String language) {
    final index = source?['DefaultSubtitleStreamIndex'];
    ServerSubtitle? first, marked;
    for (final track in _server) {
      if (track.isExternal != true) continue;
      final stream = streamAt('Subtitle', track.index);
      if (stream?['IsTextSubtitleStream'] == false) continue;
      if (language != 'auto' && !_matchesLanguage(track, language)) continue;
      if (index != null && track.index == index) return track;
      if (stream?['IsDefault'] == true) marked ??= track;
      first ??= track;
    }
    return marked ?? first;
  }

  bool _matchesLanguage(ServerSubtitle track, String language) =>
      matchesSubtitleLanguage('${track.language} ${track.title}', language);

  String _label(SubtitleTrack track) {
    final embedded = embeddedSubtitleStream(track);
    return [
      track.language,
      track.title,
      embedded?['DisplayTitle'],
      embedded?['DisplayLanguage'],
      embedded?['Title'],
      embedded?['Language'],
    ].whereType<String>().join(' ');
  }
}
