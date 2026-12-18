import 'dart:async';

import 'package:http/http.dart' as http;

import '../core/network_proxy.dart';
import 'dlna.dart';

Duration? parseDlnaTime(String? text) {
  final parts = RegExp(r'^(\d{1,5}):([0-5]\d):([0-5]\d)(?:\.(\d+))?$')
      .firstMatch(text ?? '');
  if (parts == null) return null;
  return Duration(
    hours: int.parse(parts[1]!),
    minutes: int.parse(parts[2]!),
    seconds: int.parse(parts[3]!),
    milliseconds: int.parse((parts[4] ?? '').padRight(3, '0').substring(0, 3)),
  );
}

typedef DlnaReading = ({String? state, Duration? position, bool otherTrack});

class DlnaTimeline {
  final DlnaRenderer renderer;
  final Uri media;
  DlnaTimeline(this.renderer, this.media);
  bool _replaced = false;

  Future<void> stopIfOwned() async {
    if (_replaced) return;
    final client = AppNetwork.client();
    try {
      await renderer.action(client, 'Stop');
    } catch (_) {
      // The renderer may already be offline.
    } finally {
      client.close();
    }
  }

  Future<DlnaReading> read(http.Client client) async {
    String? state;
    try {
      state = (await renderer.action(
        client,
        'GetTransportInfo',
      ))['CurrentTransportState'];
    } on DlnaActionError {
      // Some renderers implement position queries but omit transport state.
    }
    late final Map<String, String> info;
    try {
      info = await renderer.action(client, 'GetPositionInfo');
    } catch (_) {
      if (state == 'STOPPED' || state == 'NO_MEDIA_PRESENT') {
        return (state: state, position: null, otherTrack: false);
      }
      rethrow;
    }
    final uri = info['TrackURI'] ?? '';
    final other =
        uri.isNotEmpty &&
        uri != 'NOT_IMPLEMENTED' &&
        Uri.tryParse(uri) != media;
    if (other) _replaced = true;
    final time =
        parseDlnaTime(info['RelTime']) ?? parseDlnaTime(info['AbsTime']);
    return (state: state, position: other ? null : time, otherTrack: other);
  }

  // A successful Seek response may precede the actual jump or be ignored
  // while the TV prepares its decoder. Only a position read-back confirms it.
  Future<Duration?> resume(
    http.Client client,
    Duration target,
    bool Function() active,
  ) async {
    final timer = Stopwatch()..start();
    Duration? lastCommand;
    var unit = 'REL_TIME';
    var attempts = 0;
    while (active() && timer.elapsed < const Duration(seconds: 18)) {
      final reading = await read(client);
      if (_replaced || !active()) return null;
      final pos = reading.position;
      final ready =
          reading.state == 'PLAYING' ||
          reading.state == 'PAUSED_PLAYBACK' ||
          (reading.state == null && pos != null && pos > Duration.zero);
      if (ready) {
        if (pos != null && (pos - target).abs() <= const Duration(seconds: 2)) {
          return pos;
        }
        if (lastCommand == null ||
            timer.elapsed - lastCommand >= const Duration(seconds: 3)) {
          if (attempts >= 3) return null;
          if (attempts >= 2) unit = 'ABS_TIME';
          try {
            await renderer.action(client, 'Seek', {
              'Unit': unit,
              'Target': dlnaTime(target),
            });
          } on DlnaActionError catch (error) {
            if (error.upnpCode == 710 && unit == 'REL_TIME') {
              unit = 'ABS_TIME';
            } else if (error.upnpCode != 701) {
              rethrow;
            }
          }
          attempts++;
          lastCommand = timer.elapsed;
        }
      }
      if (active()) {
        await Future<void>.delayed(const Duration(milliseconds: 450));
      }
    }
    return null;
  }
}
