import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/subtitle_search.dart';
import 'package:jellume/player/subtitle_sync_dialog.dart';
import 'package:jellume/player/subtitle_timing.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

class _Preview extends Fake implements SubtitleSyncPreview {
  _Preview(this.confidence, [this.referenceLabel = '']);
  @override
  final double confidence;
  @override
  final String referenceLabel;
  @override
  int get offsetMs => -320;
  @override
  double get scale => 1.001;
  @override
  int get segmentCount => 3;
}

class _Session extends ChangeNotifier implements PlaybackSession {
  @override
  int get subtitleDelayMs => 0;
  @override
  bool get hasSeason => false;
  @override
  List<String> get syncTargets => ['English', '中文'];
  late final match = Completer<SubtitleSyncPreview?>();
  int? requested;
  int? applied;
  int cancels = 0;

  @override
  Future<SubtitleSyncPreview?> previewSync(
    int target, {
    bool allowAudio = true,
  }) {
    requested = target;
    return match.future;
  }

  @override
  void cancelSync() => cancels++;
  @override
  bool canUndoSync(int target) => applied == target;
  @override
  Future<void> applySync(SubtitleSyncPreview preview) async {
    applied = requested;
    notifyListeners();
  }

  @override
  Future<void> undoSync(int target) async {
    expect(target, applied);
    applied = null;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final start = find.byKey(const ValueKey('subtitle-sync-start'));
  final apply = find.byKey(const ValueKey('subtitle-sync-apply'));
  late _Session session;

  setUp(() {
    session = _Session();
    addTearDown(session.dispose);
  });

  testWidgets('TV remote selects a track, confirms preview and undoes', (
    tester,
  ) async {
    session.match.complete(_Preview(.92));
    await tester.pumpWidget(
      TvMode(
        enabled: true,
        child: MaterialApp(
          home: Scaffold(body: SubtitleTimingPanel(session: session)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> key(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await key(LogicalKeyboardKey.arrowDown);
    await key(LogicalKeyboardKey.arrowDown);
    await key(LogicalKeyboardKey.select);
    await key(LogicalKeyboardKey.arrowDown);
    final focus = FocusManager.instance.primaryFocus;
    await key(LogicalKeyboardKey.select);
    expect(session.requested, 1);
    expect(session.applied, isNull);
    expect(find.text('参考源：音频'), findsOneWidget);
    expect(find.text('偏移：-320 毫秒'), findsOneWidget);
    expect(find.text('倍率：1.00100×'), findsOneWidget);
    expect(find.text('分段数：3'), findsOneWidget);
    expect(find.text('匹配度：92%'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.select);
    expect(session.applied, 1);
    expect(FocusManager.instance.primaryFocus, focus);
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.select);
    expect(session.applied, isNull);
    expect(FocusManager.instance.primaryFocus, focus);
    expect(session.cancels, 0);
  });

  testWidgets('large text preview scrolls on a small display', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    addTearDown(tester.view.reset);
    session.match.complete(_Preview(.76, 'English · long subtitle title'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SubtitleTimingPanel(session: session)),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.65)),
          child: child!,
        ),
      ),
    );
    await tester.ensureVisible(start);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(find.textContaining('参考源：English'), findsOneWidget);
    expect(apply, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(session.cancels, 1);
    expect(session.applied, isNull);
  });

  for (final score in [null, .849, .85, double.nan]) {
    testWidgets('download match score $score', (tester) async {
      session.match.complete(score == null ? null : _Preview(score));
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final result = showSubtitleSync(
        tester.element(find.byType(Scaffold)),
        session,
        0,
        autoApplyWhile: () => true,
      );
      await tester.pumpAndSettle();
      final valid = score == .85;
      expect(await result, valid ? SyncOutcome.applied : SyncOutcome.skipped);
      expect(session.applied, valid ? 0 : null);
      expect(session.cancels, valid ? 0 : 1);
    });
  }

  testWidgets('cancel ignores a late strong match', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final result = showSubtitleSync(
      tester.element(find.byType(Scaffold)),
      session,
      0,
      autoApplyWhile: () => true,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('取消'));
    session.match.complete(_Preview(1));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(session.applied, isNull);
    expect(session.cancels, 1);
  });

  testWidgets('changed media cannot apply a late preview', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    var current = true;
    final result = showSubtitleSync(
      tester.element(find.byType(Scaffold)),
      session,
      0,
      autoApplyWhile: () => current,
    );
    await tester.pump();
    expect(session.requested, 0);
    current = false;
    session.match.complete(_Preview(1));
    await tester.pumpAndSettle();
    expect(await result, SyncOutcome.skipped);
    expect(session.applied, isNull);
    expect(session.cancels, 1);
  });

  testWidgets('download auto-sync is opt-in', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SubtitleSearch(
            initialQuery: 'Example',
            isCurrent: () => true,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    final toggle = find.byKey(const ValueKey('subtitle-sync-download'));
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
  });
}
