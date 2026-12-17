import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'models.dart';
import 'subtitles.dart';
import 'tvos_media_compatibility.dart' show tvAudioLanguage;

String _digest(Object value) => base64Url.encode(
  const DartSha256().hashSync(utf8.encode(jsonEncode(value))).bytes,
);

/// Never persist a delivery URI, track ordinal, raw title or service credentials.
class TrackFeatures {
  final Json fields;
  TrackFeatures._(this.fields);

  factory TrackFeatures(
    String? language,
    String? title, {
    Json? stream,
    bool? external,
  }) {
    final label = {title, stream?['Title'], stream?['DisplayTitle']}
        .whereType<String>()
        .map((s) => s.trim().toLowerCase())
        .toSet()
        .join(' ')
        .replaceAll(RegExp(r'\bs\d+e\d+\b|\b\d+\b'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final raw = string(stream?['Language']);
    final lang = tvAudioLanguage(raw.isEmpty || raw == 'und' ? language : raw);
    final script = matchesSubtitleLanguage('$raw $language $label', 'zh-Hans')
        ? 'hans'
        : matchesSubtitleLanguage('$raw $language $label', 'zh-Hant')
        ? 'hant'
        : '';
    return TrackFeatures._({
      'language': lang == 'und' ? '' : lang,
      'title': label.isEmpty ? '' : _digest(label),
      'script': script,
      'external': external ?? stream?['IsExternal'],
      'forced': stream?['IsForced'] == true || label.contains('forced'),
      'sdh': stream?['IsHearingImpaired'] == true || label.contains('sdh'),
      'commentary':
          stream?['IsCommentary'] == true ||
          label.contains('commentary') ||
          label.contains('评论音轨'),
      'codec': string(stream?['Codec']).toLowerCase(),
    });
  }

  int _score(TrackFeatures other) {
    final b = other.fields;
    final title = fields['title'] != '' && fields['title'] == b['title'];
    final language =
        fields['language'] != '' && fields['language'] == b['language'];
    if (!language && !title) return 0;
    for (final key in ['language', 'script', 'forced', 'commentary']) {
      if (fields[key] != '' && b[key] != '' && fields[key] != b[key]) return 0;
    }
    return 1 +
        (title ? 16 : 0) +
        (language ? 8 : 0) +
        (fields['script'] == b['script'] ? 4 : 0) +
        (fields['sdh'] == b['sdh'] ? 2 : 0) +
        (fields['external'] == b['external'] ? 1 : 0) +
        (fields['codec'] == b['codec'] ? 1 : 0);
  }

  T? match<T>(Iterable<T> tracks, TrackFeatures Function(T) describe) {
    T? result;
    var best = 0;
    for (final track in tracks) {
      final score = _score(describe(track));
      if (score > best) {
        result = track;
        best = score;
      } else if (score == best) {
        result = null;
      }
    }
    return result;
  }
}

typedef CaptionChoice = ({int source, String? target});

class SeasonCaptions {
  final List<CaptionChoice> choices;
  final String? serviceId;
  final bool authorized;
  final String? consentId;
  SeasonCaptions(this.choices, this.serviceId, this.authorized, this.consentId);

  AiService? service(List<AiService> services) =>
      services.where((s) => _digest(s) == serviceId).firstOrNull;
}

class SeriesPreferences {
  final SharedPreferences _store;
  final String _series;
  final String? _season;
  SeriesPreferences._(this._store, this._series, this._season);

  static SeriesPreferences? forItem(
    SharedPreferences store,
    Server server,
    MediaItem item,
  ) {
    if (!item.isEpisode || item.seriesId.isEmpty) return null;
    final key =
        'series/v1/${_digest([server.id, server.address, server.userId, item.seriesId])}';
    final seasonId = string(item.data['SeasonId']);
    final season = item.seasonNumber ?? (seasonId.isEmpty ? null : seasonId);
    return SeriesPreferences._(
      store,
      key,
      season == null ? null : '$key/${_digest(season)}',
    );
  }

  bool get hasSeason => _season != null;
  double? get rate {
    final value = _store.get('$_series/rate');
    return value is double && value >= .5 && value <= 3 ? value : null;
  }

  Future<bool> saveRate(double value) =>
      _store.setDouble('$_series/rate', value);
  int get delay {
    final value = hasSeason ? _store.get('$_season/delay') : null;
    return value is int ? value : 0;
  }

  Future<bool> saveDelay(int value) => value == 0
      ? _store.remove('${_season!}/delay')
      : _store.setInt('${_season!}/delay', value);

  Json _read(String key) {
    final raw = _store.get(key);
    if (raw is! String) return {};
    try {
      return object(jsonDecode(raw));
    } on FormatException {
      return {};
    }
  }

  TrackFeatures? get audio {
    final value = _read('$_series/audio');
    return value.isEmpty ? null : TrackFeatures._(value);
  }

  Future<bool> saveAudio(TrackFeatures? track) => track == null
      ? _store.remove('$_series/audio')
      : _store.setString('$_series/audio', jsonEncode(track.fields));

  Json get _sub => hasSeason ? _read('$_season/sub') : {};
  bool get subtitlesOff => _sub['off'] == true;
  TrackFeatures? get subtitle {
    final value = object(_sub['track']);
    return value.isEmpty ? null : TrackFeatures._(value);
  }

  Future<bool> saveSubtitle(TrackFeatures? track) => _store.setString(
    '${_season!}/sub',
    jsonEncode(track == null ? {'off': true} : {'track': track.fields}),
  );

  Future<bool> saveCaptions(
    List<CaptionChoice> choices,
    List<TrackFeatures> sources,
    AiService? service, {
    required bool authorize,
  }) {
    if (choices.any((c) => c.source >= sources.length)) {
      return _store.remove('${_season!}/sub');
    }
    return _store.setString(
      '${_season!}/sub',
      jsonEncode({
        'choices': [
          for (final c in choices)
            {
              if (c.source >= 0) 'track': sources[c.source].fields,
              'target': c.target,
            },
        ],
        if (service != null) 'service': _digest(service),
        'authorized': service != null && authorize,
        if (authorize && service?.consentId != null) 'consentId': service!.consentId,
      }),
    );
  }

  SeasonCaptions? captions(List<TrackFeatures> sources) {
    final data = _sub;
    final entries = objects(data['choices']);
    if (entries.length != 2) return null;
    final result = <CaptionChoice>[];
    for (final entry in entries) {
      final target = entry['target'];
      if (target != null && !translationLanguages.contains(target)) return null;
      final index = entry['track'] == null
          ? -1
          : TrackFeatures._(object(entry['track']))
                .match(Iterable.generate(sources.length), (i) => sources[i]);
      if (index == null || index < 0 && target != null) return null;
      result.add((source: index, target: target as String?));
    }
    final service = data['service'];
    return SeasonCaptions(
      result,
      service is String ? service : null,
      data['authorized'] == true,
      data['consentId'] is String ? data['consentId'] as String : null,
    );
  }
}
