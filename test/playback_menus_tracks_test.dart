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

class _Player extends Fake implements Player {
  @override
  final state = const PlayerState(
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
  Server? active = Server.fromJson({'id': 'first'});
}

class _Session extends ChangeNotifier with Fake implements PlaybackSession {
  @override
  final _App app = _App();
  @override
  final player = _Player();
  @override
  final item = MediaItem({'Name': 'Example'});
  @override
  bool closed = false, ready = true;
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
  List<AudioTrack> get audioTracks => [
    ...player.state.tracks.audio,
    const AudioTrack('3', null, null),
  ];
  @override
  String get audioTrackId => '3';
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

  Future<void> open(
    WidgetTester tester, {
    bool tv = false,
    bool audio = false,
  }) async {
    session = _Session();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      TvMode(
        enabled: tv,
        child: const MaterialApp(
          localizationsDelegates: [AppStrings.delegate],
          home: Scaffold(),
        ),
      ),
    );
    final context = tester.element(find.byType(Scaffold));
    menus = PlaybackMenus(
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
    if (audio) {
      menus.audio();
    } else {
      menus.subtitles();
    }
    await tester.pumpAndSettle();
  }

  ListTile row(WidgetTester tester, String title) =>
      tester.widget(find.widgetWithText(ListTile, title));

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
    session.app.active = Server.fromJson({'id': 'second'});
    await tester.tap(find.text('1.25×'));
    await tester.pumpAndSettle();
    expect(find.text('1.25×'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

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
