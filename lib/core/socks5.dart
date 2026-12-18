import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// RFC 1928 CONNECT with no authentication.
/// Only the proxy address is resolved on the device.
Future<ConnectionTask<Socket>> connectSocks5(
  String proxyHost,
  int proxyPort,
  Uri target, {
  SecurityContext? context,
}) async {
  if (!{'http', 'https'}.contains(target.scheme) ||
      target.port < 1 ||
      target.port > 65535) {
    throw const SocketException('Invalid SOCKS destination');
  }
  final task = await Socket.startConnect(proxyHost, proxyPort);
  Socket? active;
  var cancelled = false;
  final connected = task.socket.then<Socket>((socket) async {
    active = socket;
    try {
      if (cancelled) throw const SocketException.closed();
      socket.setOption(SocketOption.tcpNoDelay, true);
      final input = _SocksInput(socket);
      await input.negotiate(target);
      if (cancelled) throw const SocketException.closed();
      if (target.scheme == 'https') {
        // The socket subscription is paused exactly at the end of the reply.
        // SecureSocket takes it over and authenticates the destination host.
        active = await SecureSocket.secure(
          socket,
          host: target.host,
          context: context,
        );
        if (cancelled) throw const SocketException.closed();
        return active!;
      }
      return _TunnelSocket(socket, input.remaining());
    } catch (_) {
      active?.destroy();
      rethrow;
    }
  });
  return ConnectionTask.fromSocket(connected, () {
    cancelled = true;
    if (active == null) {
      task.cancel();
    } else {
      active!.destroy();
    }
  });
}

class _SocksInput {
  _SocksInput(this.socket) : input = StreamIterator(socket);

  final Socket socket;
  final StreamIterator<Uint8List> input;
  var _chunk = Uint8List(0);
  var _offset = 0;
  static const _failure = SocketException('SOCKS5 handshake failed');

  // TCP can split or coalesce any fields in the handshake.
  Future<Uint8List> _read(int length) async {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      while (_offset == _chunk.length) {
        if (!await input.moveNext()) throw _failure;
        _chunk = input.current;
        _offset = 0;
      }
      bytes[i] = _chunk[_offset++];
    }
    return bytes;
  }

  Future<void> negotiate(Uri target) async {
    socket.add([5, 1, 0]);
    final chosen = await _read(2);
    if (chosen[0] != 5 || chosen[1] != 0) throw _failure;

    final ip = InternetAddress.tryParse(target.host);
    final name = utf8.encode(target.host);
    if (ip == null && (name.isEmpty || name.length > 255)) throw _failure;
    socket.add([
      5,
      1,
      0,
      if (ip != null) ...[
        ip.type == InternetAddressType.IPv4 ? 1 : 4,
        ...ip.rawAddress,
      ] else ...[
        3,
        name.length,
        ...name,
      ],
      target.port >> 8,
      target.port & 255,
    ]);
    final response = await _read(4);
    if (response[0] != 5 || response[1] != 0 || response[2] != 0) {
      throw _failure;
    }
    final length = switch (response[3]) {
      1 => 4,
      3 => (await _read(1)).first,
      4 => 16,
      _ => throw _failure,
    };
    if (length == 0) throw _failure;
    await _read(length + 2);
    // HTTP and TLS are client-first. Reject unsolicited bytes before sending
    // a request, instead of treating them as an origin response.
    if (_offset != _chunk.length) throw _failure;
  }

  Stream<Uint8List> remaining() async* {
    try {
      while (await input.moveNext()) {
        yield input.current;
      }
    } finally {
      await input.cancel();
    }
  }
}

/// Plain HTTP must continue the original single-subscription stream after
/// negotiation. Writes, flow control and socket options still use the socket.
class _TunnelSocket extends StreamView<Uint8List> implements Socket {
  _TunnelSocket(this._socket, super.stream);
  final Socket _socket;

  @override
  InternetAddress get address => _socket.address;
  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;
  @override
  int get port => _socket.port;
  @override
  int get remotePort => _socket.remotePort;
  @override
  bool setOption(SocketOption option, bool enabled) =>
      _socket.setOption(option, enabled);
  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _socket.getRawOption(option);
  @override
  void setRawOption(RawSocketOption option) => _socket.setRawOption(option);
  @override
  Encoding get encoding => _socket.encoding;
  @override
  set encoding(Encoding value) => _socket.encoding = value;
  @override
  void write(Object? obj) => _socket.write(obj);
  @override
  void writeAll(Iterable objects, [String separator = '']) =>
      _socket.writeAll(objects, separator);
  @override
  void writeln([Object? obj = '']) => _socket.writeln(obj);
  @override
  void writeCharCode(int charCode) => _socket.writeCharCode(charCode);
  @override
  void add(List<int> data) => _socket.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _socket.addError(error, stackTrace);
  @override
  Future<void> addStream(Stream<List<int>> stream) => _socket.addStream(stream);
  @override
  Future<void> flush() => _socket.flush();
  @override
  Future<void> close() => _socket.close();
  @override
  Future<void> get done => _socket.done;
  @override
  void destroy() => _socket.destroy();
}
