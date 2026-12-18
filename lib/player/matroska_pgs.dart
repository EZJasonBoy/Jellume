import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'pgs_packets.dart';

/// Retains compressed PGS display sets only. Each HTTP range has its own EBML
/// cursor because mpv can fetch the index while the first GET is still open.
class MatroskaPgs {
  final _tracks = <int, SplayTreeMap<int, PgsPacket>>{};
  final _compressed = <int>{};
  final _history = Queue<(int, int)>();
  final _seeks = SplayTreeMap<int, Null>();
  int _bytes = 0;
  int _scale = 1000000;
  bool _failed = false;
  int? selected;
  void Function()? onChange;

  bool supports(int id) => !_failed && _tracks.containsKey(id);

  void Function(List<int>)? range(int offset) =>
      _failed ? null : _MkvRange(this, offset).add;

  PgsPacket? at(int ms) {
    final track = _tracks[selected];
    if (_failed || track == null) return null;
    final start = track.lastKeyBefore(ms + 1);
    if (start == null) return null;
    final packet = track[start]!;
    final end = packet.endMs;
    if (end != null) return ms < end ? packet : null;
    // A seek can skip the clear event of an open-ended display set.
    final boundary = _seeks.lastKeyBefore(ms + 1);
    if (boundary != null && start < boundary) return null;
    return packet;
  }

  void dispose() {
    _failed = true;
    onChange = null;
    _tracks.clear();
    _compressed.clear();
    _history.clear();
    _seeks.clear();
    _bytes = 0;
  }

  void _fail() {
    final notify = onChange;
    dispose();
    notify?.call();
  }

  PgsPacket _store(int id, int ms, Uint8List data) {
    final track = _tracks[id]!;
    final cached = track[ms];
    if (cached != null) return cached;
    final packet = track[ms] = PgsPacket(
      ms,
      data,
      compressed: _compressed.contains(id),
    );
    _history.add((id, ms));
    _bytes += data.length;
    while (_bytes > 8 * 1024 * 1024 || _history.length > 2048) {
      final (key, time) = _history.removeFirst();
      _bytes -= _tracks[key]!.remove(time)!.data.length;
    }
    if (id == selected) onChange?.call();
    return packet;
  }
}

int _length(int first) {
  if (first == 0) throw const FormatException();
  return 9 - first.bitLength;
}

int _uint(List<int> data, int start, int length, {bool vint = false}) {
  if (length < 1 || length > 8) throw const FormatException();
  var n = data[start];
  if (vint) n &= 0xff >> length;
  for (var i = 1; i < length; i++) {
    n = (n << 8) | data[start + i];
  }
  return n;
}

class _MkvRange {
  _MkvRange(this._owner, int offset) : _fromStart = offset == 0;
  final MatroskaPgs _owner;
  final bool _fromStart;
  bool _first = true;
  bool _firstCluster = true;
  final _header = Uint8List(12);
  int _used = 0, _tag = 0, _remaining = 0;
  int? _clusterTime;
  Uint8List? _data;
  PgsPacket? _group;
  int? _duration;
  bool _done = false;

