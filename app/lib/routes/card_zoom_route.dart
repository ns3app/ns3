import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/cupertino.dart'
    show CupertinoPageTransition, CupertinoRouteTransitionMixin;
import 'package:flutter/gestures.dart' show HorizontalDragGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show Simulation, SpringDescription, SpringSimulation, Tolerance;

import 'page_transitions.dart';

/// Marks an artwork card whose tap opens a page with [pushCardPage].
///
/// The destination page zooms smoothly out of this card's bounds on open,
/// shrinks under predictive or left-edge back swipes, and folds back into
/// this exact card on close.
class CardZoomSource extends StatefulWidget {
  const CardZoomSource({
    super.key,
    this.radius = 0,
    this.boundsKey,
    required this.child,
  });

  /// Corner radius of the source card artwork.
  final double radius;

  /// Optional key pointing to the artwork box inside a full-width row so the
  /// zoom originates from the artwork rather than the full row width.
  final GlobalKey? boundsKey;

  final Widget child;

  @override
  State<CardZoomSource> createState() => _CardZoomSourceState();
}

class _CardZoomSourceState extends State<CardZoomSource> {
  static _CardZoomSourceState? _lifted;

  void _handlePointerUp(PointerUpEvent event) {
    _lifted = this;
    scheduleMicrotask(() {
      if (identical(_lifted, this)) _lifted = null;
    });
  }

  Rect? get bounds {
    if (!mounted) return null;
    final targetContext = widget.boundsKey?.currentContext ?? context;
    final box = targetContext.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  @override
  Widget build(BuildContext context) =>
      Listener(onPointerUp: _handlePointerUp, child: widget.child);
}

/// Helper wrapping a full-width album/playlist row so tapping anywhere on the
/// row zooms the destination page cleanly out of the artwork box keyed by the
/// [GlobalKey] passed to [builder].
class CardZoomRow extends StatefulWidget {
  const CardZoomRow({
    super.key,
    this.radius = 10,
    required this.builder,
  });

  final double radius;
  final Widget Function(BuildContext context, GlobalKey artworkKey) builder;

  @override
  State<CardZoomRow> createState() => _CardZoomRowState();
}

class _CardZoomRowState extends State<CardZoomRow> {
  final GlobalKey _artworkKey = GlobalKey();

  @override
  Widget build(BuildContext context) => CardZoomSource(
        radius: widget.radius,
        boundsKey: _artworkKey,
        child: widget.builder(context, _artworkKey),
      );
}

/// Captured handle to the tapped [CardZoomSource] for delayed pushes.
final class TappedCard {
  const TappedCard._(this._source);

  final _CardZoomSourceState? _source;
}

/// Captures the [CardZoomSource] most recently tapped in this dispatch turn.
TappedCard takeTappedCard() {
  final source = _CardZoomSourceState._lifted;
  _CardZoomSourceState._lifted = null;
  return TappedCard._(source);
}

/// Builds a [CardZoomPageRoute] zooming from the tapped [CardZoomSource], or
/// falls back to [SteadyPageRoute] when no card source is available.
PageRoute<T> cardPageRoute<T>(
  NavigatorState navigator,
  WidgetBuilder builder, {
  TappedCard? card,
}) {
  final source = (card ?? takeTappedCard())._source;
  if (source == null ||
      source.bounds == null ||
      !identical(Navigator.maybeOf(source.context), navigator)) {
    return SteadyPageRoute<T>(builder: builder);
  }
  return CardZoomPageRoute<T>(
    builder: builder,
    cardBounds: () => source.bounds,
    cardRadius: source.widget.radius,
  );
}

/// Pushes [builder] using [cardPageRoute].
Future<T?> pushCardPage<T>(
  BuildContext context,
  WidgetBuilder builder, {
  TappedCard? card,
}) {
  final navigator = Navigator.of(context);
  return navigator.push(cardPageRoute<T>(navigator, builder, card: card));
}

/// Full-page zoom route:
/// opens from the tapped card's exact width & top edge on a 350ms smooth
/// critically damped spring, shrinks into a rounded card under back-swipe,
/// and zooms straight back onto the source card when popped.
class CardZoomPageRoute<T> extends PageRoute<T> with SteadyStartRoute<T> {
  CardZoomPageRoute({
    required this.builder,
    required ValueGetter<Rect?> cardBounds,
    this.cardRadius = 0,
    super.settings,
  }) : _cardBounds = cardBounds;

