import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'network_proxy.dart';

const repositoryUrl = 'https://github.com/eater-altria/Jellume';
const releasesUrl = '$repositoryUrl/releases/latest';

class DirectRelease {
  const DirectRelease(
    this.version,
    this.build,
    this.notes,
    this.size,
    this.apk,
  );
  final String version, notes;
  final int build, size;
  final Uri apk;

  // Keep GitHub's change descriptions readable on narrow screens.
  static String _notes(String body) => body
      .replaceAll(
        RegExp(
          r'^\*\*Full Changelog\*\*: https://github\.com/eater-altria/Jellume/compare/\S+\s*$',
          multiLine: true,
        ),
        '',
      )
      .replaceAll(RegExp(r'^#{1,6} +', multiLine: true), '')
      .replaceAll(RegExp(r'^\* +', multiLine: true), '• ')
      .replaceAllMapped(
        RegExp(r'https://github\.com/eater-altria/Jellume/pull/(\d+)'),
        (match) => '#${match[1]}',
      )
      .trim();

  static DirectRelease? parse(
    Map<String, dynamic> data,
    int installed,
    List<String> abis,
  ) {
    final tag = data['tag_name'] as String;
    final match = RegExp(r'^direct-v(\d+\.\d+\.\d+)\+(\d+)-g[0-9a-f]{12}$')
        .firstMatch(tag);
    if (match == null ||
        data['draft'] != false ||
        data['prerelease'] != false) {
      throw const FormatException('Unexpected release');
    }
    final build = int.parse(match[2]!);
    if (build <= installed) return null;
    final version = match[1]!;
    final arch = abis.contains('arm64-v8a')
        ? 'arm64'
        : abis.contains('armeabi-v7a')
        ? 'armv7'
        : throw UnsupportedError('ABI');
    final name = 'Jellume-$version-direct-$arch.apk';
    final assets = data['assets'] as List;
    final size = assets.singleWhere((a) => a['name'] == name)['size'] as int;
    if (size <= 0 || !assets.any((a) => a['name'] == '$name.sha256')) {
      throw const FormatException('Missing release files');
    }
    return DirectRelease(
      version,
      build,
      _notes(data['body'] as String? ?? ''),
      size,
      Uri.parse(
        '$repositoryUrl/releases/download/${Uri.encodeComponent(tag)}/$name',
      ),
    );
  }
}

/// One client per dialog. No media server credentials or shared cookies.
class DirectUpdate {
  DirectUpdate({http.Client? client}) : _client = client ?? AppNetwork.client();
  final http.Client _client;
  static const _timeout = Duration(seconds: 30);
  bool _closed = false;

  void close() {
    _closed = true;
    _client.close();
  }

  Future<http.StreamedResponse> _get(Uri url) async {
    for (var hop = 0; ; hop++) {
      if (_closed) throw StateError('Cancelled');
      if (url.scheme != 'https' ||
          url.userInfo.isNotEmpty ||
          url.port != 443 ||
          !const {
            'api.github.com',
            'github.com',
            'release-assets.githubusercontent.com',
            'objects.githubusercontent.com',
            'github-releases.githubusercontent.com',
          }.contains(url.host)) {
        throw const FormatException('Invalid release URL');
      }
      final request = http.Request('GET', url)
        ..followRedirects = false
        ..headers['User-Agent'] = 'Jellume-Direct';
      final response = await _client.send(request).timeout(_timeout);
      if (response.statusCode == 200) return response;
      await response.stream.listen(null).cancel();
      final location = response.headers['location'];
      if (hop >= 5 ||
          location == null ||
          location.isEmpty ||
          !const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      url = url.resolve(location);
    }
  }

  Future<String> _text(Uri url, int limit) async {
    final response = await _get(url);
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(_timeout)) {
      if (bytes.length + chunk.length > limit) throw const FormatException();
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes);
  }

  Future<DirectRelease?> latest(int installed, List<String> abis) async {
    final json = await _text(
      Uri.https(
        'api.github.com',
        '/repos/eater-altria/Jellume/releases/latest',
      ),
      1024 * 1024,
    );
    return DirectRelease.parse(
      jsonDecode(json) as Map<String, dynamic>,
      installed,
      abis,
    );
  }

  Future<void> download(
    DirectRelease release,
    File target,
    void Function(double) progress,
  ) async {
    final checksum = await _text(Uri.parse('${release.apk}.sha256'), 512);
    final parts = checksum.trim().split(RegExp(r'\s+'));
    if (parts.length != 2 ||
        parts.last != release.apk.pathSegments.last ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(parts.first)) {
      throw const FormatException('Invalid SHA-256');
    }
    final response = await _get(release.apk);
    var received = 0;
    try {
      final output = await target.open(mode: FileMode.write);
      try {
        await for (final chunk in response.stream.timeout(_timeout)) {
          received += chunk.length;
          if (_closed || received > release.size) throw const FormatException();
          await output.writeFrom(chunk);
          progress(received / release.size);
        }
      } finally {
        await output.close();
      }
      if (_closed ||
          received != release.size ||
          (await sha256.bind(target.openRead()).single).toString() !=
              parts.first) {
        throw const FormatException('Invalid APK');
      }
    } catch (_) {
      if (await target.exists()) await target.delete();
      rethrow;
    }
  }
}
