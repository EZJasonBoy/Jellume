import 'dart:async';
import 'dart:io';

import '../core/http_transport.dart';
import '../core/network_proxy.dart';

/// A seek, a cache reset, and teardown all cancel the current upstream.
/// Fallback replaces only that upstream, keeping the player's request alive.
class MediaConnection {
  HttpClient? _client;
  bool _closed = false;
  bool get closed => _closed;

  HttpClient client({bool Function(Uri, InternetAddress)? allowAddress}) {
    if (_closed) throw const Cancelled();
    return _client ??= AppNetwork.mediaClient(allowAddress: allowAddress);
  }

  void reset() {
    AppNetwork.closeMedia(_client);
    _client = null;
  }

  void close() {
    _closed = true;
    reset();
  }
}

/// Keep the original headers when the first media bytes have already been
/// checked. The disk cache and the streaming path consume the same body.
class MediaResponse extends StreamView<List<int>> {
  MediaResponse(this.raw, this.uri, [Stream<List<int>>? body])
    : super(body ?? raw);
  final HttpClientResponse raw;
  final Uri uri;
  int get statusCode => raw.statusCode;
  int get contentLength => raw.contentLength;
  HttpHeaders get headers => raw.headers;
}
