import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'matroska_ebml.dart';
import 'pgs_packets.dart';

/// Only subtitle data and timestamps cross the TV worker boundary. Video
/// blocks are skipped in the parser and never copied to the UI isolate.
sealed class PgsUpdate {
  int get bytes => 0;
  void apply(MatroskaPgs target);
}

final class _TrackFound extends PgsUpdate {
  _TrackFound(this.id, this.compressed);
  final int id;
  final bool compressed;
  @override
  void apply(MatroskaPgs target) {
    if (target._failed) return;
    if (compressed) target._compressed.add(id);
    target._tracks.putIfAbsent(id, SplayTreeMap.new);
  }
}

final class _Cue extends PgsUpdate {
  _Cue(this.id, this.time, this.data);
  final int id, time;
  final Uint8List data;
  @override
  int get bytes => data.length;
  @override
  void apply(MatroskaPgs target) {
    if (target.supports(id)) target._store(id, time, data);
  }
}

final class _CueEnd extends PgsUpdate {
  _CueEnd(this.id, this.start, this.end);
  final int id, start, end;
  @override
  void apply(MatroskaPgs target) {
    target._tracks[id]?[start]?.endMs = end;
  }
}

final class _Seek extends PgsUpdate {
  _Seek(this.time);
  final int time;
  @override
  void apply(MatroskaPgs target) {
    if (target._failed) return;
    if (target._seeks.length >= 2048) target._seeks.clear();
    target._seeks[time] = null;
  }
}

final class _Failed extends PgsUpdate {
  @override
  void apply(MatroskaPgs target) => target.fail();
}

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
  void Function(PgsUpdate)? forward;

  void _update(PgsUpdate update) {
    update.apply(this);
    forward?.call(update);
  }

  void _end(int id, PgsPacket packet, int end) {
    packet.endMs = end;
    forward?.call(_CueEnd(id, packet.startMs, end));
  }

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
    forward = null;
    _tracks.clear();
    _compressed.clear();
    _history.clear();
    _seeks.clear();
    _bytes = 0;
  }

  void fail() {
    final notify = onChange;
    final send = forward;
    dispose();
    send?.call(_Failed());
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
    forward?.call(_Cue(id, ms, data));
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

class _MkvRange {
  _MkvRange(this._owner, int offset) : _fromStart = offset == 0;
  final MatroskaPgs _owner;
  final bool _fromStart;
  final _lastCue = <int, int>{};
  bool _first = true;
  bool _firstCluster = true;
  final _header = Uint8List(12);
  int _used = 0, _tag = 0, _remaining = 0;
  int? _clusterTime;
  Uint8List? _data;
  (int, PgsPacket)? _group;
  int? _duration;
  bool _done = false;

  void add(List<int> chunk) {
    if (_done || _owner._failed) return;
    try {
      var i = 0;
      while (i < chunk.length && !_done) {
        if (_remaining == 0) {
          _header[_used++] = chunk[i++];
          final idSize = vintWidth(_header[0]);
          if (idSize > 4) throw const FormatException();
          if (_used <= idSize) continue;
          final n = vintWidth(_header[idSize]);
          if (_used < idSize + n) continue;
          _tag = readUint(_header, 0, idSize);
          _remaining = readUint(_header, idSize, n, vint: true);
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
          final n = vintWidth(data.first);
          if (n > data.length) throw const FormatException();
          final id = readUint(data, 0, n, vint: true);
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
          final time = _ms(_clusterTime! + readUint(data, n, 2).toSigned(16));
          // Two consecutive displays in the same read bound the first cue,
          // even without BlockDuration. Reopening inside that interval must
          // not hide it. Never infer continuity across separate HTTP reads.
          final previous = _owner._tracks[id]![_lastCue[id]];
          if (previous != null && previous.startMs < time) {
            if (previous.endMs == null) _owner._end(id, previous, time);
          }
          _lastCue[id] = time;
          final packet = _owner._store(
            id,
            time,
            Uint8List.sublistView(data, n + 3),
          );
          if (_tag == 0xa1) {
            _group = (id, packet);
            if (_duration != null) {
              _owner._end(id, packet, packet.startMs + _duration!);
            }
          }
        } else if (_tag == 0xae) {
          _track(data);
        } else {
          final value = readUint(data, 0, data.length);
          if (_tag == 0x2ad7b1) {
            if (value <= 0) throw const FormatException();
            _owner._scale = value;
          }
          if (_tag == 0xe7) {
            _clusterTime = value;
            if (!_fromStart && _firstCluster) {
              _owner._update(_Seek(_ms(value)));
            }
            _firstCluster = false;
          }
          if (_tag == 0x9b && value > 0) {
            _duration = _ms(value);
            if (_group case (final id, final packet)) {
              _owner._end(id, packet, packet.startMs + _duration!);
            }
          }
        }
      }
    } on Object {
      // An index probe may start midway through an element. Never let a
      // subtitle parsing error cancel the downstream video response.
      _done = true;
      if (_fromStart || !_first) _owner.fail();
    }
  }

  int _ms(int ticks) => (ticks * (_owner._scale / 1000000)).round();

  void _track(Uint8List data) {
    int? number;
    Uint8List? encodings;
    var pgs = false;
    for (final (id, bytes) in _fields(data)) {
      if (id == 0xd7) number = readUint(bytes, 0, bytes.length);
      if (id == 0x86 && bytes.length == 10) {
        pgs = String.fromCharCodes(bytes) == 'S_HDMV/PGS';
      }
      if (id == 0x6d80) encodings = bytes;
      // Custom timestamp transforms stay with libmpv.
      if (id == 0x23314f || id == 0x537f) return;
    }
    if (!pgs || number == null || _owner._tracks.length >= 64) return;
    if (encodings != null && !_zlibFrames(encodings)) return;
    _owner._update(_TrackFound(number, encodings != null));
  }
}

Iterable<(int, Uint8List)> _fields(Uint8List data) sync* {
  for (final field in ebmlFields(data)) {
    if (field.id != 0xec && field.id != 0xbf) yield (field.id, field.bytes);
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
        if (readUint(bytes, 0, bytes.length) != 0) return false;
      case 0x5032: // Scope
        if (readUint(bytes, 0, bytes.length) != 1) return false;
      case 0x5034: // Compression, default algorithm 0
        if (compressed) return false;
        for (final (tag, value) in _fields(bytes)) {
          if (tag != 0x4254 || readUint(value, 0, value.length) != 0) {
            return false;
          }
        }
        compressed = true;
      default:
        return false;
    }
  }
  return compressed;
}
