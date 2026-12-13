import 'dart:io' show Platform;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fixture_api.dart';

final _movie = MediaItem({
  'Id': 'glass-example',
  'Name': '合成影片',
  'Type': 'Movie',
  'UserData': {'PlaybackPositionTicks': 200000000},
  'Overview': '这一段合成简介用于检查滚动时的页面背景。' * 60,
});

class _MovieApi extends FixtureApi {
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => _movie;
  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([media('合成推荐')], 1);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'detail background remains visible throughout Android top stretch',
    (tester) async {
      await Glass.initialize();
      expect(Glass.shadersReady, isTrue);
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        _MovieApi(),
      );
      app.settings['themeMode'] = 'light';
      app.settings['resumeFromLastPosition'] = true;
      addTearDown(app.dispose);
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  DetailPage(server: fixtureServer, initial: _movie),
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('展开简介'));
      await tester.pumpAndSettle();
      final scroll = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(DetailPage),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(scroll.maxScrollExtent, greaterThan(0));

      // Sample the page background beside the title and the three glass action
      // buttons throughout the pull to catch both darkening and chroma corruption.
      await binding.convertFlutterSurfaceToImage();
      await tester.pumpAndSettle();
      Future<
        ({double background, List<({double luma, double chroma})> buttons})
      >
      sample(String name) async {
        final title = tester.getRect(find.byType(SelectableText).first);
        final actionRects = [
          tester.getRect(find.widgetWithText(FilledButton, '继续 00:20')),
          tester.getRect(find.widgetWithText(FilledButton, '从头观看')),
          tester.getRect(find.byTooltip('更多操作')),
        ];
        final size = tester.view.physicalSize / tester.view.devicePixelRatio;
        final bytes = await binding.takeScreenshot('detail-pull-$name');
        final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
        final image = (await codec.getNextFrame()).image;
        try {
          final pixels = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          double averageLuma(int cx, int cy, int radius) {
            var sum = 0;
            var count = 0;
            for (var row = cy - radius; row <= cy + radius; row++) {
              for (var col = cx - radius; col <= cx + radius; col++) {
                final i = (row * image.width + col) * 4;
                sum +=
                    pixels.getUint8(i) +
                    pixels.getUint8(i + 1) +
                    pixels.getUint8(i + 2);
                count++;
              }
            }
            return sum / (count * 3);
          }

          ({double luma, double chroma}) inspectRect(Rect rect) {
            final left = (rect.left * image.width / size.width).round() + 4;
            final right = (rect.right * image.width / size.width).round() - 4;
            final top = (rect.top * image.height / size.height).round() + 4;
            final bottom =
                (rect.bottom * image.height / size.height).round() - 4;
            var sum = 0;
            var count = 0;
            var maxChroma = 0;
            for (var row = top; row <= bottom; row += 2) {
              for (var col = left; col <= right; col += 2) {
                final i = (row * image.width + col) * 4;
                final r = pixels.getUint8(i);
                final g = pixels.getUint8(i + 1);
                final b = pixels.getUint8(i + 2);
                final hi = r > g ? (r > b ? r : b) : (g > b ? g : b);
                final lo = r < g ? (r < b ? r : b) : (g < b ? g : b);
                if (hi - lo > maxChroma) maxChroma = hi - lo;
                sum += r + g + b;
                count++;
              }
            }
            return (luma: sum / (count * 3), chroma: maxChroma.toDouble());
          }

          final x = ((size.width - 54) * image.width / size.width).round();
          final y = (title.center.dy * image.height / size.height).round();
          return (
            background: averageLuma(x, y, 3),
            buttons: [for (final rect in actionRects) inspectRect(rect)],
          );
        } finally {
          image.dispose();
          codec.dispose();
        }
      }

      final more = find.byTooltip('更多操作');
      final toolbarRect = tester.getRect(more);
      expect(
        toolbarRect.center.dy,
        closeTo(tester.getCenter(find.byType(GlassBackButton)).dy, .5),
      );
      final actions = find.byType(GlassNavigationGroup);
      final viewWidth =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      if (viewWidth >= 320 &&
          tester.platformDispatcher.textScaleFactor == 1 &&
          ui.ImageFilter.isShaderFilterSupported) {
        expect(actions, findsOneWidget);
        expect(
          find.descendant(
            of: actions,
            matching: find.byType(liquid.LiquidGlassLayer),
          ),
          findsOneWidget,
        );
      }
      final rest = await sample('rest');
      expect(rest.background, greaterThan(190));
      for (final button in rest.buttons) {
        expect(button.luma, greaterThan(165));
      }
      final gesture = await tester.startGesture(const Offset(150, 170));
      await gesture.moveBy(const Offset(0, 40));
      for (final dy in [90.0, 110.0]) {
        await gesture.moveBy(Offset(0, dy));
        await tester.pumpAndSettle();
        final active = find.byWidgetPredicate(
          (widget) =>
              widget is StretchEffect &&
              widget.axis == Axis.vertical &&
              widget.stretchStrength.abs() > 0,
        );
        expect(
          active,
          findsOneWidget,
          reason: 'the gesture must exercise Android stretch',
        );
        expect(scroll.pixels, scroll.minScrollExtent);
        final held = await sample('held-${dy.toInt()}');
        expect(
          held.background,
          closeTo(rest.background, 22),
          reason: 'overview darkened during the pull',
        );
        for (var i = 0; i < held.buttons.length; i++) {
          expect(
            held.buttons[i].luma,
            closeTo(rest.buttons[i].luma, 24),
            reason: 'action button $i darkened during the pull',
          );
          expect(
            held.buttons[i].chroma,
            lessThan(rest.buttons[i].chroma + 40),
            reason: 'action button $i shifted colour during the pull',
          );
        }
      }
      await gesture.up();
      await tester.pumpAndSettle();
      final released = await sample('released');
      expect(released.background, closeTo(rest.background, 10));
      for (var i = 0; i < released.buttons.length; i++) {
        expect(released.buttons[i].luma, closeTo(rest.buttons[i].luma, 12));
      }
      await tester.drag(
        find.byType(SelectableText).first,
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(0));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(actions, findsNothing);
      expect(tester.getRect(more), toolbarRect);
      expect(find.byTooltip('收藏'), findsNothing);
      await tester.tap(more);
      await tester.pumpAndSettle();
      final favorite = find.widgetWithText(ListTile, '收藏');
      await tester.ensureVisible(favorite);
      await tester.tap(favorite);
      await tester.pumpAndSettle();
      expect(app.current(fixtureServer, _movie).favorite, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isAndroid,
  );
}
