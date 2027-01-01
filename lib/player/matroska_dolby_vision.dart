import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'dolby_vision_rpu.dart';
import 'matroska_ebml.dart';

enum DolbyVisionMode { original, profile81, hdr10 }

class DolbyVisionFormatException extends FormatException {
  const DolbyVisionFormatException() : super('Unsupported Dolby Vision stream');
}

typedef DolbyVisionTrack = ({int id, int nalWidth});

/// Session-local view of a single-track, dual-layer HEVC Matroska file.
/// Probe only the original Tracks element. A new GET snapshots its own mode
/// so an old index read cannot corrupt a later playback attempt.
class MatroskaDolbyVision {
  DolbyVisionTrack? _track;
  int? _firstClusterPayload;
  int _revision = 0;
  int get revision => _revision;
  bool _invalid = false;
  bool _disabled = false;
  DolbyVisionMode _mode = DolbyVisionMode.original;
  DolbyVisionMode get mode => _mode;
  bool get supported => !_disabled && _track != null;
  DolbyVisionMode? get next => !supported
      ? null
      : switch (_mode) {
          DolbyVisionMode.original => DolbyVisionMode.profile81,
          DolbyVisionMode.profile81 => DolbyVisionMode.hdr10,
          DolbyVisionMode.hdr10 => null,
        };
  void Function(DolbyVisionMode)? onInvalid;
  void Function(DolbyVisionTrack)? onTrack;

  void found(DolbyVisionTrack track) {
    if (_track != null || _disabled) return;
    _track = track;
    onTrack?.call(track);
  }

  void invalid(int revision) {
    if (_invalid || revision != _revision) return;
    _invalid = true;
    onInvalid?.call(_mode);
  }

  void select(DolbyVisionMode mode) {
    if (mode != DolbyVisionMode.original && !supported) {
      throw StateError('Missing Profile 7 track');
    }
    _revision++;
    _firstClusterPayload = null;
    // If even the base layer cannot be extracted safely, leave the original
    // bytes to the normal texture/software recovery. Never cycle indefinitely.
    if (_invalid && mode == DolbyVisionMode.original) _disabled = true;
    _invalid = false;
    _mode = mode;
  }

  void _fail(EventSink<List<int>> sink) {
    invalid(_revision);
    sink.addError(const DolbyVisionFormatException());
    sink.close();
  }

  Stream<List<int>> transform(
    Stream<List<int>> input,
    int offset, {
    bool Function()? cancelled,
  }) {
    final revision = _revision;
    final mode = _mode;
    if (mode == DolbyVisionMode.original) {
      if (offset != 0 || supported || _disabled) return input;
      final probe = _Range(mode, offset, null);
      return input.map((chunk) {
        if (!probe.done && revision == _revision) {
          try {
            probe.add(chunk, null);
            if (probe.track case final track?) found(track);
          } on FormatException {
            // Discovery must never change or interrupt the source stream.
            probe.done = true;
          }
        }
        return chunk;
      });
    }
    // Media3 reads the Cues index, then resumes *after* the first Cluster
    // header. Only accept the exact boundary parsed in this revision. A
    // random offset that happens to start with a CRC or block is unsafe.
    final range = _Range(
      mode,
      offset,
      _track,
      clusterPayload: offset == _firstClusterPayload,
    );
    var interrupted = false;
    return input.transform(
      StreamTransformer.fromHandlers(
        handleData: (chunk, sink) {
          if (revision != _revision) {
            sink.close();
            return;
          }
          try {
            range.add(chunk, sink);
            if (offset == 0 && revision == _revision) {
              _firstClusterPayload ??= range.firstClusterPayload;
            }
          } on FormatException {
            _fail(sink);
          }
        },
        handleError: (error, stack, sink) {
          interrupted = true;
          sink.addError(error, stack);
        },
        handleDone: (sink) {
          if (!interrupted &&
              revision == _revision &&
              range.incomplete &&
              cancelled?.call() != true) {
            return _fail(sink);
          }
          sink.close();
        },
      ),
    );
  }
}

// Use EBML Void for removed bytes. Every cluster, block, cue and seek offset
// stays valid, but the decoder never receives the enhancement bitstream.
void _void(Uint8List data, int start, int end) {
  final size = end - start;
  var width = 1;
  while (size - 1 - width >= (1 << (7 * width)) - 1) {
    width++;
  }
  if (size < 2) throw const FormatException();
  data[start] = 0xec;
  _writeLength(data, start + 1, width, size - width - 1, vint: true);
  data.fillRange(start + 1 + width, end, 0);
}

