import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/pagination.dart';
import 'package:jellume/player/danmaku.dart';
import 'package:jellume/sync/server_sync.dart';

const server = Server(
  id: 'local',
  name: 'Fixture',
  address: 'https://fixture.invalid/proxy/emby',
  protocol: 'emby',
  userId: 'u',
  userName: 'fixture',
  token: 'synthetic',
  deviceId: 'device',
);
void main() {
  test('refresh supersedes an in-flight append and pause publishes idle', () async {
    final requests = <int>[];
    final latePage = Completer<MediaPage>();
    final item = MediaItem({'Id':'1'});
    final pager = MediaPager((offset,scope) async {
      requests.add(offset);
      if (offset == 1) return latePage.future;
      return MediaPage([item],3);
    });
    addTearDown(pager.dispose);
    await pager.load();
    final append = pager.load();
    await pager.load(refresh:true);
    expect(requests,[0,1,0]);
    latePage.complete(MediaPage([MediaItem({'Id':'old'})],3));
    await append;
    expect(pager.items,[item]);
    final events = <bool>[];
    pager.addListener(() => events.add(pager.loading));
    final next = pager.load();
    pager.pause();
    expect(events,[true,false]);
    await next;
  });

  test('declaration-like comment text survives JSON and XML CDATA', () {
    expect(parseDanmaku('[{"p":"1,1,1","m":"<!DOCTYPE example>"}]').single.text,'<!DOCTYPE example>');
    expect(parseDanmaku('<i><d p="1,1,24,1"><![CDATA[<!ENTITY example>]]></d></i>').single.text,'<!ENTITY example>');
  });

  test(
    'WebDAV performs conditional round trips, rejects stale writes and cancels slow reads',
    () async {
      final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final pending = Completer<void>();
      String? stored;
      var revision = 0, puts = 0;
      fixture.listen((req) async {
        expect(
          req.headers.value('authorization'),
          'Basic ${base64Encode(utf8.encode('fixture:fixture'))}',
        );
        if (req.uri.path == '/slow') {
          if (!pending.isCompleted) pending.complete();
          return;
        }
        if (req.method == 'PUT') {
          puts++;
          final body = await utf8.decoder.bind(req).join();
          final valid = stored == null
              ? req.headers.value('if-none-match') == '*'
              : req.headers.value('if-match') == '"$revision"';
          if (valid) {
            stored = body;
            revision++;
            req.response.statusCode = 204;
          } else {
            req.response.statusCode = 412;
          }
        } else if (stored == null) {
          req.response.statusCode = 404;
        } else {
          req.response.headers.set('etag', '"$revision"');
          req.response.write(stored);
        }
        await req.response.close();
      });
      final dav = WebDav();
      final uri = syncAddress('http://127.0.0.1:${fixture.port}/directory');
      addTearDown(() async {
        dav.close();
        await fixture.close(force: true);
      });
      expect((await dav.read(uri, 'fixture', 'fixture')).body, isNull);
      await dav.write(uri, 'fixture', 'fixture', 'encrypted-one', create: true);
      final first = await dav.read(uri, 'fixture', 'fixture');
      expect(first, (body: 'encrypted-one', etag: '"1"'));
      await dav.write(
        uri,
        'fixture',
        'fixture',
        'encrypted-two',
        etag: first.etag,
        create: false,
      );
      await expectLater(
        dav.write(
          uri,
          'fixture',
          'fixture',
          'stale',
          etag: first.etag,
          create: false,
        ),
        throwsFormatException,
      );
      await expectLater(
        dav.write(
          uri,
          'fixture',
          'fixture',
          'unsafe',
          etag: 'W/"2"',
          create: false,
        ),
        throwsFormatException,
      );
      expect(puts, 3);
      expect((await dav.read(uri, 'fixture', 'fixture')).body, 'encrypted-two');
      final slow = dav.read(uri.replace(path: '/slow'), 'fixture', 'fixture');
      final cancelled = expectLater(slow, throwsA(anything));
      await pending.future;
      dav.close();
      await cancelled;
    },
  );
  test('logo uses the item image before an inherited logo', () {
    final api = MediaApi(server);
    addTearDown(api.close);
    final inherited = {
      'Id': 'episode',
      'ParentLogoItemId': 'series',
      'ParentLogoImageTag': 'series-tag',
    };
    final own = MediaItem({
      ...inherited,
      'ImageTags': {'Logo': 'own'},
    });
    expect(
      api.artwork(own, 'Logo'),
      api.image('episode', 'Logo', tag: 'own'),
    );
    expect(
      api.artwork(MediaItem(inherited), 'Logo'),
      api.image('series', 'Logo', tag: 'series-tag'),
    );
    expect(api.artwork(MediaItem({'Id': 'movie'}), 'Logo'), isNull);
  });

  test('landscape episode artwork prefers episode still over series backdrop', () {
    final api = MediaApi(server);
    addTearDown(api.close);
    final baseEpisode = {
      'Id': 'episode-1',
      'Type': 'Episode',
      'SeriesId': 'series-1',
      'ParentBackdropItemId': 'series-1',
      'SeriesPrimaryImageTag': 'series-poster',
    };
    expect(
      api.artwork(
        MediaItem({
          ...baseEpisode,
          'ImageTags': {'Thumb': 'ep-thumb', 'Primary': 'ep-still'},
        }),
        'Thumb',
      ),
      api.image('episode-1', 'Thumb', tag: 'ep-thumb'),
    );
    expect(
      api.artwork(
        MediaItem({
          ...baseEpisode,
          'ImageTags': {'Primary': 'ep-still'},
        }),
        'Thumb',
      ),
      api.image('episode-1', 'Primary', tag: 'ep-still'),
    );
    expect(
      api.artwork(MediaItem(baseEpisode), 'Thumb'),
      api.image('series-1', 'Backdrop', index: 0),
    );
    expect(
      api.artwork(
        MediaItem({
          'Id': 'episode-1',
          'Type': 'Episode',
          'SeriesId': 'series-1',
          'SeriesPrimaryImageTag': 'series-poster',
        }),
        'Thumb',
      ),
      api.image('series-1', 'Primary', tag: 'series-poster'),
    );
    expect(
      api.artwork(
        MediaItem({
          'Id': 'movie-1',
          'Type': 'Movie',
          'ImageTags': {'Primary': 'movie-poster'},
          'BackdropImageTags': ['movie-backdrop'],
        }),
        'Thumb',
      ),
      api.image('movie-1', 'Backdrop', tag: 'movie-backdrop', index: 0),
    );
  });

  test(
    'proxy prefixes, advertised aliases and external credential isolation',
    () {
      final api = MediaApi(server);
      expect(
        api.resolveMedia('/emby/Videos/1/stream?custom=a').path,
        '/proxy/emby/Videos/1/stream',
      );
      expect(
        api.resolveMedia('/proxy/emby/Videos/1/stream').path,
        '/proxy/emby/Videos/1/stream',
      );
      expect(api.resolveMedia('//cdn.invalid/video?auth=own').queryParameters, {
        'auth': 'own',
      });
      expect(
        api
            .resolveMedia('https://cdn.invalid/video?api_key=external')
            .queryParameters['api_key'],
        'external',
      );
      expect(
        api
            .resolveMedia('/Videos/1?X-Emby-Token=existing')
            .queryParameters
            .containsKey('api_key'),
        false,
      );
      expect(
        normalizeAddress(
          'https://fixture.invalid/proxy',
          newProtocol: 'emby',
        ).path,
        '/proxy/emby',
      );
      expect(
        normalizeAddress(
          'https://fixture.invalid/proxy/emby',
          newProtocol: 'emby',
        ).path,
        '/proxy/emby',
      );
    },
  );
  test(
    'HTTP authentication, POST payload, redirects and active cancellation',
    () async {
      final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var leaked = false;
      other.listen((req) {
        leaked = true;
        req.response.close();
      });
      final seen = <String, String>{};
      final pending = Completer<void>();
      fixture.listen((req) async {
        if (req.uri.path.endsWith('login')) {
          seen['auth'] = req.headers.value('x-emby-authorization') ?? '';
          seen['ua'] = req.headers.value('user-agent') ?? '';
          seen['body'] = await utf8.decoder.bind(req).join();
          req.response.write('{"ok":true}');
          await req.response.close();
        } else if (req.uri.path.endsWith('redirect')) {
          req.response.statusCode = 302;
          req.response.headers.set(
            'location',
            'http://127.0.0.1:${other.port}/leak',
          );
          await req.response.close();
        } else {
          if (!pending.isCompleted) pending.complete();
        }
      });
      final local = Server.fromJson({
        ...server.toJson(),
        'address': 'http://127.0.0.1:${fixture.port}/proxy',
      });
      final api = MediaApi(local);
      await api.post('login', body: {'Username': 'fixture', 'Pw': 'fixture'});
      expect(seen['auth'], startsWith('MediaBrowser '));
      expect(seen['ua'], ClientIdentity.defaultUserAgent);
      expect(jsonDecode(seen['body']!)['Pw'], 'fixture');
      await expectLater(api.get('redirect'), throwsA(isA<ApiException>()));
      expect(leaked, false);
      final scope = RequestScope();
      final job = api.get('slow', scope: scope);
      final assertion = expectLater(job, throwsA(isA<Cancelled>()));
      await pending.future;
      scope.cancel();
      await assertion;
      await fixture.close(force: true);
      await other.close(force: true);
    },
  );
  test(
    'pager advances wire offset and ignores cancelled late results',
    () async {
      final offsets = <int>[];
      final late = Completer<MediaPage>();
      final pager = MediaPager((offset, scope) async {
        offsets.add(offset);
        if (offset == 2) return late.future;
        return MediaPage([
          MediaItem({'Id': 'a'}),
          MediaItem({'Id': 'a'}),
        ], 4);
      });
      await pager.load();
      expect(pager.items.length, 1);
      expect(pager.offset, 2);
      final job = pager.load();
      pager.cancel();
      late.complete(
        MediaPage([
          MediaItem({'Id': 'late'}),
        ], 4),
      );
      await job;
      expect(pager.items.single.id, 'a');
      expect(offsets, [0, 2]);
      pager.dispose();
    },
  );
  test(
    'XML and JSON parsing reject executable declarations and skip advanced modes',
    () {
      final parsed = parseDanmaku(
        '<i><d p="1,1,24,16711680">hello &amp; world</d><d p="2,7,24,0">code</d><d p="3,6,24,255">reverse</d></i>',
      );
      expect(parsed.length, 2);
      expect(parsed.first.text, 'hello & world');
      expect(parsed.first.color, 0xff0000);
      expect(
        parseDanmaku(
          '{"comments":[{"p":"1,1,255,123","m":"blue"}]}',
        ).single.color,
        255,
      );
      expect(
        () => parseDanmaku(
          '<!DOCTYPE i [<!ENTITY x SYSTEM "file:///etc/passwd">]><i/>',
        ),
        throwsFormatException,
      );
    },
  );
  test('bare endpoints use HTTPS and preserve ports and proxy paths', () {
    expect(
      normalizeAddress('media.invalid:8096/proxy/web/', stripWebPath: true),
      Uri.parse('https://media.invalid:8096/proxy'),
    );
    expect(() => normalizeAddress('HTTP://media.invalid'), throwsFormatException);
    expect(syncAddress('192.168.1.10/dav').scheme, 'https');
    expect(syncAddress('dav.invalid/web').scheme, 'https');
    expect(
      validateServers([{...server.toJson(), 'address': 'media.invalid/proxy'}])
          .single.address,
      'https://media.invalid/proxy',
    );
  });

  test('WebDAV accepts HTTP only on private and loopback IPs', () {
    final values =
        jsonDecode(
              File(
                'test/support/webdav-addresses.json',
              ).readAsStringSync(),
            )
            as Map;
    for (final address in values['allowed'] as List) {
      expect(() => syncAddress(address), returnsNormally, reason: address);
    }
    for (final address in values['denied'] as List) {
      expect(
        () => syncAddress(address),
        throwsFormatException,
        reason: address,
      );
    }
  });
  test(
    'sync AES-GCM interoperates with Node WebCrypto and validates import atomically',
    () async {
      const passphrase = 'synthetic-test-passphrase';
      final customSettings = {
        ...defaultAppSettings,
        'themeMode': 'dark',
        'language': 'en',
        'accentColor': 0xff0a84ff,
        'playerCacheSizeMB': 512,
        'danmakuEnabled': true,
        'danmakuApiUrl': 'https://danmaku.example.invalid/api',
        'danmakuOffset': -12.5,
      };
      final encrypted = await encryptSnapshot(
        [server],
        passphrase,
        settings: customSettings,
      );
      final result = await Process.run('node', [
        '-e',
        r'''
const c=require('node:crypto');const j=JSON.parse(process.argv[1]);const ciphertext=Buffer.from(j.ciphertext,'base64');const k=c.pbkdf2Sync(process.argv[2],Buffer.from(j.salt,'base64'),600000,32,'sha256');const d=c.createDecipheriv('aes-256-gcm',k,Buffer.from(j.iv,'base64'));d.setAAD(Buffer.from('myjellyfinclient-servers:1'));d.setAuthTag(ciphertext.subarray(-16));console.log(Buffer.concat([d.update(ciphertext.subarray(0,-16)),d.final()]).toString());
''',
        encrypted,
        passphrase,
      ]);
      expect(result.exitCode, 0);
      final nodePayload = jsonDecode(result.stdout as String) as Map;
      expect((nodePayload['servers'] as List).single['deviceId'], 'device');
      expect((nodePayload['settings'] as Map)['themeMode'], 'dark');
      expect((nodePayload['settings'] as Map)['playerCacheSizeMB'], 512);
      final decrypted = await decryptSnapshot(encrypted, passphrase);
      expect(decrypted.servers.single.token, 'synthetic');
      expect(decrypted.settings, customSettings);
      await expectLater(
        decryptSnapshot(encrypted, 'wrong-passphrase'),
        throwsFormatException,
      );
      expect(
        () => validateServers([server.toJson(), server.toJson()]),
        throwsFormatException,
      );
      final imported = Server.fromJson({...server.toJson(), 'id': 'remote'});
      final plan = planImport([server], [imported]);
      expect(plan.updated, 1);
      expect(plan.servers.single.id, 'local');
      // Deterministic reverse vector: Node encrypts the desktop envelope, then
      // Dart restores it without losing legacy optional whitelist fields.
      final legacy = {...server.toJson(), 'clientName': 'Legacy Client'}
        ..remove('userName');
      final nodeEncrypted = await Process.run('node', [
        '-e',
        r'''
const c=require('node:crypto');const salt=Buffer.from(Array.from({length:16},(_,i)=>i));const iv=Buffer.from(Array.from({length:12},(_,i)=>i+16));const key=c.pbkdf2Sync(process.argv[2],salt,600000,32,'sha256');const enc=c.createCipheriv('aes-256-gcm',key,iv);enc.setAAD(Buffer.from('myjellyfinclient-servers:1'));const payload=JSON.stringify({format:'myjellyfinclient-servers',version:1,servers:[JSON.parse(process.argv[1])]});const ciphertext=Buffer.concat([enc.update(payload),enc.final(),enc.getAuthTag()]);console.log(JSON.stringify({format:'myjellyfinclient-servers',version:1,algorithm:'PBKDF2-SHA256/AES-256-GCM',iterations:600000,salt:salt.toString('base64'),iv:iv.toString('base64'),ciphertext:ciphertext.toString('base64')}));
''',
        jsonEncode(legacy),
        passphrase,
      ]);
      expect(nodeEncrypted.exitCode, 0);
      final legacyRestored = await decryptSnapshot(
        nodeEncrypted.stdout as String,
        passphrase,
      );
      expect(legacyRestored.settings, isNull);
      final restored = legacyRestored.servers.single;
      expect(restored.clientName, 'Legacy Client');
      expect(restored.userName, '');
      expect(
        validateServers([restored.toJson()]).single.clientName,
        'Legacy Client',
      );
      expect(
        planImport([server], [restored]).servers.single.clientName,
        'Legacy Client',
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'chainedPages paginates phases in order across boundaries, retries and refreshes',
    () async {
      final phase0 = List.generate(
        5,
        (i) => MediaItem({'Id': 'm-$i', 'Type': 'Movie'}),
      );
      final phase1 = List.generate(
        6,
        (i) => MediaItem({'Id': 'e-$i', 'Type': 'Episode'}),
      );
      final requests = <(int phase, int offset, int limit)>[];
      var failFirstPhase1 = true;

      final pager = MediaPager(
        chainedPages([
          (offset, limit, scope) async {
            requests.add((0, offset, limit));
            return MediaPage(
              phase0.skip(offset).take(limit).toList(),
              phase0.length,
            );
          },
          (offset, limit, scope) async {
            requests.add((1, offset, limit));
            if (failFirstPhase1) {
              failFirstPhase1 = false;
              throw StateError('transient');
            }
            return MediaPage(
              phase1.skip(offset).take(limit).toList(),
              phase1.length,
            );
          },
        ], batchSize: 4),
        batchSize: 4,
      );
      addTearDown(pager.dispose);

      await pager.load();
      expect(pager.items.map((i) => i.id).toList(), [
        'm-0',
        'm-1',
        'm-2',
        'm-3',
      ]);
      expect(pager.complete, isFalse);
      expect(requests, [(0, 0, 4)]);

      // Boundary page fails during phase 1; phase state must stay rolled back so
      // retrying starts from the same phase-0 offset without losing items.
      await pager.load();
      expect(pager.error, isA<StateError>());
      expect(pager.items, hasLength(4));
      expect(requests, [(0, 0, 4), (0, 4, 4), (1, 0, 3)]);

      await pager.load();
      expect(pager.error, isNull);
      expect(pager.items.map((i) => i.id).toList(), [
        'm-0',
        'm-1',
        'm-2',
        'm-3',
        'm-4',
        'e-0',
        'e-1',
        'e-2',
      ]);
      expect(pager.total, 11);
      expect(pager.complete, isFalse);

      await pager.load();
      expect(pager.items.map((i) => i.id).toList(), [
        'm-0',
        'm-1',
        'm-2',
        'm-3',
        'm-4',
        'e-0',
        'e-1',
        'e-2',
        'e-3',
        'e-4',
        'e-5',
      ]);
      expect(pager.total, 11);
      expect(pager.complete, isTrue);
      expect(requests.last, (1, 3, 4));

      // Refresh resets phase boundaries cleanly.
      await pager.load(refresh: true);
      expect(pager.items.map((i) => i.id).toList(), [
        'm-0',
        'm-1',
        'm-2',
        'm-3',
      ]);
      expect(pager.complete, isFalse);
      expect(requests.last, (0, 0, 4));
    },
  );

  test(
    'chainedPages handles exact batch boundary on phase 0 and empty phases',
    () async {
      final phase0 = List.generate(
        4,
        (i) => MediaItem({'Id': 'm-$i', 'Type': 'Movie'}),
      );
      final requests = <(int phase, int offset, int limit)>[];
      final pager = MediaPager(
        chainedPages([
          (offset, limit, scope) async {
            requests.add((0, offset, limit));
            return MediaPage(
              phase0.skip(offset).take(limit).toList(),
              phase0.length,
            );
          },
          (offset, limit, scope) async {
            requests.add((1, offset, limit));
            return MediaPage([], 0);
          },
        ], batchSize: 4),
        batchSize: 4,
      );
      addTearDown(pager.dispose);

      // Phase 0 fills the exact batch size; phase 1 is deferred until next page.
      await pager.load();
      expect(pager.items, hasLength(4));
      expect(pager.complete, isFalse);
      expect(requests, [(0, 0, 4)]);

      await pager.load();
      expect(pager.items, hasLength(4));
      expect(pager.total, 4);
      expect(pager.complete, isTrue);
      expect(requests, [(0, 0, 4), (1, 0, 4)]);
    },
  );
}
