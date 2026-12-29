import '../../l10n/strings.dart';
import '../api.dart';
import '../client_identity.dart';
import '../models.dart';
import '../state.dart';

/// The phone receives exactly the editable fields for this TV. It never sees
/// the complete preferences map (which also contains per-season data).
class TvPreferences {
  TvPreferences({required this.appleTv, required this.directMediaCodec});
  final bool appleTv, directMediaCodec;

  late final groups = <String, List<_Field>>{
    '通用': [
      _Field(
        'language',
        '语言',
        options: appLanguageValues,
        labels: appLanguageNames,
      ),
      const _Field(
        'themeMode',
        '外观',
        options: ['system', 'light', 'dark'],
        labels: ['跟随系统', '浅色', '深色'],
      ),
      const _Field('accentColor', '主题强调色', options: accentPresets),
      _Field(
        defaultModuleSetting,
        '默认打开',
        options: List.unmodifiable(AppModule.values.map((module) => module.id)),
        labels: List.unmodifiable(
          AppModule.values.map((module) => module.title),
        ),
      ),
    ],
    '高级设置': [
      for (final field in IdentityField.values) _Field(field.key, field.label),
    ],
    '列表': const [
      _Field(
        'libraryCoverSource',
        '封面来源',
        options: ['server', 'collage'],
        labels: ['服务器封面', '库内封面拼图'],
      ),
      _Field('thumbnailFill', '缩略图铺满'),
      _Field('showPreviewImage', '显示预览图片'),
      _Field('showPlayProgress', '显示播放进度'),
      _Field('showMediaDuration', '显示媒体时长'),
      _Field('showResolution', '显示分辨率'),
      _Field('simplifyResolution', '简化分辨率'),
      _Field('showNewBadge', '最近添加标记'),
      _Field('showHdrBadge', 'HDR 标记'),
      _Field('showFolderTime', '显示文件夹日期'),
      _Field('preferEmbeddedCover', '优先使用媒体封面'),
      _Field('previewTimePercent', '章节预览位置', min: 0, max: 100, unit: '%'),
      _Field('sortFoldersSeparately', '文件夹优先排序'),
    ],
    '网络设置': const [_Field(networkSetting, 'HTTP 连接提醒')],
    '播放': [
      const _Field('resumeFromLastPosition', '从上次位置继续播放'),
      const _Field('smartContinuation', '智能续播与自动连播'),
      const _Field('rewindSeconds', '后退间隔', min: 5, max: 120, unit: 's'),
      const _Field('forwardSeconds', '前进间隔', min: 5, max: 120, unit: 's'),
      _Field(
        appleTv ? tvForwardCacheSetting : forwardCacheSetting,
        '预读缓存上限',
        min: 1,
        max: 8192,
        unit: 'MiB',
      ),
      _Field(
        appleTv ? tvBackCacheSetting : backCacheSetting,
        '回退缓存上限',
        min: 1,
        max: 8192,
        unit: 'MiB',
      ),
    ],
    '播放界面': [
      const _Field('skipSegmentButton', '显示跳过片头片尾按钮'),
      const _Field('showSkipButtons', '显示快进快退按钮'),
      const _Field('showSwitchMediaButton', '显示上一个 / 下一个视频按钮'),
      if (!appleTv) const _Field('showScreenshotButton', '显示截图入口'),
      const _Field('subtitlesInMenu', '将字幕移到更多菜单'),
      const _Field('danmakuInMenu', '将弹幕移到更多菜单'),
    ],
    if (!appleTv)
      '视频': [
        const _Field('preferHwDecode', '优先硬件加速'),
        if (directMediaCodec)
          const _Field('preferDirectMediaCodec', '优先使用 MediaCodec 直接解码'),
        const _Field('tvSkia', 'Skia 兼容模式'),
        const _Field(
          'screenshotFormat',
          '截图格式',
          options: ['jpg', 'png'],
          labels: ['JPEG', 'PNG'],
        ),
      ],
    '音频': const [
      _Field('rememberAudioTrack', '记住选择的音轨'),
      _Field(
        'preferredAudioLanguage',
        '偏好音频语言',
        options: ['auto', 'chi', 'eng', 'jpn'],
        labels: ['默认', '中文', '英文', '日语'],
      ),
    ],
    '字幕': const [
      _Field('rememberSubtitle', '记住选择的字幕'),
      _Field(
        'preferredSubtitleLanguage',
        '偏好字幕语言',
        options: ['auto', 'zh-Hans', 'zh-Hant', 'eng', 'off'],
        labels: ['默认', '简体中文', '繁体中文', '英文', '关闭字幕'],
      ),
      _Field(
        'externalSubtitleRule',
        '外挂字幕规则',
        options: ['sameFolderSameName', 'sameFolder', 'none'],
        labels: ['同目录同名', '同目录', '不加载'],
      ),
    ],
    '弹幕': const [
      _Field('danmakuEnabled', '启用弹幕'),
      _Field(
        'danmakuSource',
        '默认来源',
        options: ['server', 'api'],
        labels: ['服务器插件', '自定义 API'],
      ),
      _Field('danmakuApiUrl', '弹弹play 兼容 API 地址'),
      _Field(
        'danmakuOpacity',
        '不透明度',
        min: .1,
        max: 1,
        step: .01,
        scale: 100,
        unit: '%',
      ),
      _Field('danmakuFontSize', '字号', min: 12, max: 48),
      _Field(
        'danmakuArea',
        '显示区域',
        min: .25,
        max: 1,
        step: .01,
        scale: 100,
        unit: '%',
      ),
      _Field(
        'danmakuDuration',
        '显示时长',
        min: 4,
        max: 20,
        step: .1,
        scale: AppState.danmakuDurationScale,
        unit: 's',
      ),
      _Field('danmakuOffset', '时间偏移', min: -600, max: 600, unit: 's'),
    ],
  };

