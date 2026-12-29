import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Tracks the exact `Rect` of the empty artwork slots in both `MiniPlayerScreen`
/// and `NowPlayingScreen` relative to the root full-screen `PlayerMorphHost`
/// container so both rects share viewport coordinates across the entire morph.
///
/// Provides deterministic fallback rects before the first layout pass completes
/// so frame 1 never crashes or visibly jumps.
class ArtworkRectTracker {
  /// Attached to the empty artwork slot inside `MiniPlayerScreen`.
  final GlobalKey miniArtworkKey = GlobalKey(debugLabel: 'miniArtworkSlot');

  /// Attached to the empty artwork slot inside `NowPlayingScreen`.
  final GlobalKey fullArtworkKey = GlobalKey(debugLabel: 'fullArtworkSlot');

  /// Attached to the full-screen root `Stack` inside `PlayerMorphHost`.
  final GlobalKey hostKey = GlobalKey(debugLabel: 'playerMorphHost');

  /// Optional guard preventing `_measuredMini` updates while the mini pill is
  /// translated/hidden (e.g. during swipe-down dismiss or while expanded).
  bool Function()? canMeasureMini;

  /// Optional guard preventing `_measuredFull` updates while `NowPlayingScreen`
  /// is translated, hidden, or animating (e.g. collapsed/mid-open lift), which
  /// would otherwise poison the target artwork rect with the slide offset.
  bool Function()? canMeasureFull;

  /// Increments only when a measured `Rect` changes meaningfully (`> 0.5 px`),
  /// letting `AnimatedBuilder` stay in sync without calling `setState`.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  Rect? _measuredMini;
  Rect? _measuredFull;
  Size? _lastScreenSize;
  EdgeInsets? _lastPadding;
  Orientation? _lastOrientation;
  bool _measureScheduled = false;
  bool _disposed = false;

  /// Records viewport metrics and schedules a post-frame re-measurement when
  /// screen size, orientation, or `MediaQuery` padding changes.
  void updateMetrics({
    required Size screenSize,
    required EdgeInsets padding,
    required Orientation orientation,
  }) {
    if (_disposed) return;
    final changed = _lastScreenSize != screenSize ||
        _lastPadding != padding ||
        _lastOrientation != orientation;
    _lastScreenSize = screenSize;
    _lastPadding = padding;
    _lastOrientation = orientation;
    if (changed) {
      // Viewport geometry changed, so discard any stale collapsed mini rect
      // until the sheet rests at t == 0 again; callers supply a live fallback.
      _measuredMini = null;
      _measuredFull = null;
    }
    if (changed || _measuredMini == null || _measuredFull == null) {
      scheduleMeasure();
    }
  }

  /// Schedules a safe post-frame measurement of both artwork slots relative to
  /// [hostKey]'s `RenderBox`.
  void scheduleMeasure() {
    if (_disposed || _measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      measureNow();
    });
  }

  /// Measures both artwork slots immediately if attached and laid out.
  void measureNow() {
    if (_disposed) return;
    final hostBox = _renderBoxFor(hostKey);
    if (hostBox == null) return;

    final nextMini = (canMeasureMini?.call() ?? true)
        ? _rectRelativeTo(miniArtworkKey, hostBox)
        : null;
    final nextFull = (canMeasureFull?.call() ?? true)
        ? _rectRelativeTo(fullArtworkKey, hostBox)
        : null;

    var changed = false;
    if (nextMini != null && !_roughlyEqual(_measuredMini, nextMini)) {
      _measuredMini = nextMini;
      changed = true;
    }
    if (nextFull != null && !_roughlyEqual(_measuredFull, nextFull)) {
      _measuredFull = nextFull;
      changed = true;
    }
    if (changed) {
      revision.value += 1;
    }
  }

  /// Returns the mini artwork slot rect relative to [hostKey], or [fallback]
  /// (falling back to bottom-left above the safe area if omitted).
  Rect miniRect({
    required Size screenSize,
    required EdgeInsets padding,
    Rect? fallback,
  }) {
    final rect = _measuredMini;
    if (rect != null && rect.width > 0 && rect.height > 0) return rect;
    if (fallback != null && fallback.width > 0 && fallback.height > 0) {
      return fallback;
    }
    return Rect.fromLTWH(
      19.0,
      math.max(0.0, screenSize.height - padding.bottom - 121.0),
      50.0,
      50.0,
    );
  }

  /// Returns the full artwork slot rect relative to [hostKey], or a
  /// deterministic centered square sized `screenWidth - 48dp` below the grab pill.
  Rect fullRect({required Size screenSize, required EdgeInsets padding}) {
    final rect = _measuredFull;
    if (rect != null && rect.width > 0 && rect.height > 0) return rect;

    final safeWidth = math.max(1.0, screenSize.width);
    final safeHeight = math.max(1.0, screenSize.height);
    final side = math.min(
      math.max(120.0, safeWidth - 48.0),
      math.max(120.0, safeHeight - padding.top - padding.bottom - 310.0),
    );
    final left = (safeWidth - side) / 2.0;
    final top = padding.top + 52.0;
    return Rect.fromLTWH(left, top, side, side);
  }

  RenderBox? _renderBoxFor(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx == null) return null;
    final obj = ctx.findRenderObject();
    if (obj is! RenderBox || !obj.attached || !obj.hasSize) return null;
    if (obj.size.width <= 0 || obj.size.height <= 0) return null;
    return obj;
  }

  Rect? _rectRelativeTo(GlobalKey slotKey, RenderBox hostBox) {
    final slotBox = _renderBoxFor(slotKey);
    if (slotBox == null) return null;
    final topLeft = slotBox.localToGlobal(Offset.zero, ancestor: hostBox);
    if (!topLeft.dx.isFinite || !topLeft.dy.isFinite) return null;
    final size = slotBox.size;
    if (!size.width.isFinite || !size.height.isFinite) return null;
    if (size.width <= 0 || size.height <= 0) return null;
    return topLeft & size;
  }

  bool _roughlyEqual(Rect? a, Rect b) {
    if (a == null) return false;
    return (a.left - b.left).abs() < 0.5 &&
        (a.top - b.top).abs() < 0.5 &&
        (a.width - b.width).abs() < 0.5 &&
        (a.height - b.height).abs() < 0.5;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    canMeasureMini = null;
    canMeasureFull = null;
    revision.dispose();
  }
}
