import 'dart:math' as math;

/// Time spent before PlaybackSession.open. Timers only cover application
/// work, excluding the viewer's choice in a resume conflict dialog.
final class PlaybackPreparation {
  final details = Stopwatch();
  final resumeCheck = Stopwatch();
  final handover = Stopwatch();
  final navigation = Stopwatch();
  int? pendingReportedAt;

  PlaybackPhase? get phase {
    if (details.isRunning) return PlaybackPhase.episodeLookup;
    if (resumeCheck.isRunning) return PlaybackPhase.resumeCheck;
    if (handover.isRunning) return PlaybackPhase.handover;
    return null;
  }

  void stop() {
    details.stop();
    resumeCheck.stop();
    handover.stop();
    navigation.stop();
  }

  int get elapsedMs =>
      details.elapsedMilliseconds +
      resumeCheck.elapsedMilliseconds +
      handover.elapsedMilliseconds +
      navigation.elapsedMilliseconds;
}

enum PlaybackPhase {
  episodeLookup,
  resumeCheck,
  handover,
  queue,
  retire,
  capabilities,
  quality,
  negotiation,
  source,
  playerSetup,
  cache,
  subtitles,
  surface,
  relay,
  decoder,
  open,
  resumeDuration,
  resumeSeek,
  restore,
  tracks,
  playback,
  recovery,
}

/// All marks are relative to the attempt; no wall clock, position or duration
/// of the title is retained in these measurements.
final class PlaybackTiming {
  PlaybackTiming({this.preparation, this.clock});

  final PlaybackPreparation? preparation;
  final int Function()? clock;
  final _timer = Stopwatch()..start();
  late final int _offset = preparation?.elapsedMs ?? 0;
  int get now => (clock?.call() ?? _timer.elapsedMilliseconds) + _offset;

  PlaybackPhase phase = PlaybackPhase.queue;
  final _spent = <PlaybackPhase, int>{};
  late int _phaseStart = _offset;
  int? _playerOpen, _openReturned, _firstVideo, _firstAudio, _firstPlay;
  int? _currentOpen, _currentVideo, _currentProgress;
  int? _lastPosition;
  int? firstProgress;
  int? _ready;
  int _opens = 0, _seeks = 0, _audioChanges = 0, _subtitleChanges = 0;
  int get opens => _opens;
  int? _lastSeek, _lastAudio, _lastSubtitle;
  int _buffers = 0, _bufferMs = 0, _maxBuffer = 0;
  int? _bufferStart;
  bool get opened => _currentOpen != null;
  bool get hasVideo => _currentVideo != null;
  int? get currentProgress => _currentProgress;

  void retirePlayer() {
    buffering(false);
    _currentOpen = _currentVideo = _currentProgress = _lastPosition = null;
  }

  void openingPlayer() {
    retirePlayer();
    _opens++;
    _currentOpen = now;
    _playerOpen ??= _currentOpen;
  }

  void enter(PlaybackPhase next) {
    final t = now;
    if (phase != PlaybackPhase.playback) {
      _spent[phase] = (_spent[phase] ?? 0) + t - _phaseStart;
    }
    _phaseStart = t;
    phase = next;
    if (next == PlaybackPhase.open) openingPlayer();
    if (next == PlaybackPhase.playback) _ready ??= t;
  }

  void openedPlayer() => _openReturned ??= now;
  void video() {
    if (!opened) return;
    _currentVideo ??= now;
    _firstVideo ??= _currentVideo;
  }

  void audio() {
    if (opened) _firstAudio ??= now;
  }

  void playing(bool active) {
    if (!opened) return;
    if (active) {
      _firstPlay ??= now;
    } else {
      buffering(false);
      _lastPosition = null;
    }
  }

  // A single position event can be the resume point, even for a decoder
  // which never started. Require a subsequent advance of the playback clock.
  void position(int milliseconds) {
    if (!opened || _currentProgress != null) return;
    final previous = _lastPosition;
    _lastPosition = milliseconds;
    if (previous != null && milliseconds > previous) {
      _currentProgress = now;
      firstProgress ??= _currentProgress;
    }
  }

  void buffering(bool active) {
    if (!opened) return;
    if (active) {
      if (_bufferStart != null) return;
      _bufferStart = now;
      _buffers++;
    } else if (_bufferStart case final start?) {
      final elapsed = now - start;
      _bufferMs += elapsed;
      _maxBuffer = math.max(_maxBuffer, elapsed);
      _bufferStart = null;
    }
  }

  void seek() {
    _seeks++;
    _lastSeek = now;
    _lastPosition = null;
  }

  void changeAudio() {
    _audioChanges++;
    _lastAudio = now;
  }

  void changeSubtitle() {
    _subtitleChanges++;
    _lastSubtitle = now;
  }

  Map<String, Object> snapshot() {
    final t = now;
    final pending = _bufferStart == null ? 0 : t - _bufferStart!;
    final spent = {..._spent};
    if (phase != PlaybackPhase.playback &&
        phase != PlaybackPhase.episodeLookup &&
        phase != PlaybackPhase.resumeCheck &&
        phase != PlaybackPhase.handover) {
      spent[phase] = (spent[phase] ?? 0) + t - _phaseStart;
    }
    return {
      if (preparation case final prep?) ...{
        'episode_details_ms': prep.details.elapsedMilliseconds,
        'resume_check_ms': prep.resumeCheck.elapsedMilliseconds,
        'handover_ms': prep.handover.elapsedMilliseconds,
        'route_init_ms': prep.navigation.elapsedMilliseconds,
      },
      for (final entry in spent.entries) '${entry.key.name}_ms': entry.value,
      'opens': _opens,
      if (_opens > 1) ...{
        'last_open_at_ms': ?_currentOpen,
        'last_open_video_params_ms': ?_currentVideo,
        'last_open_progress_ms': ?_currentProgress,
      },
      'open_at_ms': ?_playerOpen,
      'open_returned_at_ms': ?_openReturned,
      'first_playing_ms': ?_firstPlay,
      'first_video_params_ms': ?_firstVideo,
      'first_audio_params_ms': ?_firstAudio,
      'first_progress_ms': ?firstProgress,
      'ready_at_ms': ?_ready,
      'buffer_events': _buffers,
      'buffer_ms': _bufferMs + pending,
      'max_buffer_ms': math.max(_maxBuffer, pending),
      'seeks': _seeks,
      'audio_changes': _audioChanges,
      'subtitle_changes': _subtitleChanges,
      if (_lastSeek case final last?) 'since_seek_ms': t - last,
      if (_lastAudio case final last?) 'since_audio_change_ms': t - last,
      if (_lastSubtitle case final last?) 'since_subtitle_change_ms': t - last,
    };
  }
}
