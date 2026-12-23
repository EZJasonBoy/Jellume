import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/subtitles.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/player/playback_menus.dart';
import 'package:jellume/player/player_page_menu_sheet.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/subtitle_search.dart';
import 'package:jellume/player/translated_subtitles.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

// Use the real selectRate extension and an Apple TV player without a decoder.
class _RateSession extends PlaybackSession {
  _RateSession(AppState app, {super.androidTvDisplay})
    : super(
        app: app,
        server: fixtureServer,
        item: media('film'),
        appleTv: true,
      );

  @override
  int mediaGeneration = 0;
  @override
  bool recoveringVideo = false;
}

class _Player extends Fake implements Player {
  @override
  var state = const PlayerState(
    track: Track(subtitle: SubtitleTrack('1', null, null)),
    tracks: Tracks(
      subtitle: [
        SubtitleTrack('auto', null, null),
        SubtitleTrack('no', null, null),
        SubtitleTrack('1', 'Native', 'en'),
        SubtitleTrack('2', null, null),
        SubtitleTrack('cached', 'Duplicate', null),
      ],
    ),
  );
}

class _App extends Fake implements AppState {
  @override
  Server? active = fixtureServer;
}

class _Session extends ChangeNotifier with Fake implements PlaybackSession {
  @override
  final _App app = _App();
  @override
  final server = fixtureServer;
  @override
  final _Player player = _Player();
  @override
  final item = MediaItem({'Name': 'Example'});
  @override
  bool closed = false, ready = true, recoveringVideo = false;
  @override
  Size? androidTvDisplay;
  @override
  int mediaGeneration = 0;
  @override
  int get subtitleDelayMs => 0;
  @override
  Null get appleTvPlayer => null;
  @override
  CaptionTranslation? captions;
  @override
  final serverSubtitleIndices = {'cached': 7};
  @override
  int? selectedServerSubtitle;
  @override
  Json? embeddedSubtitleStream(SubtitleTrack track) =>
      track.id == '1' ? {'DisplayTitle': 'Embedded'} : null;
  @override
  final serverSubtitles = [
    for (final index in [7, null])
      ServerSubtitle(
        index: index,
        isExternal: index == null ? null : true,
        title: index == null ? 'Unindexed' : 'Server $index',
        language: 'en',
        uri: Uri(),
      ),
  ];

  final selection = Completer<void>();
  final choices = <String>[];

  Future<void> _select(String id) {
    choices.add(id);
    return selection.future;
  }

  @override
  List<AudioTrack> audioTracks = [
    ...const Tracks().audio,
    const AudioTrack('3', null, null),
  ];
  @override
  String audioTrackId = '3';
  @override
  Future<void> selectAudio(AudioTrack track) => _select(track.id);
  @override
  Future<void> selectSubtitle(
    SubtitleTrack track, {
    bool overlay = false,
    bool restoring = false,
  }) => _select(track.id);

  @override
  Future<void> selectServerSubtitle(
    ServerSubtitle subtitle, {
    bool restoring = false,
  }) async {
    choices.add(subtitle.title);
  }

  @override
  Future<void> importSubtitle(
    String title,
    String language,
    Uint8List bytes,
  ) async {
    choices.add(title);
  }
}

