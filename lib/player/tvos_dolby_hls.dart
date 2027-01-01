import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../core/http_transport.dart';
import 'tvos_dolby_subtitles.dart';

/// Only the local muxer can produce this manifest. Container labels and
/// server-supplied codec strings never become AVPlayer playlist entries.
final class TvDolbyManifest {
  TvDolbyManifest(Map data, {required int bitrate})
    : width = data['width'] as int,
      height = data['height'] as int,
      profile = data['profile'] as int,
      level = data['level'] as int,
      fps = (data['fps'] as num).toDouble(),
      codec = data['codec'] as String,
      channels = data['audioChannels'] as int,
      audioMode = data['audioMode'] as int,
      sourceAudio = switch (data['sourceAudio']) {
        'truehd' => 'TrueHD',
        'dts' => 'DTS',
        'ac3' => 'AC-3',
        'eac3' => 'E-AC-3',
        'aac' => 'AAC',
        'flac' => 'FLAC',
        'alac' => 'ALAC',
        _ => '',
      },
      audioRate = data['audioRate'] as int,
      audioFrame = data['audioFrame'] as int,
      times = (data['times'] as List).cast<int>(),
      bandwidth = bitrate > 0
          ? (bitrate * 1.5).round().clamp(2000000, 400000000)
          : 80000000 {
    if (width < 1 ||
        width > 4096 ||
        height < 1 ||
        height > 2160 ||
        !const {7, 8}.contains(profile) ||
        level < 1 ||
        level > 9 ||
        !fps.isFinite ||
        fps < 1 ||
        fps > 60.1 ||
        !RegExp(r'^hvc1\.2\.[A-F0-9]{1,8}\.[LH][0-9]{1,3}(\.[A-F0-9]{2}){0,6}$')
            .hasMatch(codec) ||
        channels < 0 ||
        channels > 8 ||
        audioMode < 0 ||
        audioMode > 2 ||
        (hasAudio && (audioRate <= 0 || audioFrame <= 0)) ||
        times.length < 2 ||
        times.length > 32769 ||
        times.first != 0) {
      throw const FormatException();
    }
    for (var i = 1; i < times.length; i++) {
      final length = times[i] - times[i - 1];
      if (length <= 0 || length > 12000000) throw const FormatException();
    }
  }

  final int width,
      height,
      profile,
      level,
      channels,
      audioMode,
      audioRate,
      audioFrame,
      bandwidth;
  final double fps;
  final String codec;
  final String sourceAudio;
  String get audioPath {
    if (!hasAudio || audioMode == 0) return sourceAudio;
    final target = audioMode == 1 ? 'FLAC' : 'AAC';
    return sourceAudio.isEmpty || sourceAudio == target
        ? target
        : '$sourceAudio → $target';
  }

  final List<int> times;

  bool get hasAudio => channels > 0;
  String get audio => !hasAudio
      ? 'none'
      : switch (audioMode) {
          1 => 'flac',
          2 => 'aac',
          _ => 'copy',
        };
  int get count => times.length - 1;

  String get master {
    final sound = !hasAudio
        ? ''
        : audioMode == 1
        ? ',fLaC'
        : ',mp4a.40.2';
    return [
      '#EXTM3U',
      '#EXT-X-VERSION:9',
      if (hasAudio)
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="main",NAME="Original",DEFAULT=YES,AUTOSELECT=YES,CHANNELS="$channels",URI="a.m3u8"',
      '#EXT-X-STREAM-INF:BANDWIDTH=$bandwidth,RESOLUTION=${width}x$height,'
          'FRAME-RATE=${fps.toStringAsFixed(3)},CODECS="$codec$sound",'
          'SUPPLEMENTAL-CODECS="dvh1.08.0$level/db1p",VIDEO-RANGE=PQ,'
          '${hasAudio ? 'AUDIO="main",' : ''}CLOSED-CAPTIONS=NONE',
      'v.m3u8',
      '',
    ].join('\n');
  }

  // Round intermediate audio cuts up to the nearest complete audio packet.
  // FLAC packets can span substantially more than one video frame.
  int _time(int i, bool audio) {
    if (!audio || i == count) return times[i];
    final unit = audioFrame * Duration.microsecondsPerSecond;
    return ((times[i] * audioRate + unit - 1) ~/ unit * unit / audioRate)
        .round();
  }

  // Apple HLS authoring rule 8.2 requires the same target in both
  // renditions. A FLAC cut can cross the next whole second.
  late final int _targetDuration = () {
    var longest = 0;
    for (var i = 0; i < count; ++i) {
      final video = times[i + 1] - times[i];
      if (video > longest) longest = video;
      if (hasAudio) {
        final audio = _time(i + 1, true) - _time(i, true);
        if (audio > longest) longest = audio;
      }
    }
    return (longest / Duration.microsecondsPerSecond).ceil();
  }();

