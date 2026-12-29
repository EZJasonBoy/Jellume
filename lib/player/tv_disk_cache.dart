import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/http_transport.dart';
import 'hls_routes.dart';
import 'media_connection.dart';
import 'player_cache.dart';

typedef OpenRange = Future<MediaResponse> Function(MediaConnection, String);

/// Cache fills and streaming retries must describe the same representation.
/// The exclusive stop can be earlier than the end of the original file.
bool matchesMediaRange(
  MediaResponse source,
  int start,
  int length, {
  int? stop,
  String? etag,
}) {
  stop ??= length;
  final headers = source.headers;
  final encoding = headers.value('content-encoding');
  return source.statusCode == HttpStatus.partialContent &&
      start < stop &&
      stop <= length &&
      headers.value('content-range') == 'bytes $start-${stop - 1}/$length' &&
      (source.contentLength < 0 || source.contentLength == stop - start) &&
      (encoding == null || encoding.toLowerCase() == 'identity') &&
      (etag == null || headers.value('etag') == etag) &&
      !hasPlaylistMime(headers);
}

/// A single original-media relay owns one rolling file. MPV's built-in disk
/// cache is append-only and its demuxer limits only bound packet metadata.
class TvDiskCache {
  static const _mib = PlayerCachePolicy.bytesPerMB;
  static const ramForward = 192, ramBack = 64;
  static final storage = PlayerCacheStorage(
    rootDirectory: () async =>
        Directory('${Directory.systemTemp.path}/jellume-tv-cache'),
  );

  final DiskWindowLease _lease;
  final int forwardBytes, backBytes;
  final File _file;
  int get storedBytes => _end - _start;
  int get _capacity => forwardBytes + backBytes;
  TvDiskCache._(this._lease, this.forwardBytes, this.backBytes)
    : _file = File('${_lease.directory.path}/media');

  static Future<TvDiskCache?> prepare(
    int forwardMiB,
    int backMiB, {
    PlayerCacheStorage? store,
  }) async {
    final ahead = math.max<int>(
      0,
      PlayerCachePolicy.clampMB(forwardMiB) - ramForward,
    );
    // The relay reads ahead of the playhead by MPV's in-memory window.
    final history = backMiB > ramBack
        ? PlayerCachePolicy.clampMB(backMiB) + forwardMiB.clamp(1, ramForward)
        : 0;
    if (ahead + history == 0) return null;
    final lease = await (store ?? storage).prepareDiskWindow(ahead + history);
    if (lease == null) return null;
    final available = lease.bytes;
    final forward = math.min(available, ahead * _mib);
    return TvDiskCache._(lease, forward, available - forward);
  }

  MediaConnection? _client;
  StreamIterator<Uint8List>? _input;
  late PlaylistProbe _probe;
  RandomAccessFile? _writer;
  Future<void>? _pending;
  int _start = 0, _end = 0, _length = 0, _cursor = 0;
  String? _etag;
  bool _closed = false, _failed = false, _invalidContent = false;
  int _generation = 0;

  static const _blockSize = 256 * 1024;
  static Stream<Uint8List> _blocks(Stream<List<int>> source) async* {
    var buffer = Uint8List(_blockSize);
    var filled = 0;
    await for (final chunk in source) {
      var offset = 0;
      while (offset < chunk.length) {
        final count = math.min(_blockSize - filled, chunk.length - offset);
        buffer.setRange(filled, filled + count, chunk, offset);
        filled += count;
        offset += count;
        if (filled == _blockSize) {
          yield buffer;
          buffer = Uint8List(_blockSize);
          filled = 0;
        }
      }
    }
    if (filled != 0) yield Uint8List.sublistView(buffer, 0, filled);
  }

  void _disconnect() {
    _client?.close();
    _client = null;
    final old = _input;
    _input = null;
    if (old != null) unawaited(old.cancel().catchError((Object _) {}));
  }

  bool _contains(int position) => position >= _start && position < _end;