  late final _fields = {
    for (final group in groups.values)
      for (final field in group) field.key: field,
  };

  Json describe() => {
    for (final entry in groups.entries)
      entry.key: [for (final field in entry.value) field.descriptor],
  };

  Json read(Json current) => {
    for (final field in _fields.values)
      field.key: field.read(current[field.key]),
  };

  Json apply(Json current, Json patch) {
    final result = {...current};
    for (final entry in patch.entries) {
      final field = _fields[entry.key];
      if (field == null) throw const FormatException('无效的配置项');
      result[field.key] = field.validate(entry.value);
    }
    if (patch.containsKey('preferDirectMediaCodec') &&
        result['preferHwDecode'] != true) {
      throw const FormatException('无效的配置项');
    }
    return result;
  }
}

class _Field {
  const _Field(
    this.key,
    this.title, {
    this.options,
    this.labels,
    this.min,
    this.max,
    this.unit,
    this.step = 1,
    this.scale = 1,
  });
  final String key, title;
  final List<Object>? options;
  final List<String>? labels;
  final num? min, max;
  final num step, scale;
  final String? unit;
  Json get descriptor => {
    'key': key,
    'title': title,
    if (IdentityField.byKey[key] case final field?) ...{
      'placeholder': field.fallback,
      'maxLength': field.maxLength,
    },
    if (options != null) 'options': options,
    if (labels != null) 'labels': labels,
    if (min != null) ...{
      'min': min,
      'max': max,
      'step': step,
      'unit': unit,
      'scale': scale,
    },
  };

  Object read(Object? value) {
    try {
      return validate(value);
    } on FormatException {
      // Do not send malformed legacy values, especially URLs containing tokens.
      return AppState.defaults[key]!;
    }
  }

  Object validate(Object? value) {
    if (options != null) {
      if (options!.contains(value)) return options![options!.indexOf(value!)];
    } else if (min != null) {
      if (value is num &&
          value.isFinite &&
          value >= min! &&
          value <= max! &&
          (step != 1 || value == value.toInt())) {
        return step == 1 ? value.toInt() : value.toDouble();
      }
    } else if (IdentityField.byKey[key] case final field?) {
      final normalized = field.normalize(value);
      if (normalized != null) return normalized;
    } else if (key == 'danmakuApiUrl') {
      if (value is String &&
          value.length <= 8192 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
        if (value.trim().isNotEmpty) normalizeAddress(value);
        return value.trim();
      }
    } else if (value is bool) {
      return value;
    }
    throw const FormatException('无效的配置项');
  }
}
