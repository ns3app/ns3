import 'dart:async';

import 'package:flutter/material.dart';

import 'models.dart';
import 'player/player_sheet_controller.dart';
import 'services/player_controller.dart';

/// Starts playback through the app-wide player and expands the persistent
/// overlay player sheet (no Navigator push / PageRouteBuilder).
Future<void> playTrack(
  BuildContext context,
  Track track, {
  List<Track>? queue,
  int? index,
  String? contextLabel,
  bool startRadio = false,
  bool openPlayer = true,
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
