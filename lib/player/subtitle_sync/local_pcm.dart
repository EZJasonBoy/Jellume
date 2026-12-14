import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as mpv;

const sampleRate = 8000;

// Only accept an opaque, credential-free loopback URL from MediaRelay.
Future<Uint8List> decodePcm(Uri uri, int startMs, int seconds) {
  if (uri.scheme != 'http' ||
      uri.host != '127.0.0.1' ||
      !RegExp(r'^/[a-zA-Z0-9-]+/video\.(mp4|mkv|m4v|mov|webm)$')
          .hasMatch(uri.path) ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.userInfo.isNotEmpty ||
      seconds < 1 ||
      seconds > 45 ||
      startMs < 0) {
    throw const FormatException();
  }
  return Isolate.run(() => _decode(uri, startMs, seconds));
}

Uint8List _decode(Uri uri, int startMs, int seconds) => using((arena) {
  // MPVKit is statically linked on tvOS. The mobile builds ship libmpv
  // as a shared library. Probe all symbols before creating a native handle.
  final process = DynamicLibrary.process();
  final DynamicLibrary library;
  try {
    library = process.providesSymbol('mpv_create')
        ? process
        : DynamicLibrary.open(
            Platform.isAndroid ? 'libmpv.so' : 'Mpv.framework/Mpv',
          );
  } on ArgumentError {
    throw const FormatException();
  }
  for (final symbol in [
    'mpv_create',
    'mpv_initialize',
    'mpv_command_string',
    'mpv_set_option_string',
    'mpv_wait_event',
    'mpv_terminate_destroy',
  ]) {
    if (!library.providesSymbol(symbol)) throw const FormatException();
  }
  final api = mpv.MPV(library);
  final dir = Directory.systemTemp.createTempSync('jellume-pcm-');
  final output = File('${dir.path}/sample.raw');
  final count = seconds * sampleRate * 2;
  Pointer<Int8> str(String value) =>
      value.toNativeUtf8(allocator: arena).cast();
  try {
    final handle = api.mpv_create();
    if (handle == nullptr) throw const FormatException();
    try {
      final options = {
        'config': 'no',
        'vid': 'no',
        'sid': 'no',
        'aid': '1',
        'audio-file-auto': 'no',
        'sub-auto': 'no',
        'ao': 'pcm',
        'ao-pcm-file': output.path,
        'ao-pcm-waveheader': 'no',
        'audio-format': 's16',
        'audio-channels': 'mono',
        'audio-samplerate': '$sampleRate',
        'cache': 'no',
        'demuxer-max-bytes': '2097152',
        'demuxer-max-back-bytes': '0',
        'network-timeout': '5',
        'demuxer': 'lavf',
        'demuxer-lavf-format':
            uri.path.endsWith('.mkv') || uri.path.endsWith('.webm')
            ? 'matroska'
            : 'mov',
        'hr-seek': 'yes',
        'start': '${startMs / 1000}',
        'length': '${seconds + 1}',
      };
      for (final option in options.entries) {
        if (api.mpv_set_option_string(
              handle,
              str(option.key),
              str(option.value),
            ) <
            0) {
          throw FormatException('Unsupported option ${option.key}');
        }
      }
      if (api.mpv_initialize(handle) < 0 ||
          api.mpv_command_string(handle, str('loadfile $uri')) < 0) {
        throw const FormatException();
      }
      final clock = Stopwatch()..start();
      while (true) {
        final event = api.mpv_wait_event(handle, .05).ref;
        if (event.event_id == mpv.mpv_event_id.MPV_EVENT_END_FILE) {
          final end = event.data.cast<mpv.mpv_event_end_file>().ref;
          if (end.reason != mpv.mpv_end_file_reason.MPV_END_FILE_REASON_EOF) {
            throw FormatException('Audio decoding failed ${end.error}');
          }
          break;
        }
        if (clock.elapsed.inSeconds >= 12 ||
            (output.existsSync() && output.lengthSync() > count + 65536)) {
          throw const FormatException();
        }
      }
    } finally {
      api.mpv_terminate_destroy(handle);
    }
    final size = output.lengthSync();
    if (size < count || size > count + 65536) {
      throw FormatException('Unexpected PCM length $size');
    }
    return Uint8List.sublistView(output.readAsBytesSync(), 0, count);
  } finally {
    dir.deleteSync(recursive: true);
  }
});
