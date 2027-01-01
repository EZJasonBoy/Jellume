import 'models.dart';

enum TvPlaybackStage { direct, local, transcode }

const _nativeContainers = {'mp4', 'mov', 'm4v'};
const _nativeAudio = {'aac', 'ac3', 'eac3', 'mp3', 'alac'};

String _field(Json? stream, String name) =>
    string(stream?[name]).trim().toLowerCase();

String tvAudioLanguage(String? language) =>
    switch ((language ?? '').trim().toLowerCase().split(RegExp('[-_]')).first) {
      'en' => 'eng',
      'zh' || 'zho' || 'cmn' => 'chi',
      'ja' => 'jpn',
      final language => language,
    };

bool tvSupportsNativeAudio(Json stream) =>
    stream['IsExternal'] != true &&
    _nativeAudio.contains(_field(stream, 'Codec')) &&
    number(stream['Channels']) <= 8;

int? _index(Json? stream) => stream?['Index'] is int ? stream!['Index'] : null;

class TvDecoderCapabilities {
  final Json value;
  TvDecoderCapabilities(Json? raw) : value = raw ?? const {};

  bool get hevc => value['hevcHardware'] == true;
  bool get hdr10 => value['hdr10'] == true;
  bool get dolbyVision => value['dolbyVision'] == true;
  bool get hlg => value['hlg'] == true;

  List<String> get ranges => [
    'SDR',
    if (hdr10) 'HDR10',
    if (hlg) 'HLG',
    if (dolbyVision) ...['DOVI', 'DOVIWithHDR10', 'DOVIWithHLG'],
  ];
}

class TvMediaCompatibility {
  final Json raw;
  final TvDecoderCapabilities caps;
  final int? preferredIndex;
  final String? preferredLanguage;
  final bool allowDolbyHls;
  TvMediaCompatibility(
    this.raw,
    this.caps,
    this.preferredIndex,
    this.preferredLanguage, {
    this.allowDolbyHls = false,
  });

  late final streams = objects(raw['MediaStreams']);
  late final video = streams
      .where((s) => s['Type'] == 'Video' && s['IsAttachedPic'] != true)
      .firstOrNull;
  late final audio = streams.where((s) => s['Type'] == 'Audio').toList();
  late final defaultAudio =
      audio
          .where((s) => _index(s) == raw['DefaultAudioStreamIndex'])
          .firstOrNull ??
      audio.where((s) => s['IsDefault'] == true).firstOrNull ??
      audio.firstOrNull;
  // AVPlayer's initial selection on a static file is independent of Jellyfin's
  // per-user DefaultAudioStreamIndex. The local backend can pin either track.
  late final containerAudio =
      audio.where((s) => s['IsDefault'] == true).firstOrNull ??
      audio.firstOrNull;
  late final Json? chosenAudio = _chooseAudio();
  int? get audioIndex => _index(chosenAudio);
  String get videoCodec => _field(video, 'Codec');
  String get range => _field(video, 'VideoRangeType');
  bool get profile7 =>
      video?['DvProfile'] == 7 ||
      video?['DvProfile'] == null && range.startsWith('doviwithel');

  // The server only identifies candidates. The native muxer must validate
  // the unencrypted stream, the Dolby configuration and real RPUs.
  bool get dolbyHls {
    if (!_dolbyCandidate) return false;
    // An unused commentary track can be external. Only the selected stream
    // needs to map to a real index in this MKV.
    final track = chosenAudio;
    return track == null ||
        track['IsExternal'] != true && (_index(track) ?? -1) >= 0;
  }

  late final bool _dolbyCandidate = _canProbeDolby();

