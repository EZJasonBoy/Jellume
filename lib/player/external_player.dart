import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../core/subtitles.dart';

/// Android-only opt-in: Dolby Vision sources are handed to an external
/// player (DV Player) instead of the built-in mpv. The setting is kept out
/// of [defaultAppSettings] so it stays on this device and is not synced to
/// platforms that cannot use it.
const externalPlayerSetting = 'useExternalPlayer';

bool get externalPlayerSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Whether the selected media source is a Dolby Vision source, based on the
/// video stream metadata the server reported for this exact version.
/// Unknown metadata means "not Dolby Vision" so playback stays in mpv.
bool isDolbyVisionSource(Json source) {
  if (source['IsInfiniteStream'] == true || source['LiveStreamId'] != null) {
    return false;
  }
  final video = objects(source['MediaStreams'])
      .where(
        (stream) => stream['Type'] == 'Video' && stream['IsExternal'] != true,
      )
      .firstOrNull;
  if (video == null) return false;
  final range = '${video['VideoRangeType'] ?? ''} ${video['VideoRange'] ?? ''}'
      .toUpperCase()
      .replaceAll(RegExp(r'[^A-Z0-9]'), '');
  if (range.contains('DOVI') || range.contains('DOLBYVISION')) return true;
  // Some servers omit VideoRangeType but still report the DV profile.
  final rawProfile = video['DvProfile'];
  final profile = number(
    rawProfile is String ? double.tryParse(rawProfile) : rawProfile,
  );
  return profile > 0;
}

/// Emby/Jellyfin ticks are 100 ns units; the external player API uses
/// integer milliseconds (an Android `int` extra).
int ticksToExternalMs(int ticks) {
  if (ticks <= 0) return 0;
  final ms = ticks ~/ 10000;
  return ms > 0x7fffffff ? 0x7fffffff : ms;
}

int externalMsToTicks(int ms) => ms <= 0 ? 0 : ms * 10000;

Duration externalPosition(int ms) => Duration(milliseconds: ms < 0 ? 0 : ms);

/// Removes credential query parameters from a same-server media URL. The
/// external player receives authentication through request headers instead,
/// so the token never travels inside the URL it is asked to open.
Uri stripCredentialQuery(Uri uri) {
  if (!uri.hasQuery) return uri;
  final kept = <String, List<String>>{};
  uri.queryParametersAll.forEach((key, values) {
    if (!const {
      'api_key',
      'apikey',
      'x-emby-token',
    }.contains(key.toLowerCase())) {
      kept[key] = values;
    }
  });
  return kept.isEmpty ? uri.replace(query: '') : uri.replace(queryParameters: kept);
}

/// Header lines in the "Name: value" layout DV Player parses. The JSON
/// content type of API calls must not leak into media requests.
List<String> externalHeaderLines(Map<String, String> headers) => [
  for (final entry in headers.entries)
    if (entry.key.toLowerCase() != 'content-type' &&
        entry.value.isNotEmpty &&
        !entry.value.contains('\r') &&
        !entry.value.contains('\n'))
      '${entry.key}: ${entry.value}',
];

class ExternalSubtitle {
  final Uri uri;
  final String name;
  final bool enabled;
  final int? streamIndex;
  const ExternalSubtitle({
    required this.uri,
    required this.name,
    this.enabled = false,
    this.streamIndex,
  });
}

