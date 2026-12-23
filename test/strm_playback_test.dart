import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/playback_quality.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/strm_playback.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _auto = StrmPlaybackMode.auto;
const _direct = StrmPlaybackMode.directOnly;
const _server = StrmPlaybackMode.serverOnly;
const _address = 'https://media.example.org/reverse/emby';
const _remote = {
  'Id': 'version',
  'Protocol': 'Http',
  'IsRemote': true,
  'SupportsDirectPlay': true,
  'Container': 'mp4',
  'Path': 'https://source.example.org/play/42?sig=a%2Fb+c&sig=z',
};

Server _connection(
  String id, {
  String protocol = 'emby',
  String address = _address,
}) => Server.fromJson({
  'id': id,
  'address': address,
  'userId': 'viewer',
  'token': 'login-value',
  'deviceId': 'tv-device',
  'protocol': protocol,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final a = _connection('first');
  final b = _connection('second');
  final jellyfin = _connection('other', protocol: 'jellyfin');
  final api = MediaApi(a);

  test('only selected remote Emby originals can provide direct links', () {
    final plan = StrmPlayback.select(api, _remote, _auto)!;
    expect(plan.direct.toString(), _remote['Path']);
    expect(plan.userAgent, api.userAgent);
    expect(StrmPlayback.select(MediaApi(jellyfin), _remote, _direct), isNull);
    expect(StrmPlayback.select(api, _remote, _server)!.direct, isNull);
    expect(
      StrmPlayback.select(api, {
        'Id': 'local',
        'Path': '/library/movie.mkv',
        'Protocol': 'File',
        'DirectStreamUrl': _remote['Path'],
        'TranscodingUrl': _remote['Path'],
      }, _direct),
      isNull,
    );
    for (final marker in ['RequiresOpening', 'IsInfiniteStream']) {
      expect(
        StrmPlayback.select(api, {..._remote, marker: true}, _auto),
        isNull,
      );
    }
    for (final variant in [
      {..._remote, 'Container': 'strm'},
      {..._remote}..remove('IsRemote'),
      {..._remote}..remove('Protocol'),
    ]) {
      expect(StrmPlayback.select(api, variant, _auto)!.direct, plan.direct);
    }
    for (final change in <Json>[
      {'Path': '/library/file.strm'},
      {'Path': ''},
      {'Id': ''},
      {'IsRemote': false},
      {'Protocol': 'File'},
      {'SupportsDirectPlay': false},
      {'SupportsDirectPlay': null},
      {'Container': 'm3u8'},
      {'Path': 'https://cdn.example.org/master.m3u8?s=test'},
      {'Path': 'https://cdn.example.org/playlist.mpd'},
      {'Path': 'smb://nas/library/title'},
      {
        'RequiredHttpHeaders': {'Cookie': 'secret'},
      },
      {
        'RequiredHttpHeaders': {'Authorization': 'secret'},
      },
      {
        'RequiredHttpHeaders': {'User-Agent': 'agent\r\nInjected: yes'},
      },
      {
        'RequiredHttpHeaders': {'User-Agent': 'login-value'},
      },
      {
        'RequiredHttpHeaders': ['bad'],
      },
    ]) {
      expect(
        StrmPlayback.select(api, {..._remote, ...change}, _auto)!.direct,
        isNull,
        reason: change.keys.join(','),
      );
    }
    expect(
      StrmPlayback.select(
        api,
        {'Id': 'version'},
        _direct,
        knownStrm: true,
      )!.unavailable,
      StrmFailure.unavailable,
    );
    expect(
      () => originalPlaybackUri(api, 'item', {
        ..._remote,
        'SupportsDirectPlay': false,
      }, 'session'),
      throwsFormatException,
    );
    expect(
      StrmPlayback.select(api, {
        ..._remote,
        'RequiredHttpHeaders': {'user-AGENT': 'Fixed/3'},
      }, _auto)!.userAgent,
      'Fixed/3',
    );
  });

  test('checks every destination and keeps raw query signatures', () {
    final start = StrmPlayback.target(api, _remote['Path'] as String);
    expect(
      StrmPlayback.target(
        api,
        '../cdn?sig=a%2Fb+c&api_key=login-value&sig=z',
        from: start,
      ).query,
      'sig=a%2Fb+c&sig=z',
    );
    expect(
      StrmPlayback.target(api, '$_address/asset?Token=login%2Dvalue&k=v').query,
      'k=v',
    );
    expect(
      StrmPlayback.target(
        api,
        'http://cdn.example.org:8080/d/item.mp4?f=%C8%CB&api_key=login-value&k=v',
      ).query,
      'f=%C8%CB&k=v',
    );
    expect(
      StrmPlayback.target(
        api,
        'http://cdn.example.org/media?sig=1',
        from: start,
      ).scheme,
      'http',
    );
    for (final raw in [
      'https://name:pw@source.example.org/file',
      'https://@source.example.org/file',
      'https://%31%32%37.0.0.1/file',
      'https://localhost:8443/file',
      'https://internal.local/file',
      'https://0.0.0.0/file',
      'https://127.0.0.1/file',
      'https://169.254.169.254/metadata',
      'https://[::1]/file',
      'https://[fe80::2]/file',
      'https://[::ffff:7f00:1]/file',
      'https://[fd00::1]/file',
      'https://192.168.1.9/file',
      'https://10.0.0.1/file',
      'http://198.18.0.2/file',
      'https://198.18.0.2/file',
      'https://100.64.0.1/file',
      'https://223.1.1.1:0/file',
      'https://2130706433/file',
      'https://metadata.google.internal/file',
      'https://cdn.example.org\\@internal/file',
      'file:///library/a',
      'data:text/html,test',
    ]) {
      expect(
        () => StrmPlayback.target(api, raw),
        throwsFormatException,
        reason: raw,
      );
      expect(
        () => StrmPlayback.target(api, raw, from: start),
        throwsFormatException,
        reason: raw,
      );
    }
    final lan = MediaApi(
      _connection('lan', address: 'http://192.168.3.7/emby'),
    );
    expect(
      StrmPlayback.target(lan, 'http://192.168.3.7:8000/video').port,
      8000,
    );
    expect(
      () => StrmPlayback.target(lan, 'http://192.168.3.8/video'),
      throwsFormatException,
    );
    expect(
      () => StrmPlayback.target(lan, 'http://192.168.3.7/video', from: start),
      throwsFormatException,
    );
    expect(
      StrmPlayback.allowedAddress(api.base, start, InternetAddress('10.1.1.1')),
      isFalse,
    );
    expect(
      StrmPlayback.allowedAddress(
        api.base,
        start,
        InternetAddress('10.1.1.1'),
        resolved: true,
      ),
      isFalse,
    );
    expect(
      StrmPlayback.allowedAddress(
        api.base,
        Uri.parse('https://media.example.org:8080/video'),
        InternetAddress('192.168.1.10'),
        resolved: true,
      ),
      isTrue,
    );
    expect(
      StrmPlayback.allowedAddress(
        api.base,
        start,
        InternetAddress('198.18.0.2'),
      ),
      isFalse,
    );
    expect(
      StrmPlayback.allowedAddress(
        api.base,
        Uri.parse('http://198.18.0.2/video'),
        InternetAddress('198.18.0.2'),
        resolved: true,
      ),
      isFalse,
    );
    expect(
      StrmPlayback.allowedAddress(
        api.base,
        start,
        InternetAddress('198.18.0.2'),
        resolved: true,
      ),
      isTrue,
    );
    expect(
      StrmPlayback.allowedAddress(
        api.base,
        start,
        InternetAddress('2001:db8::1'),
        resolved: true,
      ),
      isTrue,
    );
    expect(
      StrmPlayback.allowedAddress(
        api.base,
        start,
        InternetAddress('203.0.113.42'),
      ),
      isTrue,
    );
  });

  test(
    'modes survive restart, reorder and sync but not removal or reset',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      addTearDown(app.dispose);
      await app.saveServers([a, b, jellyfin]);
      expect(app.strmPlaybackMode(a), _auto);
      await Future.wait([
        app.setStrmPlaybackMode(a, _server),
        app.setStrmPlaybackMode(b, _direct),
        app.setStrmPlaybackMode(jellyfin, _direct),
      ]);
      await app.select(b);
      await app.saveServers([b, a, jellyfin]);
      expect(app.strmPlaybackMode(a), _server);
      expect(app.strmPlaybackMode(b), _direct);
      expect(app.strmPlaybackMode(jellyfin), _auto);
      expect(prefs.getString('settings'), isNot(contains(a.token)));
      expect(prefs.getString('settings'), isNot(contains(a.address)));
      expect(
        jsonEncode(exportSettings(app.settings)),
        isNot(contains('directOnly')),
      );
      final restored = AppState(prefs);
      addTearDown(restored.dispose);
      await restored.load();
      final saved = restored.servers;
      expect(restored.strmPlaybackMode(saved[0]), _direct);
      expect(restored.strmPlaybackMode(saved[1]), _server);
      await restored.restoreBackup(
        saved,
        nextSettings: {
          'embyStrmPlayback': {'first': 'directOnly'},
        },
      );
      expect(restored.strmPlaybackMode(saved[1]), _server);
      await restored.saveServers([saved[0]]);
      await restored.setStrmPlaybackMode(saved[1], _direct);
      await restored.saveServers(saved);
      expect(restored.strmPlaybackMode(saved[1]), _auto);
      expect(restored.strmPlaybackMode(saved[0]), _direct);
      await restored.setStrmPlaybackMode(saved[0], _auto);
      expect(restored.settings.containsKey('embyStrmPlayback'), isFalse);
      await restored.setStrmPlaybackMode(saved[1], _direct);
      await restored.resetSettings();
      expect(restored.strmPlaybackMode(saved[1]), _auto);
    },
  );
}