void main() {
  late _Session session;
  late PlaybackMenus menus;

  Future<PlaybackMenus> mount(
    WidgetTester tester,
    PlaybackSession session, {
    bool tv = false,
    bool appleTv = false,
  }) async {
    await tester.pumpWidget(
      TvMode(
        enabled: tv || appleTv,
        appleTv: appleTv,
        child: const MaterialApp(
          localizationsDelegates: [AppStrings.delegate],
          home: Scaffold(),
        ),
      ),
    );
    final context = tester.element(find.byType(Scaffold));
    return PlaybackMenus(
      context,
      session,
      (title, children, [trigger]) => showPlaybackMenuSheet(
        context,
        trigger: trigger,
        title: title,
        options: SingleChildScrollView(child: Column(children: children)),
      ),
      () => true,
      (_) async {},
    );
  }

  Future<void> open(
    WidgetTester tester, {
    bool tv = false,
    bool audio = false,
  }) async {
    session = _Session()
      ..androidTvDisplay = tv ? tester.view.physicalSize : null;
    addTearDown(session.dispose);
    menus = await mount(tester, session, tv: tv);
    if (audio) {
      menus.audio();
    } else {
      menus.subtitles();
    }
    await tester.pumpAndSettle();
  }

  ListTile row(WidgetTester tester, String title) =>
      tester.widget(find.widgetWithText(ListTile, title));

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    final tv = tester.widget<TvMode>(find.byType(TvMode));
    await tester.sendKeyEvent(key, platform: tv.appleTv ? 'ios' : 'android');
    await tester.pumpAndSettle();
  }

  Future<FocusNode> focusAudioTrack(WidgetTester tester) async {
    await open(tester, audio: true, tv: true);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    return FocusManager.instance.primaryFocus!;
  }

  Future<_RateSession> openSpeeds(
    WidgetTester tester, {
    bool appleTv = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    final playback = _RateSession(
      app,
      androidTvDisplay: appleTv ? null : tester.view.physicalSize,
    )..ready = true;
    addTearDown(playback.dispose);
    menus = await mount(tester, playback, tv: true, appleTv: appleTv);
    menus.speeds();
    await tester.pumpAndSettle();
    return playback;
  }

  testWidgets(
    'audio closes immediately and reports a late error on the player',
    (tester) async {
      await open(tester, audio: true);
      expect(find.text('Auto select'), findsOneWidget);
      expect(row(tester, 'Audio track 3').trailing, isNotNull);
      await tester.tap(find.text('Disable audio'));
      await tester.pumpAndSettle();
      expect(session.choices, ['no']);
      expect(find.byType(ListTile), findsNothing);
      session.selection.completeError(const FormatException('Audio error'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SnackBar, 'Audio error'), findsOneWidget);
    },
  );

  testWidgets('audio and speed ignore stale results and actions', (
    tester,
  ) async {
    await open(tester, audio: true);
    await tester.tap(find.text('Disable audio'));
    session.mediaGeneration++;
    session.selection.completeError(const FormatException('Old source'));
    await tester.pumpAndSettle();
    expect(session.choices, ['no']);
    expect(find.byType(SnackBar), findsNothing);

    menus.speeds();
    await tester.pumpAndSettle();
    session.app.active = Server.fromJson({
      ...fixtureServer.toJson(),
      'userId': 'another-user',
    });
    await tester.tap(find.text('1.25×'));
    await tester.pumpAndSettle();
    expect(find.text('1.25×'), findsOneWidget);
    session.mediaGeneration++;
    session.notifyListeners();
    await tester.pumpAndSettle();
    await tester.tap(find.text('1.25×'));
    await tester.pumpAndSettle();
    expect(find.text('1.25×'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a server rename keeps the open audio menu usable', (
    tester,
  ) async {
    await open(tester, audio: true);
    session.app.active = Server.fromJson({
      ...fixtureServer.toJson(),
      'name': 'Renamed',
    });
    session.audioTrackId = 'auto';
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(row(tester, 'Auto select').trailing, isNotNull);
    session.app.active = Server.fromJson({
      ...fixtureServer.toJson(),
      'name': 'Renamed again',
    });
    await tester.tap(find.text('Audio track 3'));
    await tester.pumpAndSettle();
    expect(session.choices, ['3']);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('Android TV keeps audio focus during an in-place video retry', (
    tester,
  ) async {
    final focus = await focusAudioTrack(tester);
    final selected = row(tester, 'Audio track 3');
    final tracks = session.audioTracks;

    // mpv clears the tracks without changing readiness or media generation.
    session.recoveringVideo = true;
    session.audioTracks = const Tracks().audio;
    session.audioTrackId = 'auto';
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(row(tester, 'Audio track 3'), same(selected));
    expect(FocusManager.instance.primaryFocus, same(focus));
    await press(tester, LogicalKeyboardKey.select);
    await tester.tap(find.text('Disable audio'));
    await tester.pumpAndSettle();
    expect(session.choices, isEmpty);

    session.audioTracks = tracks;
    session.audioTrackId = '3';
    session.notifyListeners();
    await press(tester, LogicalKeyboardKey.select);
    expect(session.choices, isEmpty);
    session.recoveringVideo = false;
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));
    await press(tester, LogicalKeyboardKey.select);
    expect(session.choices, ['3']);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('Android TV waits for track events after mpv accepts a reopen', (
    tester,
  ) async {
    final focus = await focusAudioTrack(tester);
    final tracks = session.audioTracks;

    // A fast reopen can finish between frames. No tracks have arrived yet.
    session.player.state = const PlayerState();
    session.audioTracks = session.player.state.tracks.audio;
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Audio track 3'), findsOneWidget);
    await tester.tap(find.text('Disable audio'));
    expect(session.choices, isEmpty);

    session.player.state = PlayerState(tracks: Tracks(audio: tracks));
    session.audioTracks = tracks;
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));
    await tester.tap(find.text('Audio track 3'));
    await tester.pumpAndSettle();
    expect(session.choices, ['3']);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('Android TV accepts a video-only track list', (tester) async {
    await focusAudioTrack(tester);
    session.player.state = const PlayerState(
      tracks: Tracks(video: [VideoTrack('1', null, null)]),
    );
    session.audioTracks = session.player.state.tracks.audio;
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Audio track 3'), findsNothing);
    await tester.tap(find.text('Auto select'));
    await tester.pumpAndSettle();
    expect(session.choices, ['auto']);
  });

  testWidgets('Android TV speed is available as soon as the retry ends', (
    tester,
  ) async {
    final playback = await openSpeeds(tester);
    expect(playback.player.state.tracks, const Tracks());
    playback.recoveringVideo = true;
    await press(tester, LogicalKeyboardKey.select);
    expect(playback.player.state.rate, 1);
    playback.recoveringVideo = false;
    await press(tester, LogicalKeyboardKey.select);
    expect(playback.player.state.rate, .5);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('TV speed selection survives a decoder restart in place', (
    tester,
  ) async {
    final playback = await openSpeeds(tester, appleTv: true);
    await press(tester, LogicalKeyboardKey.arrowDown);
    final focus = FocusManager.instance.primaryFocus;
    final old = row(tester, '0.75×');
    playback.notifyListeners();
    await tester.pumpAndSettle();
    expect(row(tester, '0.75×'), same(old));

    playback.mediaGeneration++;
    playback.ready = false;
    playback.notifyListeners();
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.select);
    expect(playback.player.state.rate, 1);
    playback.ready = true;
    playback.notifyListeners();
    await tester.pumpAndSettle();
    old.onTap!();
    await tester.pumpAndSettle();
    expect(playback.player.state.rate, 1);
    expect(FocusManager.instance.primaryFocus, focus);
    await press(tester, LogicalKeyboardKey.select);
    expect(playback.player.state.rate, .75);
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets(
    'TV audio refresh keeps the focused track visible and selectable',
    (tester) async {
      session = _Session();
      addTearDown(session.dispose);
      final tracks = [
        for (var i = 0; i < 18; i++) AudioTrack('server:$i', 'Track $i', 'en'),
      ];
      session.audioTracks = tracks;
      menus = await mount(tester, session, appleTv: true);
      menus.audio();
      await tester.pumpAndSettle();
      for (var i = 0; i < 12; i++) {
        await press(tester, LogicalKeyboardKey.arrowDown);
      }
      expect(find.text('Track 12').hitTestable(), findsOneWidget);
      final focus = FocusManager.instance.primaryFocus;
      final old = row(tester, 'Track 12');
      final offset = tester.getTopLeft(find.text('Track 12'));
      session.audioTracks = [
        for (final t in tracks) AudioTrack(t.id, t.title, t.language),
      ];
      session.notifyListeners();
      await tester.pumpAndSettle();
      expect(row(tester, 'Track 12'), same(old));

      session.mediaGeneration++;
      session.ready = false;
      session.audioTracks = [];
      session.notifyListeners();
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.select);
      expect(session.choices, isEmpty);
      session.audioTracks = tracks;
      session.audioTrackId = 'server:11';
      session.ready = true;
      session.notifyListeners();
      await tester.pumpAndSettle();
      expect(row(tester, 'Track 11').trailing, isNotNull);
      expect(FocusManager.instance.primaryFocus, focus);
      expect(tester.getTopLeft(find.text('Track 12')), offset);
      old.onTap!();
      expect(session.choices, isEmpty);

      session.audioTracks = [
        const AudioTrack('server:12', 'Restored', 'de'),
        ...tracks.take(12),
        ...tracks.skip(13),
      ];
      session.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Restored').hitTestable(), findsOneWidget);
      await press(tester, LogicalKeyboardKey.select);
      expect(session.choices, ['server:12']);
      expect(find.byType(ListTile), findsNothing);
    },
  );

  testWidgets('TV focus falls back to a nearby track when a track disappears', (
    tester,
  ) async {
    await focusAudioTrack(tester);
    session.audioTracks = [const AudioTrack('av:1', 'New track', null)];
    session.mediaGeneration++;
    session.notifyListeners();
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.select);
    expect(session.choices, ['av:1']);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets(
    'replaced audio rows cannot act on the updated or reopened menu',
    (tester) async {
      await open(tester, audio: true);
      final old = row(tester, 'Audio track 3').onTap!;
      session.audioTracks.last = const AudioTrack('3', 'Commentary', 'de');
      session.notifyListeners();
      old();
      expect(session.choices, isEmpty);
      await tester.pumpAndSettle();
      final updated = row(tester, 'Commentary').onTap!;
      expect(find.text('de'), findsOneWidget);
      old();
      await tester.pumpAndSettle();
      expect(session.choices, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      menus.audio();
      await tester.pumpAndSettle();
      updated();
      await tester.pumpAndSettle();
      expect(session.choices, isEmpty);
      await tester.tap(find.text('Commentary'));
      await tester.pumpAndSettle();
      expect(session.choices, ['3']);
    },
  );

  testWidgets(
    'a press started on a retired audio track cannot select its replacement',
    (tester) async {
      await open(tester, audio: true);
      final touch = await tester.startGesture(
        tester.getCenter(find.text('Audio track 3')),
      );
      session.mediaGeneration++;
      session.audioTracks.last = const AudioTrack('4', 'Replacement', null);
      session.notifyListeners();
      await tester.pump();
      await touch.up();
      await tester.pumpAndSettle();
      expect(session.choices, isEmpty);
      await tester.tap(find.text('Replacement'));
      await tester.pumpAndSettle();
      expect(session.choices, ['4']);
    },
  );

  testWidgets(
    'subtitle rows deduplicate server tracks and keep selection distinct',
    (tester) async {
      await open(tester);
      expect(find.text('Duplicate'), findsNothing);
      expect(find.text('Native'), findsNothing);
      expect(find.text('Subtitle 2'), findsOneWidget);
      expect(find.text('Embedded subtitles'), findsOneWidget);
      expect(find.text('Server external subtitles'), findsOneWidget);
      expect(find.text('Server subtitles'), findsOneWidget);
      expect(row(tester, 'Embedded').trailing, isNotNull);
      expect(row(tester, 'Unindexed').trailing, isNull);
      final captions = CaptionTranslation([], () => 0);
      addTearDown(captions.dispose);
      session.captions = captions;
      session.selectedServerSubtitle = 7;
      session.ready = false;
      session.notifyListeners();
      await tester.pump();
      expect(row(tester, 'Embedded').trailing, isNull);
      expect(row(tester, 'Server 7').trailing, isNotNull);
      expect(row(tester, 'Subtitle timing').onTap, isNull);
      expect(row(tester, 'Search subtitles').onTap, isNotNull);
    },
  );

  testWidgets('subtitle selection waits for readiness and recovers in place', (
    tester,
  ) async {
    await open(tester);
    final select = row(tester, 'Disable subtitles').onTap!;
    select();
    session.ready = false;
    session.selection.complete();
    await tester.pumpAndSettle();
    expect(row(tester, 'Disable subtitles').onTap, isNull);
    expect(row(tester, 'Server 7').onTap, isNull);
    select();
    expect(session.choices, ['no']);
    session.ready = true;
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(row(tester, 'Disable subtitles').onTap, isNotNull);
    row(tester, 'Server 7').onTap!();
    await tester.pumpAndSettle();
    expect(session.choices, ['no', 'Server 7']);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('a failed selection stays in the sheet and can be retried', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Disable subtitles'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(
      tester
          .widgetList<ListTile>(find.byType(ListTile))
          .every((row) => row.onTap == null),
      isTrue,
    );
    session.selection.completeError(const FormatException('字幕加载失败，请重试'));
    await tester.pumpAndSettle();
    expect(find.text('Could not load subtitles. Please retry'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    await tester.ensureVisible(find.text('Server 7'));
    await tester.tap(find.text('Server 7'));
    await tester.pumpAndSettle();
    expect(session.choices, ['no', 'Server 7']);
    expect(find.byType(ListTile), findsNothing);
  });

  testWidgets('late completion unlocks a reopened sheet without closing it', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Disable subtitles'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    menus.subtitles();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(row(tester, 'Disable subtitles').onTap, isNull);
    session.selection.complete();
    await tester.pump();
    await tester.pump();
    expect(row(tester, 'Disable subtitles').onTap, isNotNull);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('a previous account’s subtitle error is discarded', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Disable subtitles'));
    session.app.active = Server.fromJson({'id': 'second'});
    session.selection.completeError(const FormatException('Old account'));
    await tester.pumpAndSettle();
    expect(find.text('Old account'), findsNothing);
    expect(row(tester, 'Disable subtitles').onTap, isNotNull);
  });

  testWidgets('TV search restores focus and imports only a current download', (
    tester,
  ) async {
    await open(tester, tv: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    final trigger = FocusManager.instance.primaryFocus;
    for (final title in [null, 'Old', 'Current']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      final search = tester.widget<SubtitleSearch>(find.byType(SubtitleSearch));
      expect(search.isCurrent(), isTrue);
      if (title != null) {
        search.onSelected((
          title: title,
          language: 'en',
          bytes: Uint8List(1),
          autoSync: false,
        ));
      }
      if (title == 'Old') session.mediaGeneration++;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      if (title != 'Current') {
        expect(FocusManager.instance.primaryFocus, trigger);
        expect(session.choices, isEmpty);
      }
    }
    expect(session.choices, ['Current']);
    expect(find.byType(ListTile), findsNothing);
  });
}
