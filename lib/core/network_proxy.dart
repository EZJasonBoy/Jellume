import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'socks5.dart';

enum ProxyType {
  http('HTTP', 80),
  https('HTTPS', 443),
  socks5('SOCKS5', 1080);

  const ProxyType(this.label, this.defaultPort);
  final String label;
  final int defaultPort;

  static ProxyType? parse(String scheme) => switch (scheme.toLowerCase()) {
    'http' => http,
    'https' => https,
    'socks5' || 'sock5' => socks5,
    _ => null,
  };
}

/// Store the type even when the user has not entered an address yet.
class NetworkProxy {
  const NetworkProxy._(
    this.type,
    this.authority,
    this.enabled, {
    this.blocked = false,
  });
  static const off = NetworkProxy._(ProxyType.http, '', false);
  // A damaged or unreadable record must not silently switch to direct access.
  static const unavailable = NetworkProxy._(
    ProxyType.http,
    '',
    false,
    blocked: true,
  );
  static const invalidMessage = '请输入有效的代理地址，不含账号、密码、路径或参数';

  final ProxyType type;
  final String authority;
  final bool enabled, blocked;
  String get url => authority.isEmpty ? '' : '${type.name}://$authority';

  bool matches(NetworkProxy other) =>
      type == other.type &&
      authority == other.authority &&
      enabled == other.enabled &&
      blocked == other.blocked;

  NetworkProxy edited({String? url, bool? enabled, ProxyType? type}) {
    final selected = type ?? this.type;
    if (url == null) {
      // A type or switch change cannot repair an unreadable address.
      return NetworkProxy._(
        selected,
        authority,
        authority.isNotEmpty && (enabled ?? this.enabled),
        blocked: blocked,
      );
    }
    final next = tryParse(
      url,
      enabled: enabled ?? (this.enabled && url.trim().isNotEmpty),
      type: selected,
    );
    return next ?? (throw const FormatException(invalidMessage));
  }

  static final _address = RegExp(
    r'^(?:([a-z0-9]+)://)?(\[[a-f0-9:.]+\]|[a-z0-9.-]+)(?::([0-9]{1,5}))?/?$',
    caseSensitive: false,
  );
  static final _label = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$',
    caseSensitive: false,
  );

  /// Pasting a URL selects its scheme. A bare host uses the selected type.
  static NetworkProxy? tryParse(
    String input, {
    required bool enabled,
    ProxyType type = ProxyType.http,
  }) {
    final url = input.trim();
    if (url.isEmpty) return enabled ? null : NetworkProxy._(type, '', false);
    if (url.length > 300) return null;
    final match = _address.firstMatch(url);
    if (match == null || (match[1] == null && match[3] == null)) return null;
    final selected = match[1] == null ? type : ProxyType.parse(match[1]!);
    if (selected == null) return null;
    final host = match[2]!.toLowerCase();
    final port = match[3] == null ? null : int.parse(match[3]!);
    if (port != null && (port < 1 || port > 65535)) return null;
    if (host.startsWith('[')) {
      if (InternetAddress.tryParse(host.substring(1, host.length - 1))?.type !=
          InternetAddressType.IPv6) {
        return null;
      }
    } else if (host.length > 253 ||
        !host.split('.').every(_label.hasMatch) ||
        (RegExp(r'^[0-9.]+$').hasMatch(host) &&
            InternetAddress.tryParse(host) == null)) {
      return null;
    }
    return NetworkProxy._(
      selected,
      port == null ? host : '$host:$port',
      enabled,
    );
  }

  static NetworkProxy fromJson(Object? value) {
    if (value case {
      'type': String scheme,
      'url': String url,
      'enabled': bool enabled,
    }) {
      final type = ProxyType.parse(scheme);
      if (type != null) {
        final result = tryParse(url, type: type, enabled: enabled);
        if (result != null && result.type == type) return result;
      }
    }
    throw const FormatException(invalidMessage);
  }

  static NetworkProxy restore(String? data) {
    if (data == null) return off;
    try {
      return fromJson(jsonDecode(data));
    } on FormatException {
      return unavailable;
    }
  }

  Map<String, Object> toJson() {
    if (blocked) throw const FormatException('无法读取代理设置，请重新保存');
    return {'type': type.name, 'url': url, 'enabled': enabled};
  }

  HttpClient createHttpClient({SecurityContext? context}) {
    if (blocked) throw const SocketException('Proxy settings unavailable');
    final client = HttpClient(context: context);
    if (!enabled) return client;
    final endpoint = Uri.parse(url);
    final host = endpoint.host;
    final port = endpoint.hasPort ? endpoint.port : type.defaultPort;
    client.connectionTimeout = const Duration(seconds: 15);
    if (type == ProxyType.socks5) {
      // The factory connects only to the proxy, with remote DNS for names.
      client.findProxy = null;
      client.connectionFactory = (uri, _, _) =>
          connectSocks5(host, port, uri, context: context);
    } else {
      // One proxy, no DIRECT fallback or LAN exception. Dart sends absolute
      // URLs for HTTP and uses CONNECT plus origin TLS for HTTPS.
      client.findProxy = (_) => 'PROXY $host:$port';
      if (type == ProxyType.https) {
        // The first TLS session authenticates the proxy itself.
        client.connectionFactory = (_, _, _) =>
            SecureSocket.startConnect(host, port, context: context);
      }
    }
    return client;
  }
}