  String media({required bool audio}) {
    if (audio && !hasAudio) throw const FormatException();
    final prefix = audio ? 'a' : 'v';
    final body = StringBuffer();
    for (var i = 0; i < count; i++) {
      final duration =
          (_time(i + 1, audio) - _time(i, audio)) /
          Duration.microsecondsPerSecond;
      if (duration <= 0) throw const FormatException();
      body.writeln('#EXTINF:${duration.toStringAsFixed(6)},');
      body.writeln('$prefix$i.m4s');
    }
    return '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n'
        '#EXT-X-TARGETDURATION:$_targetDuration\n#EXT-X-MEDIA-SEQUENCE:0\n'
        '#EXT-X-MAP:URI="$prefix.mp4"\n$body#EXT-X-ENDLIST\n';
  }
}

/// AVPlayer requests only this session's HLS files over loopback. Native
/// FFmpeg sees only the original MediaRelay URL and has no server credentials.
final class TvDolbyHls {
  TvDolbyHls({required this.aac});
  final bool aac;
  static const _channel = MethodChannel('app.altriayu.jellume/tvos_dolby');
  final _id = const Uuid().v4();
  final _path = '/${const Uuid().v4()}/';
  final _playlists = <String, List<int>>{};
  final _jobs = <int, Future<void>>{};
  final _sizes = <int, int>{};
  final _readers = <int, int>{};
  int _bytes = 0;
  bool _closed = false;
  HttpServer? _server;
  TvDolbyManifest? manifest;
  TvDolbySubtitles? subtitles;
  late final Directory _directory;
  int? failure;

  bool get canRetryAudio =>
      !aac &&
      (failure == -5 ||
          failure == -10 ||
          (manifest?.audioMode == 1 && failure == null));

  Future<Uri> open(
    Uri relay, {
    required int? audioIndex,
    required int bitrate,
    required RequestScope scope,
  }) async {
    scope.check();
    if (_closed ||
        _server != null ||
        relay.scheme != 'http' ||
        relay.host != '127.0.0.1' ||
        !relay.hasPort ||
        relay.userInfo.isNotEmpty ||
        relay.hasQuery ||
        relay.hasFragment ||
        !RegExp(r'^/[0-9a-f-]{36}/video\.(mkv|bin)$').hasMatch(relay.path)) {
      throw const FormatException();
    }
    final wait = RequestScope.linked([scope]);
    void check() {
      scope.check();
      if (_closed) throw const Cancelled();
    }

    Future<Uri> start() async {
      final data = await _channel.invokeMapMethod<String, dynamic>('open', {
        'id': _id,
        'url': relay.toString(),
        'audio': ?audioIndex,
        'aac': aac,
      });
      check();
      if (data == null) throw const FormatException();
      final plan = manifest = TvDolbyManifest(data, bitrate: bitrate);
      subtitles = TvDolbySubtitles(data['subtitles']);
      _directory = Directory(data['folder'] as String);
      _playlists['dolby.m3u8'] = utf8.encode(plan.master);
      _playlists['v.m3u8'] = utf8.encode(plan.media(audio: false));
      if (plan.hasAudio) {
        _playlists['a.m3u8'] = utf8.encode(plan.media(audio: true));
      }
      // Confirm actual RPU-bearing samples before advertising Dolby Vision.
      await _load(0);
      check();
      // The HDMI display must accept PQ before AVPlayer validates the master.
      await _channel.invokeMethod<void>('prepareDisplay', {'id': _id});
      check();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (_closed || scope.cancelled) {
        await server.close(force: true);
        throw const Cancelled();
      }
      _server = server;
      server.listen(_serve, onError: (Object _) {});
      return Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
        path: '${_path}dolby.m3u8',
      );
    }