void _writeLength(
  Uint8List data,
  int at,
  int width,
  int size, {
  bool vint = false,
}) {
  if (vint) size |= 1 << (7 * width);
  for (var i = at + width - 1; i >= at; i--) {
    data[i] = size & 255;
    size >>= 8;
  }
  if (size != 0) throw const FormatException();
}

DolbyVisionTrack? _tracks(Uint8List bytes, DolbyVisionMode mode) {
  DolbyVisionTrack? track;
  var videos = 0;
  for (final entry in ebmlFields(bytes)) {
    if (entry.id == 0xbf && mode != DolbyVisionMode.original) {
      _void(bytes, entry.start, entry.end);
    }
    if (entry.id != 0xae) continue;
    final data = entry.bytes;
    int? id, width;
    var hevc = false, video = false, encoded = false;
    for (final field in ebmlFields(data)) {
      final value = field.bytes;
      switch (field.id) {
        case 0xd7:
          id = readUint(value, 0, value.length);
        case 0x83:
          video = readUint(value, 0, value.length) == 1;
        case 0x86:
          hevc =
              value.length == 16 &&
              String.fromCharCodes(value) == 'V_MPEGH/ISO/HEVC';
        case 0x63a2:
          if (value.length >= 23 && value.first == 1) {
            width = (value[21] & 3) + 1;
          }
        case 0x6d80: // encrypted or header-stripped blocks
          encoded = true;
      }
    }
    if (!video) continue;
    if (++videos > 1 ||
        !hevc ||
        encoded ||
        id == null ||
        id <= 0 ||
        width == null ||
        width == 3) {
      return null;
    }
    // TrackType need not precede BlockAdditionMapping. Only edit the video
    // entry, leaving audio/subtitle metadata and their checksums intact.
    for (final field in ebmlFields(data)) {
      if (field.id == 0xbf && mode != DolbyVisionMode.original) {
        _void(data, field.start, field.end);
      } else if (field.id == 0x41e4 && _addition(data, field, mode)) {
        if (track != null) throw const FormatException();
        track = (id: id, nalWidth: width);
      }
    }
  }
  return track;
}

bool _addition(Uint8List parent, EbmlField field, DolbyVisionMode mode) {
  Uint8List? fourcc, config;
  for (final child in ebmlFields(field.bytes)) {
    if (child.id == 0x41e7 && child.bytes.length == 4) fourcc = child.bytes;
    if (child.id == 0x41ed) config = child.bytes;
  }
  if (fourcc == null) return false;
  final type = String.fromCharCodes(fourcc);
  if (type == 'hvcE') {
    if (mode != DolbyVisionMode.original) _void(parent, field.start, field.end);
    return false;
  }
  if (type != 'dvcC' && type != 'dvvC') return false;
  if (config == null ||
      config.length < 5 ||
      config[0] != 1 ||
      config[2] >> 1 != 7 ||
      (config[3] & 7) != 7 ||
      config[4] >> 4 != 6) {
    return false;
  }
  if (mode == DolbyVisionMode.hdr10) {
    _void(parent, field.start, field.end);
  } else if (mode == DolbyVisionMode.profile81) {
    for (final child in ebmlFields(field.bytes)) {
      if (child.id == 0xbf) _void(field.bytes, child.start, child.end);
    }
    fourcc[2] = 0x76; // dvvC, for Dolby Vision profiles 8 and up
    config[2] = (8 << 1) | (config[2] & 1); // retain dv_level
    config[3] &= ~2; // clear el_present_flag
    config[4] = (1 << 4) | (config[4] & 15); // HDR10 compatibility
  }
  return true;
}

class _Range {
  _Range(this.mode, this.offset, this.track, {bool clusterPayload = false})
    : _first = !clusterPayload,
      _cluster = clusterPayload;
  final DolbyVisionMode mode;
  final int offset;
  DolbyVisionTrack? track;
  bool done = false;
  bool _first, _cluster;
  int? firstClusterPayload;
  int _consumed = 0;
  final _header = Uint8List(12);
  int _used = 0, _remaining = 0, _tag = 0;
  Uint8List? _body;

  bool get incomplete => _used != 0 || _body != null;

