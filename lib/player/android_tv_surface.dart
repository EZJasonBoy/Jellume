import 'dart:async';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/subtitles.dart';
import 'matroska_pgs.dart';
import 'pgs_packets.dart';

typedef TvSurfacePlan = ({Size size, bool matroska});

/// Only use known, unrotated original-video dimensions as a texture hint.
/// Server HLS may have entirely different dimensions.
Size? tvVideoSize(Json source, Size display) {
  if (source['IsInfiniteStream'] == true ||
      source['LiveStreamId'] != null ||
      !display.isFinite ||
      display.isEmpty) {
    return null;
  }
  final video = objects(source['MediaStreams'])
      .where((s) => s['Type'] == 'Video' && s['IsExternal'] != true)
      .firstOrNull;
  final codec = switch (string(video?['Codec']).trim().toLowerCase()) {
    'hevc' ||
    'h265' ||
    'h.265' ||
    'hev1' ||
    'hvc1' ||
    'dvhe' ||
    'dvh1' => 'hevc',
    'h264' || 'h.264' || 'avc' || 'avc1' => 'h264',
    'vp9' || 'vp09' => 'vp9',
    'av1' || 'av01' => 'av1',
    _ => null,
  };
  if (video == null || codec == null || number(video['Rotation']) != 0) {
    return null;
  }
  final w = number(video['Width']);
  final h = number(video['Height']);
  if (w < 1 ||
      h < 1 ||
      w > 4096 ||
      h > 2160 ||
      w != w.round() ||
      h != h.round()) {
    return null;
  }
  return Size(w, h);
}

/// Direct MediaCodec output is useful when the original picture is larger
/// than the Flutter layer. Other known sizes can use a prepared GPU texture.
TvSurfacePlan? tvSurfacePlan(Json source, Size display) {
  final size = tvVideoSize(source, display);
  if (size == null ||
      (size.width <= display.width && size.height <= display.height)) {
    return null;
  }
  return (
    size: size,
    matroska: const {'mkv', 'matroska'}.contains(
      string(source['Container']).split(',').first.trim().toLowerCase(),
    ),
  );
}

enum TextureReason {
  notEligible,
  sizeChanged,
  timeout,
  cancelled,
  create,
  attach,
  bitmapSubtitle,
  decoderRetry,
}

/// One decoder and one output owner at a time. Once media_kit_video receives
/// dimensions it manages its own SurfaceProducer, including on resume.
class AndroidTvSurface {
  AndroidTvSurface({
    required this.write,
    required this.restoreFrame,
    required this.read,
    required this.captionTime,
  });

  final Future<void> Function(String name, String value) write;
  final Future<String> Function(String name) read;
  final int Function() captionTime;
  final Future<void> Function() restoreFrame;
  final view = ValueNotifier<Size?>(null);
  final caption = ValueNotifier<PgsPacket?>(null);
  MatroskaPgs? pgs;
  final _imports = <String, File>{};
  File? _selectedFile;
  SupPgs? _external;
  int _selection = 0;
  int _startMs = 0;
  var _ready = Completer<void>();
  Size? _reserved;
  Completer<void>? _lease;
  Future<void> _changes = Future.value();
  bool _texture = false;
  bool _closed = false;

  bool get active => view.value != null;
  bool get attached => _lease != null;
  bool get hasPgsOverlay => _external != null || pgs?.selected != null;
  TextureReason? textureReason;
  int attachments = 0, losses = 0;

  Uint8List displaySet(PgsPacket packet) =>
      packet.displaySet(_external?.at ?? pgs?.at);

  Future<void> prepare(
    TvSurfacePlan? plan,
    RequestScope scope, {
    bool deferOutput = false,
  }) async {
    scope.check();
    _reserved = null;
    if (_closed || _texture) return;
    if (deferOutput && active) {
      await reserveForDolby();
      scope.check();
    }
    if (plan == null || (active && plan.size != view.value)) {
      await useTexture(
        plan == null ? TextureReason.notEligible : TextureReason.sizeChanged,
      );
      return;
    }
    _clearCaption();
    if (plan.matroska) pgs = MatroskaPgs()..onChange = updateCaption;
    // The TV relay needs the PGS reader before the first GET. Attach the
    // mpv surface only if the native Dolby player actually needs a fallback.
    _reserved = plan.size;
    if (!deferOutput) await activate(scope);
  }

  Future<void> reserveForDolby() => _serialize(() async {
    if (_closed || _texture || !active) return;
    _reserved = view.value;
    await _detach();
    view.value = null;
    _ready = Completer<void>();
  });

  Future<void> activate(RequestScope scope) async {
    scope.check();
    final size = _reserved;
    if (size == null || _closed || _texture) return;
    _reserved = null;
    view.value = size;
    final wait = RequestScope.linked([scope]);
    try {
      await Future.any([_ready.future, wait.delay(const Duration(seconds: 2))]);
      scope.check();
      if (!_ready.isCompleted || !attached) {
        await useTexture(TextureReason.timeout);
      }
    } on Cancelled {
      await useTexture(TextureReason.cancelled);
      rethrow;
    } finally {
      wait.cancel();
    }
  }

