import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/direct_update.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/xunlei_subtitles.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/trakt_api.dart';

/// A synthetic TLS endpoint, trusted only by the single client under test.
/// No private key or test trust anchor is kept in the repository.
Future<({SecurityContext server, SecurityContext client})> _tls() async {
  final root = await Directory.systemTemp.createTemp('jellume-proxy-');
  try {
    final key = '${root.path}/key.pem', cert = '${root.path}/cert.pem';
    final ca = '${root.path}/ca.pem', signer = '${root.path}/ca-key.pem';
    final request = '${root.path}/leaf.csr';
    final config = File('${root.path}/test.cnf');
    await config.writeAsString('''
[req]
distinguished_name=dn
[dn]
[ca]
basicConstraints=critical,CA:true
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
[ext]
basicConstraints=critical,CA:false
extendedKeyUsage=serverAuth
keyUsage=critical,digitalSignature,keyEncipherment
subjectAltName=IP:127.0.0.1,DNS:media.invalid
''');
    Future<void> run(List<String> args) async {
      final result = await Process.run('openssl', args);
      if (result.exitCode != 0) fail('Cannot create temporary TLS certificate');
    }

    final generate = [
      'req',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-sha256',
      '-config',
      config.path,
    ];
    await run([
      ...generate,
      '-x509',
      '-days',
      '1',
      '-extensions',
      'ca',
      '-subj',
      '/CN=Proxy test CA',
      '-keyout',
      signer,
      '-out',
      ca,
    ]);
    await run([
      ...generate,
      '-subj',
      '/CN=media.invalid',
      '-keyout',
      key,
      '-out',
      request,
    ]);
    await run([
      'x509',
      '-req',
      '-in',
      request,
      '-CA',
      ca,
      '-CAkey',
      signer,
      '-set_serial',
      '12',
      '-days',
      '1',
      '-sha256',
      '-extfile',
      config.path,
      '-extensions',
      'ext',
      '-out',
      cert,
    ]);
    return (
      server: SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(key),
      client: SecurityContext()..setTrustedCertificates(ca),
    );
  } finally {
    await root.delete(recursive: true);
  }
}

Future<Uint8List> _socksMessage(
  StreamIterator<Uint8List> input, {
  required bool greeting,
}) async {
  final bytes = <int>[];
  while (await input.moveNext()) {
    bytes.addAll(input.current);
    // The method count is byte 2. A domain CONNECT gives its length in byte 5.
    if (bytes.length < (greeting ? 2 : 5)) continue;
    final length = greeting
        ? 2 + bytes[1]
        : switch (bytes[3]) {
            1 => 4 + 4 + 2,
            3 => 5 + bytes[4] + 2,
            4 => 4 + 16 + 2,
            _ => fail('Unexpected SOCKS5 address type'),
          };
    if (bytes.length < length) continue;
    // The client waits for our reply before sending the next message.
    expect(bytes, hasLength(length));
    return Uint8List.fromList(bytes);
  }
  throw const SocketException.closed();
}

Future<String> _headers(StreamIterator<Uint8List> input) async {
  var text = '';
  while (await input.moveNext()) {
    text += latin1.decode(input.current);
    if (text.contains('\r\n\r\n')) return text;
    if (text.length > 8192) break;
  }
  throw const HttpException('Missing headers');
}

Future<void> _streamVideo(Socket socket) async {
  const chunks = 64;
  final chunk = ascii.encode('a' * 4096);
  socket.write(
    'HTTP/1.1 200 OK\r\nContent-Length: ${chunks * chunk.length}\r\n\r\n',
  );
  for (var i = 0; i < chunks; i++) {
    socket.add(chunk);
    await socket.flush();
  }
}

/// This fixture never resolves the requested destination or forwards outside
/// the test. It acts as the origin after a successful CONNECT.
class _ProxyServer {
  _ProxyServer(this.server, this.type, this.context);
  final ServerSocket server;
  final ProxyType type;
  final SecurityContext context;
  final connections = <String>[];
  final requests = <String>[];
  final sockets = <Socket>{};
  bool reject = false;
  bool stall = false;
  final entered = Completer<void>();
  final disconnected = Completer<void>();

