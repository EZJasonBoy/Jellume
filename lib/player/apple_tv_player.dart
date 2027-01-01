import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_player/video_player.dart' as av;

import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/network_policy.dart';
import 'pgs_overlay.dart';
import 'tvos_dolby_subtitles.dart';

/// Only fixed stage names and numeric mpv errors cross the diagnostic boundary.
class TvLocalFailure extends FormatException {
  final String stage;
  final int? code;
  const TvLocalFailure._(this.stage, this.code)
    : super(
        stage == 'timeout' ? '连接超时，请检查网络后重试' : '本机无法播放这个媒体版本，请更换版本或手动选择固定码率',
      );

  factory TvLocalFailure.from(Object error, String operation) {
    if (error is TimeoutException) {
      return const TvLocalFailure._('timeout', null);
    }
    if (error is PlatformException && error.code == 'local-playback') {
      final data = error.details;
      if (data is Map) {
        final stage = data['stage'];
        final code = data['mpv'];
        if (stage is String &&
            const {
              'create',
              'surface',
              'option',
              'init',
              'load',
              'video',
              'output',
              'audio',
              'format',
              'play',
              'control',
            }.contains(stage)) {
          return TvLocalFailure._(stage, code is int ? code : null);
        }
      }
    }
    return TvLocalFailure._(operation, null);
  }

  bool get videoFailure => stage == 'video' || stage == 'output';
  String get diagnostic => 'mpv $stage${code == null ? "" : " $code"}';
}

/// AVPlayer for Apple platforms, with a tvOS-only local mpv adapter.
class AppleTvPlayer extends PlatformPlayer {
  AppleTvPlayer({required super.configuration});

  int forwardCacheMiB = tvForwardCacheDefault;
  int backCacheMiB = tvBackCacheDefault;
  bool useLocalDecoder = false, preferHardware = true;
  static int _nextLocalId = 0;
  static const _mpv = MethodChannel('app.altriayu.jellume/mpv');
  int? _localId;
  Timer? _localTimer;
  final localAudioTracks = <int, AudioTrack>{};
  av.VideoPlayerController? _controller;
  int _subtitleRevision = 0;
  TvDolbySubtitles? _embedded;
  static const _channel = MethodChannel('app.altriayu.jellume/tvos_playback');
  void Function(String)? onDiagnostic;
  void Function(Map<Object?, Object?>)? onPlayerSnapshot;
  void Function(String decoder, bool fallback)? onDecoder;
  void Function(Object? transportError)? onTerminalError;
  Completer<void>? _cancelOpening;

  void cancelOpening() {
    final work = _cancelOpening;
    if (work != null && !work.isCompleted) work.complete();
  }

  bool playbackRequested = true;
  bool? displayMatching;
  String? _decoder;
  String get decoder => _decoder ?? (preferHardware ? 'HW requested' : 'SW');
  bool _opened = false, _failed = false;
  Future<Map<String, dynamic>?> capabilities() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('capabilities');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> _display(
    String method,
    av.VideoPlayerController controller,
  ) async {
    try {
      final matching = await _channel.invokeMethod<bool>(method, {
        // ignore: invalid_use_of_visible_for_testing_member
        'playerId': controller.playerId,
      });
      if (method == 'matchDisplay' && identical(controller, _controller)) {
        displayMatching = matching;
      }
    } on MissingPluginException {
      // Playback continues using the current HDMI mode.
    } on PlatformException {
      // Display criteria depend on the active output and tvOS settings.
    }
  }

