import 'dart:async';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/android_tv_surface.dart';

const _ui = Size(1920, 1080);
const _uhd = Size(3840, 2160);
const _plan = (size: _uhd, matroska: true);

Json _source([Json extra = const {}]) => {
  'Container': 'MKV,webm',
  'MediaStreams': [
    {'Type': 'Audio'},
    {'Type': 'Video', 'Codec': 'HEVC', 'Width': 3840, 'Height': 2160, ...extra},
  ],
};

void main() {
  test('direct output needs a supported original larger than the UI', () {
    for (final codec in [
      'hevc',
      'H264',
      'vp9',
      'av1',
      'av01',
      'avc1',
      'hvc1',
      'dvhe',
      'dvh1',
      'vp09',
    ]) {
      expect(tvSurfacePlan(_source({'Codec': codec}), _ui), (
        size: _uhd,
        matroska: true,
      ));
    }
    expect(
      tvSurfacePlan(_source({'Height': 1600}), _ui)?.size,
      const Size(3840, 1600),
    );
    expect(tvSurfacePlan(_source(), _uhd), isNull);
    expect(tvVideoSize(_source(), _uhd), _uhd);
    expect(
      tvVideoSize(_source({'Width': 1280, 'Height': 720}), _ui),
      const Size(1280, 720),
    );
    expect(tvVideoSize(_source({'Rotation': 90}), _ui), isNull);
    expect(tvSurfacePlan(_source(), Size.infinite), isNull);
    expect(tvSurfacePlan(_source(), Size.zero), isNull);
    for (final source in [
      <String, dynamic>{},
      {..._source(), 'LiveStreamId': 'channel'},
      {..._source(), 'IsInfiniteStream': true},
      _source({'Width': 1920, 'Height': 1080}),
      _source({'Codec': 'unknown'}),
      _source({'Rotation': 90}),
      _source({'Width': 0}),
      _source({'Width': 3840.5}),
      _source({'Height': double.nan}),
      _source({'Width': 7680}),
      _source({'IsExternal': true}),
    ]) {
      expect(tvSurfacePlan(source, _ui), isNull, reason: source.toString());
    }
  });

  late AndroidTvSurface surface;
  late List<String> calls;
  late RequestScope scope;
  late Future<String> Function(String) read;
  String? fail;
  setUp(() {
    calls = [];
    fail = null;
    read = (_) async => '';
    scope = RequestScope();
    surface = AndroidTvSurface(
      write: (key, value) async {
        calls.add('$key=$value');
        if (fail == key) throw StateError('rejected');
      },
      read: (name) => read(name),
      restoreFrame: () async {
        calls.add('restore');
      },
      captionTime: () => 0,
    );
  });
  tearDown(() async {
    scope.cancel();
    await surface.close();
  });

  test(
    'a Dolby probe reserves captions but attaches no second surface',
    () async {
      await surface.prepare(_plan, scope, deferOutput: true);
      final pgs = surface.pgs;
      expect(pgs, isNotNull);
      expect(surface.active, isFalse);
      expect(calls, isEmpty);
      final fallback = surface.activate(scope);
      expect(surface.view.value, _uhd);
      final lease = surface.attach(81);
      await fallback;
      expect(surface.attached, isTrue);
      expect(surface.pgs, same(pgs));
      await surface.reserveForDolby();
      await lease;
      expect(surface.active, isFalse);
      expect(calls.last, 'wid=0');
      final restore = surface.activate(scope);
      final second = surface.attach(82);
      await restore;
      expect(surface.pgs, same(pgs));
      expect(surface.attachments, 2);
      expect(calls, isNot(contains('restore')));
      await surface.close();
      await second;
    },
  );

  test('a retired Dolby probe cannot attach after cancellation', () async {
    await surface.prepare(_plan, scope, deferOutput: true);
    scope.cancel();
    await expectLater(surface.activate(scope), throwsA(isA<Cancelled>()));
    expect(surface.active, isFalse);
    expect(calls, isEmpty);
  });

  test(
    'a PGS event from a rejected file keeps the 4K surface for a retry',
    () async {
      final ready = surface.prepare(_plan, scope);
      final lease = surface.attach(21);
      await ready;
      const codec = 'hdmv_pgs_subtitle';
      // The file closed just after mpv reported the subtitle codec.
      await surface.selectSubtitle(codec);
      expect(surface.active, isTrue);
      read = (key) async => switch (key) {
        'current-tracks/sub/codec' => codec,
        'idle-active' => 'yes',
        _ => '',
      };
      await surface.selectSubtitle(codec);
      expect(surface.attached, isTrue);
      expect(calls, isNot(contains('wid=0')));
      // An active file with an unsupported track still needs the texture.
      read = (key) async => switch (key) {
        'current-tracks/sub/codec' => codec,
        'current-tracks/sub/src-id' => '7',
        'demuxer-start-time' => '0',
        _ => '',
      };
      await surface.selectSubtitle(codec);
      await lease;
      expect(surface.active, isFalse);
    },
  );

  test(
    'a late bitmap track lookup cannot replace text or switch outputs',
    () async {
      final ready = surface.prepare(_plan, scope);
      final lease = surface.attach(19);
      await ready;
      final name = Completer<String>();
      read = (_) => name.future;
      final pending = surface.selectSubtitle('PGSSUB');
      await surface.selectSubtitle('subrip');
      name.complete('/unexpected/file.sup');
      await pending;
      expect(surface.active, isTrue);
      expect(surface.caption.value, isNull);
      expect(surface.pgs!.selected, isNull);
      await surface.close();
      await lease;
    },
  );

  test('only explicitly registered SUP files can use the overlay', () async {
    final dir = await Directory.systemTemp.createTemp('jellume-sup-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/two lines.sup');
    final bytes = [
      for (final type in [0x16, 0x80]) ...[
        0x50,
        0x47,
        ...List.filled(8, 0),
        type,
        0,
        0,
      ],
    ];
    await file.writeAsBytes(bytes);
    final ready = surface.prepare(_plan, scope);
    final lease = surface.attach(20);
    await ready;
    surface.registerSup(file);
    read = (_) async => file.uri.toString();
    await surface.selectSubtitle('hdmv_pgs_subtitle');
    expect(surface.active, isTrue);
    expect(surface.caption.value?.data, [0x16, 0, 0, 0x80, 0, 0]);
    await surface.selectSubtitle('');
    expect(surface.caption.value, isNull);
    await surface.prepare(_plan, scope);
    await surface.selectSubtitle('hdmv_pgs_subtitle');
    await lease;
    expect(surface.active, isFalse);
  });

  test(
    'switching AV1 to HEVC leaves buffering to the playback session',
    () async {
      final ready = surface.prepare(
        tvSurfacePlan(_source({'Codec': 'av1'}), _ui),
        scope,
      );
      final lease = surface.attach(21);
      await ready;
      await surface.prepare(_plan, scope);
      await surface.close();
      await lease;
      expect(calls.where((c) => c.startsWith('cache-')), isEmpty);
    },
  );

  test(
    'each JNI reference stays live until its own video is detached',
    () async {
      final ready = surface.prepare(_plan, scope);
      var released = false;
      final lease = surface.attach(42).then((_) => released = true);
      await ready;
      expect(surface.attached, isTrue);
      expect(released, isFalse);
      expect(calls, [
        'android-surface-size=3840x2160',
        'wid=42',
        'vo=mediacodec_embed',
      ]);
      await surface.selectSubtitle('ass');
      expect(surface.active, isTrue);
      final lost = surface.lost();
      final second = surface.attach(84);
      await lost;
      await lease;
      await Future<void>.delayed(Duration.zero);
      expect(released, isTrue);
      expect(surface.attached, isTrue);
      expect(surface.attachments, 2);
      expect(surface.losses, 1);
      expect(surface.textureReason, isNull);
      expect(calls.skip(3), [
        'vid=no',
        'vo=null',
        'wid=0',
        'android-surface-size=3840x2160',
        'wid=84',
        'vo=mediacodec_embed',
        'vid=auto',
        'restore',
      ]);
      await surface.close();
      await second;
      expect(calls.skip(11), ['vid=no', 'vo=null', 'wid=0']);
      await surface.attach(99);
      expect(calls, hasLength(14));
    },
  );

  test(
    'unsupported bitmap fallback drops the parser and restores video once',
    () async {
      final ready = surface.prepare(_plan, scope);
      final parser = surface.pgs!;
      final lease = surface.attach(12);
      await ready;
      await surface.selectSubtitle('dvd_subtitle');
      await lease;
      expect(surface.active, isFalse);
      expect(surface.attached, isFalse);
      expect(surface.pgs, isNull);
      expect(surface.textureReason, TextureReason.bitmapSubtitle);
      expect(parser.range(0), isNull);
      await surface.lost();
      await surface.prepare(_plan, scope);
      await surface.attach(17);
      expect(calls.skip(3), ['vid=no', 'vo=null', 'wid=0', 'vid=auto']);
    },
  );

  test(
    'a source change cannot reuse PGS state or a differently sized window',
    () async {
      final ready = surface.prepare(_plan, scope);
      final lease = surface.attach(42);
      await ready;
      final first = surface.pgs!;
      await surface.prepare((size: _uhd, matroska: false), scope);
      expect(first.range(0), isNull);
      expect(surface.pgs, isNull);
      expect(surface.attached, isTrue);
      await surface.prepare((
        size: const Size(3840, 1600),
        matroska: true,
      ), scope);
      await lease;
      expect(surface.active, isFalse);
    },
  );

  test('a cancelled open ignores a late platform view', () async {
    final ready = surface.prepare(_plan, scope);
    scope.cancel();
    await expectLater(ready, throwsA(isA<Cancelled>()));
    await surface.attach(99);
    expect(surface.active, isFalse);
    expect(calls, isNot(contains('wid=99')));
  });

  test(
    'a missing platform view times out without starting a second decoder',
    () async {
      await surface.prepare(_plan, scope);
      await surface.attach(55);
      expect(surface.active, isFalse);
      expect(surface.textureReason, TextureReason.timeout);
      expect(calls, ['vid=auto']);
    },
  );

  test('a rejected output cleans up a partially installed window', () async {
    fail = 'vo';
    final ready = surface.prepare(_plan, scope);
    await surface.attach(33);
    await ready;
    expect(surface.active, isFalse);
    expect(surface.attached, isFalse);
    expect(surface.textureReason, TextureReason.attach);
    expect(calls.skip(3), ['vid=no', 'vo=null', 'wid=0', 'vid=auto']);
  });
}
