import 'dart:convert';

import 'package:enough_convert/big5.dart';
import 'package:enough_convert/gbk.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'http_transport.dart';
import 'models.dart';
import 'network_proxy.dart';

typedef SubtitleRelease = ({
  String title,
  Uri uri,
  String format,
  List<String> languages,
  Duration duration,
});

String subtitleQuery(MediaItem item) {
  if (!item.isEpisode) {
    final name = string(item.data['Name']).trim();
    return name.isEmpty ? string(item.data['OriginalTitle']).trim() : name;
  }
  final code = [
    if (item.seasonNumber case final n?) 'S${n.toString().padLeft(2, '0')}',
    if (item.episodeNumber case final n?) 'E${n.toString().padLeft(2, '0')}',
  ].join();
  return [
    item.seriesName.trim(),
    code,
  ].where((part) => part.isNotEmpty).join('.');
}

bool _validFile(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    uri.host == 'subtitle.v.geilijiasu.com' &&
    const {
      'srt',
      'ass',
      'ssa',
    }.contains(uri.path.split('.').last.toLowerCase());

List<SubtitleRelease> _parseResults(Uint8List bytes) {
  final response = object(jsonDecode(utf8.decode(bytes)));
  if (response['code'] != 0 || response['data'] is! List) {
    throw const FormatException();
  }
  final seen = <Uri>{};
  final releases = <SubtitleRelease>[];
  for (final row in objects(response['data'])) {
    final uri = Uri.tryParse(string(row['url']));
    if (uri == null || !_validFile(uri) || !seen.add(uri)) continue;
    final languages = row['languages'];
    releases.add((
      uri: uri,
      title: string(row['name']).trim(),
      format: uri.path.split('.').last.toUpperCase(),
      languages: languages is List
          ? languages
                .whereType<String>()
                .where((s) => s.isNotEmpty && s != '默认')
                .toSet()
                .toList()
          : <String>[],
      duration: Duration(milliseconds: number(row['duration']).toInt()),
    ));
  }
  return releases;
}

Uint8List _normalizeEncoding(({Uint8List bytes, bool traditional}) file) {
  try {
    utf8.decode(file.bytes);
    return file.bytes;
  } on FormatException {
    // Older releases commonly use GBK for simplified and Big5 for traditional.
    final codec = file.traditional ? big5 : gbk;
    final text = codec.decode(file.bytes);
    if (text.contains('\uFFFD')) throw const FormatException();
    return utf8.encode(text);
  }
}

class XunleiSubtitles {
  XunleiSubtitles({http.Client? client})
    : _client = client ?? AppNetwork.client();
  final http.Client _client;
  void close() => _client.close();

  Future<Uint8List> _read(Uri uri, RequestScope work) => readHttpBytes(
    _client,
    uri,
    scope: work,
    limit: 4 * 1024 * 1024,
    timeout: const Duration(seconds: 15),
    requireOk: true,
    sizeError: '字幕文件过大',
    addressError: '字幕请求失败，请重试或更换版本',
  );

  Future<List<SubtitleRelease>> search(String query, RequestScope work) async {
    final uri = Uri.https('api-shoulei-ssl.xunlei.com', '/oracle/subtitle', {
      'name': query.trim(),
    });
    final results = await compute(_parseResults, await _read(uri, work));
    work.check();
    return results;
  }

  Future<Uint8List> download(SubtitleRelease release, RequestScope work) async {
    if (!_validFile(release.uri)) throw const FormatException();
    final bytes = await compute(_normalizeEncoding, (
      bytes: await _read(release.uri, work),
      traditional: release.languages.contains('繁体'),
    ));
    work.check();
    return bytes;
  }
}
