import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/subtitles.dart';
import 'package:jellume/player/native_subtitle.dart';
import 'package:media_kit/media_kit.dart' show PlayerState, SubtitleTrack;
import 'support/fixture_api.dart';

void main() {
  test(
    'paused frame refresh covers embedded SubRip and bitmap switches',
    () async {
      const paused = PlayerState(
        position: Duration(seconds: 5),
        duration: Duration(seconds: 90),
      );
      const text = SubtitleTrack('2', 'English', 'eng', codec: 'subrip');
      final properties = {
        'current-tracks/sub/codec': 'hdmv_pgs_subtitle',
        'seekable': 'yes',
        'seeking': 'no',
      };
      final visibility = NativeSubtitleVisibility(
        readProperty: (name) async => properties[name]!,
        writeProperty: (_, _) async {},
      );
      addTearDown(visibility.stop);
      expect(await visibility.needsPausedRefresh(paused, text), isFalse);
      await visibility.sync();
      expect(await visibility.needsPausedRefresh(paused, text), isTrue);
      properties['seekable'] = 'no';
      expect(await visibility.needsPausedRefresh(paused, text), isFalse);
      properties['seekable'] = 'yes';
      properties['seeking'] = 'yes';
      expect(await visibility.needsPausedRefresh(paused, text), isFalse);
      properties['seeking'] = 'no';
      for (final state in [
        paused.copyWith(playing: true),
        paused.copyWith(completed: true),
        paused.copyWith(buffering: true),
        paused.copyWith(position: Duration.zero),
        paused.copyWith(duration: Duration.zero),
        paused.copyWith(position: paused.duration),
      ]) {
        expect(await visibility.needsPausedRefresh(state, text), isFalse);
      }
      for (final next in [
        SubtitleTrack.no(),
        SubtitleTrack.auto(),
        const SubtitleTrack('3', null, null, codec: 'hdmv_pgs_subtitle'),
        const SubtitleTrack('4', null, null, codec: 'subrip', uri: true),
        const SubtitleTrack('5', null, null, codec: 'subrip', data: true),
      ]) {
        expect(await visibility.needsPausedRefresh(paused, next), isFalse);
      }
      properties['current-tracks/sub/codec'] = 'subrip';
      await visibility.sync();
      const bitmap = SubtitleTrack('1', null, null, codec: 'hdmv_pgs_subtitle');
      expect(await visibility.needsPausedRefresh(paused, bitmap), isTrue);
      expect(await visibility.needsPausedRefresh(paused, text), isFalse);
      properties['current-tracks/sub/codec'] = '';
      expect(await visibility.needsPausedRefresh(paused, bitmap), isFalse);
    },
  );

  test('Jellyfin filesystem ASS delivery uses the subtitle stream endpoint', () {
    final api = MediaApi(fixtureServer);
    addTearDown(api.close);
    const share = r'\\fixture\media\Media\电影\Example.chi.ass';
    Uri track(String delivery, {String path = share}) => api.serverSubtitles(
      'movie',
      {
        'Id': 'version',
        'IsRemote': true,
        'MediaStreams': [
          {
            'Type': 'Subtitle',
            'Index': 4,
            'IsExternal': true,
            'Codec': 'ass',
            'Path': path,
            'DeliveryUrl': delivery,
          },
        ],
      },
    ).single.uri;
    for (final delivery in [
      share,
      '/media/Media/电影/Example.chi.ass',
      'file://fixture/media/Media/电影/Example.chi.ass',
      'smb://fixture/media/Media/电影/Example.chi.ass',
      r'D:\Movies\Example.chi.ass',
    ]) {
      expect(
        track(delivery).toString().split('?').first,
        'https://fixture.invalid/proxy/Videos/movie/version/Subtitles/4/0/Stream.ass',
      );
    }
    expect(track('/captions/Example.ass?sig=abc').query, 'sig=abc');
    expect(track('https://cdn.invalid/Example.ass').host, 'cdn.invalid');
    expect(track('//cdn.invalid/Example.ass').host, 'cdn.invalid');
  });

  test(
    'Jellyfin STRM sidecars use the original version path when available',
    () {
      final api = MediaApi(fixtureServer);
      addTearDown(api.close);
      const original = r'\\fixture\share\Movies\Example.2009.strm';
      final source = <String, dynamic>{
        'Id': 'movie',
        'Path': 'https://stream.invalid/play/123',
        'IsRemote': true,
        'MediaStreams': [
          for (final (index, path) in [
            (1, r'\\fixture\share\Movies\Example.2009.chi.srt'),
            (2, r'\\fixture\share\Movies\Other.srt'),
            (3, r'\\fixture\share\Other\Example.2009.srt'),
          ])
            {
              'Type': 'Subtitle',
              'Index': index,
              'IsExternal': true,
              'Codec': 'subrip',
              'Path': path,
            },
        ],
      };
      final tracks = api.serverSubtitles('movie', source);
      expect(tracks.map((t) => t.index), [1, 2, 3]);
      expect(
        tracks.first.uri.path,
        '/proxy/Videos/movie/movie/Subtitles/1/0/Stream.srt',
      );
      expect(api.serverSubtitles('movie', source, rule: 'none'), isEmpty);
      expect(
        api.serverSubtitles('movie', source, itemPath: original).single.index,
        1,
      );
      expect(
        api
            .serverSubtitles(
              'movie',
              source,
              itemPath: original,
              rule: 'sameFolder',
            )
            .map((t) => t.index),
        [1, 2],
      );
      expect(
        api.serverSubtitles('other', source, itemPath: original),
        hasLength(3),
      );
      source.remove('IsRemote');
      expect(api.serverSubtitles('movie', source), hasLength(3));
      source['Path'] = r'\\fixture\share\Movies\Example.2009.mkv';
      expect(api.serverSubtitles('movie', source).single.index, 1);
    },
  );

  test(
    'server subtitles retain delivery URLs and construct missing stream URLs',
    () {
      for (final protocol in ['jellyfin', 'emby']) {
        final api = MediaApi(
          Server.fromJson({
            ...fixtureServer.toJson(),
            'protocol': protocol,
            'address':
                'https://fixture.invalid/proxy${protocol == 'emby' ? '/emby' : ''}',
          }),
        );
        final source = {
          'Id': 'source/a',
          'MediaStreams': [
            {
              'Type': 'Subtitle',
              'Index': 2,
              'IsExternal': true,
              'Codec': 'subrip',
            },
            {
              'Type': 'Subtitle',
              'Index': 3,
              'IsExternal': true,
              'Codec': 'ass',
              'DeliveryUrl': '/Subtitles/3?format=ass',
            },
            {
              'Type': 'Subtitle',
              'Index': 4,
              'DeliveryUrl': 'https://cdn.invalid/sub.vtt?signature=synthetic',
            },
            {
              'Type': 'Subtitle',
              'Index': 5,
              'DeliveryMethod': 'External',
              'DeliveryUrl': '/captions/extract',
              'IsExternal': false,
              'Codec': 'srt',
            },
            {
              'Type': 'Subtitle',
              'Index': 6,
              'IsExternal': true,
              'Codec': 'pgssub',
            },
            {'Type': 'Subtitle', 'IsExternal': true, 'Codec': 'srt'},
          ],
        };
        final subs = api.serverSubtitles('item/a', source);
        expect(subs.map((s) => s.index), [2, 3, 4]);
        expect(
          subs.first.uri.toString().split('?').first,
          '${api.base}/Videos/item%2Fa/source%2Fa/Subtitles/2/0/Stream.srt',
        );
        expect(subs.map((s) => s.isExternal), [true, true, null]);
        final remux = api.serverSubtitles(
          'item/a',
          source,
          rule: 'none',
          includeEmbedded: true,
        );
        expect(remux.map((s) => s.index), [4, 5]);
        expect(remux.last.isExternal, false);
        expect(remux.last.uri.path, '${api.base.path}/captions/extract');
        expect(subs.first.preference, 'server:2');
        expect(subs[1].uri.path, '${api.base.path}/Subtitles/3');
        expect(subs[1].uri.queryParameters, {'format': 'ass'});
        expect(
          subs[2].uri.toString(),
          'https://cdn.invalid/sub.vtt?signature=synthetic',
        );
      }
    },
  );

  test(
    'external matching follows folder/name rules without rejecting missing paths',
    () {
      expect(matchesExternalSubtitleRule('', '', 'none'), false);
      expect(matchesExternalSubtitleRule('', '', 'sameFolderSameName'), true);
      expect(
        matchesExternalSubtitleRule(
          r'C:\Movies\Film.mkv',
          r'c:\movies\film.zh.ass',
          'sameFolderSameName',
        ),
        true,
      );
      expect(
        matchesExternalSubtitleRule(
          '/a/film.mkv',
          '/a/film2.srt',
          'sameFolderSameName',
        ),
        false,
      );
      expect(
        matchesExternalSubtitleRule(
          '/a/film.mkv',
          '/a/other.srt',
          'sameFolder',
        ),
        true,
      );
      expect(
        matchesExternalSubtitleRule('/a/film.mkv', '/b/film.srt', 'sameFolder'),
        false,
      );
    },
  );

  test(
    'subtitle HTTP authenticates only same origin, bounds responses, retries and cancels',
    () async {
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final external = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final observed = <HttpRequest>[], externalRequests = <HttpRequest>[];
      final content = utf8.encode('1\n00:00:00,000 --> 00:00:10,000\n合成字幕\n');
      final externalUri = Uri.parse(
        'http://127.0.0.1:${external.port}/sub.srt',
      );
      var mode = 'ok';
      var location = externalUri.toString();
      var arrived = Completer<void>();
      origin.listen((request) async {
        observed.add(request);
        if (mode == 'stall') {
          arrived.complete();
          return;
        }
        if (mode == 'redirect') {
          request.response.statusCode = 302;
          request.response.headers.set('location', location);
        } else if (mode == 'large') {
          request.response.add(List.filled(16 * 1024 * 1024 + 1, 0));
        } else if (mode == 'fail') {
          request.response.statusCode = 403;
        } else {
          request.response.add(content);
        }
        try {
          await request.response.close();
        } catch (_) {}
      });
      external.listen((request) async {
        externalRequests.add(request);
        if (request.uri.path == '/first') {
          await request.response.redirect(
            Uri.parse('sub.srt?echo=${fixtureServer.token}&sig=next'),
            status: 307,
          );
          return;
        }
        if (request.uri.path == '/slow') {
          arrived.complete();
          return;
        }
        request.response.add(content);
        await request.response.close();
      });
      try {
        final api = MediaApi(
          Server.fromJson({
            ...fixtureServer.toJson(),
            'address': 'http://127.0.0.1:${origin.port}/proxy',
          }),
        );
        final uri = api.resolveMedia('/Subtitles/2', authenticate: false);
        expect(await api.subtitleBytes(uri, RequestScope()), content);
        expect(observed.last.uri.path, '/proxy/Subtitles/2');
        expect(
          observed.last.headers.value('x-emby-token'),
          fixtureServer.token,
        );
        expect(
          observed.last.headers.value('authorization'),
          contains('MediaBrowser'),
        );
        expect(await api.subtitleBytes(externalUri, RequestScope()), content);
        expect(externalRequests.single.headers.value('authorization'), isNull);
        expect(externalRequests.single.headers.value('x-emby-token'), isNull);
        expect(externalRequests.single.uri.hasQuery, false);
        mode = 'redirect';
        const signature = 'sig=a%2Fb+c&part=1&part=2';
        location = '$externalUri?api_key=${fixtureServer.token}&$signature';
        await expectLater(
          api.get('/Subtitles/2'),
          throwsA(isA<ApiException>()),
        );
        expect(externalRequests.length, 1);
        expect(await api.subtitleBytes(uri, RequestScope()), content);
        expect(externalRequests.length, 2);
        expect(externalRequests.last.uri.query, signature);
        expect(externalRequests.last.headers.value('authorization'), isNull);
        expect(externalRequests.last.headers.value('x-emby-token'), isNull);
        expect(externalRequests.last.headers.value('x-emby-authorization'), isNull);
        location = externalUri.resolve('/first').toString();
        expect(await api.subtitleBytes(uri, RequestScope()), content);
        expect(externalRequests.last.uri.query, 'sig=next');
        expect(externalRequests.last.headers.value('x-emby-token'), isNull);
        for (location in [
          'file:///sub.srt',
          'http://user@127.0.0.1:${external.port}/sub.srt',
          'http://203.0.113.1/caption',
          '',
        ]) {
          await expectLater(
            api.subtitleBytes(uri, RequestScope()),
            throwsFormatException,
          );
        }
        expect(externalRequests.length, 4);
        location = '/loop';
        final beforeLoop = observed.length;
        await expectLater(
          api.subtitleBytes(uri, RequestScope()),
          throwsFormatException,
        );
        expect(observed.length - beforeLoop, 6);
        expect(observed.last.headers.value('x-emby-token'), fixtureServer.token);
        mode = 'fail';
        await expectLater(
          api.subtitleBytes(uri, RequestScope()),
          throwsA(isA<ApiException>()),
        );
        mode = 'large';
        await expectLater(
          api.subtitleBytes(uri, RequestScope()),
          throwsFormatException,
        );
        mode = 'ok';
        expect(await api.subtitleBytes(uri, RequestScope()), content);
        location = externalUri.resolve('/slow').toString();
        for (mode in ['stall', 'redirect']) {
          arrived = Completer<void>();
          final scope = RequestScope();
          final failure = expectLater(
            api.subtitleBytes(uri, scope),
            throwsA(isA<Cancelled>()),
          );
          await arrived.future.timeout(const Duration(seconds: 2));
          scope.cancel();
          await failure.timeout(const Duration(seconds: 2));
        }
      } finally {
        await origin.close(force: true);
        await external.close(force: true);
        HttpOverrides.global = overrides;
      }
    },
  );

  test(
    'bitmap subtitle detection, PlaybackInfo profiles and language matching',
    () {
      for (final codec in [
        'hdmv_pgs_subtitle',
        'PGSSUB',
        'pgs',
        'dvd_subtitle',
        'dvdsub',
        'vobsub',
        'dvb_subtitle',
        'dvbsub',
        'xsub',
        'dvb_teletext',
      ]) {
        expect(isBitmapSubtitleCodec(codec), isTrue, reason: codec);
      }
      for (final codec in [
        null,
        '',
        'subrip',
        'srt',
        'ass',
        'ssa',
        'webvtt',
        'mov_text',
      ]) {
        expect(isBitmapSubtitleCodec(codec), isFalse, reason: '$codec');
      }

      final direct = mobileSubtitleProfiles(directPlay: true);
      expect(
        direct.any((p) => p['Format'] == 'pgssub' && p['Method'] == 'Embed'),
        isTrue,
      );
      expect(
        direct.any((p) => p['Format'] == 'srt' && p['Method'] == 'External'),
        isTrue,
      );
      final transcoded = mobileSubtitleProfiles(directPlay: false);
      expect(transcoded.any((p) => p['Format'] == 'pgssub'), isFalse);
      expect(transcoded.every((p) => p['Method'] == 'External'), isTrue);

      expect(
        matchesSubtitleLanguage(
          'chi Chinese Simplified (默认 PGSSUB) Chinese Simplified',
          'zh-Hans',
        ),
        isTrue,
      );
      expect(matchesSubtitleLanguage('chi [SC]', 'zh-Hans'), isTrue);
      expect(matchesSubtitleLanguage('eng misc disc', 'zh-Hans'), isFalse);
      expect(
        matchesSubtitleLanguage('chi Chinese Traditional (PGSSUB)', 'zh-Hant'),
        isTrue,
      );
      expect(matchesSubtitleLanguage('chi [TC]', 'zh-Hant'), isTrue);
    },
  );

  test(
    'native subtitle visibility toggles for bitmap tracks, coalesces updates and stops cleanly',
    () async {
      var activeCodec = '';
      final writes = <String>[];
      final observed = <String, Future<void> Function(String)>{};
      final unobserved = <String>[];
      var failNextWrite = false;
      Completer<String>? slowRead;

      final controller = NativeSubtitleVisibility(
        readProperty: (name) async {
          expect(name, 'current-tracks/sub/codec');
          if (slowRead != null) {
            final pending = slowRead!;
            slowRead = null;
            return pending.future;
          }
          return activeCodec;
        },
        writeProperty: (name, value) async {
          expect(name, 'sub-visibility');
          if (failNextWrite) {
            failNextWrite = false;
            throw StateError('transient mpv write failure');
          }
          writes.add(value);
        },
        observeProperty: (name, listener) async {
          expect(observed.containsKey(name), isFalse);
          observed[name] = listener;
        },
        unobserveProperty: (name) async {
          unobserved.add(name);
          observed.remove(name);
        },
      );

      await controller.prepare();
      expect(observed.keys, containsAll(['sid', 'current-tracks/sub/codec']));
      expect(writes, ['no']);
      expect(controller.visible, isFalse);

      // Re-preparing on media reopen must not double-observe properties.
      await controller.prepare();
      expect(writes, ['no']);

      // mpv auto-selects embedded PGS track: transient write failure retries cleanly.
      activeCodec = 'hdmv_pgs_subtitle';
      failNextWrite = true;
      await controller.sync();
      expect(controller.visible, isFalse);
      await observed['current-tracks/sub/codec']!('hdmv_pgs_subtitle');
      await controller.sync();
      expect(writes, ['no', 'yes']);
      expect(controller.visible, isTrue);

      // Switching to text subtitle hides native rendering before switching.
      await controller.hide();
      activeCodec = 'subrip';
      await controller.sync();
      expect(writes, ['no', 'yes', 'no']);
      expect(controller.visible, isFalse);

      // Concurrent syncs coalesce without overlapping writes; stop waits for in-flight read.
      activeCodec = 'dvd_subtitle';
      final readGate = Completer<String>();
      slowRead = readGate;
      final first = controller.sync();
      final second = controller.sync();
      expect(identical(first, second), isTrue);
      final stopping = controller.stop();
      readGate.complete('dvd_subtitle');
      await Future.wait([first, stopping]);
      expect(writes, ['no', 'yes', 'no']);
      expect(unobserved, containsAll(['sid', 'current-tracks/sub/codec']));

      // Late callbacks after stop must be ignored.
      activeCodec = 'hdmv_pgs_subtitle';
      await controller.sync();
      await controller.hide();
      expect(writes, ['no', 'yes', 'no']);
    },
  );
}