  static Future<_ProxyServer> start(
    ProxyType type,
    SecurityContext context,
  ) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _ProxyServer(server, type, context);
    server.listen(fixture.serve, onError: (Object _) {});
    addTearDown(() async {
      await server.close();
      for (final socket in fixture.sockets) {
        socket.destroy();
      }
    });
    return fixture;
  }

  NetworkProxy get config => NetworkProxy.tryParse(
    '${type.name}://127.0.0.1:${server.port}',
    enabled: true,
  )!;

  Future<void> serve(Socket socket) async {
    sockets.add(socket);
    try {
      if (type == ProxyType.https) {
        socket = await SecureSocket.secureServer(socket, context);
        sockets.add(socket);
      }
      var input = StreamIterator(socket);
      var secure = false;
      String? forwardedRequest;
      if (type == ProxyType.socks5) {
        expect(await _socksMessage(input, greeting: true), [5, 1, 0]);
        if (!entered.isCompleted) entered.complete();
        if (stall) {
          await input.moveNext();
          return;
        }
        socket.add([5]);
        await socket.flush();
        await Future<void>.delayed(const Duration(milliseconds: 5));
        socket.add([reject ? 255 : 0]);
        if (reject) return;
        final data = await _socksMessage(input, greeting: false);
        expect(data.take(3), [5, 1, 0]);
        final port = data[data.length - 2] * 256 + data.last;
        final host = data[3] == 3
            ? utf8.decode(data.sublist(5, 5 + data[4]))
            : InternetAddress.fromRawAddress(data.sublist(4, data.length - 2))
                  .address;
        connections.add('$host:$port');
        secure = port == 443;
        // Split the variable-length reply, including the port, across writes.
        socket.add([5, 0, 0, 3, 3, 97]);
        await socket.flush();
        await Future<void>.delayed(const Duration(milliseconds: 5));
        socket.add([98, 99, 0, 80]);
      } else {
        final head = await _headers(input);
        if (!entered.isCompleted) entered.complete();
        if (head.startsWith('CONNECT ')) {
          connections.add(head.split(' ')[1]);
          expect(head.toLowerCase(), isNot(contains('authorization:')));
          if (stall) {
            await input.moveNext();
            return;
          }
          socket.write(
            reject
                ? 'HTTP/1.1 403 Forbidden\r\n\r\n'
                : 'HTTP/1.1 200 OK\r\n\r\n',
          );
          await socket.flush();
          if (reject) return;
          secure = true;
        } else {
          forwardedRequest = head;
        }
      }
      if (secure) {
        socket = await SecureSocket.secureServer(socket, context);
        sockets.add(socket);
        input = StreamIterator(socket);
      }
      var request = forwardedRequest ?? await _headers(input);
      while (true) {
        requests.add(request);
        if (!request.startsWith('GET /video ')) break;
        await _streamVideo(socket);
        request = await _headers(input);
      }
      socket.write(
        'HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nproxy',
      );
      await socket.flush();
      await socket.close();
    } on IOException {
      // Negative tests terminate the handshake or close a pending socket.
    } finally {
      socket.destroy();
      if (!disconnected.isCompleted) disconnected.complete();
    }
  }
}

Future<String> _get(HttpClient client, String url) async {
  final request = await client.getUrl(Uri.parse(url));
  request.headers.set('Authorization', 'test-origin');
  return utf8.decoder.bind(await request.close()).join();
}

