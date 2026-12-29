import 'dart:io';

import 'package:http/http.dart' show ClientException;

/// Classify only recognizable transport signals. No exception text, endpoint
/// or platform-specific error number is used as a label.
String? networkErrorDetail(Object? error) {
  if (error is HandshakeException) {
    if (error.message.contains('CERTIFICATE_VERIFY_FAILED') ||
        error.osError?.message.contains('CERTIFICATE_VERIFY_FAILED') == true) {
      return 'certificate';
    }
    return 'tlsHandshake';
  }
  final message = switch (error) {
    SocketException(:final message) => message,
    HttpException(:final message) => message,
    ClientException(:final message) => message,
    _ => null,
  };
  if (message == null) return null;
  if (message.startsWith('Failed host lookup')) return 'dns';
  if (message.startsWith('Connection closed before full header')) {
    return 'shortHeaders';
  }
  if (message.startsWith('Connection closed while receiving data') ||
      message.startsWith('Connection closed before full body')) {
    return 'shortBody';
  }
  if (message.startsWith('Proxy failed to establish tunnel')) {
    return 'proxyTunnel';
  }
  final os = error is SocketException ? error.osError?.message : null;
  return switch (os ?? message) {
    'SOCKS5 handshake failed' => 'socksHandshake',
    'Proxy settings unavailable' => 'proxyUnavailable',
    'Connection refused' => 'refused',
    'Connection reset by peer' => 'reset',
    'Network is unreachable' || 'No route to host' => 'unreachable',
    'Operation timed out' || 'Connection timed out' => 'timeout',
    'Broken pipe' => 'brokenPipe',
    _ => null,
  };
}
