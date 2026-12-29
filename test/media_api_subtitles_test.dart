import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';

final _server = Server.fromJson({
  'address': 'https://media.invalid/proxy',
  'token': 'synthetic+token',
});
const _signature = 'sig=a%2Fb+c&part=1&part=2';

Json _track(
  Object? index, {
  bool? external,
  String codec = 'subrip',
  String? path,
  String? delivery,
}) => {
  'Type': 'Subtitle',
  'Index': index,
  'IsExternal': ?external,
  'Codec': codec,
  'Path': ?path,
  'DeliveryUrl': ?delivery,
};

class _CustomApi extends MediaApi {
  _CustomApi() : super(_server);
  final resolved = <(String, bool)>[];

  @override
  String subtitleMatchingPath(String itemId, Json source, String itemPath) =>
      '/selected/movie.mkv';

  @override
  Uri resolveMedia(String input, {bool authenticate = true}) {
    resolved.add((input, authenticate));
    return super.resolveMedia(input, authenticate: authenticate);
  }
}

void main() {
  test('embedded extraction and delivery depend on explicit stream flags', () {
    final api = MediaApi(_server);
    final source = {
      'Id': 'v/1',
      'MediaStreams': [
        _track(0, external: false, codec: 'MOV_TEXT'),
        _track(1, external: false, codec: 'WebVTT', delivery: '/embedded'),
        _track(2),
        _track(3, delivery: '/unclassified'),
        _track(4, external: true, codec: 'unknown', delivery: '/custom'),
        _track(5, external: true),
        _track('6', external: true),
        _track(7, external: false, codec: 'ASS', delivery: '/styled'),
      ],
    };
    List<int?> indices({bool include = false, bool extract = false}) => api
        .serverSubtitles(
          'i/2',
          source,
          includeEmbedded: include,
          extractEmbedded: extract,
        )
        .map((track) => track.index)
        .toList();

    expect(indices(), [3, 4, 5]);
    expect(indices(extract: true), [3, 4, 5]);
    expect(indices(include: true), [1, 3, 4, 5, 7]);
    expect(indices(include: true, extract: true), [0, 1, 3, 4, 5, 7]);
    final text = api.serverSubtitles(
      'i/2',
      source,
      includeEmbedded: true,
      extractEmbedded: true,
      supportedFormats: const {'srt', 'vtt'},
      rule: 'none',
    );
    expect(text.map((track) => track.index), [0, 1, 3]);
    expect(text.map((track) => track.isExternal), [false, false, null]);
    expect(
      text.first.uri.path,
      '/proxy/Videos/i%2F2/v%2F1/Subtitles/0/0/Stream.srt',
    );
  });

  test('STRM uses a local path for the selected version only', () {
    final api = MediaApi(_server);
    const path = '/movies/original.STRM';
    String match(String id, String sourcePath, String itemPath) =>
        api.subtitleMatchingPath('movie', {
          'Id': id,
          'Path': sourcePath,
        }, itemPath);
    const url = 'HTTPS://cdn.invalid/remote.strm';
    expect(match('movie', url, path), path);
    expect(match('version', url, path), isEmpty);
    expect(match('movie', url, url), isEmpty);
    expect(match('version', '/other/cut.strm', path), '/other/cut.strm');
  });

  test('Jellyfin distinguishes local paths from signed and off-host URLs', () {
    const path = '/media/movie.srt';
    const signed = '$path?$_signature';
    final source = {
      'Id': 'v',
      'Path': '/media/movie.mkv',
      'MediaStreams': [
        _track(1, external: true, path: path, delivery: path),
        _track(2, external: true, path: path, delivery: signed),
        _track(3, external: true, path: path, delivery: '//cdn.invalid$path'),
        _track(4, external: true, delivery: r'\\nas\share\movie.srt'),
      ],
    };
    final jellyfin = MediaApi(_server).serverSubtitles('i', source);
    expect(
      jellyfin.first.uri.path,
      '/proxy/Videos/i/v/Subtitles/1/0/Stream.srt',
    );
    expect(jellyfin[1].uri.toString(), '${_server.address}$signed');
    expect(jellyfin[2].uri.toString(), 'https://cdn.invalid$path');
    expect(jellyfin[3].uri.path, '/proxy/Videos/i/v/Subtitles/4/0/Stream.srt');
    final emby = MediaApi(
      Server.fromJson({..._server.toJson(), 'protocol': 'emby'}),
    );
    expect(emby.serverSubtitles('i', source).first.uri.path, '/proxy$path');
  });

  test('Emby resolves proxy paths before adding media credentials', () {
    for (final mount in ['emby', 'MediaBrowser']) {
      final base = '${_server.address}/$mount';
      final api = MediaApi(
        Server.fromJson({
          ..._server.toJson(),
          'protocol': 'emby',
          'address': base,
        }),
      );
      expect(normalizeAddress('$base/', newProtocol: 'emby').toString(), base);
      for (final path in [
        'sub',
        '/emby/sub',
        '/mediabrowser/sub',
        '/proxy/$mount/sub',
      ]) {
        final input = '$path?$_signature';
        expect(
          api.resolveMedia(input, authenticate: false).toString(),
          '$base/sub?$_signature',
        );
        expect(
          api.resolveMedia(input).query,
          '$_signature&api_key=synthetic%2Btoken',
        );
      }
      const signed = '$_signature&X-Emby-Token=provided';
      expect(api.resolveMedia('/sub?$signed').query, signed);
      expect(
        api.resolveMedia('//cdn.invalid/sub?$_signature').query,
        _signature,
      );
    }
  });

  test('matching and resolution stay overridable and skip only bad URLs', () {
    final api = _CustomApi();
    final result = api.serverSubtitles('movie', {
      'MediaStreams': [
        _track(1, external: true, path: '/wrong/movie.srt', delivery: '/wrong'),
        _track(2, external: true, delivery: 'ftp://cdn.invalid/bad'),
        {
          ..._track(
            -1,
            external: true,
            path: '/selected/movie.en.srt',
            delivery: '/ok',
          ),
          'Language': 'eng',
          'Title': 'English',
        },
      ],
    });
    expect(api.resolved, [('ftp://cdn.invalid/bad', false), ('/ok', false)]);
    expect(result.single.uri.path, '/proxy/ok');
    expect(result.single.preference, isNull);
    expect(result.single.title, 'English');
    expect(result.single.language, 'eng');
  });

  test(
    'subtitle redirects isolate credentials and discard late responses',
    () async {
      final arrived = Completer<void>();
      final lateReply = Completer<http.Response>();
      final api = MediaApi(
        _server,
        client: MockClient((request) async {
          if (request.url.host == 'media.invalid') {
            expect(request.headers['X-Emby-Token'], _server.token);
            expect(
              request.url.toString(),
              '${_server.address}/sub?$_signature',
            );
            return http.Response(
              '',
              302,
              headers: {
                'location':
                    '//cdn.invalid/sub?echo=synthetic%2Btoken&$_signature',
              },
            );
          }
          expect(request.url.toString(), 'https://cdn.invalid/sub?$_signature');
          expect(request.headers['Authorization'], isNull);
          expect(request.headers['X-Emby-Authorization'], isNull);
          expect(request.headers['X-Emby-Token'], isNull);
          if (arrived.isCompleted) return http.Response.bytes([2], 200);
          arrived.complete();
          return lateReply.future;
        }),
      );
      addTearDown(api.close);
      final uri = api
          .serverSubtitles('movie', {
            'MediaStreams': [_track(1, delivery: '/proxy/sub?$_signature')],
          })
          .single
          .uri;
      final scope = RequestScope();
      final pending = expectLater(
        api.subtitleBytes(uri, scope),
        throwsA(isA<Cancelled>()),
      );
      await arrived.future.timeout(const Duration(seconds: 2));
      scope.cancel();
      lateReply.complete(http.Response.bytes([1], 200));
      await pending;
      expect(await api.subtitleBytes(uri, RequestScope()), [2]);
    },
  );
}
