import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/remote/host.dart';

Future<void> phone(RemoteHost host, [String? mode]) async {
  final child = await Process.start('node', [
    'test/support/remote_channel.mjs',
    ?mode,
  ]);
  addTearDown(() => child.kill());
  child.stdin.writeln(host.link);
  await child.stdin.close();
  final errors = child.stderr.transform(const SystemEncoding().decoder).join();
  expect(await child.exitCode, 0, reason: await errors);
}

void main() {
  test(
    'phone ES module and TV exchange authenticated packets once per approval',
    () async {
      var approvals = 0, connected = 0;
      final calls = <String>[];
      final closed = Completer<void>();
      final host = await RemoteHost.bind(
        InternetAddress.loopbackIPv4,
        handle: (action, data) async {
          calls.add(action);
          if (action == 'failure') {
            throw const FormatException('synthetic-private-value');
          }
          return data;
        },
        approve: (code) async {
          expect(code, matches(r'^\d{6}$'));
          approvals++;
          return true;
        },
        onConnected: () => connected++,
        onClosed: closed.complete,
      );
      addTearDown(host.close);
      await phone(host);
      expect(approvals, 1);
      expect(connected, 1);
      expect(calls, ['inspect', 'failure']);
      await closed.future.timeout(const Duration(seconds: 2));
      expect(host.closed, isTrue);
    },
  );
  for (final denied in [true, false]) {
    test(
      denied
          ? 'denial closes the session without granting access'
          : 'only real interaction extends the pairing, polls do not',
      () async {
        final done = Completer<void>();
        final host = await RemoteHost.bind(
          InternetAddress.loopbackIPv4,
          handle: (_, _) async => fail('unexpected command'),
          approve: (_) async => !denied,
          onConnected: () => expect(denied, isFalse),
          onClosed: done.complete,
          idle: const Duration(milliseconds: 1400),
        );
        addTearDown(host.close);
        await phone(host, denied ? 'reject' : 'timeout');
        await done.future.timeout(const Duration(seconds: 2));
        expect(host.connected, isFalse);
      },
    );
  }
  test('pairing expires and releases the listening socket', () async {
    final done = Completer<void>();
    final host = await RemoteHost.bind(
      InternetAddress.loopbackIPv4,
      handle: (_, _) async => throw StateError('no access'),
      approve: (_) async => false,
      onConnected: () => fail('unexpected connection'),
      onClosed: done.complete,
      pairing: const Duration(milliseconds: 80),
    );
    final port = host.address.port;
    await done.future;
    await expectLater(
      Socket.connect(InternetAddress.loopbackIPv4, port),
      throwsA(isA<SocketException>()),
    );
    host.close();
  });
}
