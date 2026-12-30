import 'dart:io';

import 'api.dart';
import 'client_identity.dart';
import 'models.dart';
import 'network_policy.dart';

enum StrmRoute { direct, server }

enum StrmFailure {
  unavailable,
  policy,
  headers,
  http,
  timeout,
  connection,
  invalidMedia,
}

/// Only the selected PlaybackInfo source can supply a URL. Item metadata can
/// identify a STRM whose link Emby withheld, but must never supply its bytes.
class StrmPlayback {
  final StrmPlaybackMode mode;
  final Uri? direct;
  final String userAgent;
  final StrmFailure? unavailable;
  final bool preferServer;

  const StrmPlayback._(
    this.mode,
    this.userAgent,
    this.direct,
    this.unavailable, {
    this.preferServer = false,
  });

  static StrmPlayback? select(
    MediaApi api,
    Json source,
    StrmPlaybackMode mode, {
    bool knownStrm = false,
    bool preferServerForRemote = false,
  }) {
    if (api.server.protocol != 'emby' ||
        source['IsInfiniteStream'] == true ||
        source['RequiresOpening'] == true ||
        string(source['LiveStreamId']).isNotEmpty) {
      return null;
    }
    final path = string(source['Path']).trim();
    final protocol = string(source['Protocol']).toLowerCase();
    final http = protocol == 'http' || protocol == 'https';
    if (!knownStrm &&
        string(source['Container']).toLowerCase() != 'strm' &&
        !path.toLowerCase().endsWith('.strm') &&
        source['IsRemote'] != true &&
        !http) {
      return null;
    }
    StrmPlayback server([StrmFailure? reason]) =>
        StrmPlayback._(mode, '', null, reason);
    if (mode == StrmPlaybackMode.serverOnly) return server();
    if (string(source['Id']).isEmpty ||
        source['SupportsDirectPlay'] != true ||
        source['IsRemote'] == false ||
        (!http && (protocol.isNotEmpty || source['IsRemote'] != true)) ||
        path.isEmpty ||
        _playlist.hasMatch(string(source['Container']))) {
      return server(StrmFailure.unavailable);
    }
    final required = source['RequiredHttpHeaders'];
    var agent = api.userAgent;
    if (required != null) {
      // Never replay arbitrary server-supplied headers at a different origin.
      if (required is! Map || required.length > 1) {
        return server(StrmFailure.headers);
      }
      if (required.isNotEmpty) {
        final header = required.entries.single;
        final value = IdentityField.userAgent.normalize(header.value);
        if (string(header.key).toLowerCase() != 'user-agent' ||
            value == null ||
            value.isEmpty) {
          return server(StrmFailure.headers);
        }
        agent = value;
      }
    }
    if (api.server.token.isNotEmpty && agent.contains(api.server.token)) {
      return server(StrmFailure.headers);
    }
    try {
      final direct = target(api, path);
      return StrmPlayback._(
        mode,
        agent,
        direct,
        null,
        preferServer:
            preferServerForRemote &&
            mode == StrmPlaybackMode.auto &&
            source['IsRemote'] == true &&
            source['SupportsDirectStream'] == true,
      );
    } on FormatException {
      return server(StrmFailure.policy);
    }
  }

  static final _playlist = RegExp(
    r'(?:^|[.,])(?:m3u8?|mpd|hls|dash)(?:,|$)',
    caseSensitive: false,
  );
  static final _invalid = RegExp(r'[\x00-\x1f\x7f\\]');
  static final _authority = RegExp(
    r'^(?:https?:)?//([^/?#]*)',
    caseSensitive: false,
  );
  static final _domain = RegExp(
    r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]*$',
  );

  /// Apply the same policy to every Location. The app may talk to a LAN
  /// media server, but its library cannot direct the player to other devices.
  static Uri target(MediaApi api, String raw, {Uri? from}) {
    const denied = FormatException('Invalid STRM target');
    final authority = _authority.firstMatch(raw)?[1];
    if (raw.isEmpty ||
        raw.length > 16384 ||
        _invalid.hasMatch(raw) ||
        (from == null && authority == null) ||
        (authority != null &&
            (authority.isEmpty || authority.contains(RegExp(r'[%@]'))))) {
      throw denied;
    }
    final uri = from == null ? Uri.parse(raw) : from.resolve(raw);
    if (!{'http', 'https'}.contains(uri.scheme) ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.hasFragment ||
        uri.path.toLowerCase().endsWith('.strm') ||
        _playlist.hasMatch(uri.path)) {
      throw denied;
    }
    final ip = InternetAddress.tryParse(uri.host);
    if (ip == null) {
      if (!_domain.hasMatch(uri.host) ||
          const [
            '.local',
            '.localhost',
            '.internal',
            '.lan',
            '.home.arpa',
          ].any(uri.host.endsWith)) {
        throw denied;
      }
    } else if (!allowedAddress(api.base, uri, ip) ||
        (isAllowedHttpHost(ip.address) &&
            from != null &&
            from.host != api.base.host)) {
      throw denied;
    }
    return api.mediaResourceTarget(uri, authenticate: false);
  }

  static bool allowedAddress(
    Uri server,
    Uri target,
    InternetAddress address, {
    bool resolved = false,
  }) {
    if (address.isLinkLocal || address.isLoopback || address.isMulticast) {
      return false;
    }
    if (isAllowedHttpHost(address.address)) {
      return target.host == server.host &&
          (resolved || target.host == address.address);
    }
    final bytes = address.rawAddress;
    if (bytes.length == 16) {
      // Global unicast only. In particular exclude IPv4-mapped addresses.
      return bytes.first & 0xe0 == 0x20;
    }
    final isFakeIp = bytes.first == 198 && (bytes[1] == 18 || bytes[1] == 19);
    if (isFakeIp) {
      // System TUN proxies (e.g. Surge, Clash) map validated hostnames to
      // 198.18.0.0/15 Fake IPs. Still reject literal 198.18/15 URLs.
      return resolved && InternetAddress.tryParse(target.host) == null;
    }
    return bytes.first != 0 &&
        bytes.first < 224 &&
        !(bytes.first == 100 && bytes[1] >= 64 && bytes[1] <= 127);
  }
}