  // Only files explicitly selected or downloaded by this session may be
  // opened. The filename reported by mpv is a lookup key, never an IO target.
  void registerSup(File file) {
    if (_closed || !active) return;
    _imports[file.uri.toString()] = _imports[file.path] = file;
  }

  Future<void> selectSubtitle(String codec) async {
    if (_closed || !active) return;
    final request = ++_selection;
    bool current() => !_closed && active && request == _selection;
    final track = pgs;
    if (!isBitmapSubtitleCodec(codec)) {
      track?.selected = null;
      _external = null;
      _selectedFile = null;
      caption.value = null;
      return;
    }
    if (const {
      'hdmv_pgs_subtitle',
      'pgssub',
      'pgs',
    }.contains(codec.trim().toLowerCase())) {
      try {
        final external = await read('current-tracks/sub/external-filename');
        if (!current()) return;
        final file = _imports[external];
        if (file != null) {
          if (file == _selectedFile) return;
          if (await file.length() <= 16 * 1024 * 1024 && current()) {
            final bytes = await file.readAsBytes();
            if (!current()) return;
            final sup = await compute(SupPgs.new, bytes);
            if (!current()) return;
            track?.selected = null;
            _selectedFile = file;
            _external = sup;
            updateCaption();
            return;
          }
        } else if (external.isEmpty && track != null) {
          final id = int.tryParse(await read('current-tracks/sub/src-id'));
          final start = double.tryParse(await read('demuxer-start-time'));
          if (!current()) return;
          // When initialization fails mpv can tear down the file between
          // the codec event and this lookup. A stale PGS event must not
          // permanently release the 4K surface needed for the next attempt.
          if (id == null &&
              start == null &&
              (await read('current-tracks/sub/codec') != codec ||
                  await read('idle-active') == 'yes')) {
            return;
          }
          if (id != null && track.supports(id)) {
            _external = null;
            _selectedFile = null;
            _startMs = start != null && start.isFinite
                ? (start * 1000).round()
                : 0;
            track.selected = id;
            updateCaption();
            return;
          }
        }
      } catch (_) {
        // Let mpv handle formats or metadata the overlay cannot interpret.
      }
    }
    if (current()) await useTexture(TextureReason.bitmapSubtitle);
  }

  void updateCaption() {
    if (_closed) return;
    if (_external case final sup?) {
      caption.value = sup.at(captionTime());
      return;
    }
    final track = pgs;
    final id = track?.selected;
    if (track == null || id == null) return;
    if (!track.supports(id)) {
      unawaited(useTexture(TextureReason.bitmapSubtitle));
      return;
    }
    caption.value = track.at(captionTime() + _startMs);
  }

  void _clearCaption() {
    _selection++;
    _imports.clear();
    _selectedFile = null;
    _external = null;
    pgs?.dispose();
    pgs = null;
    caption.value = null;
  }

  /// Hold the JNI reference until mpv has stopped using the old window.
  Future<void> attach(int ref) async {
    if (ref == 0) return useTexture(TextureReason.attach);
    final lease = Completer<void>();
    try {
      await _serialize(() async {
        final size = view.value;
        if (_closed || _texture || size == null || attached) return;
        _lease = lease;
        await write(
          'android-surface-size',
          '${size.width.toInt()}x${size.height.toInt()}',
        );
        await write('wid', '$ref');
        await write('vo', 'mediacodec_embed');
        attachments++;
        if (_ready.isCompleted) {
          await write('vid', 'auto');
          if (!_closed) await restoreFrame();
        } else {
          _ready.complete();
        }
      });
    } catch (_) {
      // An incomplete attachment can already have assigned wid.
      await useTexture(TextureReason.attach);
    }
    if (_lease == lease) await lease.future;
  }

  Future<void> lost() => _serialize(() {
    if (attached) losses++;
    return _detach();
  });

  Future<void> _detach() async {
    final lease = _lease;
    if (lease == null) return;
    // A MediaCodec decoder owns its Surface until the video track closes.
    // A disposed backend may reject writes. Still attempt all three steps
    // so a failure cannot leave a global JNI reference pending forever.
    for (final (name, value) in const [
      ('vid', 'no'),
      ('vo', 'null'),
      ('wid', '0'),
    ]) {
      try {
        await write(name, value);
      } catch (_) {}
    }
    _lease = null;
    lease.complete();
  }

  Future<void> useTexture([TextureReason? reason]) => _serialize(() async {
    if (_texture || _closed) return;
    textureReason = reason;
    final wasActive = active;
    await _detach();
    _texture = true;
    _reserved = null;
    _clearCaption();
    view.value = null;
    if (!_ready.isCompleted) _ready.complete();
    if (wasActive) await write('vid', 'auto');
  });

  Future<void> _serialize(Future<void> Function() action) {
    final next = _changes.then((_) => action());
    _changes = next.catchError((Object _) {});
    return next;
  }

  Future<void> close() async {
    if (_closed) return _changes;
    _closed = true;
    if (!_ready.isCompleted) _ready.complete();
    await _serialize(_detach);
    _clearCaption();
    caption.dispose();
    view.value = null;
    view.dispose();
  }
}
