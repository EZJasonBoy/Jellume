const httpPolicyMessage = '请改用 HTTPS。HTTP 仅支持局域网私有 IP 和回环 IP，不能使用域名。';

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

void checkHttpPolicy(Uri uri) {
  if (uri.scheme == 'http' &&
      (uri.userInfo.isNotEmpty || !isAllowedHttpHost(uri.host))) {
    throw const FormatException(httpPolicyMessage);
  }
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
