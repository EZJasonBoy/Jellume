import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../core/http_transport.dart';
import '../core/models.dart';
import 'pgs_packets.dart';
import 'translated_subtitles.dart';

/// Server metadata only decides whether to probe. Media3 must parse Dolby
/// configuration bytes and render a frame with a matching hardware decoder.
bool androidDolbyCandidate(
  Json source, {
  required bool hardware,
  required bool transcode,
  required bool television,
  bool directMediaCodec = false,
}) {
  if (!hardware ||
      transcode ||
      (television && !directMediaCodec) ||
      source['LiveStreamId'] != null ||
      source['IsInfiniteStream'] == true ||
      !const {'mkv', 'matroska', 'mp4', 'm4v', 'mov'}.contains(
        string(source['Container']).split(',').first.trim().toLowerCase(),
      )) {
    return false;
  }
  final videos = objects(source['MediaStreams']).where(
    (s) =>
        s['Type'] == 'Video' &&
        s['IsExternal'] != true &&
        s['IsAttachedPic'] != true,
  );
  if (videos.length != 1) return false;
  final video = videos.single;
  final codec = string(video['Codec']).trim().toLowerCase();
  if (!const {
        'hevc',
        'h265',
        'h.265',
        'hvc1',
        'hev1',
        'dvhe',
        'dvh1',
      }.contains(codec) ||
      number(video['Rotation']) != 0) {
    return false;
  }
  final raw = video['DvProfile'];
  final profile = number(raw is String ? double.tryParse(raw) : raw);
  if (profile != 0) {
    return profile.isFinite && const {5, 7, 8}.contains(profile.floor());
  }
  return codec == 'dvhe' ||
      codec == 'dvh1' ||
      ['VideoRangeType', 'VideoRange', 'ExtendedVideoType'].any((key) {
        final range = string(video[key]).replaceAll(' ', '').toLowerCase();
        return range.startsWith('dovi') || range.startsWith('dolbyvision');
      });
}

Future<bool> supportsDolbyDisplay() async {
  const device = MethodChannel('app.altriayu.jellume/device');
  try {
    return await device
            .invokeMethod<bool>('dolbyVisionDisplay')
            .timeout(const Duration(seconds: 1)) ==
        true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  } on TimeoutException {
    return false;
  }
}

enum DolbyFailure {
  surface,
  open,
  format,
  video,
  audio,
  decode,
  empty,
  network,
  control,
  subtitle,
}

/// Each instance belongs to exactly one platform view and one session open.
/// Never transfer URLs, track IDs or pending channel calls to its successor.
class AndroidDolbyPlayer extends PlatformPlayer {
  AndroidDolbyPlayer({
    required super.configuration,
    required this.scope,
    required this.onFailure,
    required this.bufferBytes,
    required this.source,
    this.tvSize,
  });

  final RequestScope scope;
  final void Function(DolbyFailure) onFailure;
  final int bufferBytes;
  final Json source;
  final Size? tvSize;
  late final output = Player(platformPlayer: this);
  static const viewType = 'app.altriayu.jellume/dolby_video';
  final _attached = Completer<void>();
  final _ready = Completer<void>();
  MethodChannel? _channel;
  bool _stopped = false;
  bool _opened = false;
  DolbyFailure? failure;
  int? profile;
  String? decoder;
  bool rpuSeen = false;
  bool bt2020Pq = false;
  final _unsupportedAudio = <String>{};
  bool audioPreferenceSkipped = false;
  String? audioMime;
  String? audioDecoder;
  int audioRendered = 0;
  double? aspect;
  final overlayBitmap = ValueNotifier<PgsPacket?>(null);
  final _sidecars = <String, SubtitleTrack>{};
  CaptionTrack? _text;
  CaptionTrack? get externalCaptions => _text;
  SupPgs? _sup;
  int _delayMs = 0, _selection = 0;
  bool get _current => !_stopped && !scope.cancelled;