  bool _canProbeDolby() {
    if (!allowDolbyHls ||
        !caps.hevc ||
        !caps.dolbyVision ||
        caps.value['dolbyHls'] != true ||
        !const {
          'mkv',
          'matroska',
        }.contains(_field(raw, 'Container').split(',').first.trim()) ||
        raw['LiveStreamId'] != null ||
        raw['IsInfiniteStream'] == true ||
        !const {
          'hevc',
          'h265',
          'h.265',
          'dvhe',
          'dvh1',
          'hvc1',
          'hev1',
        }.contains(videoCodec) ||
        video?['IsExternal'] == true ||
        number(video?['Rotation']) != 0 ||
        number(video?['Width']) > 4096 ||
        number(video?['Height']) > 2160 ||
        streams
                .where(
                  (s) => s['Type'] == 'Video' && s['IsAttachedPic'] != true,
                )
                .length !=
            1) {
      return false;
    }
    final dv = num.tryParse('${video?['DvProfile']}') ?? 0;
    final compat = num.tryParse('${video?['DvBlSignalCompatibilityId']}') ?? 0;
    if (dv >= 7 && dv < 8) return compat == 0 || compat == 6;
    if (dv >= 8 && dv < 9) return compat == 0 || compat == 1;
    if (dv != 0) return false;
    return videoCodec == 'dvhe' ||
        videoCodec == 'dvh1' ||
        ['VideoRangeType', 'VideoRange', 'ExtendedVideoType'].any((key) {
          final label = _field(video, key).replaceAll(' ', '');
          return label.startsWith('dovi') || label.startsWith('dolbyvision');
        });
  }

  // Jellyfin reports the Blu-ray base layer as compatibility ID 6 and the
  // single-layer 8.1/8.4 bases as IDs 1/4. Profile 5 has no HDR10 fallback.
  String? get baseLayerRange {
    if (video?['BlPresentFlag'] == 0) return null;
    final compat = video?['DvBlSignalCompatibilityId'];
    if (profile7) {
      final hdr10 =
          range == 'doviwithel' ||
          range == 'doviwithelhdr10plus' ||
          compat == 6 ||
          compat == 1;
      return hdr10 && caps.hdr10 ? 'HDR10' : null;
    }
    final dv = video?['DvProfile'];
    if ((dv != null && dv != 8) ||
        video?['ElPresentFlag'] == 1 ||
        caps.dolbyVision && number(video?['DvLevel']) <= 7) {
      return null;
    }
    final indicatedBase = switch (range) {
      'doviwithhdr10' || 'doviwithhdr10plus' => 1,
      'doviwithhlg' => 4,
      '' || 'unknown' || 'dovi' when dv == 8 => compat,
      _ => null,
    };
    if (compat != null && indicatedBase != compat) return null;
    return switch (indicatedBase) {
      1 when caps.hdr10 => 'HDR10',
      4 when caps.hlg => 'HLG',
      _ => null,
    };
  }

  bool get convertsAudio =>
      chosenAudio != null && !tvSupportsNativeAudio(chosenAudio!);

  bool acceptsOutputAudio(List<String> codecs) {
    if (chosenAudio == null) return true;
    if (codecs.isEmpty) return !convertsAudio;
    return codecs.every(
      (c) => _nativeAudio.contains(c) || c == 'copy' && !convertsAudio,
    );
  }

  Json? _chooseAudio() {
    if (preferredIndex != null) {
      final selected = audio
          .where((s) => _index(s) == preferredIndex)
          .firstOrNull;
      if (selected != null) return selected;
    }
    final preferred = preferredLanguage == null || preferredLanguage == 'auto'
        ? tvAudioLanguage(string(defaultAudio?['Language']))
        : tvAudioLanguage(preferredLanguage);
    final sameLanguage = audio.where(
      (s) => tvAudioLanguage(string(s['Language'])) == preferred,
    );
    // If the language was identified, preserve it even when audio encoding is
    // required. An unlabelled default can use a compatible alternate.
    final choices = preferred.isNotEmpty && sameLanguage.isNotEmpty
        ? sameLanguage
        : audio;
    final ordered = [
      if (defaultAudio != null && choices.contains(defaultAudio)) defaultAudio!,
      ...choices,
    ];
    if (_dolbyCandidate) return ordered.firstOrNull;
    return ordered.where(tvSupportsNativeAudio).firstOrNull ??
        ordered.firstOrNull;
  }