  void add(List<int> bytes, EventSink<List<int>>? sink) {
    final input = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final base = _consumed;
    _consumed += input.length;
    var i = 0;
    while (i < input.length && !done) {
      if (_remaining == 0) {
        _header[_used++] = input[i++];
        final idSize = vintWidth(_header.first);
        if (idSize > 4) throw const FormatException();
        if (_used <= idSize) continue;
        final width = vintWidth(_header[idSize]);
        if (_used < idSize + width) continue;
        _tag = readUint(_header, 0, idSize);
        _remaining = readUint(_header, idSize, width, vint: true);
        if (_first) {
          // Normal seeks begin at an entire element, usually a Cluster.
          if (offset == 0 && _tag != 0x1a45dfa3) throw const FormatException();
          if (offset != 0 &&
              !const {
                0x1f43b675,
                0x1c53bb6b,
                0x1254c367,
                0x114d9b74,
                0x1941a469,
                0x1043a770,
                0x1549a966,
                0x1654ae6b,
                0xec,
              }.contains(_tag)) {
            throw const FormatException();
          }
          _first = false;
        }
        if (_tag == 0x18538067 || _tag == 0x1f43b675 || _tag == 0xa0) {
          if (_tag == 0x1f43b675) {
            if (sink == null) {
              done = true;
              return;
            }
            if (offset == 0) firstClusterPayload ??= base + i;
            _cluster = true;
          }
          _remaining = 0; // walk children of Segment, Cluster, BlockGroup
        }
        final tracks = _tag == 0x1654ae6b;
        final block = _cluster && (_tag == 0xa3 || _tag == 0xa1);
        if (tracks || block) {
          final limit = tracks ? 1024 * 1024 : 8 * 1024 * 1024;
          if (_remaining < 1 || _remaining > limit) {
            throw const FormatException();
          }
          _body = Uint8List(_remaining);
        } else {
          if (_tag == 0xbf) _header[0] = 0xec; // CRC of a modified master
          sink?.add(_header.sublist(0, _used));
        }
        _used = 0;
        continue;
      }
      final n = math.min(input.length - i, _remaining);
      final body = _body;
      if (body == null) {
        sink?.add(Uint8List.sublistView(input, i, i + n));
      } else {
        final dst = body.length - _remaining;
        body.setRange(dst, dst + n, input, i);
      }
      i += n;
      _remaining -= n;
      if (_remaining != 0 || body == null) continue;
      _body = null;
      final idSize = vintWidth(_header.first);
      final width = vintWidth(_header[idSize]);
      if (_tag == 0x1654ae6b) {
        final found = _tracks(body, mode);
        if (sink == null) {
          track = found;
          done = true;
          return;
        }
        if (track != found) throw const FormatException();
      } else {
        final size = _block(body, track!, mode);
        if (size < body.length) {
          _void(body, size, body.length);
          _writeLength(_header, idSize, width, size, vint: true);
        }
      }
      sink!.add(_header.sublist(0, idSize + width));
      sink.add(body);
    }
  }
}

int _block(Uint8List data, DolbyVisionTrack track, DolbyVisionMode mode) {
  final n = vintWidth(data.first);
  if (data.length < n + 3) throw const FormatException();
  if (readUint(data, 0, n, vint: true) != track.id) return data.length;
  if ((data[n + 2] & 6) != 0) throw const FormatException(); // lacing
  final width = track.nalWidth;
  var dst = n + 3;
  var rpu = false, picture = false;
  for (var at = dst; at < data.length;) {
    if (at + width > data.length) throw const FormatException();
    final size = readUint(data, at, width);
    final start = at + width;
    final end = start + size;
    if (size < 2 || end > data.length || data[start] & 0x80 != 0) {
      throw const FormatException();
    }
    final type = data[start] >> 1;
    if (type == 62) {
      if (mode == DolbyVisionMode.profile81) {
        if (rpu) throw const FormatException();
        final nal = profile81Rpu(Uint8List.sublistView(data, start, end));
        if (nal.length > size) throw const FormatException();
        _writeLength(data, dst, width, nal.length);
        data.setAll(dst + width, nal);
        dst += width + nal.length;
        rpu = true;
      }
    } else if (type != 63) {
      if (type <= 31) picture = true;
      if (dst != at) data.setRange(dst, dst + width + size, data, at);
      dst += width + size;
    }
    at = end;
  }
  if (!picture || (mode == DolbyVisionMode.profile81 && !rpu)) {
    throw const FormatException();
  }
  return dst;
}