  Future<bool> _prepareRead(
    int position,
    OpenRange open,
    int generation,
  ) async {
    final hit = _contains(position);
    // Only an established input can follow a seek. A pending open still
    // belongs to the previous GET, even if this GET can read from disk.
    if (_input != null && (hit || position == _end)) return true;
    _disconnect();
    if (hit) return true;

    await _pending;
    if (_closed || generation != _generation) throw const Cancelled();
    final client = _client = MediaConnection();
    try {
      final source = await open(client, 'bytes=$position-');
      if (client.closed) throw const Cancelled();
      final range = source.headers.value('content-range');
      final size = int.tryParse(range?.split('/').last ?? '') ?? 0;
      if (!matchesMediaRange(source, position, size)) {
        if ((source.statusCode == 200 || source.statusCode == 206) &&
            hasPlaylistMime(source.headers)) {
          throw const FormatException();
        }
        if (source.statusCode == 200) _failed = true;
        return false;
      }
      final etag = source.headers.value('etag');
      if (_writer == null) {
        final file = await _file.open(mode: FileMode.write);
        if (client.closed) {
          await file.close();
          throw const Cancelled();
        }
        _writer = file;
      }
      _length = size;
      _etag = etag;
      _start = _end = position;
      _probe = PlaylistProbe();
      final bytes = _probe.check(source, expectedBytes: size - position);
      _input = StreamIterator(_blocks(bytes));
      return true;
    } catch (_) {
      if (client.closed) throw const Cancelled();
      rethrow;
    } finally {
      if (_client == client && _input == null) _disconnect();
    }
  }

  // Only one write can be in flight. An unread block cannot be overwritten.
  Future<void> _append() async {
    final input = _input;
    try {
      if (input == null ||
          !await input.moveNext().timeout(const Duration(seconds: 30))) {
        throw const HttpException('Short media range');
      }
      if (input != _input || _closed) return;
      final bytes = input.current;
      if (bytes.length > _capacity || _end + bytes.length > _length) {
        throw const HttpException('Invalid media range');
      }
      final offset = _end % _capacity;
      final first = math.min(bytes.length, _capacity - offset);
      _start = math.max(_start, _end + bytes.length - _capacity);
      await _writer!.setPosition(offset);
      await _writer!.writeFrom(bytes, 0, first);
      if (first < bytes.length) {
        await _writer!.setPosition(0);
        await _writer!.writeFrom(bytes, first);
      }
      _end += bytes.length;
      if (_end == _length) _disconnect();
    } on Exception catch (error) {
      if (input == _input && !_closed) {
        // A prefetch may finish without an active reader. Report invalid
        // content to the reader instead of retrying it as a disk failure.
        _invalidContent = error is FormatException;
        _failed = true;
        _disconnect();
      }
    }
  }

  void _pump({bool demand = false}) {
    if (_closed || _failed || _input == null || _pending != null) return;
    if (!demand && _end - _cursor + _blockSize > forwardBytes) return;
    _pending = _append().whenComplete(() {
      _pending = null;
      _pump();
    });
  }

