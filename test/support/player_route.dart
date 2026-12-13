import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/player_page.dart';
import 'package:material_ui/material_ui.dart';

/// Inspect and pop the newly pushed route before the native player mounts.
PlayerPage popPlayerRoute(BuildContext context) {
  final detail = ModalRoute.of(context)!;
  PlayerPage? page;
  Navigator.of(context).popUntil((route) {
    if (route == detail) return true;
    page = (route as MaterialPageRoute).builder(context) as PlayerPage;
    return false;
  });
  expect(page, isNotNull);
  return page!;
}