  void attach(int id) {
    if (!_current || _attached.isCompleted) return;
    final channel = _channel = MethodChannel('$viewType/$id');
    channel.setMethodCallHandler((call) async {
      if (!_current || failure != null) return;
      try {
        switch (call.method) {
          case 'ready':
            if (_ready.isCompleted) return;
            final data = call.arguments as Map;
            _tracks(data);
            _update(data);
            _ready.complete();
          case 'state':
            if (_ready.isCompleted) _update(call.arguments as Map);
          case 'failure':
            _fail(
              DolbyFailure.values
                      .where((f) => f.name == call.arguments)
                      .firstOrNull ??
                  DolbyFailure.decode,
            );
        }
      } catch (_) {
        _fail(DolbyFailure.format);
      }
    });
    _attached.complete();
  }

  void surfaceFailed() => _fail(DolbyFailure.surface);

  void _fail(DolbyFailure reason) {
    if (!_current || failure != null) return;
    failure = reason;
    if (!_attached.isCompleted) _attached.complete();
    if (!_ready.isCompleted) _ready.complete();
    if (_opened) onFailure(reason);
  }

  Future<void> _wait(Future<void> operation, Duration deadline) async {
    await Future.any([operation, scope.whenCancelled]).timeout(deadline);
    if (!_current) throw const Cancelled();
    if (failure != null) throw const FormatException();
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (playable is! Media || _opened || !_current) throw const Cancelled();
    final url = Uri.parse(playable.uri);
    if (url.scheme != 'http' ||
        url.host != '127.0.0.1' ||
        !url.hasPort ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        !RegExp(r'^/[0-9a-f-]{36}/video\.(mkv|mp4|mov|m4v|bin)$')
            .hasMatch(url.path)) {
      throw const FormatException();
    }
    await _wait(_attached.future, const Duration(seconds: 3));
    await _wait(
      _channel!.invokeMethod<void>('open', {
        'url': url.toString(),
        'startMs': playable.start?.inMilliseconds ?? 0,
        'bufferBytes': bufferBytes,
        if (tvSize case final size?) ...{
          'width': size.width.toInt(),
          'height': size.height.toInt(),
        },
      }),
      const Duration(seconds: 4),
    );
    await _wait(_ready.future, const Duration(seconds: 25));
    if (play) {
      await _wait(_send('play'), const Duration(seconds: 3));
    }
    _opened = true;
  }

  void _tracks(Map data) {
    final width = data['width'] as int, height = data['height'] as int;
    final actual = data['profile'] as int;
    if (width <= 0 || height <= 0 || !const {5, 7, 8}.contains(actual)) {
      throw const FormatException();
    }
    final streams = objects(source['MediaStreams']);
    List<Json> embedded(String type) => streams
        .where((s) => s['Type'] == type && s['IsExternal'] != true)
        .toList();
    final audio = embedded('Audio');
    final subs = embedded('Subtitle');
    final nativeAudio = (data['audio'] as List).cast<Map>();
    final nativeSubs = (data['subtitles'] as List).cast<Map>();
    // mpv and persisted preferences number each type from 1. A missing
    // stream would slide the remaining IDs onto the wrong languages.
    if (audio.isNotEmpty && audio.length != nativeAudio.length ||
        subs.isNotEmpty && subs.length != nativeSubs.length) {
      throw const FormatException();
    }
    final audioOptions = [AudioTrack.auto(), AudioTrack.no()];
    final subOptions = [SubtitleTrack.auto(), SubtitleTrack.no()];
    var selectedAudio = AudioTrack.no();
    var selectedSub = SubtitleTrack.no();
    for (final (i, t) in nativeAudio.indexed) {
      final stream = audio.elementAtOrNull(i);
      final id = '${i + 1}';
      final track = AudioTrack(
        id,
        (t['title'] ?? stream?['DisplayTitle'] ?? stream?['Title']) as String?,
        (t['language'] ?? stream?['Language']) as String?,
        codec: stream?['Codec'] as String?,
      );
      audioOptions.add(track);
      if (t['supported'] == false) _unsupportedAudio.add(id);
      if (t['selected'] == true) selectedAudio = track;
    }
    for (final (i, t) in nativeSubs.indexed) {
      final track = SubtitleTrack(
        '${i + 1}',
        t['title'] as String?,
        t['language'] as String?,
        codec: subs.elementAtOrNull(i)?['Codec'] as String?,
      );
      subOptions.add(track);
      if (t['selected'] == true) selectedSub = track;
    }
    profile = actual;
    decoder = data['decoder'] as String?;
    final ratio = (data['pixelRatio'] as num?)?.toDouble() ?? 1;
    aspect = width / height * (ratio.isFinite && ratio > 0 ? ratio : 1);
    state = state.copyWith(
      track: Track(audio: selectedAudio, subtitle: selectedSub),
      tracks: Tracks(audio: audioOptions, subtitle: subOptions),
      width: width,
      height: height,
      videoParams: VideoParams(
        w: width,
        h: height,
        dw: width,
        dh: height,
        rotate: 0,
      ),
    );
    tracksController.add(state.tracks);
    trackController.add(state.track);
    videoParamsController.add(state.videoParams);
    widthController.add(width);
    heightController.add(height);
  }

