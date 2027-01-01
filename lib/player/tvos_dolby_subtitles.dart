import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' show SubtitleTrack;
import 'package:video_player/video_player.dart' as av;

import 'pgs_packets.dart';
import 'translated_subtitles.dart';

/// The IDs are the same one-based subtitle ordinals that the local player
/// uses. Stream indices belong to the MKV and to the server playback report.
class TvDolbySubtitles {
  TvDolbySubtitles(Object? descriptions) {
    if (descriptions is! List) return;
    for (final raw in descriptions.whereType<Map>().take(256)) {
      final index = raw['index'], ordinal = raw['ordinal'];
      final codec = raw['codec'];
      if (index is! int ||
          index < 0 ||
          index >= 256 ||
          ordinal is! int ||
          ordinal < 1 ||
          ordinal > 256 ||
          codec is! String ||
          !const {'pgs', 'ass', 'vtt', 'srt'}.contains(codec) ||
          _streams.containsKey(index) ||
          _indices.containsKey('$ordinal')) {
        continue;
      }
      String? field(String key) {
        final value = raw[key];
        return value is String &&
                value.trim().isNotEmpty &&
                value.length <= 1024
            ? value.trim()
            : null;
      }

      final track = SubtitleTrack(
        '$ordinal',
        field('title'),
        field('language'),
        codec: codec,
      );
      _indices[track.id] = index;
      _streams[index] = track;
      _timeline[index] = SplayTreeMap();
      if (raw['default'] == true) _preferred ??= track;
    }
  }

  final _streams = <int, SubtitleTrack>{};
  final _indices = <String, int>{};
  final _timeline = <int, SplayTreeMap<int, _Cue>>{};
  final _history = <(int, int), int>{};
  final _cuts = SplayTreeMap<int, Null>();
  final visible = ValueNotifier<({String text, PgsPacket? bitmap})>((
    text: '',
    bitmap: null,
  ));
  SubtitleTrack? _preferred;
  int? _selected;
  int _bytes = 0, _position = 0, _delay = 0;
  bool _closed = false;

  List<SubtitleTrack> get tracks => _streams.values.toList(growable: false);
  bool get hasTracks => _streams.isNotEmpty;
  int? index(String id) => _indices[id];
  SubtitleTrack? preferred(int? serverIndex) =>
      serverIndex == null ? _preferred : _streams[serverIndex];

  void select(SubtitleTrack track) {
    if (_closed) return;
    _selected = track.uri || track.data ? null : _indices[track.id];
    _refresh();
  }

  void position(Duration time) {
    if (_closed || _position == time.inMilliseconds) return;
    _position = time.inMilliseconds;
    if (_selected != null) _refresh();
  }

  void delay(Duration value) {
    if (_closed) return;
    _delay = value.inMilliseconds;
    _refresh();
  }

  // Fragments can arrive in any order. Seeking can also return packets from
  // the preceding cluster. Keep one copy per track and composition time.
  void add(Object? packets, {int? seekMs}) {
    if (_closed || !hasTracks) return;
    if (seekMs != null) {
      if (_cuts.length >= 2048) _cuts.clear();
      _cuts[seekMs] = null;
    }
    if (packets is List) {
      for (final packet in packets.take(512)) {
        if (packet case [int stream, int ms, int length, Uint8List bytes]) {
          final track = _streams[stream];
          if (track == null ||
              bytes.isEmpty ||
              bytes.length > PgsPacket.maxBytes ||
              ms < -60000 ||
              ms > 86401000 ||
              length < 0 ||
              length > 86400000) {
            continue;
          }
          final map = _timeline[stream]!;
          final key = (stream, ms);
          final end = length > 0 ? ms + length : null;
          if (track.codec == 'pgs') {
            if (map.containsKey(ms)) continue;
            map[ms] = _Cue(null, PgsPacket(ms, bytes)..endMs = end, end);
          } else {
            final text = _subtitleText(bytes, ass: track.codec == 'ass');
            if (text.isEmpty) continue;
            final old = map[ms];
            final line = old?.text;
            if (line != null &&
                (line == text ||
                    line.split('\n').contains(text) ||
                    line.length + text.length > 4096)) {
              continue;
            }
            final until = end ?? ms + 5000;
            map[ms] = _Cue(
              line == null ? text : '$line\n$text',
              null,
              (old?.end ?? 0) > until ? old!.end : until,
            );
          }
          final weight = bytes.length + 64;
          _history[key] = (_history[key] ?? 0) + weight;
          _bytes += weight;
          while (_bytes > 24 * 1024 * 1024 || _history.length > 8192) {
            final first = _history.keys.first;
            _bytes -= _history.remove(first)!;
            _timeline[first.$1]?.remove(first.$2);
          }
        }
      }
    }
    _refresh();
  }

  void _refresh() {
    final ms = _position - _delay;
    final map = _timeline[_selected];
    final key = map?.lastKeyBefore(ms + 1);
    String text = '';
    PgsPacket? bitmap;
    if (key != null && map != null) {
      final cue = map[key]!;
      if (cue.bitmap != null) {
        final cut = _cuts.lastKeyBefore(ms + 1);
        if (cue.end != null ? ms < cue.end! : cut == null || key >= cut) {
          bitmap = cue.bitmap;
        }
      } else {
        final lines = <String>[];
        int? next = key;
        for (var j = 0; j < 16 && next != null; ++j) {
          final item = map[next]!;
          if ((item.end ?? 0) > ms && item.text != null) lines.add(item.text!);
          next = map.lastKeyBefore(next);
        }
        text = lines.reversed.join('\n');
      }
    }
    visible.value = (text: text, bitmap: bitmap);
  }

  Uint8List displaySet(PgsPacket packet) => packet.displaySet((time) {
    final map = _timeline[_selected];
    final before = map?.lastKeyBefore(time + 1);
    return before == null ? null : map?[before]?.bitmap;
  });

  void dispose() {
    if (_closed) return;
    _closed = true;
    visible.dispose();
    _timeline.clear();
    _history.clear();
    _cuts.clear();
    _bytes = 0;
  }
}

class _Cue {
  _Cue(this.text, this.bitmap, this.end);
  final String? text;
  final PgsPacket? bitmap;
  final int? end;
}

String _subtitleText(Uint8List bytes, {required bool ass}) {
  if (bytes.length > 65536) return '';
  var text = utf8.decode(bytes, allowMalformed: true);
  if (ass) {
    // Matroska stores ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,
    // Effect,Text. Commas after the eighth separator belong to the text.
    var end = -1;
    for (var i = 0; i < 8; ++i) {
      end = text.indexOf(',', end + 1);
      if (end < 0) return '';
    }
    text = text.substring(end + 1);
    if (RegExp(r'\{[^}]*\\p[1-9]').hasMatch(text)) return '';
  }
  final line = plainCaptionText(text);
  return line.length > 4096 ? '' : line;
}

class TvAssCaptionFile extends av.ClosedCaptionFile {
  TvAssCaptionFile(String source)
    : captions = [
        for (final (i, line) in parseCaptions(source).indexed)
          av.Caption(
            number: i + 1,
            start: Duration(milliseconds: line.start),
            end: Duration(milliseconds: line.end),
            text: line.text,
          ),
      ];
  @override
  final List<av.Caption> captions;
}
