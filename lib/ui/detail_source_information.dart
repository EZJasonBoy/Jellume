part of 'detail.dart';

Widget _traktInformation(BuildContext context, TraktMatch status, Json? ids) {
  final label = switch (status) {
    TraktMatch.missingId => context.tr('服务器未提供可匹配的影片编号'),
    TraktMatch.conflictingIds => context.tr('影片编号不一致'),
    TraktMatch.missingRuntime => context.tr('服务器未提供片长'),
    TraktMatch.differentEdition => context.tr('片长相差超过 5%，已暂停自动续播'),
    TraktMatch.checking => context.tr('正在核对进度'),
    TraktMatch.unavailable => context.tr('暂时无法获取续播记录'),
    TraktMatch.noPosition => context.tr('未找到对应的续播记录'),
    TraktMatch.matched => context.tr('已匹配续播进度'),
    TraktMatch.estimated => context.tr('已估算续播位置，播放前核对片长'),
    TraktMatch.choose => context.tr('播放前选择续播位置'),
    TraktMatch.server => context.tr('采用当前服务器的进度'),
  };
  final parts = [
    'Trakt',
    label,
    if (ids?['tmdb'] != null) 'TMDB ${ids!['tmdb']}',
    if (ids?['imdb'] != null) 'IMDb ${ids!['imdb']}',
    if (ids?['tvdb'] != null) 'TVDB ${ids!['tvdb']}',
  ];
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Text(
      parts.join(' · '),
      style: TextStyle(color: secondaryText(context)),
    ),
  );
}

Map<String, String> _sourceOptions(BuildContext context, List<Json> sources) {
  String name(Json source) {
    final title = string(source['Name']).trim();
    final container = string(source['Container']).trim();
    if (title.isNotEmpty) return title;
    return container.isEmpty ? context.tr('媒体文件') : container;
  }

  final names = sources.map(name).toList();
  final seen = <String>{};
  final duplicates = names.where((title) => !seen.add(title)).toSet();
  final options = <String, String>{};
  for (final (index, source) in sources.indexed) {
    final title = names[index];
    options[string(source['Id'])] = duplicates.contains(title)
        ? [
            '$title #${index + 1}',
            formatSize(number(source['Size'])),
          ].where((part) => part.isNotEmpty).join(' · ')
        : title;
  }
  return options;
}

class SourceInformation extends StatelessWidget {
  final Json source, fallback;
  final bool expanded;
  const SourceInformation({
    super.key,
    required this.source,
    this.fallback = const {},
    this.expanded = false,
  });

  @override
  Widget build(BuildContext context) {
    final sourceStreams = objects(source['MediaStreams']);
    final streams = sourceStreams.isEmpty
        ? objects(fallback['MediaStreams'])
        : sourceStreams;
    final video = streams.where((s) => s['Type'] == 'Video').firstOrNull ?? {};
    final bitrate = number(source['Bitrate'], number(video['BitRate']));
    String tracks(String type) => streams
        .where((s) => s['Type'] == type)
        .map(
          (s) => string(
            s['DisplayTitle'],
            string(s['Language'], string(s['Codec'])),
          ),
        )
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final summary = {
      context.tr('分辨率'): resolution(video, false),
      context.tr('编码'): string(video['Codec']).toUpperCase(),
      context.tr('码率'): bitrate > 0
          ? '${(bitrate / 1000000).toStringAsFixed(2)} Mbps'
          : '',
      context.tr('大小'): formatSize(
        number(source['Size'], number(fallback['Size'])),
      ),
      context.tr('音轨'): tracks('Audio'),
      context.tr('字幕'): tracks('Subtitle'),
    };
    final fps = number(
      video['RealFrameRate'],
      number(video['AverageFrameRate']),
    );
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      initiallyExpanded: expanded,
      title: Text(string(source['Name'], context.tr('媒体文件'))),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in summary.entries)
          if (entry.value.isNotEmpty) _MediaField(entry.key, entry.value),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(context.tr('高级技术信息')),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (fps > 0)
              _MediaField(
                context.tr('帧率'),
                '${double.parse(fps.toStringAsFixed(3))} fps',
              ),
            for (final key in [
              'Path',
              'Container',
              'Size',
              'Bitrate',
              'Protocol',
            ])
              if (source[key] != null) _MediaField(key, '${source[key]}'),
            for (final stream in streams)
              ExpansionTile(
                title: Text(
                  string(stream['DisplayTitle'], string(stream['Type'])),
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final entry in stream.entries)
                    if (entry.value != null &&
                        entry.value is! Map &&
                        entry.value is! List)
                      _MediaField(entry.key, '${entry.value}'),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

class _MediaField extends StatelessWidget {
  final String label, value;
  const _MediaField(this.label, this.value);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: SelectableText.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label  ',
            style: TextStyle(
              color: secondaryText(context),
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: value),
        ],
      ),
    ),
  );
}