/// A route change invalidates active transfers and idle keep-alive sockets
/// across isolates. API clients obtain a fresh pool on the next request.
abstract final class AppNetwork {
  static NetworkProxy _proxy = NetworkProxy.off;
  static final _clients = <_AppClient>{};
  static final _streams = <HttpClient>{};
  static final _workers = <void Function()>{};

  /// Capture the effective route and register teardown before spawning. Never
  /// allow an existing worker to keep a previous proxy or fall back to direct.
  static NetworkProxy registerMediaWorker(void Function() stop) {
    _workers.add(stop);
    return _proxy;
  }

  static void unregisterMediaWorker(void Function() stop) =>
      _workers.remove(stop);

  static void configure(NetworkProxy next) {
    final previous = _proxy;
    _proxy = next;
    if (previous.blocked == next.blocked &&
        previous.enabled == next.enabled &&
        (!next.enabled || previous.url == next.url)) {
      return;
    }
    for (final stop in _workers.toList()) {
      stop();
    }
    for (final client in _clients) {
      client._reset();
    }
    _clients.clear();
    for (final stream in _streams) {
      stream.close(force: true);
    }
    _streams.clear();
  }

  static http.Client client({NetworkProxy? restoring}) => _AppClient(restoring);

  static HttpClient mediaClient({
    bool Function(Uri, InternetAddress)? allowAddress,
  }) {
    final client = _proxy.createHttpClient()
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 10);
    if (allowAddress != null && !_proxy.enabled) {
      // Connect to the address we actually checked. Keep the hostname on
      // the lookup result for TLS. An explicit proxy owns its DNS and tunnel.
      client.connectionFactory = (uri, proxyHost, proxyPort) async {
        if (proxyHost != null) {
          return Socket.startConnect(proxyHost, proxyPort!);
        }
        final addresses = await InternetAddress.lookup(uri.host);
        final allowed = addresses
            .where((ip) => allowAddress(uri, ip))
            .toList(growable: false);
        if (allowed.isEmpty) {
          throw const FormatException('Blocked media address');
        }
        final ip = allowed.firstWhere(
          (ip) => ip.type == InternetAddressType.IPv4,
          orElse: () => allowed.first,
        );
        if (!_streams.contains(client)) throw const SocketException.closed();
        return uri.scheme == 'https'
            ? SecureSocket.startConnect(ip, uri.port)
            : Socket.startConnect(ip, uri.port);
      };
    }
    _streams.add(client);
    return client;
  }

  static void closeMedia(HttpClient? client) {
    if (client != null && _streams.remove(client)) client.close(force: true);
  }
}

class _AppClient extends http.BaseClient {
  _AppClient(this._restoring);
  final NetworkProxy? _restoring;
  http.Client? _pool;
  bool _closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_closed) throw http.ClientException('Client is closed', request.url);
    if (_pool == null) {
      // A confirmed restore can require its new proxy just to reach the
      // incoming servers. Do not switch the rest of the app before commit.
      final proxy = _restoring?.enabled == true
          ? _restoring!
          : AppNetwork._proxy;
      _pool = proxy.enabled || proxy.blocked
          ? IOClient(proxy.createHttpClient())
          : http.Client();
      AppNetwork._clients.add(this);
    }
    return _pool!.send(request);
  }

  void _reset() {
    _pool?.close();
    _pool = null;
  }

  @override
  void close() {
    _closed = true;
    AppNetwork._clients.remove(this);
    _reset();
  }
}