  Future<Object?> _diagnose(
    av.VideoPlayerController controller,
    String phase,
  ) async {
    final emit = onDiagnostic;
    final snapshot = onPlayerSnapshot;
    if (emit == null) return null;
    try {
      // video_player_tvos keys its diagnostic snapshot by the plugin player ID.
      final data = await _channel
          .invokeMethod<Object?>('diagnostics', {
            // ignore: invalid_use_of_visible_for_testing_member
            'playerId': controller.playerId,
          })
          .timeout(const Duration(seconds: 2));
      emit('AVPlayer $phase ${jsonEncode(data)}');
      if (data is Map) {
        if (identical(controller, _controller)) snapshot?.call(data);
        for (final key in [
          'itemError',
          'failedToPlayToEnd',
          'playerError',
          'errorLog',
        ]) {
          final chain = data[key];
          if (chain is! List) continue;
          for (final event in chain.whereType<Map>()) {
            final code = event['code'];
            if (code == 401 || code == 403) return ApiException(code as int);
            if (event['domain'] == 'NSURLErrorDomain') {
              if (code == -1001) return TimeoutException('AVPlayer');
              if (const {
                -1003,
                -1004,
                -1005,
                -1006,
                -1009,
                -1200,
                -1201,
                -1202,
                -1203,
                -1204,
                -1205,
                -1206,
              }.contains(code)) {
                return const SocketException('AVPlayer network failure');
              }
            }
          }
        }
      }
    } catch (_) {
      emit('AVPlayer $phase diagnostics unavailable');
    }
    return null;
  }

