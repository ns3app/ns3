import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// Manages the single normalized expansion progress `t` in `[0.0, 1.0]` for the
/// Oto Music / YouTube Music style expandable player sheet.
///
/// - `0.0` = collapsed Mini Player
/// - `1.0` = expanded Now Playing screen
class PlayerSheetController {
  PlayerSheetController({
    required TickerProvider vsync,
    Duration duration = const Duration(milliseconds: 320),
    double initialValue = 0.0,
  }) : _controller = AnimationController(
          vsync: vsync,
          duration: duration,
          value: initialValue.clamp(0.0, 1.0),
        ) {
    _controller.addListener(_syncFlags);
    _syncFlags();
    activeInstance = this;
  }

  /// Active root-shell controller so sub-screens can expand the overlay
  /// without pushing a route.
  static PlayerSheetController? activeInstance;

  /// Expands the active root-shell overlay if mounted. Returns `true` if handled.
  static bool openActive() {
    final instance = activeInstance;
    if (instance == null) return false;
    instance.expand();
    return true;
  }

  // Lush critically damped spring (~620ms settle, zero overshoot wobble)
  // so opening/closing feels unhurried and silky smooth while keeping the
  // curved right-side artwork arc clearly readable.
  static const SpringDescription _settleSpring = SpringDescription(
    mass: 1.0,
    stiffness: 105.0,
    damping: 20.5,
  );
  static const Tolerance _springTolerance = Tolerance(
    distance: 0.001,
    velocity: 0.008,
  );
  static const double _velocityThreshold = 420.0;
  static const double _snapThreshold = 0.45;

  final AnimationController _controller;

  /// Coarse open flag (`value > 0.01`) so tab shells avoid per-frame rebuilds.
  final ValueNotifier<bool> isOpenNotifier = ValueNotifier<bool>(false);

  /// Coarse fully-expanded flag (`value >= 0.99`) for `PopScope` & scroll lock.
  final ValueNotifier<bool> isExpandedNotifier = ValueNotifier<bool>(false);

  /// Smooth visibility factor (`0.0` hidden .. `1.0` visible) for the shared
  /// floating artwork (animated smoothly when toggling Lyrics or Queue mode).
  final ValueNotifier<double> sharedArtworkOpacity = ValueNotifier<double>(1.0);

  /// Optional mini-player swipe-down-to-dismiss progress (`0.0` to `1.0`).
  final ValueNotifier<double> miniDismissProgress = ValueNotifier<double>(0.0);

  /// Active vertical drag distance (px) synced by `PlayerMorphHost` so nested
  /// scroll handoff matches the outer sheet 1:1.
  double travelDistance = 400.0;

  /// Optional back-handler override registered by [NowPlayingScreen] so system
  /// Back exits Lyrics/Queue before collapsing the sheet.
  bool Function()? _innerBackHandler;

  int _settleToken = 0;
  bool _disposed = false;

  /// Read-only view of the normalized progress animation (`0.0` to `1.0`).
  Animation<double> get animation => _controller.view;

  /// Current expansion progress in `[0.0, 1.0]`.
  double get value => _controller.value;

  /// Whether the sheet is fully expanded (`value >= 0.99`).
  bool get isExpanded => _controller.value >= 0.99;

  /// Whether the sheet is fully collapsed (`value <= 0.01`).
  bool get isCollapsed => _controller.value <= 0.01;

  /// Whether an expand/collapse settle animation is currently running.
  bool get isAnimating => _controller.isAnimating;

  /// Registers an optional inner back interceptor (e.g. closing Lyrics/Queue).
  void setInnerBackHandler(bool Function()? handler) {
    _innerBackHandler = handler;
  }

  /// Handles Android system Back: consumes inner sub-modes first, then
  /// collapses Now Playing back to the Mini Player.
  bool handleBack() {
    if (!isOpenNotifier.value) return false;
    final handledInner = _innerBackHandler?.call() ?? false;
    if (handledInner) return true;
    collapse();
    return true;
  }

