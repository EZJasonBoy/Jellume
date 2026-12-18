import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../core/http_transport.dart';
import '../core/network_policy.dart';
import '../core/network_proxy.dart';

bool supportsDlnaCasting({required bool television}) =>
    !television &&
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

const _renderer = 'urn:schemas-upnp-org:device:MediaRenderer:';
const _transport = 'urn:schemas-upnp-org:service:AVTransport:';
const _timeout = Duration(seconds: 5);

bool _onDevice(Uri uri, String address) =>
    ((uri.scheme == 'http' && isAllowedHttpHost(uri.host)) ||
        uri.scheme == 'https') &&
    uri.host == address &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment;

/// Logs and user-visible diagnostics contain numeric protocol codes only.
class DlnaActionError implements Exception {
  final int httpStatus;
  final int? upnpCode;
  const DlnaActionError(this.httpStatus, this.upnpCode);
  @override
  String toString() =>
      'HTTP $httpStatus${upnpCode == null ? '' : ' / UPnP $upnpCode'}';
}

class DlnaRenderer {
  final String name, id, service;
  final Uri control;
  final InternetAddress localAddress;
  const DlnaRenderer(
    this.name,
    this.id,
    this.service,
    this.control,
    this.localAddress,
  );

  static Iterable<DlnaRenderer> parse(
    String xml,
    Uri location,
    InternetAddress local,
  ) sync* {
    if (xml.contains('<!DOCTYPE')) return;
    final root = XmlDocument.parse(xml).rootElement;
    String field(XmlElement e, String key) =>
        e.getElement(key)?.innerText.trim() ?? '';
    final base = location.resolve(field(root, 'URLBase'));
    for (final device in root.findAllElements('device')) {
      if (!field(device, 'deviceType').startsWith(_renderer)) continue;
      final services = device
          .getElement('serviceList')
          ?.findElements('service');
      for (final entry in services ?? <XmlElement>[]) {
        final service = field(entry, 'serviceType');
        if (!service.startsWith(_transport) ||
            int.tryParse(service.substring(_transport.length)) == null) {
          continue;
        }
        final path = field(entry, 'controlURL');
        final uri = base.resolve(path);
        if (path.isEmpty || !_onDevice(uri, location.host)) continue;
        final name = field(device, 'friendlyName'), udn = field(device, 'UDN');
        yield DlnaRenderer(
          name.isEmpty ? uri.host : name,
          udn.isEmpty ? uri.toString() : udn,
          service,
          uri,
          local,
        );
        break;
      }
    }
  }

  Future<Map<String, String>> action(
    http.Client client,
    String action, [
    Map<String, String> args = const {},
  ]) async {
    checkHttpPolicy(control);
    final xml = XmlBuilder();
    xml.element(
      's:Envelope',
      attributes: {
        'xmlns:s': 'http://schemas.xmlsoap.org/soap/envelope/',
        's:encodingStyle': 'http://schemas.xmlsoap.org/soap/encoding/',
      },
      nest: () => xml.element(
        's:Body',
        nest: () => xml.element(
          'u:$action',
          attributes: {'xmlns:u': service},
          nest: () {
            xml.element('InstanceID', nest: '0');
            for (final entry in args.entries) {
              xml.element(entry.key, nest: entry.value);
            }
          },
        ),
      ),
    );
    final abort = Completer<void>();
    final request =
        http.AbortableRequest('POST', control, abortTrigger: abort.future)
          // Some receivers close a successful HTTP/1.1 response without sending
          // Connection: close. Reusing that socket loses the next AVTransport action.
          ..persistentConnection = false
          ..followRedirects = false
          ..headers.addAll({
            'Content-Type': 'text/xml; charset="utf-8"',
            'SOAPAction': '"$service#$action"',
          })
          ..body = xml.buildDocument().toXmlString();
    Future<Map<String, String>> send() async {
      final response = await client.send(request);
      final bytes = <int>[];
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > 65536) {
          throw const FormatException('SOAP size');
        }
        bytes.addAll(chunk);
      }
      final ok = response.statusCode >= 200 && response.statusCode < 300;
      XmlDocument? document;
      try {
        document = XmlDocument.parse(utf8.decode(bytes));
      } on FormatException {
        if (ok) rethrow;
      } on XmlException {
        if (ok) rethrow;
      }
      final fault = document?.descendantElements
          .where((e) => e.name.local == 'Fault')
          .firstOrNull;
      if (!ok || fault != null) {
        final code = fault?.descendantElements
            .where((e) => e.name.local == 'errorCode')
            .firstOrNull;
        throw DlnaActionError(
          response.statusCode,
          int.tryParse(code?.innerText.trim() ?? ''),
        );
      }
      final result = document?.descendantElements
          .where((e) => e.name.local == '${action}Response')
          .firstOrNull;
      if (result == null) throw const FormatException('SOAP response');
      return {
        for (final child in result.childElements)
          child.name.local: child.innerText.trim(),
      };
    }

    try {
      // Discovery is short-lived. Opening media on a cold TV can take longer.
      final seconds = switch (action) {
        'GetPositionInfo' || 'GetTransportInfo' => 2,
        'Seek' || 'Stop' => 5,
        _ => 30,
      };
      return await send().timeout(Duration(seconds: seconds));
    } finally {
      abort.complete();
    }
  }
}

