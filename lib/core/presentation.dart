import 'api.dart';
import '../l10n/strings.dart';
import 'models.dart';
import 'state.dart';

Json videoStream(MediaItem item) =>
    [
      ...objects(item.data['MediaStreams']),
      ...objects(item.sources.firstOrNull?['MediaStreams']),
    ].where((s) => s['Type'] == 'Video').firstOrNull ??
    {};
String resolution(Json video, bool simple) {
  final width = number(video['Width']).toInt(),
      height = number(video['Height']).toInt();
  if (width <= 0 || height <= 0) return '';
  if (!simple) return '$width × $height';
  if (width >= 7680 || height >= 4320) return '8K';
  if (width >= 3840 || height >= 2160) return '4K';
  if (width >= 2560 || height >= 1440) return '1440p';
  if (width >= 1920 || height >= 1080) return '1080p';
  if (width >= 1280 || height >= 720) return '720p';
  return '${height}p';
}

String hdrLabel(Json video) {
  final range =
      '${video['VideoRangeType']} ${video['VideoRange']} ${video['ColorTransfer']}'
          .toUpperCase();
  if (RegExp(r'DOVI|DOLBY\s*VISION').hasMatch(range)) return 'Dolby Vision';
  if (RegExp(r'HDR10\+|HDR10PLUS').hasMatch(range)) return 'HDR10+';
  if (range.contains('HDR10')) return 'HDR10';
  if (range.contains('HLG')) return 'HLG';
  return RegExp(r'HDR|PQ|SMPTE2084|ARIB-STD-B67').hasMatch(range) ? 'HDR' : '';
}

bool isNewMedia(MediaItem item, {DateTime? now}) {
  final created = DateTime.tryParse(string(item.data['DateCreated']));
  if (created == null || item.played) return false;
  final age = (now ?? DateTime.now()).difference(created);
  return !age.isNegative && age <= const Duration(days: 7);
}

String formatSize(double bytes) {
  if (bytes <= 0) return '';
  if (bytes >= 1073741824) {
    return '${(bytes / 1073741824).toStringAsFixed(1)} GB';
  }
  return '${(bytes / 1048576).toStringAsFixed(1)} MB';
}

List<String> listMetadata(
  MediaItem item,
  AppState app, [
  AppStrings strings = AppStrings.source,
]) {
  final video = videoStream(item);
  final folderDate = DateTime.tryParse(string(item.data['DateCreated']))
      ?.toLocal();
  return [
    if (app.flag('showFolderTime') &&
        (item.isContainer || item.isSeries) &&
        folderDate != null)
      '${folderDate.year}-${folderDate.month.toString().padLeft(2, '0')}-${folderDate.day.toString().padLeft(2, '0')}',
    if (app.flag('showMediaDuration') && item.duration.inMinutes > 0)
      strings.text('{0} 分钟', [item.duration.inMinutes]),
    if (app.flag('showResolution'))
      resolution(video, app.flag('simplifyResolution')),
  ].where((s) => s.isNotEmpty).toList();
}

({String? primary, String? fallback}) previewUrls(
  MediaApi api,
  MediaItem item,
  AppState app,
  bool landscape,
) {
  if (!app.flag('showPreviewImage')) return (primary: null, fallback: null);
  final cover = landscape ? api.artwork(item, 'Thumb') : api.artwork(item);
  if (app.flag('preferEmbeddedCover') && cover != null || item.ticks <= 0) {
    return (primary: cover, fallback: null);
  }
  final target =
      item.ticks * app.value('previewTimePercent').clamp(0, 100) / 100;
  final chapters =
      item.chapters.indexed
          .where(
            (e) =>
                e.$2['ImageTag'] != null && e.$2['StartPositionTicks'] is num,
          )
          .toList()
        ..sort(
          (a, b) => (number(a.$2['StartPositionTicks']) - target)
              .abs()
              .compareTo((number(b.$2['StartPositionTicks']) - target).abs()),
        );
  if (chapters.isEmpty) return (primary: cover, fallback: null);
  final chapter = chapters.first;
  return (
    primary: api.image(
      item.id,
      'Chapter',
      index: chapter.$1,
      tag: string(chapter.$2['ImageTag']),
    ),
    fallback: cover,
  );
}

class SourceSummary {
  final String quality, range, audio, size, bitrate, container;
  SourceSummary._(
    this.quality,
    this.range,
    this.audio,
    this.size,
    this.bitrate,
    this.container,
  );

  factory SourceSummary(Json source, {Json fallback = const {}}) {
    final streams = objects(source['MediaStreams']);
    final tracks = streams.isEmpty
        ? objects(fallback['MediaStreams'])
        : streams;
    final video =
        tracks
            .where((s) => s['Type'] == 'Video' && s['IsExternal'] != true)
            .firstOrNull ??
        <String, dynamic>{};
    final audio = tracks.where((s) => s['Type'] == 'Audio');
    final track =
        audio
            .where(
              (s) =>
                  s['Index'] != null &&
                  s['Index'] == source['DefaultAudioStreamIndex'],
            )
            .firstOrNull ??
        audio.where((s) => s['IsDefault'] == true).firstOrNull ??
        audio.firstOrNull ??
        <String, dynamic>{};
    final hdr = hdrLabel(video);
    final sdr = [
      video['VideoRangeType'],
      video['VideoRange'],
    ].any((v) => string(v).toUpperCase() == 'SDR');
    final rate = [
      source['Bitrate'],
      source['BitRate'],
      fallback['Bitrate'],
      video['BitRate'],
    ].map((v) => number(v)).where((n) => n > 0).firstOrNull;
    final height = number(video['Height']).toInt();
    final quality = resolution(video, true);
    return SourceSummary._(
      quality.isEmpty && height > 0 ? '${height}p' : quality,
      hdr.isNotEmpty
          ? hdr
          : sdr
          ? 'SDR'
          : '',
      _audioLabel(track),
      formatSize(number(source['Size'], number(fallback['Size']))),
      rate == null ? '' : '${(rate / 1000000).toStringAsFixed(2)} Mbps',
      string(source['Container'], string(fallback['Container'])).toUpperCase(),
    );
  }

  static String _audioLabel(Json track) {
    final description = [
      'DisplayTitle',
      'Title',
      'Profile',
      'Codec',
    ].map((k) => string(track[k])).join(' ');
    if (RegExp(r'\bAtmos\b', caseSensitive: false).hasMatch(description)) {
      return 'Dolby Atmos';
    }
    return switch (string(track['Codec']).toLowerCase()) {
      'ac3' || 'ac-3' => 'Dolby Digital',
      'eac3' || 'e-ac-3' => 'Dolby Digital Plus',
      'truehd' => 'Dolby TrueHD',
      _ => string(track['Codec']).toUpperCase(),
    };
  }
}
