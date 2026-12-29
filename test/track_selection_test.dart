import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/series_preferences.dart';
import 'package:jellume/core/subtitles.dart';
import 'package:jellume/player/track_selection.dart';
import 'package:media_kit/media_kit.dart';

ServerSubtitle _server(
  int index, {
  String language = 'eng',
  bool external = true,
}) => ServerSubtitle(
  index: index,
  isExternal: external,
  language: language,
  title: language == 'eng' ? 'English' : language,
  uri: Uri.parse('https://fixture.invalid/$index.srt'),
);

TrackSelection _tracks({
  List<AudioTrack> audio = const [],
  List<SubtitleTrack> native = const [],
  List<ServerSubtitle> server = const [],
  List<Json> streams = const [],
  int? defaultIndex,
  bool usesSourceTracks = true,
  Map<String, int> downloaded = const {},
}) => TrackSelection(
  {'MediaStreams': streams, 'DefaultSubtitleStreamIndex': defaultIndex},
  Tracks(
    audio: [AudioTrack.auto(), AudioTrack.no(), ...audio],
    subtitle: [SubtitleTrack.auto(), SubtitleTrack.no(), ...native],
  ),
  usesSourceTracks: usesSourceTracks,
  serverSubtitleIndices: downloaded,
  serverSubtitles: () => server,
);

SubtitleChoice _subtitle(
  TrackSelection tracks, {
  String? saved,
  String language = 'auto',
  String active = 'no',
  bool remember = true,
  bool remote = false,
  bool serverOnly = false,
}) => tracks.chooseSubtitle(
  saved: saved,
  remember: remember,
  language: language,
  activeId: active,
  remoteOrStrm: remote,
  serverOnly: serverOnly,
);

