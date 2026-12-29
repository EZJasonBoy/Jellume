const httpPolicyMessage = '请改用 HTTPS。HTTP 仅支持局域网私有 IP 和回环 IP，不能使用域名。';
const invalidServerAddressMessage = '请输入有效的 HTTP 或 HTTPS 服务器地址，不含账号、参数或片段';
const mediaHttpConsentMessage = '请在服务器列表中选择此连接，确认使用 HTTP 或改用 HTTPS。';

final _decimal = RegExp(r'^(?:0|[1-9][0-9]{0,2})$');
final _hexAddress = RegExp(r'^[a-fA-F0-9:]+$');

bool _allowedHost(String host, {required bool loopbackOnly}) {
  if (host.contains(':')) {
    if (host.length > 39 || !_hexAddress.hasMatch(host)) return false;
    try {
      final bytes = Uri.parseIPv6Address(host);
      return (!loopbackOnly && (bytes.first & 0xfe) == 0xfc) ||
          (bytes.last == 1 && bytes.take(15).every((byte) => byte == 0));
    } on FormatException {
      return false;
    }
  }
  if (host.length > 15) return false;
  final parts = host.split('.');
  if (parts.length != 4 ||
      !parts.every(
        (part) => _decimal.hasMatch(part) && int.parse(part) <= 255,
      )) {
    return false;
  }
  final first = int.parse(parts[0]), second = int.parse(parts[1]);
  return first == 127 ||
      (!loopbackOnly &&
          (first == 10 ||
              (first == 172 && second >= 16 && second <= 31) ||
              (first == 192 && second == 168)));
}

bool isAllowedHttpHost(String host) => _allowedHost(host, loopbackOnly: false);
bool isLoopbackIp(String host) => _allowedHost(host, loopbackOnly: true);

/// Captured by queued artwork and playback requests. Retiring a saved
/// connection also invalidates the permission held by its existing consumers.
final class MediaHttpApproval {
  final Uri _origin;
  bool _active = true;
  MediaHttpApproval(this._origin);

  bool get active => _active;
  void revoke() => _active = false;

  bool allows(Uri uri) =>
      _active &&
      _origin.scheme == 'http' &&
      uri.scheme == _origin.scheme &&
      uri.host == _origin.host &&
      uri.port == _origin.port;
}

void checkHttpPolicy(Uri uri, {MediaHttpApproval? approvedServer}) {
  if (uri.scheme != 'http') return;
  if (uri.userInfo.isNotEmpty ||
      (!isAllowedHttpHost(uri.host) && approvedServer?.allows(uri) != true)) {
    throw const FormatException(httpPolicyMessage);
  }
}

// Check the original authority before Dart can decode or normalize it. Only
// media accounts may request this exception, never arbitrary resource URLs.
final _mediaAuthority = RegExp(
  r'^http://(\[[a-f0-9:]+\]|[a-z0-9.-]+)(?::[0-9]{1,5})?(?:/|$)',
  caseSensitive: false,
);
final _hostLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final _numericHost = RegExp(
  r'^(?:0x[0-9a-f]+|[0-9]+)(?:\.(?:0x[0-9a-f]+|[0-9]+))*$',
);

bool canConfirmMediaHttp(String raw) {
  final value = raw.trim();
  if (!_mediaAuthority.hasMatch(value) ||
      value.contains(RegExp(r'[\x00-\x1f\x7f\\]'))) {
    return false;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.userInfo.isNotEmpty ||
      uri.port < 1 ||
      uri.port > 65535) {
    return false;
  }
  final host = uri.host;
  // Uri already validated the IPv6 literal.
  if (host.contains(':')) return true;
  if (host.length > 253) return false;
  final labels = host.split('.');
  if (_numericHost.hasMatch(host)) {
    return labels.length == 4 &&
        labels.every((p) => _decimal.hasMatch(p) && int.parse(p) <= 255);
  }
  return labels.every(_hostLabel.hasMatch);
}

// Uri.parse decodes escaped digits and treats backslashes as slashes.
bool isBlockedHttpAddress(String raw) {
  final value = raw.trim();
  if (value.length < 5 || value.substring(0, 5).toLowerCase() != 'http:') {
    return false;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !value.startsWith('//', 5) ||
      uri.hasQuery ||
      uri.hasFragment) {
    return true;
  }
  final authority = value.substring(7).split(RegExp(r'[/#?]')).first;
  return authority.contains(RegExp(r'[%@\\]')) || !isAllowedHttpHost(uri.host);
}