  void _update(Map data) {
    final old = state;
    audioMime = data['audioMime'] as String?;
    audioDecoder = data['audioDecoder'] as String?;
    audioRendered = data['audioRendered'] as int? ?? 0;
    rpuSeen |= data['rpu'] == true;
    if (data['bt2020Pq'] case final bool pq) {
      bt2020Pq = pq;
    }
    state = old.copyWith(
      playing: data['playing'] == true,
      buffering: data['buffering'] == true,
      completed: data['completed'] == true,
      duration: Duration(milliseconds: data['duration'] as int),
      position: Duration(milliseconds: data['position'] as int),
      buffer: Duration(milliseconds: data['buffer'] as int),
    );
    if (state.position != old.position) {
      positionController.add(state.position);
      _refreshSidecar();
    }
    if (state.playing != old.playing) playingController.add(state.playing);
    if (state.buffering != old.buffering) {
      bufferingController.add(state.buffering);
    }
    if (state.completed != old.completed) {
      completedController.add(state.completed);
    }
    if (state.duration != old.duration) durationController.add(state.duration);
    if (state.buffer != old.buffer) bufferController.add(state.buffer);
  }

  Future<void> _send(String method, [Object? value]) async {
    final reply = await _channel!.invokeMethod<Object?>(method, value);
    if (_current && failure == null && reply is Map) _update(reply);
  }

  Future<void> _control(String method, [Object? value]) async {
    if (!_current || failure != null) return;
    try {
      await _send(method, value).timeout(const Duration(seconds: 3));
    } catch (_) {
      _fail(switch (method) {
        'audio' => DolbyFailure.audio,
        'subtitle' => DolbyFailure.subtitle,
        _ => DolbyFailure.control,
      });
    }
  }

  @override
  Future<void> play() => _control('play');
  @override
  Future<void> pause() => _control('pause');
  @override
  Future<void> playOrPause() => state.playing ? pause() : play();
  @override
  Future<void> seek(Duration duration) =>
      _control('seek', duration.inMilliseconds);
  @override
  Future<void> setRate(double rate) async {
    if (!_current) return;
    state = state.copyWith(rate: rate);
    rateController.add(rate);
    await _control('speed', rate);
  }

  @override
  Future<void> setVolume(double volume) async {
    await _control('volume', volume / 100);
    if (!_current) return;
    state = state.copyWith(volume: volume);
    volumeController.add(volume);
  }