  void add(List<int> chunk) {
    if (_done || _owner._failed) return;
    try {
      var i = 0;
      while (i < chunk.length && !_done) {
        if (_remaining == 0) {
          _header[_used++] = chunk[i++];
          final idSize = _length(_header[0]);
          if (idSize > 4) throw const FormatException();
          if (_used <= idSize) continue;
          final n = _length(_header[idSize]);
          if (_used < idSize + n) continue;
          _tag = _uint(_header, 0, idSize);
          _remaining = _uint(_header, idSize, n, vint: true);
          _used = 0;
          // Only resume a demux at a verified cluster. Index requests and
          // arbitrary probes must not change the active file's track state.
          if (_first && !_fromStart && _tag != 0x1f43b675) {
            _done = true;
            return;
          }
          _first = false;
          switch (_tag) {
            case 0x18538067: // Segment
            case 0x1549a966: // Info
            case 0x1654ae6b: // Tracks
              _remaining = 0;
            case 0x1f43b675: // Cluster
              if (_owner._tracks.isEmpty) {
                _done = true;
                return;
              }
              _clusterTime = null;
              _remaining = 0;
            case 0xa0: // BlockGroup
              _group = null;
              _duration = null;
              _remaining = 0;
            case 0x2ad7b1: // TimestampScale
            case 0xe7: // Cluster Timestamp
            case 0x9b: // BlockDuration
              if (_remaining > 8) throw const FormatException();
              _data = Uint8List(_remaining);
            case 0xae: // TrackEntry
              if (_remaining <= 256 * 1024) _data = Uint8List(_remaining);
            case 0xa1: // Block
            case 0xa3: // SimpleBlock
              // Read just the track number before skipping video/audio.
              if (_clusterTime != null && _remaining >= 4) {
                _data = Uint8List(math.min(8, _remaining));
              }
          }
          if (_remaining == 0) _data = null;
          continue;
        }
        final data = _data;
        final count = math.min(
          chunk.length - i,
          data == null ? _remaining : data.length - _used,
        );
        if (data != null) {
          data.setRange(_used, _used + count, chunk, i);
          _used += count;
        }
        i += count;
        _remaining -= count;
        if (data == null || _used < data.length) continue;
        _data = null;
        _used = 0;
        if (_tag == 0xa1 || _tag == 0xa3) {
          final n = _length(data.first);
          if (n > data.length) throw const FormatException();
          final id = _uint(data, 0, n, vint: true);
          if (!_owner._tracks.containsKey(id)) continue;
          final total = _remaining + data.length;
          if (total > PgsPacket.maxBytes || total <= n + 3) {
            throw const FormatException();
          }
          if (_remaining > 0) {
            _data = Uint8List(total)..setAll(0, data);
            _used = data.length;
            continue;
          }
          if ((data[n + 2] & 6) != 0) throw const FormatException(); // Lacing
          final time = _clusterTime! + _uint(data, n, 2).toSigned(16);
          final packet = _owner._store(
            id,
            _ms(time),
            Uint8List.sublistView(data, n + 3),
          );
          if (_tag == 0xa1) {
            _group = packet;
            if (_duration != null) packet.endMs = packet.startMs + _duration!;
          }
        } else if (_tag == 0xae) {
          _track(data);
        } else {
          final value = _uint(data, 0, data.length);
          if (_tag == 0x2ad7b1) {
            if (value <= 0) throw const FormatException();
            _owner._scale = value;
          }
          if (_tag == 0xe7) {
            _clusterTime = value;
            if (!_fromStart && _firstCluster) {
              final seeks = _owner._seeks;
              if (seeks.length >= 2048) seeks.clear();
              seeks[_ms(value)] = null;
            }
            _firstCluster = false;
          }
          if (_tag == 0x9b && value > 0) {
            _duration = _ms(value);
            if (_group != null) _group!.endMs = _group!.startMs + _duration!;
          }
        }
      }
    } on Object {
      // An index probe may start midway through an element. Never let a
      // subtitle parsing error cancel the downstream video response.
      _done = true;
      if (_fromStart || !_first) _owner._fail();
    }
  }

  int _ms(int ticks) => (ticks * (_owner._scale / 1000000)).round();

  void _track(Uint8List data) {
    int? number;
    Uint8List? encodings;
    var pgs = false;
    for (final (id, bytes) in _fields(data)) {
      if (id == 0xd7) number = _uint(bytes, 0, bytes.length);
      if (id == 0x86 && bytes.length == 10) {
        pgs = String.fromCharCodes(bytes) == 'S_HDMV/PGS';
      }
      if (id == 0x6d80) encodings = bytes;
      // Custom timestamp transforms stay with libmpv.
      if (id == 0x23314f || id == 0x537f) return;
    }
    if (!pgs || number == null || _owner._tracks.length >= 64) return;
    if (encodings != null) {
      if (!_zlibFrames(encodings)) return;
      _owner._compressed.add(number);
    }
    _owner._tracks.putIfAbsent(number, SplayTreeMap.new);
  }
}

Iterable<(int, Uint8List)> _fields(Uint8List data) sync* {
  for (var i = 0; i < data.length;) {
    final idSize = _length(data[i]);
    final id = _uint(data, i, idSize);
    i += idSize;
    final n = _length(data[i]);
    final size = _uint(data, i, n, vint: true);
    i += n;
    if (i + size > data.length) throw const FormatException();
    if (id != 0xec && id != 0xbf) {
      yield (id, Uint8List.sublistView(data, i, i + size));
    }
    i += size;
  }
}

// A single ContentEncoding, applying ordinary zlib to each block. Reject
// encryption, chained encodings, custom dictionaries and header stripping.
bool _zlibFrames(Uint8List encodings) {
  final entries = _fields(encodings).take(2).toList();
  if (entries.length != 1 || entries.single.$1 != 0x6240) return false;
  var compressed = false;
  for (final (id, bytes) in _fields(entries.single.$2)) {
    switch (id) {
      case 0x5031: // Order
      case 0x5033: // Type
        if (_uint(bytes, 0, bytes.length) != 0) return false;
      case 0x5032: // Scope
        if (_uint(bytes, 0, bytes.length) != 1) return false;
      case 0x5034: // Compression, default algorithm 0
        if (compressed) return false;
        for (final (tag, value) in _fields(bytes)) {
          if (tag != 0x4254 || _uint(value, 0, value.length) != 0) return false;
        }
        compressed = true;
      default:
        return false;
    }
  }
  return compressed;
}
