import 'package:flutter/widgets.dart';

import '../player/player_sheet_controller.dart';

/// Compatibility facade that expands the persistent overlay player hosted in
/// `AppShell` without pushing a route or modal bottom sheet.
class PlayerScreen {
  PlayerScreen._();

  static Future<void> open(BuildContext context) {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.popUntil((route) => route.isFirst);
    }
    PlayerSheetController.openActive();
    return Future<void>.value();
  }
}