  final WidgetBuilder builder;
  final double cardRadius;
  final ValueGetter<Rect?> _cardBounds;
  Rect? _lastCard;

  static final SpringDescription _standardSpring =
      SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 350),
    bounce: 0,
  );

  static const double _scrim = 0.20;
  static const double _solidAt = 0.35;
  static const double _goneAt = 0.10;
  static const double _roundest = 32;
  static const double _swipeShrink = 0.40;
  static const Tolerance _settled = Tolerance(distance: 0.002, velocity: 0.02);

  bool _dragging = false;
  double? _releasedAt;
  double _releaseVelocity = 0;

  static double backSwipeValue(double progress) => 1 - progress.clamp(0.0, 1.0);

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 520);

  @override
  void install() {
    super.install();
    controller!.addStatusListener(_settle);
  }

  void _settle(AnimationStatus status) {
    if (!status.isAnimating && !_dragging) _releasedAt = null;
  }

  @override
  Simulation? createSimulation({required bool forward}) {
    final velocity = _releaseVelocity;
    _releaseVelocity = 0;
    final end = forward ? 1.0 : 0.0;
    final context = navigator?.context;
    if (context != null &&
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      return _Settled(end);
    }
    return SpringSimulation(
      _standardSpring,
      controller!.value,
      end,
      velocity,
      snapToEnd: true,
      tolerance: _settled,
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) =>
      Semantics(
        scopesRoute: true,
        explicitChildNodes: true,
        child: builder(context),
      );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      _ZoomTransition(
        route: this,
        child: CupertinoPageTransition(
          primaryRouteAnimation: kAlwaysCompleteAnimation,
          secondaryRouteAnimation: secondaryAnimation,
          linearTransition: navigator?.userGestureInProgress ?? false,
          child: child,
        ),
      );

  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) =>
      nextRoute is PageRoute &&
      !nextRoute.fullscreenDialog &&
      (nextRoute is MaterialRouteTransitionMixin ||
          nextRoute is CupertinoRouteTransitionMixin);

  @override
  bool didPop(T? result) {
    if (_dragging) {
      _dragging = false;
      _releasedAt = controller!.value;
      navigator?.didStopUserGesture();
    }
    return super.didPop(result);
  }

  @override
  void handleStartBackGesture({double progress = 0}) {
    _startDrag();
    controller!.value = progress;
  }

  @override
  void handleUpdateBackGestureProgress({required double progress}) {
    if (_dragging && isCurrent) controller!.value = progress;
  }

  @override
  void handleCommitBackGesture() => _endDrag(pop: true);

  @override
  void handleCancelBackGesture() => _endDrag(pop: false);

  void _startDrag() {
    if (_dragging) return;
    final navigator = this.navigator;
    if (navigator == null || controller == null) return;
    _dragging = true;
    _releasedAt = null;
    navigator.didStartUserGesture();
  }

  void _dragBy(double delta) {
    final ctrl = controller;
    if (_dragging && isCurrent && ctrl != null) ctrl.value -= delta;
  }

  void _release(double velocity) {
    final ctrl = controller;
    if (!_dragging || ctrl == null) return;
    _endDrag(
      pop: velocity.abs() >= 1 ? velocity > 0 : ctrl.value < 0.5,
      velocity: -velocity,
    );
  }

  void _endDrag({required bool pop, double velocity = 0}) {
    if (!_dragging) return;
    _dragging = false;
    final navigator = this.navigator;
    final ctrl = controller;
    if (ctrl == null) {
      if (navigator != null && navigator.mounted) {
        navigator.didStopUserGesture();
      }
      return;
    }
    _releasedAt = ctrl.value;
    if (pop && isCurrent && navigator != null) {
      _releaseVelocity = math.min(velocity, 0);
      navigator.pop();
    } else if (isActive) {
      _releaseVelocity = math.max(velocity, 0);
      final sim = createSimulation(forward: true);
      if (sim != null) ctrl.animateWith(sim);
    }
    if (navigator != null && navigator.mounted) {
      navigator.didStopUserGesture();
    }
  }

  void _abandonDrag() {
    if (!_dragging) return;
    _dragging = false;
    final navigator = this.navigator;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigator?.mounted ?? false) navigator!.didStopUserGesture();
    });
  }

  Rect? _cardIn(RenderBox? space) {
    final card = _cardBounds() ?? _lastCard;
    _lastCard = card;
    if (card == null || space == null || !space.attached) return null;
    return Rect.fromPoints(
      space.globalToLocal(card.topLeft),
      space.globalToLocal(card.bottomRight),
    );
  }

  _Pose _cardPose(Rect card, Size size) => _Pose(
        Rect.fromLTWH(
          card.left,
          card.top,
          card.width,
          size.height * card.width / size.width,
        ),
        cardRadius,
        0,
      );

  _Pose _zoomPose(double t, Rect card, Size size, {bool closing = false}) {
    final rect = Rect.lerp(_cardPose(card, size).rect, Offset.zero & size, t)!;
    var inset = math.min(
      math.min(rect.left, rect.top),
      size.width - rect.right,
    );
    final below = size.height - rect.bottom;
    if (below >= 0) inset = math.min(inset, below);
    final radius = math.min(
      lerpDouble(cardRadius, _roundest, t)!,
      math.max(inset, cardRadius * (1 - t)),
    );
    final from = closing ? _goneAt : 0.0;
    return _Pose(
      rect,
      math.max(radius, 0),
      ((t - from) / (_solidAt - from)).clamp(0.0, 1.0),
    );
  }

  _Pose _swipePose(double t, Size size, TextDirection direction) {
    final pulled = (1 - t).clamp(0.0, 1.0);
    final scale = 1 - _swipeShrink * pulled;
    final width = size.width * scale;
    final height = size.height * scale;
    return _Pose(
      Rect.fromLTWH(
        direction == TextDirection.ltr ? size.width - width : 0,
        (size.height - height) / 2,
        width,
        height,
      ),
      _roundest * (pulled * 10).clamp(0.0, 1.0),
      1,
    );
  }

  _Pose _pose(Size size, RenderBox? space, TextDirection direction) {
    final controller = this.controller!;
    final full = _Pose(Offset.zero & size, 0, 1);
    if (!_dragging && controller.isCompleted) return full;
    if (_dragging) return _swipePose(controller.value, size, direction);
    final t = controller.value.clamp(0.0, 1.0);
    final released = _releasedAt;
    if (released != null && controller.status == AnimationStatus.forward) {
      return _Pose.lerp(
        _swipePose(released, size, direction),
        full,
        released >= 1 ? 1 : ((t - released) / (1 - released)).clamp(0.0, 1.0),
      );
    }
    var card = _cardIn(space);
    if (card == null || !card.overlaps(Offset.zero & size)) {
      card = Rect.fromCenter(
        center: size.center(Offset.zero),
        width: size.width / 2,
        height: size.height / 2,
      );
    }
    if (released == null) {
      return _zoomPose(
        t,
        card,
        size,
        closing: controller.status == AnimationStatus.reverse,
      );
    }
    final swiped = _swipePose(released, size, direction);
    final way = released <= 0 ? 0.0 : (t / released).clamp(0.0, 1.0);
    final onCard = _cardPose(card, size);
    return _Pose(
      Rect.lerp(onCard.rect, swiped.rect, way)!,
      lerpDouble(onCard.radius, swiped.radius, way)!,
      (way / _solidAt).clamp(0.0, 1.0),
    );
  }
}

