import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/models.dart';
import 'trakt_api.dart';
import 'trakt_progress.dart';

/// Retries carry the original viewing time, even across a process restart.
/// No access token, server address, playback URL or title goes into preferences.
class TraktEvent {
  final TraktMedia media;
  final String action;
  final WatchPoint point;
  final String? serverItemId;
  TraktEvent(this.media, this.action, this.point, {String? itemId})
    : serverItemId =
          itemId != null && RegExp(r'^[a-zA-Z0-9_-]{1,80}$').hasMatch(itemId)
          ? itemId
          : null;
  DateTime get observed => point.at!;
  bool get addsHistory => action == 'stop' && point.percent >= 80;

  // A completed playback is reported at 100% to Trakt. The media server
  // represents it as a watched item with a zero resume position.
  WatchPoint get localPoint => action == 'stop' && point.percent == 100
      ? WatchPoint(
          percent: 0,
          watched: true,
          at: observed,
          lastWatched: observed,
          plays: point.plays + 1,
          runtimeMs: point.runtimeMs,
        )
      : point;

  Json encode() => {
    'type': media.type,
    'ids': media.ids,
    'action': action,
    'serverItemId': ?serverItemId,
    'point': point.encode(),
  };
  static TraktEvent? decode(Json data) {
    final media = TraktMedia.parse(string(data['type']), data['ids']);
    final action = string(data['action']);
    final point = WatchPoint.decode(object(data['point']));
    if (media == null ||
        !const {'pause', 'stop'}.contains(action) ||
        point.at == null ||
        point.percent < 1 ||
        point.runtimeMs <= 0) {
      return null;
    }
    return TraktEvent(
      media,
      action,
      point,
      itemId: string(data['serverItemId']),
    );
  }
}

class TraktStore {
  static const prefix = 'trakt.profile.v1.';
  final SharedPreferences _prefs;
  final String _key;
  bool enabled = false, record = true, resume = true;
  final snapshots = <String, TraktSnapshot>{};
  final pending = <String, TraktEvent>{};
  final manual = <String, DateTime>{};
  Future<void> _writes = Future.value();

  static String _digest(List<String> parts) => base64Url.encode(
    const DartSha256().hashSync(utf8.encode(jsonEncode(parts))).bytes,
  );

  TraktStore(this._prefs, TraktAccount account, Server server)
    : _key =
          prefix +
          _digest([
            account.clientId,
            account.uuid,
            server.id,
            server.protocol,
            server.address,
            server.remoteServerId,
            server.userId,
          ]) {
    final settings = _read(_key);
    enabled = settings['enabled'] == true;
    record = settings['record'] != false;
    resume = settings['resume'] != false;
    final data = _read('$_key.data');
    for (final entry in object(data['base']).entries) {
      try {
        snapshots[entry.key] = TraktSnapshot.decode(object(entry.value));
      } catch (_) {
        // Bad local state cannot justify overwriting a remote position.
      }
    }
    for (final entry in object(data['manual']).entries) {
      final at = traktDate(entry.value);
      if (at != null) manual[entry.key] = at;
    }
    for (final raw in objects(data['pending'])) {
      final event = TraktEvent.decode(raw);
      if (event != null) pending[event.media.keys.first] = event;
    }
  }

  Json _read(String key) {
    try {
      final raw = _prefs.getString(key);
      return raw == null ? {} : object(jsonDecode(raw));
    } catch (_) {
      return {};
    }
  }

  Future<void> configure({bool? enabled, bool? record, bool? resume}) async {
    final next = {
      'enabled': enabled ?? this.enabled,
      'record': record ?? this.record,
      'resume': resume ?? this.resume,
    };
    try {
      if (!await _prefs.setString(_key, jsonEncode(next))) {
        throw TraktFailure.storage;
      }
    } catch (_) {
      await _prefs.reload();
      throw TraktFailure.storage;
    }
    this.enabled = next['enabled']!;
    this.record = next['record']!;
    this.resume = next['resume']!;
    if (!this.record || !this.enabled) {
      pending.clear();
      await save();
    }
  }

  void acknowledge(String key, TraktSnapshot snapshot) {
    snapshots.remove(key);
    snapshots[key] = snapshot;
    if (snapshots.length > 512) snapshots.remove(snapshots.keys.first);
  }

  void enqueue(TraktEvent event) {
    final key = event.media.keys.first;
    pending.remove(key);
    pending[key] = event;
    if (pending.length > 64) pending.remove(pending.keys.first);
  }

  Future<void> save() {
    final encoded = jsonEncode({
      'base': snapshots.map(
        (key, snapshot) => MapEntry(key, snapshot.encode()),
      ),
      'manual': manual.map(
        (key, date) => MapEntry(key, date.toUtc().toIso8601String()),
      ),
      'pending': pending.values.map((event) => event.encode()).toList(),
    });
    final result = _writes.then((_) async {
      if (!await _prefs.setString('$_key.data', encoded)) {
        throw TraktFailure.storage;
      }
    });
    _writes = result.catchError((Object _) {});
    return result;
  }

  Future<void> get flushed => _writes;

  static Future<void> clear(SharedPreferences preferences) async {
    for (final key in preferences.getKeys().where(
      (k) => k.startsWith(prefix),
    )) {
      if (!await preferences.remove(key)) throw TraktFailure.storage;
    }
  }
}