  // A saved choice is best effort. If Media3 has already selected a usable
  // track, don't tear down the Dolby surface to restore an unavailable one.
  // A deliberate change in the menu may still request mpv for that track.
  Future<bool> restoreAudioTrack(AudioTrack track) async {
    if (!_current || failure != null) return false;
    final active = state.track.audio.id;
    if (active == track.id) return true;
    if (int.tryParse(active) != null && _unsupportedAudio.contains(track.id)) {
      audioPreferenceSkipped = true;
      debugPrintSynchronously('JellumeVideo audio=retained reason=unsupported');
      return false;
    }
    await setAudioTrack(track);
    return _current && failure == null;
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    if (!_current || failure != null) return;
    audioPreferenceSkipped = false;
    if (state.track.audio.id == track.id && int.tryParse(track.id) != null) {
      return;
    }
    state = state.copyWith(track: state.track.copyWith(audio: track));
    trackController.add(state.track);
    await _control('audio', track.id);
  }

  @override
  Future<Uint8List?> screenshot({
    String? format = 'image/jpeg',
    bool includeLibassSubtitles = false,
  }) async {
    if (!_current) return null;
    final bytes = await _channel?.invokeMethod<Uint8List>('screenshot', format);
    return _current ? bytes : null;
  }

  // External captions already passed the session's download policy. Keep
  // filenames and local filesystem access entirely on the Dart side.
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    final revision = ++_selection;
    bool valid() => _current && _selection == revision;
    if (!valid()) return;
    final added = track.uri || track.data;
    final sidecar = added ? track : _sidecars[track.id];
    CaptionTrack? text;
    SupPgs? sup;
    if (sidecar != null) {
      if (sidecar.uri) {
        final file = File.fromUri(Uri.parse(sidecar.id));
        if (await file.length() > 16 * 1024 * 1024) {
          throw const FormatException();
        }
        final bytes = await file.readAsBytes();
        if (!valid()) return;
        if (bytes.length >= 13 && bytes[0] == 0x50 && bytes[1] == 0x47) {
          sup = await compute(SupPgs.new, bytes);
        } else {
          text = CaptionTrack(
            await compute(parseCaptions, utf8.decode(bytes)),
            null,
          );
        }
      } else {
        text = CaptionTrack(await compute(parseCaptions, sidecar.id), null);
      }
      if (!valid()) return;
    }
    // A rejected embedded track can immediately trigger a reload in mpv.
    // Store the requested choice before the platform callback can run.
    _text = text;
    _sup = sup;
    var selected = track;
    if (added) {
      final subs = state.tracks.subtitle;
      selected = SubtitleTrack(
        '${subs.length - 1}',
        track.title ?? 'external',
        track.language,
        codec: sup != null ? 'pgs' : 'subrip',
      );
      _sidecars[selected.id] = track;
      state = state.copyWith(
        tracks: Tracks(
          audio: state.tracks.audio,
          subtitle: [...subs, selected],
        ),
      );
      tracksController.add(state.tracks);
    }
    state = state.copyWith(track: state.track.copyWith(subtitle: selected));
    trackController.add(state.track);
    _refreshSidecar();
    await _control('subtitle', sidecar == null ? track.id : 'no');
  }

  Future<void> setSubtitleDelay(int ms) async {
    _delayMs = ms;
    if (!_current) return;
    _refreshSidecar();
    await _control('delay', ms);
  }

  void _refreshSidecar() {
    final ms = state.position.inMilliseconds - _delayMs;
    overlayBitmap.value = _sup?.at(ms);
  }

  Uint8List displaySet(PgsPacket packet) => packet.displaySet(_sup?.at);
  void subtitleFailed() => _fail(DolbyFailure.subtitle);

  @override
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    if (!_attached.isCompleted) _attached.complete();
    if (!_ready.isCompleted) _ready.complete();
    final channel = _channel;
    _channel = null;
    channel?.setMethodCallHandler(null);
    try {
      await channel
          ?.invokeMethod<void>('stop')
          .timeout(const Duration(seconds: 3));
    } on Exception {
      // PlatformView.dispose releases the player even if the channel was lost.
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
    overlayBitmap.dispose();
    await super.dispose();
  }
}
