import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'apple_tv.dart';
import 'http_transport.dart';
import 'models.dart';
import 'network_policy.dart';
import 'network_proxy.dart';

const badgeFiles = {
  '8K': '8k',
  '4K': '4k',
  '1440p': '1440p',
  '1080p': '1080p',
  '720p': '720p',
  '576p': '576p',
  '480p': '480p',
  'Dolby Vision': 'dolby-vision',
  'HDR10+': 'hdr10plus',
  'HDR10': 'hdr10',
  'HDR': 'hdr',
  'HLG': 'hlg',
  'SDR': 'sdr',
  'Dolby Atmos': 'atmos',
  'Dolby TrueHD': 'truehd',
  'Dolby Digital': 'dd',
  'Dolby Digital Plus': 'ddp',
  'AAC': 'aac',
  'FLAC': 'flac',
  'DTS': 'dts',
};

const _base =
    'https://raw.githubusercontent.com/jyotiprakash101/nuvio-badge-kit/main';
const badgePresets = {
  'Obsidian': '$_base/obsidian.json',
  'Prism': '$_base/prism.json',
  'Neon': '$_base/neon.json',
  'Cinema': '$_base/cinema.json',
  'Liquid': '$_base/liquid.json',
};

Uri badgeAddress(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null ||
      !{'https', 'http'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      input.length > 4096) {
    throw const FormatException('徽章地址无效');
  }
  checkHttpPolicy(uri);
  return uri;
}

String _token(String value) =>
    value.toLowerCase().replaceAll(RegExp('[^a-z0-9+]'), '');
final _ids = {
  for (final entry in badgeFiles.entries) ...{
    _token(entry.key): entry.value,
    _token(entry.value): entry.value,
  },
  '2160p': '4k',
  '4kuhd': '4k',
  '8kuhd': '8k',
  'dv': 'dolby-vision',
  'dovi': 'dolby-vision',
  'eac3': 'ddp',
  'ac3': 'dd',
  'dd+': 'ddp',
  'dolbydigital+': 'ddp',
};

// Read only known media labels. Never evaluate a remote pack's regex patterns.
Map<String, Uri> badgeImages(Uri manifest, Object? data) {
  final root = object(data);
  final rows = data is List ? data : root['filters'] ?? root['badges'] ?? root;
  final filters = rows is Map
      ? [
          for (final e in rows.entries) {'id': e.key, 'imageURL': e.value},
        ]
      : objects(rows);
  final images = <String, Uri>{};
  for (final row in filters) {
    if (row['isEnabled'] == false) continue;
    final id =
        _ids[_token(
          string(row['id'])
              .replaceFirst(RegExp('^nuvio-', caseSensitive: false), ''),
        )] ??
        _ids[_token(string(row['name']))];
    final raw = string(row['imageURL'] ?? row['imageUrl'] ?? row['url']).trim();
    if (id == null || raw.isEmpty || images.containsKey(id)) continue;
    final target = badgeAddress(manifest.resolve(raw).toString());
    if (target.scheme == 'http' && target.origin != manifest.origin) {
      throw const FormatException('徽章地址无效');
    }
    images[id] = target;
  }
  if (images.isEmpty) throw const FormatException('未找到可用的徽章');
  return images;
}

Future<void> _validateImage(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width > 2048 || descriptor.height > 1024) {
        throw const FormatException();
      }
      final codec = await descriptor.instantiateCodec();
      try {
        if (codec.frameCount != 1) throw const FormatException();
        (await codec.getNextFrame()).image.dispose();
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

class BadgePack extends ChangeNotifier {
  BadgePack(
    this._storage, {
    Future<Directory> Function()? root,
    http.Client Function()? client,
  }) : _root = root ?? _defaultRoot,
       _client = client ?? AppNetwork.client;
  final FlutterSecureStorage _storage;
  final Future<Directory> Function() _root;
  final http.Client Function() _client;
  static const _key = 'sourceBadges.v1';
  static Future<Directory> _defaultRoot() async {
    final parent = await (isAppleTv
        ? getApplicationCacheDirectory()
        : getApplicationSupportDirectory());
    return Directory('${parent.path}/source-badges');
  }

  String? _url;
  String? get url => _url;
  Directory? _folder;
  Map<String, File> _files = {};
  File? image(String id) => _files[id];
  int get count => _files.length;
  RequestScope? _active;
  bool _disposed = false;

  Future<void> restore() async {
    try {
      final saved = await _storage.read(key: _key);
      if (saved == null) return;
      final config = object(jsonDecode(saved));
      final version = string(config['version']);
      if (!RegExp(r'^[a-f0-9-]{36}$').hasMatch(version)) return;
      _url = badgeAddress(string(config['url'])).toString();
      final dir = Directory('${(await _root()).path}/$version');
      _folder = dir;
      final files = <String, File>{};
      await for (final entry in dir.list(followLinks: false)) {
        final id = entry.uri.pathSegments.last;
        if (entry is File && badgeFiles.containsValue(id)) files[id] = entry;
      }
      _files = files;
    } catch (_) {
      // A missing cache or locked keychain must not block startup.
    }
  }

  Future<void> _remove(Directory? dir) async {
    try {
      await dir?.delete(recursive: true);
    } on FileSystemException {
      /* Best effort. */
    }
  }

  Future<void> apply(
    String? input,
    RequestScope scope, {
    void Function(int, int)? progress,
  }) async {
    if (_active != null || _disposed) throw StateError('Busy');
    _active = scope;
    Directory? staging;
    http.Client? client;
    try {
      final next = <String, File>{};
      String? record;
      String? url;
      scope.check();
      if (input != null) {
        final manifest = badgeAddress(input);
        url = manifest.toString();
        final transport = client = _client();
        Future<Uint8List> fetch(Uri uri) => readHttpBytes(
          transport,
          uri,
          limit: 1024 * 1024,
          sizeError: 'Badge size',
          addressError: 'Badge URL',
          requireOk: true,
          scope: scope,
          timeout: const Duration(seconds: 15),
        );
        final images = badgeImages(
          manifest,
          jsonDecode(utf8.decode(await fetch(manifest))),
        );
        final version = const Uuid().v4();
        final dir = staging = await Directory(
          '${(await _root()).path}/$version',
        ).create(recursive: true);
        final entries = images.entries.iterator;
        progress?.call(0, images.length);
        Future<void> worker() async {
          try {
            while (entries.moveNext()) {
              scope.check();
              final e = entries.current;
              final bytes = await fetch(e.value);
              await _validateImage(bytes);
              scope.check();
              next[e.key] = await File('${dir.path}/${e.key}')
                  .writeAsBytes(bytes, flush: true);
              progress?.call(next.length, images.length);
            }
          } catch (_) {
            scope.cancel();
            rethrow;
          }
        }

        await Future.wait([for (var i = 0; i < 3; i++) worker()]);
        record = jsonEncode({'url': url, 'version': version});
      }
      scope.check();
      // Publish the URL and its immutable directory in a single secure write.
      await _storage.write(key: _key, value: record);
      final old = _folder;
      _url = url;
      _files = next;
      _folder = staging;
      staging = null;
      if (!_disposed) notifyListeners();
      await _remove(old);
    } finally {
      client?.close();
      await _remove(staging);
      _active = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _active?.cancel();
    super.dispose();
  }
}
