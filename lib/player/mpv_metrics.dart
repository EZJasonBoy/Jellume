/// A small, fixed set of read-only libmpv properties. Do not query paths,
/// metadata, track lists, devices or the full demuxer state.
final class MpvMetrics {
  MpvMetrics._(this._values, this._clocks);

  final Map<String, Object> _values;
  // Positions stay in memory for one comparison. Neither the values nor
  // their differences may enter a snapshot, log, tag or persisted report.
  final Map<String, double> _clocks;
  static const _clockProperties = {
    'time-pos': 'mpv_clock',
    'audio-pts': 'audio_clock',
  };
  static const counters = {
    'decoder-frame-drop-count': 'decoder_drops',
    'frame-drop-count': 'output_drops',
    'mistimed-frame-count': 'mistimed',
    'vo-delayed-frame-count': 'delayed',
  };
  static const _flags = {
    'paused-for-cache': 'cache_pause',
    'cache-on-disk': 'cache_on_disk',
    'cache-pause-initial': 'cache_pause_initial',
    'demuxer-cache-idle': 'cache_idle',
    'demuxer-cache-state/underrun': 'cache_underrun',
    'display-sync-active': 'display_sync',
    'seeking': 'seeking',
    'vo-configured': 'vo_configured',
    'idle-active': 'idle',
    'core-idle': 'core_idle',
    'eof-reached': 'eof',
    'demuxer-cache-state/eof': 'cache_eof',
    'seekable': 'seekable',
  };
  static const _rates = {
    'estimated-vf-fps': 'estimated_vf_fps',
    'container-fps': 'container_fps',
    'display-fps': 'display_fps',
  };
  static const _sizes = {
    'demuxer-cache-state/fw-bytes': 'forward_mib',
    'demuxer-cache-state/file-cache-bytes': 'disk_mib',
  };
  static const _labels = {
    'framedrop': {'vo', 'decoder', 'decoder+vo', 'vo+decoder', 'no', 'yes'},
    'current-vo': {'gpu', 'gpu-next', 'mediacodec_embed', 'libmpv', 'null'},
    'current-ao': {
      'audiotrack',
      'opensles',
      'aaudio',
      'audiounit',
      'coreaudio',
      'null',
    },
    'hwdec-current': {
      'mediacodec',
      'mediacodec-copy',
      'videotoolbox',
      'videotoolbox-copy',
      'no',
    },
  };

  static Future<MpvMetrics> read(
    Future<String> Function(String name) get, {
    required bool Function() current,
    bool includeClocks = true,
  }) async {
    final values = <String, String>{};
    for (final name in [
      ...counters.keys,
      'vid',
      'aid',
      if (includeClocks) ..._clockProperties.keys,
      'avsync',
      'video-bitrate',
      'audio-bitrate',
      'demuxer-cache-duration',
      ..._flags.keys,
      ..._sizes.keys,
      ..._rates.keys,
      ..._labels.keys,
    ]) {
      if (!current()) break;
      try {
        final raw = await get(name);
        if (raw.isNotEmpty && raw.length <= 32) values[name] = raw;
      } catch (_) {
        // A property can be unavailable for this renderer, file or build.
      }
    }
    return MpvMetrics.parse(values);
  }

  factory MpvMetrics.parse(Map<String, String> values) {
    double? decimal(String name) => double.tryParse(values[name] ?? '');
    return MpvMetrics._(
      {
        for (final key in const {'vid', 'aid'})
          if (values[key] case final raw?
              when raw == 'no' || (int.tryParse(raw) ?? 0) > 0)
            (key == 'vid' ? 'video_selected' : 'audio_selected'): raw != 'no',
        for (final entry in counters.entries)
          if (int.tryParse(values[entry.key] ?? '') case final n?
              when n >= 0 && n <= 0x7fffffff)
            entry.value: n,
        for (final entry in _flags.entries)
          if (values[entry.key] case final raw?
              when raw == 'yes' || raw == 'no')
            entry.value: raw == 'yes',
        for (final entry in _sizes.entries)
          if (int.tryParse(values[entry.key] ?? '') case final n?
              when n >= 0 && n <= 64 * 1024 * 1024 * 1024)
            entry.value: n ~/ 1048576,
        for (final entry in _rates.entries)
          if (decimal(entry.key) case final n? when n > 0 && n <= 480)
            entry.value: (n * 1000).round() / 1000,
        for (final entry in _labels.entries)
          if (values[entry.key] case final raw? when entry.value.contains(raw))
            entry.key: raw,
        if (decimal('video-bitrate') case final n?
            when n > 0 && n <= 2000000000)
          'video_mbps': (n / 1000000).round(),
        if (decimal('audio-bitrate') case final n? when n > 0 && n <= 100000000)
          'audio_kbps': (n / 10000).round() * 10,
        if (decimal('avsync') case final n? when n.abs() <= 60)
          'av_sync_ms': (n * 1000).round(),
        if (decimal('demuxer-cache-duration') case final n?
            when n >= 0 && n <= 3600)
          'demux_cache_ms': (n * 1000).round(),
      },
      {
        for (final entry in _clockProperties.entries)
          if (decimal(entry.key) case final value? when value.isFinite)
            entry.value: value,
      },
    );
  }

  int? get cacheMs => _values['demux_cache_ms'] as int?;
  int? get videoMbps => _values['video_mbps'] as int?;
  int? get avSyncMs => _values['av_sync_ms'] as int?;
  bool get seeking => _values['seeking'] == true;
  bool get waiting => _values['cache_pause'] == true;
  bool get outputUnavailable =>
      _values['video_selected'] == false ||
      _values['vo_configured'] == false ||
      _values['current-vo'] == 'null';
  String? get hwdec => _values['hwdec-current'] as String?;
  Map<String, Object> snapshot() => {
    ..._values,
    'decoder_counter_available': _values.containsKey('decoder_drops'),
    'output_counter_available': _values.containsKey('output_drops'),
  };

  Map<String, String> motionSince(MpvMetrics? previous) => {
    if (!seeking && previous != null && !previous.seeking)
      for (final entry in _clocks.entries)
        if (previous._clocks[entry.key] case final before?)
          entry.key: entry.value > before
              ? 'advanced'
              : entry.value == before
              ? 'unchanged'
              : 'backward',
  };

  /// A seek, reload or backend change can reset a counter. Missing readings
  /// cannot establish a zero count or a delta against an earlier sample.
  Map<String, int> deltas(MpvMetrics? previous) => {
    for (final key in counters.values)
      if (_values[key] case final int n)
        if (previous?._values[key] case final int old when n >= old)
          key: n - old,
  };
}
