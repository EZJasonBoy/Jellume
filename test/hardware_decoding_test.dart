import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/hardware_decoding.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only video decoder failures trigger a recovery check', () {
    bool matches(String prefix, String text, [String level = 'error']) =>
        isVideoDecoderError(
          PlayerLog(prefix: prefix, level: level, text: text),
        );
    expect(matches('vd', 'Could not open codec.'), isTrue);
    expect(matches('cplayer', 'Could not initialize video chain.'), isTrue);
    expect(matches('ffmpeg/video', 'MediaCodec failure'), isTrue);
    expect(matches('ffmpeg/video', 'VideoToolbox failure'), isTrue);
    expect(matches('vd', 'fallback complete', 'info'), isFalse);
    expect(matches('ad', 'Could not open codec.'), isFalse);
    expect(matches('stream', 'HTTP 403'), isFalse);
    expect(matches('ffmpeg/video', 'corrupt packet'), isFalse);
    expect(matches('cplayer', 'Failed to open file'), isFalse);
  });

  test('only original MKV HEVC sources are eligible for a Profile 7 probe', () {
    final video = <String, dynamic>{'Type': 'Video', 'Codec': 'HEVC'};
    final media = <String, dynamic>{
      'Container': 'mkv',
      'MediaStreams': [video],
    };
    bool canProbe() => canProbeProfile7(media, transcode: false);
    expect(canProbe(), isTrue);
    video['DvProfile'] = 7;
    expect(canProbe(), isTrue);
    video['DvProfile'] = '7.6';
    expect(canProbe(), isTrue);
    expect(canProbeProfile7(media, transcode: true), isFalse);
    media['LiveStreamId'] = 'live';
    expect(canProbe(), isFalse);
    media.remove('LiveStreamId');
    for (final profile in [5, 8, '8.1']) {
      video['DvProfile'] = profile;
      expect(canProbe(), isFalse);
    }
    video.remove('DvProfile');
    media['Container'] = 'mp4';
    expect(canProbe(), isFalse);
    media['Container'] = 'matroska';
    video['Codec'] = 'h264';
    expect(canProbe(), isFalse);
  });

  test(
    'only terminal player messages identify missing media or audio output',
    () {
      const audio = 'Failed to initialize audio driver private';
      const format = 'Failed to recognize file format. private';
      expect(
        isAudioOutputFailure(
          const PlayerLog(prefix: 'cplayer', level: 'error', text: audio),
        ),
        isTrue,
      );
      expect(
        isAudioOutputFailure(
          const PlayerLog(prefix: 'ao', level: 'warn', text: audio),
        ),
        isFalse,
      );
      expect(
        isAudioOutputFailure(
          const PlayerLog(prefix: 'ao', level: 'error', text: 'underrun'),
        ),
        isFalse,
      );
      expect(
        isUnplayableMedia(
          const PlayerLog(prefix: 'cplayer', level: 'fatal', text: format),
        ),
        isTrue,
      );
      expect(
        isUnplayableMedia(
          const PlayerLog(prefix: 'sub', level: 'fatal', text: format),
        ),
        isFalse,
      );
    },
  );

  test('only final output rejection is a failure candidate', () {
    bool matches(String prefix, String text, String level) =>
        isVideoOutputFailure(
          PlayerLog(prefix: prefix, level: level, text: text),
        );
    expect(
      matches(
        'cplayer',
        'Error opening/initializing the selected video_out (--vo) device.',
        'fatal',
      ),
      isTrue,
    );
    expect(
      matches('cplayer', 'Error opening/initializing the VO window.', 'fatal'),
      isTrue,
    );
    expect(
      matches('vo/gpu/opengl', 'Could not create a GL context.', 'error'),
      isFalse,
    );
    expect(matches('cplayer', 'Failed to open file', 'fatal'), isFalse);
  });

  test(
    'physical Android TVs use direct MediaCodec regardless of model',
    () async {
      const video = MethodChannel('com.alexmercerind/media_kit_video');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var emulator = false;
      var emulatorChecks = 0;
      messenger.setMockMethodCallHandler(video, (call) async {
        expect(call.method, 'Utils.IsEmulator');
        emulatorChecks++;
        return emulator;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(video, null);
      });

      expect(await detectDirectMediaCodecSupport(androidTv: false), isFalse);
      expect(emulatorChecks, 0);
      expect(await detectDirectMediaCodecSupport(androidTv: true), isTrue);
      emulator = true;
      expect(await detectDirectMediaCodecSupport(androidTv: true), isFalse);
      messenger.setMockMethodCallHandler(video, null);
      expect(await detectDirectMediaCodecSupport(androidTv: true), isFalse);
      messenger.setMockMethodCallHandler(
        video,
        (_) async => throw PlatformException(code: 'unavailable'),
      );
      expect(await detectDirectMediaCodecSupport(androidTv: true), isFalse);
    },
  );

  testWidgets('Skia is local to Android TV and independent of decoding', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final app = AppState(prefs);
    addTearDown(app.dispose);
    await app.load();
    final option = find.text('Skia 兼容模式');
    Future<void> showVideo({bool tv = true, bool apple = false}) async {
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: tv,
            appleTv: apple,
            child: MaterialApp(
              theme: tvTheme(ThemeData.dark()),
              home: const SettingsDetail(group: 'video'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await showVideo();
    expect(option, findsOneWidget);
    expect(app.flag('tvSkia'), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(app.flag('tvSkia'), isTrue);
    expect(app.flag('preferHwDecode'), isTrue);
    final restored = AppState(prefs);
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.flag('tvSkia'), isTrue);
    final backup = exportSettings(restored.settings);
    expect(backup.containsKey('tvSkia'), isFalse);
    final plan = planSettingsImport(restored.settings, backup);
    expect(plan.settings['tvSkia'], isTrue);
    await restored.resetSettings();
    expect(restored.flag('tvSkia'), isFalse);
    await showVideo(apple: true);
    expect(option, findsNothing);
    await showVideo(tv: false);
    expect(option, findsNothing);
  });

  testWidgets(
    'remote can opt out, persist and restore automatic hardware decoding',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'settings': '{"preferHwDecode":true}',
      });
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs, supportsDirectMediaCodec: true);
      addTearDown(app.dispose);
      await app.load();
      Future<void> pumpSettings(AppState state) async {
        await tester.pumpWidget(
          AppScope(
            state: state,
            child: TvMode(
              enabled: true,
              child: MaterialApp(
                theme: tvTheme(ThemeData.dark()),
                home: const SettingsDetail(group: 'video'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      final option = find.text('优先使用 MediaCodec 直接解码');
      await pumpSettings(app);
      expect(option, findsOneWidget);
      expect(playbackVideoConfiguration(app).hwdec, 'mediacodec,auto-safe');
      expect(
        playbackVideoConfiguration(app).vo,
        isNull,
      ); // Keep the platform's output.
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.select);
      expect(
        playbackVideoConfiguration(app).enableHardwareAcceleration,
        isTrue,
      );
      expect(playbackVideoConfiguration(app).hwdec, isNull);

      final reloaded = AppState(prefs, supportsDirectMediaCodec: true);
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.flag('preferDirectMediaCodec'), isFalse);
      expect(playbackVideoConfiguration(reloaded).hwdec, isNull);
      await reloaded.resetSettings();
      expect(
        playbackVideoConfiguration(reloaded).hwdec,
        'mediacodec,auto-safe',
      );

      await press(LogicalKeyboardKey.select);
      expect(playbackVideoConfiguration(app).hwdec, 'mediacodec,auto-safe');
      await press(LogicalKeyboardKey.arrowUp);
      await press(LogicalKeyboardKey.select);
      expect(option, findsNothing);
      expect(
        playbackVideoConfiguration(app).enableHardwareAcceleration,
        isFalse,
      );
      expect(playbackVideoConfiguration(app).hwdec, 'no');
      await press(LogicalKeyboardKey.select);
      expect(option, findsOneWidget);
      expect(playbackVideoConfiguration(app).hwdec, 'mediacodec,auto-safe');

      final otherDevice = AppState(prefs);
      addTearDown(otherDevice.dispose);
      await otherDevice.load();
      await pumpSettings(otherDevice);
      expect(option, findsNothing);
      expect(
        playbackVideoConfiguration(otherDevice).enableHardwareAcceleration,
        isTrue,
      );
      expect(playbackVideoConfiguration(otherDevice).hwdec, isNull);
    },
  );
}