  /// A new seek supersedes the previous local GET. If the server ignores
  /// ranges or the file is unavailable, the relay can still stream directly.
  Future<({int cursor, int stop})?> serve(
    HttpRequest request,
    OpenRange open,
    String mime, {
    void Function(int bytes)? onOutput,
  }) async {
    final generation = ++_generation;
    final range = request.headers.value('range');
    final match = RegExp(r'^bytes=(\d+)-(\d*)$')
        .firstMatch(range ?? 'bytes=0-');
    if (_closed || _failed || match == null) return null;
    final position = int.tryParse(match[1]!);
    final last = int.tryParse(match[2]!);
    if (position == null || (last != null && last < position)) return null;
    bool current() => !_closed && generation == _generation;
    var cursor = position;
    var stop = position;
    var headersSet = false;
    RandomAccessFile? reader;
    try {
      _cursor = cursor;
      final ready = await _prepareRead(cursor, open, generation);
      if (!current()) throw const Cancelled();
      if (!ready) return null;
      stop = last == null ? _length : math.min(_length - 1, last) + 1;
      reader = await _file.open();
      if (!current()) throw const Cancelled();
      final out = request.response;
      while (cursor < stop && current()) {
        if (cursor == _end && !_failed) {
          _pump(demand: true);
          await _pending;
        }
        if (!current()) throw const Cancelled();
        if (_invalidContent) throw const FormatException();
        if (!headersSet) {
          // Commit confirmed media even if the cache needs a continuation.
          out.bufferOutput = false;
          out.headers.set('content-type', mime);
          out.headers.set('accept-ranges', 'bytes');
          out.contentLength = stop - cursor;
          if (range != null) {
            out.statusCode = 206;
            out.headers.set(
              'content-range',
              'bytes $cursor-${stop - 1}/$_length',
            );
          }
          headersSet = true;
        }
        if (!_contains(cursor)) {
          if (_probe.pending >= stop - cursor) {
            out.add(_probe.finish().sublist(0, stop - cursor));
            onOutput?.call(stop - cursor);
            cursor = stop;
          }
          break;
        }
        final offset = cursor % _capacity;
        final count = math.min(
          math.min(_end, stop) - cursor,
          math.min(_capacity - offset, _blockSize),
        );
        await reader.setPosition(offset);
        final data = await reader.read(count);
        if (!current()) throw const Cancelled();
        if (!_contains(cursor) || data.length != count) break;
        out.add(data);
        onOutput?.call(data.length);
        await out.flush();
        cursor += count;
        if (!current()) throw const Cancelled();
        _cursor = cursor;
        _pump();
      }
    } on FileSystemException {
      if (!current()) throw const Cancelled();
      _failed = true;
      _disconnect();
      if (!headersSet) return null;
    } finally {
      await reader?.close();
    }
    if (!current()) throw const Cancelled();
    return (cursor: cursor, stop: stop);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _disconnect();
    await _pending;
    try {
      await _writer?.close();
    } on FileSystemException {
      // The OS may already have evicted the cache.
    } finally {
      await _lease.release();
    }
  }
}

/// Validate a suffix against the same cache window that supplied its prefix.
extension TvCacheContinuation on TvDiskCache {
  Future<MediaResponse> openContinuation(
    ({int cursor, int stop}) served,
    Future<MediaResponse> Function(String range) open,
  ) async {
    final (:cursor, :stop) = served;
    final generation = _generation;
    final source = await open('bytes=$cursor-${stop - 1}');
    if (_closed || generation != _generation) throw const Cancelled();
    if (!matchesMediaRange(source, cursor, _length, stop: stop, etag: _etag)) {
      throw const HttpException('Invalid continuation');
    }
    return source;
  }

  Future<void> serveContinuation(
    HttpResponse out,
    ({int cursor, int stop}) served,
    Future<MediaResponse> Function(String range) open, {
    void Function(int bytes)? onOutput,
  }) async {
    final generation = _generation;
    bool current() => !_closed && generation == _generation;
    // A live prefetch keeps its own counters. Only a short first read has
    // bytes to replay to the player without fetching them again.
    final probe = _probe.pending == 0 ? PlaylistProbe() : _probe;
    final missing = (cursor: served.cursor + probe.pending, stop: served.stop);
    final size = missing.stop - missing.cursor;
    final source = await openContinuation(missing, open);
    // addStream closes the HTTP sink on a prefix error. Keep it writable
    // for a clean 502 when no media has reached the player yet.
    await for (final chunk in probe.check(
      source.timeout(const Duration(seconds: 30)),
      expectedBytes: size,
      allowInterruptedEnd: () => current() && out.connectionInfo != null,
    )) {
      if (!current()) throw const Cancelled();
      out.add(chunk);
      onOutput?.call(chunk.length);
      await out.flush();
    }
    if (probe.received != size) {
      throw const HttpException('Short continuation');
    }
  }
}