  bool get playableVideo {
    final depth = number(video?['BitDepth']);
    final pixelFormat = _field(video, 'PixelFormat');
    if (pixelFormat.isNotEmpty &&
        !const {
          'yuv420p',
          'yuvj420p',
          'yuv420p10le',
          'nv12',
          'p010le',
        }.contains(pixelFormat)) {
      return false;
    }
    if (videoCodec == 'h264') {
      return depth <= 8 &&
          number(video?['Level']) <= 52 &&
          number(video?['Width']) <= 4096 &&
          number(video?['Height']) <= 2160 &&
          !range.startsWith('dovi') &&
          !range.startsWith('hdr') &&
          _field(video, 'VideoRange') != 'hdr' &&
          range != 'hlg';
    }
    if (videoCodec != 'hevc' ||
        !caps.hevc ||
        depth > 10 ||
        number(video?['Width']) > 4096 ||
        number(video?['Height']) > 2160 ||
        number(video?['Level']) > 153 ||
        number(video?['RealFrameRate']) > 60) {
      return false;
    }
    final profile = _field(video, 'Profile').replaceAll(' ', '');
    if (profile.isNotEmpty && profile != 'main' && profile != 'main10') {
      return false;
    }
    if (baseLayerRange != null) return true;
    if (profile7 || number(video?['DvLevel']) > 7) return false;
    final dv = video?['DvProfile'];
    if (dv != null && dv != 0) {
      return caps.dolbyVision &&
          (dv == 5 ||
              dv == 8 && [1, 4].contains(video?['DvBlSignalCompatibilityId']));
    }
    return switch (range) {
      'hdr10' || 'hdr10plus' => caps.hdr10,
      'hlg' => caps.hlg,
      'dovi' || 'doviwithhdr10' || 'doviwithhlg' => caps.dolbyVision,
      '' || 'unknown' => _field(video, 'VideoRange') != 'hdr',
      'sdr' => true,
      _ => false,
    };
  }

  TvPlaybackStage get minimumStage {
    if (!playableVideo) return TvPlaybackStage.local;
    // An hvc1 MP4 can present a single-layer P8 stream as ordinary HEVC.
    // Let the local decoder inspect a Dolby-branded or unknown sample entry.
    if (profile7 ||
        baseLayerRange != null && _field(video, 'CodecTag') != 'hvc1' ||
        !_nativeContainers.contains(_field(raw, 'Container')) ||
        object(raw['RequiredHttpHeaders']).isNotEmpty ||
        convertsAudio ||
        audioIndex != _index(containerAudio)) {
      return TvPlaybackStage.local;
    }
    return TvPlaybackStage.direct;
  }