void main() {
  late ({SecurityContext server, SecurityContext client}) tls;
  setUpAll(() async => tls = await _tls());

  test('subtitle search, Trakt, Drive and update checks use CONNECT and stop on rejection', () async {
    final proxy = await _ProxyServer.start(ProxyType.http, tls.server)
      ..reject = true;
    final subtitles = XunleiSubtitles();
    final trakt = TraktApi(const FlutterSecureStorage());
    final drive = GoogleDriveBackup(authorize: () async => 'synthetic');
    final update = DirectUpdate();
    addTearDown(() {
      subtitles.close();
      trakt.dispose();
      drive.close();
      update.close();
      AppNetwork.configure(NetworkProxy.off);
    });
    AppNetwork.configure(proxy.config);
    await expectLater(
      subtitles.search('fixture', RequestScope()),
      throwsException,
    );
    await expectLater(
      trakt.authorize(
        clientId: 'synthetic-client',
        scope: RequestScope(),
        onCode: (_) => fail('Unexpected Trakt response'),
      ),
      throwsException,
    );
    await expectLater(drive.read(), throwsException);
    await expectLater(update.latest(0, ['arm64-v8a']), throwsException);
    expect(proxy.connections, [
      'api-shoulei-ssl.xunlei.com:443',
      'auth.trakt.tv:443',
      'www.googleapis.com:443',
      'api.github.com:443',
    ]);
    expect(proxy.requests, isEmpty);
  });

  for (final type in ProxyType.values) {
    test(
      '${type.label} forwards HTTP and tunnels HTTPS with origin validation',
      () async {
        final proxy = await _ProxyServer.start(type, tls.server);
        final client = proxy.config.createHttpClient(context: tls.client);
        addTearDown(() => client.close(force: true));
        const target = 'http://192.168.0.7:8096/library?q=a%2Fb+1';
        expect(await _get(client, target), 'proxy');
        final first = proxy.requests.single;
        expect(
          first,
          startsWith(
            type == ProxyType.socks5
                ? 'GET /library?q=a%2Fb+1 HTTP/1.1'
                : 'GET $target HTTP/1.1',
          ),
        );
        expect(first.toLowerCase(), contains('host: 192.168.0.7:8096'));
        expect(await _get(client, 'https://media.invalid/movie'), 'proxy');
        expect(proxy.connections, [
          if (type == ProxyType.socks5) '192.168.0.7:8096',
          'media.invalid:443',
        ]);
        final last = proxy.requests.last.toLowerCase();
        expect(last, startsWith('get /movie http/1.1'));
        expect(last, contains('host: media.invalid'));
        expect(last, contains('authorization: test-origin'));
        await expectLater(
          _get(client, 'https://wrong.invalid/'),
          throwsA(isA<HandshakeException>()),
        );
        expect(proxy.requests, hasLength(2));
      },
      timeout: const Timeout(Duration(seconds: 25)),
    );

    test('${type.label} cannot fall back after a rejected tunnel', () async {
      final proxy = await _ProxyServer.start(type, tls.server)
        ..reject = true;
      final client = proxy.config.createHttpClient(context: tls.client);
      addTearDown(() => client.close(force: true));
      await expectLater(
        _get(client, 'https://media.invalid/'),
        throwsA(isA<IOException>()),
      );
      expect(proxy.requests, isEmpty);
      expect(proxy.entered.isCompleted, isTrue);
    });
  }

  test(
    'SOCKS5 fixture reads a fragmented greeting and domain CONNECT',
    () async {
      const greeting = [5, 1, 0];
      const connect = [5, 1, 0, 3, 3, 97, 98, 99, 1, 187]; // abc:443
      final input = StreamIterator(
        Stream.fromIterable([
          for (final byte in [...greeting, ...connect])
            Uint8List.fromList([byte]),
        ]),
      );
      expect(await _socksMessage(input, greeting: true), greeting);
      expect(await _socksMessage(input, greeting: false), connect);
      expect(await input.moveNext(), isFalse);
    },
  );

  group('SOCKS5', () {
    const origin = 'http://[fd00::1]:8096';
    final videoBody = 'a' * (256 * 1024);
    late _ProxyServer proxy;
    late HttpClient client;

    setUp(() async {
      proxy = await _ProxyServer.start(ProxyType.socks5, tls.server);
      // The body can finish before HttpClient returns the tunnel to its pool.
      // Queue the next request until the tunnel is idle or closed.
      client = proxy.config.createHttpClient()..maxConnectionsPerHost = 1;
      addTearDown(() => client.close(force: true));
    });

    test('streams an IPv6 response and reuses the negotiated tunnel', () async {
      expect(await _get(client, '$origin/video'), videoBody);
      expect(await _get(client, '$origin/next'), 'proxy');
      expect(proxy.connections, ['fd00::1:8096']);
      expect(proxy.requests, [
        startsWith('GET /video HTTP/1.1'),
        startsWith('GET /next HTTP/1.1'),
      ]);
    });

    test('negotiates a new tunnel after Connection: close', () async {
      expect(await _get(client, '$origin/next'), 'proxy');
      expect(await _get(client, '$origin/video'), videoBody);
      expect(proxy.connections, ['fd00::1:8096', 'fd00::1:8096']);
      expect(proxy.requests, [
        startsWith('GET /next HTTP/1.1'),
        startsWith('GET /video HTTP/1.1'),
      ]);
    });
  });

  test(
    'HTTPS proxy requires a trusted proxy certificate even for HTTP',
    () async {
      final proxy = await _ProxyServer.start(ProxyType.https, tls.server);
      final client = proxy.config.createHttpClient();
      addTearDown(() => client.close(force: true));
      await expectLater(
        _get(client, 'http://127.0.0.1/'),
        throwsA(isA<HandshakeException>()),
      );
      expect(proxy.requests, isEmpty);
    },
  );
  for (final type in ProxyType.values) {
    test('closing a client cancels a pending ${type.label} tunnel', () async {
      final proxy = await _ProxyServer.start(type, tls.server)
        ..stall = true;
      final client = proxy.config.createHttpClient(context: tls.client);
      final result = expectLater(
        _get(client, 'https://media.invalid/'),
        throwsA(isA<IOException>()),
      );
      await proxy.entered.future;
      client.close(force: true);
      await result.timeout(const Duration(seconds: 2));
      await proxy.disconnected.future.timeout(const Duration(seconds: 2));
    });
  }
}
