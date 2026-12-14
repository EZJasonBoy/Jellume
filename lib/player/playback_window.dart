import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../core/apple_tv.dart';

/// Losing focus to the notification shade is not backgrounding. On Android,
/// onStop distinguishes a hidden activity from a visible picture-in-picture.
class PlaybackWindow extends ChangeNotifier with WidgetsBindingObserver {
  static PlaybackWindow? _owner;
  static const channel = MethodChannel('app.altriayu.jellume/playback_window');
  final TargetPlatform platform;
  final VoidCallback onTogglePlayback;
  bool supported = false, inPictureInPicture = false, transitioning = false;
  bool _nativeReady = false, _stopped = false, _background = false;
  bool _disposed = false, _entering = false;
  int _sequence = -1;
  String? _configuration;
  @visibleForTesting
  int toggleRequests = 0;

  PlaybackWindow({required this.onTogglePlayback, TargetPlatform? platform})
    : platform = platform ?? defaultTargetPlatform;

  bool get compact => inPictureInPicture || transitioning || _entering;
  bool get shouldPause => _nativeReady ? _stopped : _background;

  static Future<bool> supportsPictureInPicture() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      final state = await channel.invokeMethod<Object?>('state');
      return state is Map && state['supported'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    didChangeAppLifecycleState(
      WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed,
    );
    if (isAppleTv) {
      _owner = this;
      return;
    }
    if (platform != TargetPlatform.android) return;
    _owner = this;
    channel.setMethodCallHandler((call) async {
      if (_disposed) return;
      if (call.method == 'state') _receive(call.arguments);
      if (call.method == 'togglePlayback') {
        toggleRequests++;
        onTogglePlayback();
      }
    });
    try {
      final state = await channel.invokeMethod<Object?>('state');
      if (!_disposed) _receive(state);
    } on PlatformException catch (_) {
      // Retain the Flutter background policy if native support is unavailable.
    } on MissingPluginException catch (_) {}
  }

  void _receive(Object? value) {
    if (value is! Map || _disposed) return;
    final sequence = value['sequence'] as int;
    if (sequence < _sequence) return;
    _sequence = sequence;
    _nativeReady = true;
    supported = value['supported'] == true;
    inPictureInPicture = value['pip'] == true;
    transitioning = value['transitioning'] == true;
    _stopped = value['stopped'] == true;
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _background = switch (state) {
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => true,
      _ => false,
    };
    if (state == AppLifecycleState.detached) _stopped = true;
    if (!_disposed) notifyListeners();
  }

  Future<void> configure({
    required bool active,
    required bool playing,
    int? width,
    int? height,
  }) async {
    if (_disposed || _owner != this || (!_nativeReady && !isAppleTv)) return;
    final values = {
      'active': active,
      'playing': playing,
      'width': width ?? 16,
      'height': height ?? 9,
    };
    final key = values.toString();
    if (_configuration == key) return;
    _configuration = key;
    try {
      await channel.invokeMethod<void>('configure', values);
    } on PlatformException catch (_) {
      if (_configuration == key) _configuration = null;
    } on MissingPluginException catch (_) {}
  }

  Future<bool> enter() async {
    if (_owner != this || !supported || _disposed || _entering) return false;
    _entering = true;
    notifyListeners();
    try {
      // Remove controls before Android captures the PiP transition.
      await WidgetsBinding.instance.endOfFrame;
      if (_disposed || _owner != this) return false;
      return await channel.invokeMethod<bool>('enter') ?? false;
    } on PlatformException catch (_) {
      return false;
    } on MissingPluginException catch (_) {
      return false;
    } finally {
      _entering = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    if (_owner == this) {
      _owner = null;
      channel.setMethodCallHandler(null);
      unawaited(
        channel
            .invokeMethod<void>('configure', {
              'active': false,
              'playing': false,
            })
            .catchError((Object _) {}),
      );
    }
    super.dispose();
  }
}
