import 'dart:async';

import 'package:media_kit/media_kit.dart';

import '../core/subtitles.dart';

/// Toggles libmpv's `sub-visibility` so bitmap subtitles (PGS, VobSub, DVB,
/// XSUB) render natively on the video surface while text subtitles stay on
/// Flutter's `SubtitleView` without double rendering.
class NativeSubtitleVisibility {
  static const _observed = <String>['sid', 'current-tracks/sub/codec'];

  final Future<String> Function(String property)? readProperty;
  final Future<void> Function(String property, String value)? writeProperty;
  final Future<void> Function(
    String property,
    Future<void> Function(String value) listener,
  )?
  observeProperty;
  final Future<void> Function(String property)? unobserveProperty;
  final Future<void> Function(String codec)? onCodec;

  final List<String> _registered = <String>[];
  Future<void>? _inFlight;
  bool _dirty = false;
  bool _draining = false;
  bool _observing = false;
  bool _closed = false;
  bool? _visible;

  NativeSubtitleVisibility({
    this.readProperty,
    this.writeProperty,
    this.observeProperty,
    this.unobserveProperty,
    this.onCodec,
  });

  factory NativeSubtitleVisibility.forPlayer(
    Player player, {
    Future<void> Function(String codec)? onCodec,
  }) {
    final platform = player.platform;
    if (platform is! NativePlayer || platform.configuration.libass) {
      return NativeSubtitleVisibility();
    }
    return NativeSubtitleVisibility(
      onCodec: onCodec,
      readProperty: (name) => platform.getProperty(name),
      writeProperty: (name, value) => platform.setProperty(name, value),
      observeProperty: (name, listener) =>
          platform.observeProperty(name, listener),
      unobserveProperty: (name) => platform.unobserveProperty(name),
    );
  }

  bool get _enabled => readProperty != null && writeProperty != null;

  /// Current applied `sub-visibility` state, exposed for tests.
  bool? get visible => _visible;

  /// On Android TV, mpv can stall switching between embedded bitmap and
  /// SubRip tracks while paused. Refresh the frame without resuming playback.
  Future<bool> needsPausedRefresh(PlayerState state, SubtitleTrack next) async {
    final switching =
        _visible == true && next.codec == 'subrip' ||
        _visible == false && isBitmapSubtitleCodec(next.codec);
    if (_closed ||
        !switching ||
        state.playing ||
        state.completed ||
        state.buffering ||
        state.position <= Duration.zero ||
        state.position >= state.duration ||
        next.uri ||
        next.data ||
        int.tryParse(next.id) == null) {
      return false;
    }
    try {
      if (_visible == false &&
          await readProperty!('current-tracks/sub/codec') != 'subrip') {
        return false;
      }
      return await readProperty!('seekable') == 'yes' &&
          !_closed &&
          await readProperty!('seeking') == 'no';
    } catch (_) {
      return false;
    }
  }

  /// Prepares observers before opening a media item and resets native
  /// visibility to hidden so a new item never inherits bitmap visibility from a
  /// previous stream.
  Future<void> prepare() async {
    if (_closed || !_enabled) return;
    await _ensureObserving();
    if (_closed) return;
    await hide();
  }

  /// Hides native mpv subtitles before switching to a known non-bitmap track.
  Future<void> hide() {
    if (_closed || !_enabled) return Future<void>.value();
    final previous = _inFlight;
    late final Future<void> job;
    job = () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {}
      }
      if (_closed || _visible == false) return;
      try {
        await writeProperty!('sub-visibility', 'no');
        if (!_closed) _visible = false;
      } catch (_) {
        // Best-effort: an unavailable native player must not break playback.
      }
    }();
    _inFlight = job;
    return job.whenComplete(() {
      if (identical(_inFlight, job)) _inFlight = null;
    });
  }

  /// Queries mpv's active subtitle codec and aligns `sub-visibility` with
  /// whether the active track is bitmap-based.
  ///
  /// Concurrent calls are serialized and coalesced so native property writes
  /// stay ordered and never race teardown.
  Future<void> sync() {
    if (_closed || !_enabled) return Future<void>.value();
    _dirty = true;
    if (_draining && _inFlight != null) return _inFlight!;
    final previous = _inFlight;
    _draining = true;
    late final Future<void> job;
    job = _drain(previous).whenComplete(() {
      _draining = false;
      if (identical(_inFlight, job)) _inFlight = null;
    });
    _inFlight = job;
    return job;
  }

  Future<void> _ensureObserving() async {
    if (_observing || _closed) return;
    final observe = observeProperty;
    if (observe == null) return;
    _observing = true;
    for (final property in _observed) {
      if (_closed) return;
      try {
        await observe(property, (_) async {
          if (_closed) return;
          unawaited(sync());
        });
        if (_closed) {
          try {
            await unobserveProperty?.call(property);
          } catch (_) {}
          return;
        }
        _registered.add(property);
      } catch (_) {
        // Keep playback functional even if one property observer fails.
      }
    }
  }

  Future<void> _drain(Future<void>? previous) async {
    if (previous != null) {
      try {
        await previous;
      } catch (_) {}
    }
    final read = readProperty!;
    final write = writeProperty!;
    while (_dirty && !_closed) {
      _dirty = false;
      try {
        final codec = await read('current-tracks/sub/codec');
        if (_closed) return;
        final wantVisible = isBitmapSubtitleCodec(codec);
        if (onCodec != null) await onCodec!(codec);
        if (_closed) return;
        if (_visible != wantVisible) {
          await write('sub-visibility', wantVisible ? 'yes' : 'no');
          if (!_closed) _visible = wantVisible;
        }
      } catch (_) {
        // Leave `_visible` untouched so a subsequent sync can retry.
      }
    }
  }

  /// Stops observing and waits for any in-flight native property access before
  /// the caller disposes libmpv.
  Future<void> stop() async {
    _closed = true;
    _dirty = false;
    final pending = _inFlight;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    final unobserve = unobserveProperty;
    if (unobserve != null && _registered.isNotEmpty) {
      final names = List<String>.of(_registered);
      _registered.clear();
      for (final property in names) {
        try {
          await unobserve(property);
        } catch (_) {}
      }
    }
  }
}