  double _rate = 1, _volume = 100;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (playable is! Media) throw ArgumentError.value(playable);
    final uri = Uri.parse(playable.uri);
    // All external sources, including HTTPS HLS, must use the guarded relay.
    if (uri.scheme != 'http' ||
        !isLoopbackIp(uri.host) ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException();
    }
    await stop();
    playbackRequested = play;
    if (useLocalDecoder) return _openLocal(playable, play);
    final controller = av.VideoPlayerController.networkUrl(
      uri,
      httpHeaders: playable.httpHeaders ?? const {},
      viewType: av.VideoViewType.platformView,
      // The shared session handles pauses when the app goes into the background.
      videoPlayerOptions: av.VideoPlayerOptions(allowBackgroundPlayback: true),
    );
    _controller = controller;
    controller.addListener(_publish);
    final cancel = _cancelOpening = Completer<void>();
    try {
      await Future.any<void>([
        controller.initialize().timeout(const Duration(seconds: 25)),
        cancel.future.then((_) => throw const Cancelled()),
      ]);
      if (cancel.isCompleted) throw const Cancelled();
      final start = playable.start;
      if (start != null && start > Duration.zero) {
        await controller.seekTo(start);
      }
      await controller.setVolume(_volume / 100);
      await controller.setPlaybackSpeed(_rate);
      await _loadAudioTracks(controller);
      if (play) await controller.play();
      if (controller.value.hasError) throw StateError('AVPlayerItem failed');
      _opened = true;
      unawaited(_display('matchDisplay', controller));
      unawaited(_diagnose(controller, 'ready'));
    } catch (error) {
      final transportError = cancel.isCompleted
          ? null
          : await _diagnose(
              controller,
              error is TimeoutException ? 'open-timeout' : 'open-failed',
            );
      await stop();
      if (cancel.isCompleted) throw const Cancelled();
      if (transportError != null) throw transportError;
      if (error is TimeoutException) rethrow;
      throw const FormatException('视频解码或媒体连接失败，请重试或更换媒体版本');
    } finally {
      _cancelOpening = null;
    }
  }

  Future<void> _localControl(String method, Object value) => AppleTvPlayer._mpv
      .invokeMethod<void>(method, {'id': _localId, 'value': '$value'});

  Future<void> _openLocal(Media media, bool play) async {
    final id = _localId = ++AppleTvPlayer._nextLocalId;
    final cancel = _cancelOpening = Completer<void>();
    _decoder = null;
    var operation = 'open';
    Future<void> load() async {
      await AppleTvPlayer._mpv.invokeMethod<void>('open', {
        'id': id,
        'uri': media.uri,
        'hardware': preferHardware,
        'forwardMiB': forwardCacheMiB,
        'backMiB': backCacheMiB,
        'start': (media.start ?? Duration.zero).inMicroseconds / 1e6,
      });
      operation = 'load';
      while (_localId == id && !cancel.isCompleted) {
        if (await _readLocalState(id)) break;
        await Future<void>.delayed(const Duration(milliseconds: 75));
      }
      if (_localId != id || cancel.isCompleted) throw const Cancelled();
      operation = 'tracks';
      final raw = await AppleTvPlayer._mpv.invokeListMethod<dynamic>('tracks', {
        'id': id,
      });
      if (_localId != id || cancel.isCompleted) throw const Cancelled();
      final subs = [SubtitleTrack.no()];
      for (final t in (raw ?? []).whereType<Map>()) {
        final trackId = t['id'] as String;
        final title = t['title'] as String?;
        final language = t['language'] as String?;
        if (t['type'] == 'audio') {
          localAudioTracks[t['ffIndex'] as int] = AudioTrack(
            trackId,
            title,
            language,
          );
        } else if (t['type'] == 'sub') {
          subs.add(
            SubtitleTrack(
              trackId,
              title,
              language,
              codec: t['codec'] as String?,
            ),
          );
        }
      }
      state = state.copyWith(
        tracks: Tracks(audio: localAudioTracks.values.toList(), subtitle: subs),
      );
      tracksController.add(state.tracks);
      operation = 'control';
      await _localControl('speed', _rate);
      await _localControl('volume', _volume);
      if (play) await this.play();
      if (_localId != id || cancel.isCompleted) throw const Cancelled();
      var polling = false;
      _localTimer = Timer.periodic(const Duration(milliseconds: 250), (
        timer,
      ) async {
        if (polling) return;
        polling = true;
        try {
          await _readLocalState(id);
        } catch (error) {
          timer.cancel();
          if (_localId == id) {
            onTerminalError?.call(TvLocalFailure.from(error, 'play'));
          }
        } finally {
          polling = false;
        }
      });
    }

    try {
      await Future.any([
        load().timeout(const Duration(seconds: 25)),
        cancel.future.then<void>((_) => throw const Cancelled()),
      ]);
    } catch (error) {
      await stop();
      if (cancel.isCompleted) throw const Cancelled();
      throw TvLocalFailure.from(error, operation);
    } finally {
      _cancelOpening = null;
    }
  }

  Future<bool> _readLocalState(int id) async {
    final data = await AppleTvPlayer._mpv.invokeMapMethod<String, dynamic>(
      'status',
      {'id': id},
    );
    if (_localId != id || data == null || data['ready'] != true) return false;
    final mode = data['decoder'];
    if ((mode == 'videotoolbox' || mode == 'software') && mode != _decoder) {
      final fallback =
          preferHardware &&
          mode == 'software' &&
          (data['decoderError'] == true || _decoder == 'videotoolbox');
      _decoder = mode as String;
      onDecoder?.call(mode, fallback);
      onDiagnostic?.call('mpv decoder=$_decoder');
    }
    Duration time(String key) =>
        Duration(microseconds: ((data[key] as num) * 1e6).round());
    final old = state;
    state = state.copyWith(
      position: time('position'),
      duration: time('duration'),
      playing: data['paused'] == false && data['completed'] != true,
      completed: data['completed'] == true,
      buffering: data['buffering'] == true,
      buffer: time('buffer'),
      width: (data['width'] as num).toInt(),
      height: (data['height'] as num).toInt(),
    );
    _publishChanges(old);
    return true;
  }

  Future<void> _loadAudioTracks(av.VideoPlayerController controller) async {
    if (!controller.isAudioTrackSupportAvailable()) return;
    try {
      final native = await controller.getAudioTracks();
      final tracks = [
        for (final track in native)
          AudioTrack('av:${track.id}', track.label, track.language),
      ];
      final selected = native.indexWhere((track) => track.isSelected);
      state = state.copyWith(
        tracks: Tracks(audio: tracks, subtitle: [SubtitleTrack.no()]),
        track: state.track.copyWith(
          audio: selected < 0 ? null : tracks[selected],
        ),
      );
      tracksController.add(state.tracks);
      trackController.add(state.track);
    } on PlatformException {
      // AVPlayer can still play an asset with no selectable audio tracks.
    }
  }

  void _publish() {
    final value = _controller!.value;
    if (value.hasError) {
      // video_player replaces the entire value with a zero-duration error.
      // Keep the last valid position, dimensions and track selections.
      if (_opened && !_failed) {
        _failed = true;
        final controller = _controller!;
        unawaited(
          _diagnose(controller, 'playback-failed').then((cause) {
            if (identical(controller, _controller)) {
              onTerminalError?.call(cause);
            }
          }),
        );
      }
      return;
    }
    final previous = state;
    final buffered = value.buffered
        .where((range) => range.start <= value.position)
        .lastOrNull;
    state = state.copyWith(
      playing: value.isPlaying,
      completed: value.isCompleted,
      buffering: value.isBuffering,
      position: value.position,
      duration: value.duration,
      buffer: buffered?.end ?? Duration.zero,
      width: value.size.width.round(),
      height: value.size.height.round(),
    );
    _embedded?.position(value.position);
    _publishChanges(previous);
  }

  void _publishChanges(PlayerState previous) {
    if (state.position != previous.position) {
      positionController.add(state.position);
    }
    if (state.playing != previous.playing) playingController.add(state.playing);
    if (state.completed != previous.completed) {
      completedController.add(state.completed);
    }
    if (state.buffering != previous.buffering) {
      bufferingController.add(state.buffering);
    }
    if (state.duration != previous.duration) {
      durationController.add(state.duration);
    }
    if (state.buffer != previous.buffer) bufferController.add(state.buffer);
    if (state.width != previous.width) widthController.add(state.width);
    if (state.height != previous.height) heightController.add(state.height);
  }

  @override
  Future<void> play() async {
    playbackRequested = true;
    if (_localId != null) return _localControl('pause', 'no');
    await _controller?.play();
  }

  @override
  Future<void> pause() async {
    playbackRequested = false;
    final id = _localId;
    if (id != null) {
      await _localControl('pause', 'yes');
      // Publish the paused position before the overlay can extrapolate
      // another polling interval past it.
      if (_localId == id && !playbackRequested) await _readLocalState(id);
      return;
    }
    await _controller?.pause();
  }

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> seek(Duration duration) async {
    if (_localId != null) {
      return _localControl('seek', duration.inMicroseconds / 1e6);
    }
    await _controller?.seekTo(duration);
  }

  @override
  Future<void> setRate(double rate) async {
    if (_localId != null) await _localControl('speed', rate);
    await _controller?.setPlaybackSpeed(rate);
    _rate = rate;
    state = state.copyWith(rate: rate);
    rateController.add(rate);
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_localId != null) await _localControl('volume', volume);
    await _controller?.setVolume(volume / 100);
    _volume = volume;
    state = state.copyWith(volume: volume);
    volumeController.add(volume);
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    final id = _localId;
    if (id != null) {
      await _localControl('aid', track.id);
      if (_localId != id) return;
    } else {
      final controller = _controller;
      if (controller == null || !track.id.startsWith('av:')) return;
      await controller.selectAudioTrack(track.id.substring(3));
      if (_controller != controller) return;
    }
    state = state.copyWith(track: state.track.copyWith(audio: track));
    trackController.add(state.track);
  }

  Future<void> setSubtitleDelay(Duration delay) async {
    if (_localId != null) {
      await _localControl('sub-delay', delay.inMilliseconds / 1000);
      return;
    }
    final controller = _controller;
    if (controller == null) throw const Cancelled();
    _embedded?.delay(delay);
    // video_player looks up position + offset. It reads the old offset
    // while constructing the new value, so refresh paused captions too.
    controller.setCaptionOffset(-delay);
    if (!controller.value.isPlaying) controller.setCaptionOffset(-delay);
  }

  // A locally packaged HLS stream exposes only the selected rendition.
  // Keep mobile audio IDs consistent when recovering to or from mpv.
  void bindMobileAudio(List<AudioTrack> tracks, String id) {
    final selected = tracks.where((t) => t.id == id).firstOrNull;
    state = state.copyWith(
      track: state.track.copyWith(audio: selected ?? AudioTrack.no()),
      tracks: Tracks(audio: tracks, subtitle: state.tracks.subtitle),
    );
    tracksController.add(state.tracks);
    trackController.add(state.track);
  }

  void bindEmbeddedSubtitles(TvDolbySubtitles subtitles, int? defaultIndex) {
    if (!subtitles.hasTracks) return;
    _embedded = subtitles;
    final choice = subtitles.preferred(defaultIndex) ?? SubtitleTrack.no();
    subtitles.position(state.position);
    subtitles.select(choice);
    _publishSubtitle(choice, [SubtitleTrack.no(), ...subtitles.tracks]);
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    final revision = ++_subtitleRevision;
    final id = _localId;
    if (id != null) {
      if (track.uri) {
        await _localControl('subtitle', File.fromUri(Uri.parse(track.id)).path);
      } else {
        await _localControl('sid', track.id);
      }
      if (_localId != id || revision != _subtitleRevision) return;
      _publishSubtitle(track, [
        ...state.tracks.subtitle,
        if (track.uri && !state.tracks.subtitle.contains(track)) track,
      ]);
      return;
    }
    final controller = _controller;
    if (controller == null) return;
    final embedded = _embedded;
    if (!track.uri &&
        track.id != 'no' &&
        track.id != 'auto' &&
        embedded?.index(track.id) == null) {
      throw const FormatException('字幕加载失败，请重试');
    }
    bool current() =>
        _controller == controller && revision == _subtitleRevision;
    av.ClosedCaptionFile? captions;
    if (track.uri) {
      final file = File.fromUri(Uri.parse(track.id));
      final content = (await file.readAsString()).trimLeft();
      if (!current()) return;
      captions = content.startsWith('WEBVTT')
          ? av.WebVTTCaptionFile(content)
          : RegExp(
              r'^\[Events\]\s*$',
              multiLine: true,
              caseSensitive: false,
            ).hasMatch(content)
          ? TvAssCaptionFile(content)
          : av.SubRipCaptionFile(content);
      if (captions.captions.isEmpty) throw const FormatException('字幕加载失败，请重试');
    }
    // video_player awaits the file but clears captions synchronously. Hand it
    // the parsed file immediately so a later clear cannot be undone.
    await controller.setClosedCaptionFile(
      captions == null ? null : SynchronousFuture(captions),
    );
    if (!current()) return;
    embedded?.select(track);
    _publishSubtitle(track, [
      SubtitleTrack.no(),
      ...?embedded?.tracks,
      ...state.tracks.subtitle.where((item) => item.uri && item != track),
      if (track.uri) track,
    ]);
  }

  void _publishSubtitle(SubtitleTrack track, List<SubtitleTrack> subtitles) {
    if (_embedded?.index(track.id) case final index?) {
      onDiagnostic?.call('JellumeDV embedded=true stream=$index');
    }
    state = state.copyWith(
      track: state.track.copyWith(subtitle: track),
      tracks: Tracks(audio: state.tracks.audio, subtitle: subtitles),
    );
    tracksController.add(state.tracks);
    trackController.add(state.track);
  }

  Widget video(BoxFit fit) {
    final id = _localId;
    if (id != null) {
      // A UIKit platform view is laid out in logical points. Giving it the
      // video's pixel dimensions before scaling it creates an 8K Metal surface
      // for a 4K movie on a 2x Apple TV. Let mpv fit the picture to the viewport.
      return _LocalVideoView(key: ValueKey(id), playerId: id, fit: fit);
    }
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    final size = controller.value.size;
    if (size.isEmpty) return const SizedBox.shrink();
    final video = av.VideoPlayer(controller, key: ObjectKey(controller));
    return Stack(
      fit: StackFit.expand,
      children: [
        // Keep the platform layer at the actual viewport size. It already
        // implements resizeAspect, including the video's clean aperture.
        if (fit == BoxFit.contain)
          video
        else
          ClipRect(
            child: FittedBox(
              fit: fit,
              child: SizedBox.fromSize(size: size, child: video),
            ),
          ),
        if (_embedded case final subtitles?)
          ValueListenableBuilder(
            valueListenable: subtitles.visible,
            builder: (_, cue, _) {
              if (cue.bitmap case final packet?) {
                return ClipRect(
                  child: FittedBox(
                    fit: fit,
                    child: SizedBox.fromSize(
                      size: size,
                      child: PgsOverlay(
                        packet,
                        subtitles.displaySet,
                        () => onDiagnostic?.call('JellumeDV validPGS=false'),
                      ),
                    ),
                  ),
                );
              }
              if (cue.text.isEmpty) return const SizedBox.shrink();
              return Align(
                alignment: const Alignment(0, .75),
                child: av.ClosedCaption(
                  text: cue.text,
                  textStyle: _captionStyle,
                ),
              );
            },
          ),
        Align(
          alignment: const Alignment(0, .75),
          child: ListenableBuilder(
            listenable: controller,
            builder: (_, _) {
              final text = controller.value.caption.text;
              if (text.isEmpty) return const SizedBox.shrink();
              return av.ClosedCaption(text: text, textStyle: _captionStyle);
            },
          ),
        ),
      ],
    );
  }

  TextStyle get _captionStyle => TextStyle(
    fontSize: Platform.isIOS ? 20 : 46,
    color: Color(0xffffffff),
    shadows: const [Shadow(color: Color(0xff000000), blurRadius: 4)],
  );

  @override
  Future<void> stop() async {
    _embedded = null;
    final localId = _localId;
    if (localId != null) {
      _localId = null;
      _localTimer?.cancel();
      localAudioTracks.clear();
      state = PlayerState(rate: _rate, volume: _volume);
      return _mpv.invokeMethod<void>('close', {'id': localId});
    }
    final controller = _controller;
    if (controller == null) return;
    _controller = null;
    displayMatching = null;
    controller.removeListener(_publish);
    _opened = _failed = false;
    state = PlayerState(rate: _rate, volume: _volume);
    await _display('releaseDisplay', controller);
    // If platform creation throws, video_player's private creation completer
    // may never finish. The listener is already detached from this attempt.
    await controller.dispose().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
  }

  @override
  Future<void> dispose() async {
    try {
      await stop();
    } finally {
      await super.dispose();
    }
  }
}

class _LocalVideoView extends StatefulWidget {
  const _LocalVideoView({super.key, required this.playerId, required this.fit});

  final int playerId;
  final BoxFit fit;

  @override
  State<_LocalVideoView> createState() => _LocalVideoViewState();
}

class _LocalVideoViewState extends State<_LocalVideoView> {
  bool _created = false;

  void _setFit() {
    unawaited(
      AppleTvPlayer._mpv.invokeMethod<void>('panscan', {
        'id': widget.playerId,
        'value': widget.fit == BoxFit.cover ? '1' : '0',
      }),
    );
  }

  @override
  void didUpdateWidget(_LocalVideoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_created && oldWidget.fit != widget.fit) _setFit();
  }

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: IgnorePointer(
      child: UiKitView(
        viewType: 'app.altriayu.jellume/mpv-view',
        creationParams: widget.playerId,
        onPlatformViewCreated: (_) {
          if (!mounted) return;
          _created = true;
          _setFit();
        },
        creationParamsCodec: const StandardMessageCodec(),
      ),
    ),
  );
}