void main() {
  test('audio waits for real tracks and pins only ID or series matches', () {
    expect(_tracks().hasAudio, isFalse);
    const english = AudioTrack('1', 'English', 'eng');
    const japanese = AudioTrack('2', null, null);
    final tracks = _tracks(
      audio: [english, japanese],
      streams: [
        {'Type': 'Audio', 'Index': 0, 'IsExternal': true},
        {'Type': 'Audio', 'Index': 3, 'Language': 'eng'},
        {'Type': 'Audio', 'Index': 9, 'Language': 'jpn'},
      ],
    );
    expect(tracks.hasAudio, isTrue);
    final series = TrackFeatures('ja', null);
    for (final (id, features, expected, pinned) in [
      ('1', series, english, true),
      ('missing', series, japanese, true),
      ('no', null, english, false),
    ]) {
      expect(
        tracks.chooseAudio(pinnedId: id, series: features, language: 'ENGLISH'),
        (track: expected, pinned: pinned),
      );
    }
    expect(
      tracks.chooseAudio(pinnedId: 'auto', series: null, language: 'auto'),
      isNull,
    );
  });

  const english = SubtitleTrack('1', 'English', 'eng');
  const chinese = SubtitleTrack('2', null, 'chi');
  const embedded = [
    {'Type': 'Subtitle', 'Index': 7, 'IsExternal': false},
    {'Type': 'Subtitle', 'Index': 8, 'IsExternal': true},
    {
      'Type': 'Subtitle',
      'Index': 12,
      'IsExternal': false,
      'DisplayLanguage': '繁體中文',
    },
  ];

  test('legacy server IDs wait for embedded tracks and prefer delivery', () {
    SubtitleChoice restore(TrackSelection tracks) =>
        _subtitle(tracks, saved: 'server:12');
    expect(_subtitle(_tracks()), UnchangedSubtitle.wait);
    expect(
      restore(_tracks(native: [english], streams: embedded)),
      UnchangedSubtitle.wait,
    );
    final native = _tracks(native: [english, chinese], streams: embedded);
    expect((restore(native) as NativeSubtitleChoice).track, chinese);
    final delivered = _tracks(
      native: [chinese],
      streams: embedded,
      server: [_server(12)],
    );
    final choice = restore(delivered) as ServerSubtitleChoice;
    expect(choice.track.index, 12);
    expect(choice.background, isFalse);
    expect(_subtitle(native, saved: 'missing'), UnchangedSubtitle.keep);
    expect(_subtitle(native, saved: 'server:invalid'), UnchangedSubtitle.keep);
  });

  test('remuxed and downloaded tracks are never mapped by source ordinal', () {
    for (final tracks in [
      _tracks(native: [chinese], streams: embedded, usesSourceTracks: false),
      _tracks(native: [chinese], streams: embedded, downloaded: {'2': 8}),
      _tracks(native: [SubtitleTrack.uri('2')], streams: embedded),
      _tracks(native: [SubtitleTrack.data('2')], streams: embedded),
    ]) {
      expect(_subtitle(tracks, saved: 'server:12'), UnchangedSubtitle.wait);
    }
  });

  for (final saved in ['no', 'server:8']) {
    test('disabled subtitle memory ignores $saved while waiting for mpv', () {
      SubtitleChoice choose(List<SubtitleTrack> native) => _subtitle(
        _tracks(native: native, server: [_server(8)]),
        saved: saved,
        remember: false,
        language: 'eng',
      );
      expect(choose([]), UnchangedSubtitle.wait);
      expect((choose([english]) as NativeSubtitleChoice).track, english);
    });
  }

  test(
    'STRM sidecars prefer the source default, then marked, then first text',
    () {
      for (final (index, marked, expected) in [
        (6, true, 6),
        (2, true, 5),
        (1, false, 4),
      ]) {
        final tracks = _tracks(
          defaultIndex: index,
          streams: [
            {'Type': 'Subtitle', 'Index': 2, 'IsTextSubtitleStream': false},
            {'Type': 'Subtitle', 'Index': 5, 'IsDefault': marked},
          ],
          server: [
            _server(1, external: false),
            for (final i in [2, 4, 5, 6]) _server(i),
          ],
        );
        final choice = _subtitle(
          tracks,
          saved: 'auto',
          remote: true,
        ) as ServerSubtitleChoice;
        expect(choice.track.index, expected);
        expect(choice.background, isTrue);
      }
    },
  );

  test(
    'STRM respects active subtitles and script labels on embedded streams',
    () {
      final tracks = _tracks(
        native: [english, chinese],
        streams: embedded,
        server: [
          _server(8, language: 'zh-Hant'),
          _server(9, language: 'zh-Hans'),
        ],
      );
      expect(
        _subtitle(tracks, remote: true, active: '1'),
        UnchangedSubtitle.keep,
      );
      final traditional = _subtitle(tracks, remote: true, language: 'zh-Hant');
      expect((traditional as NativeSubtitleChoice).track, chinese);
      final simplified = _subtitle(tracks, remote: true, language: 'zh-Hans');
      expect((simplified as ServerSubtitleChoice).track.index, 9);
      expect(_subtitle(tracks, language: 'zh-Hans'), UnchangedSubtitle.keep);
      final disabled = _subtitle(tracks, remote: true, saved: 'no');
      expect((disabled as NativeSubtitleChoice).track.id, 'no');
    },
  );

  test('AVPlayer and mpv preserve their respective subtitle priorities', () {
    final tracks = _tracks(server: [_server(8)], usesSourceTracks: false);
    SubtitleChoice tv(
      String saved, {
      String language = 'eng',
      bool remember = true,
    }) => _subtitle(
      tracks,
      saved: saved,
      language: language,
      remember: remember,
      serverOnly: true,
    );
    expect(tv('no'), UnchangedSubtitle.keep);
    expect(tv('server:8', language: 'off'), UnchangedSubtitle.keep);
    expect((tv('server:7') as ServerSubtitleChoice).track.index, 8);
    expect((tv('no', remember: false) as ServerSubtitleChoice).track.index, 8);
    final mpv = _subtitle(tracks, saved: 'server:8', language: 'off');
    expect((mpv as ServerSubtitleChoice).track.index, 8);
  });

  test('server options are resolved lazily once per track list', () {
    var lookups = 0;
    final tracks = TrackSelection(
      null,
      const Tracks(subtitle: [english]),
      usesSourceTracks: true,
      serverSubtitleIndices: const {},
      serverSubtitles: () {
        lookups++;
        return [_server(8)];
      },
    );
    final local = _subtitle(tracks, remote: true, language: 'eng');
    expect((local as NativeSubtitleChoice).track, english);
    expect(lookups, 0);
    expect(tracks.matchSeasonSubtitle(TrackFeatures('jpn', null)), isNull);
    final fallback = _subtitle(tracks, saved: 'server:8');
    expect((fallback as ServerSubtitleChoice).track.index, 8);
    expect(lookups, 1);
  });

  test('season matches compare both sources and exclude temporary tracks', () {
    final tracks = _tracks(
      native: [
        english,
        SubtitleTrack.uri('file:///test', title: 'English', language: 'eng'),
        SubtitleTrack.data('test', title: 'English', language: 'eng'),
      ],
      server: [_server(9)],
    );
    SubtitleChoice? match(bool? external) => tracks.matchSeasonSubtitle(
      TrackFeatures('eng', 'English', external: external),
    );
    expect(match(false), isNull);
    expect((match(null) as NativeSubtitleChoice).track, english);
    final selection = match(true) as ServerSubtitleChoice;
    expect(selection.track.index, 9);
    expect(selection.background, isFalse);
  });
}