/// Text subtitles an external player can fetch itself. Embedded tracks stay
/// inside the container for the player to select; bitmap formats are left
/// to mpv because the external subtitle API carries text tracks.
List<ExternalSubtitle> externalSubtitles(
  List<ServerSubtitle> subtitles, {
  required String preferredLanguage,
}) {
  const extensions = {'.srt', '.ass', '.ssa', '.vtt'};
  final text = subtitles.where((subtitle) {
    if (subtitle.isExternal != true) return false;
    final path = subtitle.uri.path.toLowerCase();
    return extensions.any(path.endsWith);
  }).toList();
  if (text.isEmpty) return const [];
  var enabled = 0;
  if (preferredLanguage != 'auto' && preferredLanguage != 'off') {
    final match = text.indexWhere(
      (subtitle) =>
          matchesSubtitleLanguage(
            '${subtitle.language} ${subtitle.title}',
            preferredLanguage,
          ) ||
          subtitle.language.toLowerCase().startsWith(
            preferredLanguage.toLowerCase().split('-').first,
          ),
    );
    if (match >= 0) enabled = match;
  }
  return [
    for (final (index, subtitle) in text.indexed)
      ExternalSubtitle(
        uri: stripCredentialQuery(subtitle.uri),
        name: subtitle.title.isEmpty ? subtitle.language : subtitle.title,
        enabled: index == enabled && preferredLanguage != 'off',
        streamIndex: subtitle.index,
      ),
  ];
}

/// The result an external player returns when it closes. A missing position
/// is kept distinct from zero so progress is never cleared by accident.
class ExternalPlaybackResult {
  final Duration? position;
  final Duration? duration;
  final bool completed;
  const ExternalPlaybackResult({
    this.position,
    this.duration,
    this.completed = false,
  });

  factory ExternalPlaybackResult.fromChannel(Object? value) {
    final map = value is Map ? value : const {};
    final positionMs = map['position'];
    final durationMs = map['duration'];
    final position = positionMs is num && positionMs >= 0
        ? externalPosition(positionMs.toInt())
        : null;
    final duration = durationMs is num && durationMs > 0
        ? externalPosition(durationMs.toInt())
        : null;
    final endedByCompletion = map['endBy'] == 'playback_completion';
    final nearEnd =
        position != null &&
        duration != null &&
        duration > const Duration(seconds: 30) &&
        position >= duration - const Duration(seconds: 10);
    return ExternalPlaybackResult(
      position: position,
      duration: duration,
      completed: endedByCompletion || nearEnd,
    );
  }
}

class ExternalPlayerUnavailable implements Exception {
  const ExternalPlayerUnavailable();
  @override
  String toString() => 'No external player available';
}

/// Launches the system player chooser (DV Player understands the extras;
/// other players may ignore some of them) and waits for it to close.
///
/// Extras follow the protocol DV Player implements in
/// `PlayerActivity.openVideoIntent` / `finish`: ACTION_VIEW with a video
/// MIME type, `title` (String), `position` (int, ms), `return_result`
/// (bool), `headers` (String[] of "Name: value"), `subs` / `subs.enable`
/// (Uri arrays) and `subs.name` (String[]). The result carries `position`
/// and `duration` (int, ms) plus `end_by`.
Future<ExternalPlaybackResult> launchExternalPlayer({
  required Uri uri,
  required String title,
  required Duration resume,
  required Map<String, String> headers,
  List<ExternalSubtitle> subtitles = const [],
  MethodChannel channel = const MethodChannel(
    'app.altriayu.jellume/external_player',
  ),
}) async {
  final Object? result;
  try {
    result = await channel.invokeMethod<Object?>('play', {
      'url': stripCredentialQuery(uri).toString(),
      'title': title,
      'positionMs': ticksToExternalMs(resume.inMicroseconds * 10),
      'headers': externalHeaderLines(headers),
      'subtitles': [
        for (final subtitle in subtitles)
          {
            'url': subtitle.uri.toString(),
            'name': subtitle.name,
            'enabled': subtitle.enabled,
          },
      ],
    });
  } on MissingPluginException {
    throw const ExternalPlayerUnavailable();
  } on PlatformException catch (error) {
    if (error.code == 'no_player' || error.code == 'unavailable') {
      throw const ExternalPlayerUnavailable();
    }
    rethrow;
  }
  if (result == null) throw const ExternalPlayerUnavailable();
  return ExternalPlaybackResult.fromChannel(result);
}