    try {
      return await Future.any([
        start(),
        wait.whenCancelled.then<Uri>((_) => throw const Cancelled()),
      ]).timeout(const Duration(seconds: 25));
    } on PlatformException catch (e) {
      _failure(e);
      throw const FormatException();
    } finally {
      wait.cancel();
    }
  }

  void _failure(PlatformException e) {
    final code = e.details;
    failure = code is int && code >= -11 && code < 0 ? code : -1;
  }

  Future<void> _load(int index) {
    if (_closed) throw const Cancelled();
    if (_sizes.containsKey(index)) return Future.value();
    return _jobs.putIfAbsent(
      index,
      () => _generate(index).whenComplete(() {
        _jobs.remove(index);
      }),
    );
  }

  Future<void> _generate(int index) async {
    final Map? record;
    try {
      record = await _channel.invokeMapMethod<String, dynamic>('segment', {
        'id': _id,
        'index': index,
      });
    } on PlatformException catch (e) {
      _failure(e);
      rethrow;
    }
    if (_closed) throw const Cancelled();
    if (record == null ||
        (record['rpu'] as int) <= 0 ||
        (record['video'] as int) <= 0) {
      failure = -9;
      throw const FormatException();
    }
    subtitles?.add(
      record['cues'],
      seekMs: record['sought'] == true ? manifest!.times[index] ~/ 1000 : null,
    );
    final size = (record['video'] as int) + (record['audio'] as int);
    _sizes[index] = size;
    _bytes += size;
  }

  File _file(String name) => File('${_directory.path}/$name');

  // Keep adjacent requests (audio and video) on the same demux pass. Never
  // evict a pair between validating a Range and sending its last byte.
  void _trim() {
    while (!_closed && (_bytes > 128 * 1024 * 1024 || _sizes.length > 12)) {
      final old = _sizes.keys
          .where((k) => !_readers.containsKey(k))
          .firstOrNull;
      if (old == null || _sizes.length == 1) break;
      _bytes -= _sizes.remove(old)!;
      for (final type in ['v', if (manifest!.hasAudio) 'a']) {
        try {
          _file('$type$old.m4s').deleteSync();
        } on FileSystemException {
          // tvOS can purge temporary storage independently.
        }
      }
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final out = request.response;
    out.done.ignore();
    int? reader;
    try {
      final uri = request.uri;
      if (_closed ||
          request.connectionInfo?.remoteAddress.address != '127.0.0.1' ||
          !const {'HEAD', 'GET'}.contains(request.method) ||
          uri.hasQuery ||
          uri.hasFragment ||
          !uri.path.startsWith(_path)) {
        out.statusCode = 404;
        return;
      }
      final name = uri.path.substring(_path.length);
      final list = _playlists[name];
      File? file;
      int size;
      if (list != null) {
        size = list.length;
        out.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
      } else {
        final part = RegExp(r'^([va])(?:\.mp4|(0|[1-9][0-9]{0,4})\.m4s)$')
            .firstMatch(name);
        if (part == null || (part[1] == 'a' && !manifest!.hasAudio)) {
          out.statusCode = 404;
          return;
        }
        final index = int.tryParse(part[2] ?? '');
        if (index != null) {
          if (index >= manifest!.count) {
            out.statusCode = 404;
            return;
          }
          if (_jobs.length >= 8 &&
              !_jobs.containsKey(index) &&
              !_sizes.containsKey(index)) {
            out.statusCode = 503;
            return;
          }
          reader = index;
          _readers[index] = (_readers[index] ?? 0) + 1;
          await _load(index);
        }
        if (_closed) throw const Cancelled();
        file = _file(name);
        size = await file.length();
        out.headers.set(
          'Content-Type',
          part[1] == 'v' ? 'video/mp4' : 'audio/mp4',
        );
      }
      out.headers.set('Cache-Control', 'no-store');
      out.headers.set('Accept-Ranges', 'bytes');
      final range = request.headers.value('range');
      var start = 0, stop = size;
      if (range != null) {
        final match = RegExp(r'^bytes=([0-9]+)-([0-9]*)$').firstMatch(range);
        final lower = int.tryParse(match?[1] ?? '');
        final upper = match?[2] == ''
            ? size - 1
            : int.tryParse(match?[2] ?? '');
        if (lower == null || upper == null || lower >= size || upper < lower) {
          out.statusCode = 416;
          out.headers.set('Content-Range', 'bytes */$size');
          return;
        }
        start = lower;
        stop = upper >= size ? size : upper + 1;
        out.statusCode = 206;
        out.headers.set('Content-Range', 'bytes $start-${stop - 1}/$size');
      }
      out.contentLength = stop - start;
      if (request.method == 'GET') {
        if (list != null) {
          out.add(list.sublist(start, stop));
        } else {
          await out.addStream(file!.openRead(start, stop));
        }
      }
    } catch (_) {
      try {
        out.statusCode = 502;
        out.contentLength = 0;
      } catch (_) {
        // This reader may have been discarded on a seek.
      }
    } finally {
      try {
        await out.close();
      } catch (_) {}
      if (reader != null) {
        final remaining = (_readers[reader] ?? 1) - 1;
        if (remaining == 0) {
          _readers.remove(reader);
        } else {
          _readers[reader] = remaining;
        }
      }
      _trim();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    subtitles?.dispose();
    subtitles = null;
    final stopping = _server?.close(force: true);
    try {
      await _channel
          .invokeMethod<void>('close', {'id': _id})
          .timeout(const Duration(seconds: 2));
    } on MissingPluginException {
      // Older platforms use the ordinary local player.
    } on PlatformException {
      // Native teardown is idempotent.
    } on TimeoutException {
      // The native queue owns cleanup after its interrupted read returns.
    } finally {
      await stopping;
    }
  }
}