@immutable
class _Pose {
  const _Pose(this.rect, this.radius, this.opacity);

  final Rect rect;
  final double radius;
  final double opacity;

  static _Pose lerp(_Pose a, _Pose b, double t) => _Pose(
        Rect.lerp(a.rect, b.rect, t)!,
        lerpDouble(a.radius, b.radius, t)!,
        lerpDouble(a.opacity, b.opacity, t)!,
      );
}

class _Settled extends Simulation {
  _Settled(this.end);

  final double end;

  @override
  double x(double time) => end;

  @override
  double dx(double time) => 0;

  @override
  bool isDone(double time) => true;
}

class _ZoomTransition extends StatefulWidget {
  const _ZoomTransition({required this.route, required this.child});

  final CardZoomPageRoute<dynamic> route;
  final Widget child;

  @override
  State<_ZoomTransition> createState() => _ZoomTransitionState();
}

class _ZoomTransitionState extends State<_ZoomTransition> {
  static const double _edge = 20;

  late final HorizontalDragGestureRecognizer _recognizer =
      HorizontalDragGestureRecognizer(debugOwner: this)
        ..onStart = _handleDragStart
        ..onUpdate = _handleDragUpdate
        ..onEnd = _handleDragEnd
        ..onCancel = _handleDragCancel;