class DlnaDiscovery {
  final _client = AppNetwork.client();
  final _done = Completer<void>();
  RawDatagramSocket? _socket;
  Timer? _retry;
  final InternetAddress? localAddress, destination;
  final int port;
  final Duration window;
  DlnaDiscovery({
    this.localAddress,
    this.destination,
    this.port = 1900,
    this.window = const Duration(seconds: 4),
  });

  Future<InternetAddress> _wifiAddress() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    for (final nic in interfaces) {
      final wifi = Platform.isIOS
          ? nic.name == 'en0'
          : RegExp(r'^(wlan|wifi|eth|en)\d+$').hasMatch(nic.name);
      if (wifi && nic.addresses.isNotEmpty) return nic.addresses.first;
    }
    throw const SocketException('Wi-Fi');
  }

  Future<void> search(void Function(DlnaRenderer) found) async {
    final local = localAddress ?? await _wifiAddress();
    if (_done.isCompleted) return;
    final socket = await RawDatagramSocket.bind(local, 0);
    if (_done.isCompleted) {
      socket.close();
      return;
    }
    _socket = socket;
    final locations = <Uri>{}, ids = <String>{};
    final pending = <Future<void>>[];
    final group = destination ?? InternetAddress('239.255.255.250');
    Future<void> describe(Datagram datagram) async {
      try {
        final lines = latin1.decode(datagram.data).split('\r\n');
        if (!RegExp(r'^HTTP/1\.[01] 200\b').hasMatch(lines.first)) return;
        for (final line in lines.skip(1)) {
          if (!line.toLowerCase().startsWith('location:')) continue;
          final uri = Uri.tryParse(line.substring(9).trim());
          if (uri == null ||
              !_onDevice(uri, datagram.address.address) ||
              locations.length >= 64 ||
              !locations.add(uri)) {
            return;
          }
          final bytes = await readHttpBytes(
            _client,
            uri,
            limit: 256 * 1024,
            sizeError: 'DLNA',
            addressError: 'DLNA',
            redirects: false,
            timeout: _timeout,
          ).timeout(_timeout);
          for (final device in DlnaRenderer.parse(
            utf8.decode(bytes),
            uri,
            local,
          )) {
            if (!_done.isCompleted && ids.add(device.id)) found(device);
          }
          return;
        }
      } on Exception {
        // A broken or obsolete advertisement must not hide other televisions.
      }
    }

    final packet = ascii.encode(
      'M-SEARCH * HTTP/1.1\r\n'
      'HOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\n'
      'MX: 2\r\nST: ${_renderer}1\r\n\r\n',
    );
    final socketError = Completer<void>();
    void send() {
      try {
        if (socket.send(packet, group, port) == 0) {
          throw const SocketException('SSDP');
        }
      } catch (e, stack) {
        if (!socketError.isCompleted) socketError.completeError(e, stack);
      }
    }

    try {
      if (group.isMulticast) {
        socket.setRawOption(
          RawSocketOption(
            RawSocketOption.levelIPv4,
            RawSocketOption.IPv4MulticastInterface,
            local.rawAddress,
          ),
        );
      }
      socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          final datagram = socket.receive();
          if (datagram != null && pending.length < 256) {
            pending.add(describe(datagram));
          }
        },
        onError: (Object error) {
          if (!socketError.isCompleted) socketError.completeError(error);
        },
      );
      final end = Future.any([
        _done.future,
        socketError.future,
        Future<void>.delayed(window),
      ]);
      send();
      _retry = Timer(Duration(milliseconds: window.inMilliseconds ~/ 2), send);
      await end;
      socket.close();
      await Future.wait(pending);
    } finally {
      close();
    }
  }

  void close() {
    if (!_done.isCompleted) _done.complete();
    _retry?.cancel();
    _socket?.close();
    _client.close();
  }
}

String dlnaMetadata(String title, Uri url, String mime, {Duration? duration}) {
  final xml = XmlBuilder();
  xml.element(
    'DIDL-Lite',
    attributes: {
      'xmlns': 'urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/',
      'xmlns:dc': 'http://purl.org/dc/elements/1.1/',
      'xmlns:upnp': 'urn:schemas-upnp-org:metadata-1-0/upnp/',
    },
    nest: () => xml.element(
      'item',
      attributes: {'id': '1', 'parentID': '0', 'restricted': '1'},
      nest: () {
        xml.element('dc:title', nest: title);
        xml.element('upnp:class', nest: 'object.item.videoItem');
        xml.element(
          'res',
          attributes: {
            'protocolInfo': 'http-get:*:$mime:*',
            if (duration != null && duration > Duration.zero)
              'duration': dlnaTime(duration),
          },
          nest: url.toString(),
        );
      },
    ),
  );
  return xml.buildDocument().toXmlString();
}

String dlnaTime(Duration value) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(value.inHours)}:${two(value.inMinutes % 60)}:${two(value.inSeconds % 60)}';
}