  // Only codec parameters go into diagnostics. Never include a source ID,
  // title, path, header, redirect, manifest URI, or arbitrary metadata.
  String get description {
    String token(Json? s, String key, Set<String> allowed) {
      final value = _field(s, key);
      return allowed.contains(value) ? value : '?';
    }

    String numeric(Json? s, String key) => s?[key] is num ? '${s![key]}' : '?';
    final codec = token(video, 'Codec', {
      'hevc',
      'h264',
      'vp9',
      'av1',
      'mpeg2video',
      'mpeg4',
      'vc1',
    });
    final container = token(raw, 'Container', {
      ..._nativeContainers,
      'mkv',
      'ts',
      'm2ts',
      'avi',
      'webm',
      'mpegts',
    });
    final color = token(video, 'VideoRangeType', {
      'sdr',
      'hdr10',
      'hdr10plus',
      'hlg',
      'dovi',
      'doviwithhdr10',
      'doviwithhlg',
      'doviwithel',
      'doviwithelhdr10plus',
    });
    final audios = audio
        .take(16)
        .map(
          (s) =>
              '${_index(s)}/${token(s, 'Codec', {..._nativeAudio, 'dts', 'truehd', 'flac', 'opus'})}/${numeric(s, 'Channels')}ch/${token(s, 'Profile', {'dts-hd ma', 'dts-hd hra', 'dts', 'truehd atmos', 'dolby truehd + dolby atmos', 'lc'})}',
        );
    return 'container=$container video=$codec ${numeric(video, 'Width')}x${numeric(video, 'Height')} '
        'fps=${numeric(video, 'RealFrameRate')} bitrate=${numeric(raw, 'Bitrate')} range=$color '
        'transfer=${token(video, 'ColorTransfer', {'smpte2084', 'arib-std-b67', 'bt709'})} '
        'primaries=${token(video, 'ColorPrimaries', {'bt2020', 'bt709'})} '
        'bl=${numeric(video, 'BlPresentFlag')} el=${numeric(video, 'ElPresentFlag')} compat=${numeric(video, 'DvBlSignalCompatibilityId')} '
        'dv=${numeric(video, 'DvProfile')}.${numeric(video, 'DvLevel')} depth=${numeric(video, 'BitDepth')} '
        'audio=[${audios.join(',')}] selected=$audioIndex hwHEVC=${caps.hevc}';
  }
}

Json tvDeviceProfile(
  TvDecoderCapabilities caps,
  int limit,
  TvMediaCompatibility? media,
) {
  final codecs = caps.hevc ? 'hevc,h264' : 'h264';
  final output = caps.hevc && media?.videoCodec != 'h264' ? codecs : 'h264';
  Json condition(String property, String value, String comparison) => {
    'Condition': comparison,
    'Property': property,
    'Value': value,
    'IsRequired': false,
  };
  return {
    'Name': 'Jellume Apple TV AVPlayer',
    'MaxStreamingBitrate': limit,
    'MaxStaticBitrate': limit,
    'DirectPlayProfiles': [
      {
        'Type': 'Video',
        'Container': _nativeContainers.join(','),
        'VideoCodec': codecs,
        'AudioCodec': _nativeAudio.join(','),
      },
    ],
    'TranscodingProfiles': [
      {
        'Type': 'Video',
        'Protocol': 'hls',
        'Container': 'mp4',
        'Context': 'Streaming',
        'VideoCodec': output,
        'AudioCodec': 'aac,ac3,eac3,alac,mp3',
        'MaxAudioChannels': '8',
        'EnableSubtitlesInManifest': false,
      },
    ],
    'CodecProfiles': [
      if (caps.hevc)
        {
          'Type': 'Video',
          'Codec': 'hevc',
          'Conditions': [
            condition(
              'VideoRangeType',
              media?.baseLayerRange ?? caps.ranges.join('|'),
              'EqualsAny',
            ),
            condition('VideoProfile', 'main|main 10|main10', 'EqualsAny'),
            condition('VideoBitDepth', '10', 'LessThanEqual'),
            condition('VideoLevel', '153', 'LessThanEqual'),
            condition('Width', '4096', 'LessThanEqual'),
            condition('Height', '2160', 'LessThanEqual'),
            condition('VideoFramerate', '60', 'LessThanEqual'),
          ],
        },
      {
        'Type': 'Video',
        'Codec': 'h264',
        'Conditions': [
          condition('VideoRangeType', 'SDR', 'EqualsAny'),
          condition('VideoBitDepth', '8', 'LessThanEqual'),
          condition('VideoLevel', '52', 'LessThanEqual'),
        ],
      },
    ],
    'SubtitleProfiles': [
      for (final format in ['srt', 'vtt'])
        {'Format': format, 'Method': 'External'},
    ],
  };
}