  Future<void> _settleTo(double target, {double velocityPxPerSec = 0.0}) {
    if (_disposed) return Future<void>.value();
    final token = ++_settleToken;
    final span = travelDistance > 1.0 ? travelDistance : 600.0;
    // Negative screen-Y velocity moves the sheet upward (positive progress).
    final unitVelocity = (-velocityPxPerSec / span).clamp(-2.6, 2.6);
    final sim = SpringSimulation(
      _settleSpring,
      _controller.value,
      target,
      unitVelocity,
      tolerance: _springTolerance,
    );
    return _controller.animateWith(sim).then((_) {
      if (!_disposed && token == _settleToken && !_controller.isAnimating) {
        _controller.value = target;
      }
    });
  }

  /// Smoothly expands the sheet to `1.0` with a critically damped spring,
  /// carrying optional finger release [velocity] (`px/s`).
  Future<void> expand({double velocity = 0.0}) {
    if (_disposed) return Future<void>.value();
    if (miniDismissProgress.value > 0.0) {
      miniDismissProgress.value = 0.0;
    }
    return _settleTo(1.0, velocityPxPerSec: velocity);
  }

  /// Smoothly collapses the sheet to `0.0` with a critically damped spring,
  /// carrying optional finger release [velocity] (`px/s`).
  Future<void> collapse({double velocity = 0.0}) {
    if (_disposed) return Future<void>.value();
    return _settleTo(0.0, velocityPxPerSec: velocity);
  }

  /// Immediately snaps progress to [target] clamped to `[0.0, 1.0]`.
  void jumpTo(double target) {
    if (_disposed) return;
    _settleToken++;
    _controller.value = target.clamp(0.0, 1.0);
  }

  /// Stops any running settle animation (e.g. when a finger grabs the sheet).
  void stopAnimation() {
    if (_disposed) return;
    _settleToken++;
    if (_controller.isAnimating) _controller.stop();
  }

  /// Updates expansion progress 1:1 with vertical finger movement.
  ///
  /// Upward drag (`primaryDelta < 0`) increases progress toward `1.0`.
  void handleDragUpdate(double primaryDelta, double travelDistance) {
    if (_disposed || travelDistance <= 0) return;
    _settleToken++;
    if (_controller.isAnimating) _controller.stop();
    _controller.value =
        (_controller.value - (primaryDelta / travelDistance)).clamp(0.0, 1.0);
  }

  /// Settles the sheet on release using velocity (`500 px/s`) or `0.45` position.
  void handleDragEnd(double primaryVelocity) {
    if (_disposed) return;
    if (primaryVelocity.abs() > _velocityThreshold) {
      if (primaryVelocity < 0) {
        expand(velocity: primaryVelocity);
      } else {
        collapse(velocity: primaryVelocity);
      }
      return;
    }
    if (_controller.value > _snapThreshold) {
      expand(velocity: primaryVelocity);
    } else {
      collapse(velocity: primaryVelocity);
    }
  }

  /// Linearly maps [value] from `[start, end]` into `[0.0, 1.0]`.
  double interval(double start, double end) {
    if (end <= start) return _controller.value >= end ? 1.0 : 0.0;
    return ((_controller.value - start) / (end - start)).clamp(0.0, 1.0);
  }

  /// Static variant for mapping an arbitrary [t] over `[start, end]`.
  static double intervalOf(double t, double start, double end) {
    if (end <= start) return t >= end ? 1.0 : 0.0;
    return ((t - start) / (end - start)).clamp(0.0, 1.0);
  }

  void _syncFlags() {
    final open = _controller.value > 0.01;
    if (isOpenNotifier.value != open) isOpenNotifier.value = open;
    final expanded = _controller.value >= 0.99;
    if (isExpandedNotifier.value != expanded) {
      isExpandedNotifier.value = expanded;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _settleToken++;
    if (identical(activeInstance, this)) {
      activeInstance = null;
    }
    _innerBackHandler = null;
    _controller.removeListener(_syncFlags);
    _controller.dispose();
    isOpenNotifier.dispose();
    isExpandedNotifier.dispose();
    sharedArtworkOpacity.dispose();
    miniDismissProgress.dispose();
  }
}
