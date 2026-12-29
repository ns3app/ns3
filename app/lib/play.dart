import 'dart:async';

import 'package:flutter/material.dart';

import 'models.dart';
import 'player/player_sheet_controller.dart';
import 'services/player_controller.dart';

/// Starts playback through the app-wide player. Keeps the user on the current
/// screen with playback in the Mini Player unless [openPlayer] is `true`.
Future<void> playTrack(
  BuildContext context,
  Track track, {
  List<Track>? queue,
  int? index,
  String? contextLabel,
  bool startRadio = false,
  bool openPlayer = false,
}) {
  unawaited(
    PlayerController.instance.playTrack(
      track,
      queue: queue,
      index: index,
      contextLabel: contextLabel,
      startRadio: startRadio,
    ),
  );
  if (!openPlayer) return Future<void>.value();
  final navigator = Navigator.of(context);
  if (navigator.canPop()) {
    navigator.popUntil((route) => route.isFirst);
  }
  PlayerSheetController.openActive();
  return Future<void>.value();
}