  @override
  void dispose() {
    _recognizer.dispose();
    widget.route._abandonDrag();
    super.dispose();
  }

  double _logical(double value) =>
      Directionality.of(context) == TextDirection.rtl ? -value : value;

  void _handleDragStart(DragStartDetails details) => widget.route._startDrag();

  void _handleDragUpdate(DragUpdateDetails details) {
    final width = context.size?.width ?? 0;
    final delta = details.primaryDelta;
    if (width <= 0 || delta == null) return;
    widget.route._dragBy(_logical(delta / width));
  }

  void _handleDragEnd(DragEndDetails details) {
    final width = context.size?.width ?? 0;
    if (width <= 0) {
      widget.route._release(0);
      return;
    }
    widget.route._release(_logical(details.velocity.pixelsPerSecond.dx / width));
  }

  void _handleDragCancel() => widget.route._release(0);

  void _handlePointerDown(PointerDownEvent event) {
    if (widget.route.popGestureEnabled) _recognizer.addPointer(event);
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    final direction = Directionality.of(context);
    final padding = MediaQuery.paddingOf(context);
    final edge = direction == TextDirection.rtl ? padding.right : padding.left;
    return Stack(
      fit: StackFit.expand,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            final pose = route._pose(
              size,
              route.navigator?.overlay?.context.findRenderObject()
                  as RenderBox?,
              direction,
            );
            final scale = size.width > 0 ? pose.rect.width / size.width : 1.0;
            final safeScale = (scale > 0 && scale.isFinite) ? scale : 1.0;
            final scaledRadius = pose.radius / safeScale;
            return Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(
                  color: Colors.black.withValues(
                    alpha: CardZoomPageRoute._scrim *
                        (route.animation?.value.clamp(0.0, 1.0) ?? 1.0),
                  ),
                ),
                Transform(
                  transform: Matrix4.diagonal3Values(safeScale, safeScale, 1)
                    ..setTranslationRaw(pose.rect.left, pose.rect.top, 0),
                  filterQuality: safeScale == 1 ? null : FilterQuality.low,
                  child: ClipRRect(
                    clipBehavior:
                        scaledRadius > 0 ? Clip.antiAlias : Clip.none,
                    borderRadius: BorderRadius.circular(
                      scaledRadius.isFinite && scaledRadius > 0
                          ? scaledRadius
                          : 0,
                    ),
                    child: Opacity(
                      opacity: pose.opacity,
                      child: RepaintBoundary(child: widget.child),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        PositionedDirectional(
          start: 0,
          width: math.max(edge, _edge),
          top: 0,
          bottom: 0,
          child: Listener(
            onPointerDown: _handlePointerDown,
            behavior: HitTestBehavior.translucent,
          ),
        ),
      ],
    );
  }
}
