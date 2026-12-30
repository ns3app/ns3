import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker, TickerCallback;
import 'package:flutter/services.dart' show PredictiveBackEvent;

import 'card_zoom_route.dart';

/// Material 3 standard easing curve.
const Curve kStandardEasing = Cubic(0.2, 0.0, 0.0, 1.0);

/// Returns the time in `[0, 1]` at which monotonically rising [curve] hits [value].
double curveTimeFor(Curve curve, double value) {
  if (value <= 0) return 0;
  if (value >= 1) return 1;
  var low = 0.0;
  var high = 1.0;
  for (var i = 0; i < 24; i++) {
    final middle = (low + high) / 2;
    if (curve.transform(middle) < value) {
      low = middle;
    } else {
      high = middle;
    }
  }
  return (low + high) / 2;
}

/// Drops up to the first 3 slow frames of a transition so a heavy new page
/// plays its entire entrance animation cleanly instead of jumping ahead.
class SteadyStartTicks implements TickerProvider {
  const SteadyStartTicks(this.vsync, {this.held});

  final TickerProvider vsync;
  final bool Function()? held;

  static const Duration holdLimit = Duration(milliseconds: 200);
  static const double _late = 2.5;
  static const int _first = 3;

  static Duration _frameForRate(double? rate) {
    final hz = rate != null && rate.isFinite && rate > 0 ? rate : 60;
    return Duration(microseconds: (1e6 / hz).round());
  }

  @override
  Ticker createTicker(TickerCallback onTick) {
    var last = Duration.zero;
    var leftOut = Duration.zero;
    var frames = 0;
    var moved = false;
    return vsync.createTicker((elapsed) {
      if (elapsed < last) {
        last = Duration.zero;
        leftOut = Duration.zero;
        frames = 0;
        moved = false;
      }
      final step = elapsed - last;
      last = elapsed;
      if (!moved && elapsed < holdLimit && (held?.call() ?? false)) {
        leftOut = elapsed;
        onTick(Duration.zero);
        return;
      }
      if (!moved && frames == 0 && step == Duration.zero) {
        onTick(Duration.zero);
        return;
      }
      if (frames < _first) {
        final frame = _frameForRate(
          WidgetsBinding
              .instance.platformDispatcher.displays.firstOrNull?.refreshRate,
        );
        if (step > frame * _late) {
          leftOut += step - frame;
        }
        frames++;
      }
      moved = true;
      final adjusted = elapsed - leftOut;
      onTick(adjusted < Duration.zero ? Duration.zero : adjusted);
    });
  }
}

/// Mixin giving a [TransitionRoute] a steady first-frame animation controller.
mixin SteadyStartRoute<T> on TransitionRoute<T> {
  int _holds = 0;

  void holdStart() => _holds++;

  void releaseStart() {
    if (_holds > 0) _holds--;
  }

  @override
  AnimationController createAnimationController() => AnimationController(
        duration: transitionDuration,
        reverseDuration: reverseTransitionDuration,
        debugLabel: debugLabel,
        vsync: SteadyStartTicks(
          navigator!,
          held: () => _holds > 0 && controller?.status == AnimationStatus.forward,
        ),
      );
}

/// Standard push route whose opening transition waits out heavy first frames.
class SteadyPageRoute<T> extends MaterialPageRoute<T> with SteadyStartRoute<T> {
  SteadyPageRoute({
    required super.builder,
    super.settings,
    super.requestFocus,
    super.fullscreenDialog,
  });
}

/// App-wide page transitions:
/// - Android avoids Flutter's default `PredictiveBackPageTransitionsBuilder`
///   (flutter#152323) and uses card-pop exits driven by [AppBackSwipe].
/// - iOS uses native Cupertino transitions.
const PageTransitionsTheme appPageTransitionsTheme = PageTransitionsTheme(
  builders: <TargetPlatform, PageTransitionsBuilder>{
    TargetPlatform.android: ReducedMotionPageTransitionsBuilder(
      CardBackPageTransitionsBuilder(),
    ),
    TargetPlatform.iOS: ReducedMotionPageTransitionsBuilder(
      CupertinoPageTransitionsBuilder(),
    ),
  },
);

/// Respects `MediaQuery.disableAnimations` while preserving interactive back
/// swipes under reduced motion.
class ReducedMotionPageTransitionsBuilder extends PageTransitionsBuilder {
  const ReducedMotionPageTransitionsBuilder(this.builder);

  final PageTransitionsBuilder builder;

  @override
  Duration get transitionDuration => builder.transitionDuration;

  @override
  Duration get reverseTransitionDuration => builder.reverseTransitionDuration;

  @override
  DelegatedTransitionBuilder? get delegatedTransition {
    final delegated = builder.delegatedTransition;
    if (delegated == null) return null;
    return (context, animation, secondaryAnimation, allowSnapshotting, child) {
      if (_reduced(context, Navigator.maybeOf(context))) return child;
      return delegated(
        context,
        animation,
        secondaryAnimation,
        allowSnapshotting,
        child,
      );
    };
  }

  static bool _reduced(BuildContext context, NavigatorState? navigator) =>
      MediaQuery.maybeDisableAnimationsOf(context) == true &&
      !(navigator?.userGestureInProgress ?? false);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final reduced = _reduced(context, route.navigator);
    return Offstage(
      offstage: reduced && animation.status == AnimationStatus.reverse,
      child: builder.buildTransitions<T>(
        route,
        context,
        reduced ? kAlwaysCompleteAnimation : animation,
        reduced ? kAlwaysDismissedAnimation : secondaryAnimation,
        child,
      ),
    );
  }
}

class _ArrivingFade extends Curve {
  const _ArrivingFade();

  @override
  double transformInternal(double t) {
    final way = kStandardEasing.transform(t);
    final opacity = way / CardBackPageTransitionsBuilder._solidAt;
    return opacity < 1 ? opacity : 1;
  }
}

/// Phone page transition:
/// - **Push:** incoming page glides in from 1/3 width while quickly fading
///   solid; covered page slides aside (`-0.25` width) under a `0.32` scrim.
/// - **Back / pop:** leaving page shrinks to a rounded `28dp` card (`0.88`
///   scale) and glides off the trailing side while the uncovered page returns.
class CardBackPageTransitionsBuilder extends PageTransitionsBuilder {
  const CardBackPageTransitionsBuilder();

  static const Duration _duration = Duration(milliseconds: 350);
  static const double _enterShift = 1 / 3;
  static const double _coveredShift = 0.25;
  static const double _cardScale = 0.88;
  static const double _cardRadius = 28;
  static const double _scrim = 0.32;
  static const double _solidAt = 0.75;
  static const double _backPreview = 0.8;

  static final Animatable<double> _move = CurveTween(curve: kStandardEasing);
  static final Animatable<Offset> _slideIn = Tween<Offset>(
    begin: const Offset(_enterShift, 0),
    end: Offset.zero,
  ).chain(_move);
  static final Animatable<double> _solid = CurveTween(
    curve: const _ArrivingFade(),
  );
  static final Animatable<double> _uncover = Tween<double>(
    begin: 1,
    end: 0,
  ).chain(_move);

  static final Expando<bool> _pages = Expando<bool>();

  /// Whether [route] uses this builder so [AppBackSwipe] can drive its pop.
  static bool moves(Route<dynamic> route) => _pages[route] ?? false;

  /// Maps a system predictive-back progress (`0..1`) onto route animation value.
  static double backSwipeValue(double progress) =>
      1 - curveTimeFor(kStandardEasing, _backPreview * progress.clamp(0.0, 1.0));

  @override
  Duration get transitionDuration => _duration;

  @override
  Duration get reverseTransitionDuration => _duration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    _pages[route] = true;
    return _PhonePageTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: child,
    );
  }
}

class _PhonePageTransition extends StatefulWidget {
  const _PhonePageTransition({
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_PhonePageTransition> createState() => _PhonePageTransitionState();
}

class _PhonePageTransitionState extends State<_PhonePageTransition> {
  final ProxyAnimation _enter = ProxyAnimation();
  final ProxyAnimation _leave = ProxyAnimation();
  final ProxyAnimation _covered = ProxyAnimation();
  late final Animation<double> _opacity =
      CardBackPageTransitionsBuilder._solid.animate(_enter);
  late final Animation<Offset> _position =
      CardBackPageTransitionsBuilder._slideIn.animate(_enter);

  late AnimationStatus _pageStatus = widget.animation.status;
  late AnimationStatus _coverStatus = widget.secondaryAnimation.status;
  late bool _leaving = _pageStatus == AnimationStatus.reverse;
  late bool _uncovering = _coverStatus == AnimationStatus.reverse;

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_pageChanged);
    widget.secondaryAnimation.addStatusListener(_coverChanged);
    _connect();
  }

  @override
  void didUpdateWidget(_PhonePageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    final page = !identical(oldWidget.animation, widget.animation);
    final cover = !identical(
      oldWidget.secondaryAnimation,
      widget.secondaryAnimation,
    );
    if (!page && !cover) return;
    if (page) {
      oldWidget.animation.removeStatusListener(_pageChanged);
      widget.animation.addStatusListener(_pageChanged);
      _leaving = _fromTop(widget.animation, _pageStatus, _leaving);
      _pageStatus = widget.animation.status;
    }
    if (cover) {
      oldWidget.secondaryAnimation.removeStatusListener(_coverChanged);
      widget.secondaryAnimation.addStatusListener(_coverChanged);
      _uncovering = _fromTop(
        widget.secondaryAnimation,
        _coverStatus,
        _uncovering,
      );
      _coverStatus = widget.secondaryAnimation.status;
    }
    _connect();
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_pageChanged);
    widget.secondaryAnimation.removeStatusListener(_coverChanged);
    super.dispose();
  }

  static bool _fromTop(
    Animation<double> animation,
    AnimationStatus last,
    bool held,
  ) =>
      animation.status.isAnimating && !last.isAnimating
          ? animation.value > 0.5
          : held;

  void _pageChanged(AnimationStatus status) {
    final leaving = _fromTop(widget.animation, _pageStatus, _leaving);
    _pageStatus = status;
    if (leaving == _leaving) return;
    _leaving = leaving;
    _connect();
  }

  void _coverChanged(AnimationStatus status) {
    final uncovering = _fromTop(
      widget.secondaryAnimation,
      _coverStatus,
      _uncovering,
    );
    _coverStatus = status;
    if (uncovering == _uncovering) return;
    _uncovering = uncovering;
    _connect();
  }

  void _connect() {
    final page = widget.animation;
    _enter.parent = _leaving ? kAlwaysCompleteAnimation : page;
    _leave.parent =
        _leaving ? ReverseAnimation(page) : kAlwaysDismissedAnimation;
    final cover = widget.secondaryAnimation;
    _covered.parent = _uncovering
        ? CardBackPageTransitionsBuilder._uncover
            .animate(ReverseAnimation(cover))
        : CardBackPageTransitionsBuilder._move.animate(cover);
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(
        position: _position,
        textDirection: Directionality.of(context),
        child: _LeavingCard(
          progress: _leave,
          child: _CoveredPage(amount: _covered, child: widget.child),
        ),
      ),
    );
  }
}

/// Single predictive-back observer driving both [CardBackPageTransitionsBuilder]
/// pages and [CardZoomPageRoute] album/playlist screens without hijacking
/// root modals, popups, or the Now Playing overlay sheet.
class AppBackSwipe with WidgetsBindingObserver {
  AppBackSwipe(this._navigators);

  final Iterable<NavigatorState?> Function() _navigators;
  PageRoute<dynamic>? _page;

  PageRoute<dynamic>? _target() {
    for (final navigator in _navigators()) {
      if (navigator == null) continue;
      Route<dynamic>? top;
      navigator.popUntil((route) {
        top = route;
        return true;
      });
      final route = top;
      if (route == null ||
          route.isFirst ||
          route.popDisposition == RoutePopDisposition.bubble ||
          route.popDisposition == RoutePopDisposition.doNotPop) {
        continue;
      }
      return route is PageRoute &&
              (CardBackPageTransitionsBuilder.moves(route) ||
                  route is CardZoomPageRoute) &&
              route.popGestureEnabled
          ? route
          : null;
    }
    return null;
  }

  double _value(PageRoute<dynamic> page, double progress) =>
      page is CardZoomPageRoute
          ? CardZoomPageRoute.backSwipeValue(progress)
          : CardBackPageTransitionsBuilder.backSwipeValue(progress);

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final previous = _page;
    if (previous != null) {
      previous.handleCancelBackGesture();
      _page = null;
    }
    final page = _page = backEvent.isButtonEvent ? null : _target();
    page?.handleStartBackGesture(progress: _value(page, backEvent.progress));
    return page != null;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    final page = _page;
    if (page == null || !page.isCurrent) return;
    page.handleUpdateBackGestureProgress(
      progress: _value(page, backEvent.progress),
    );
  }

  @override
  void handleCommitBackGesture() {
    final page = _page;
    _page = null;
    if (page == null) return;
    if (!page.isCurrent) {
      page.handleCancelBackGesture();
      return;
    }
    if (page is CardZoomPageRoute) {
      page.handleCommitBackGesture();
      return;
    }
    final navigator = page.navigator;
    navigator?.pop();
    navigator?.didStopUserGesture();
  }

  @override
  void handleCancelBackGesture() {
    _page?.handleCancelBackGesture();
    _page = null;
  }
}

class _LeavingCard extends AnimatedWidget {
  const _LeavingCard({required Animation<double> progress, required this.child})
      : super(listenable: progress);

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final time = (listenable as Animation<double>).value;
    final drawnIn = kStandardEasing.transform(time);
    final direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return FractionalTranslation(
      translation: Offset(Curves.easeInCubic.transform(time) * direction, 0),
      child: Transform.scale(
        scale: 1 - (1 - CardBackPageTransitionsBuilder._cardScale) * drawnIn,
        child: ClipRRect(
          clipBehavior: drawnIn > 0 ? Clip.antiAlias : Clip.none,
          borderRadius: BorderRadius.circular(
            CardBackPageTransitionsBuilder._cardRadius * drawnIn,
          ),
          child: child,
        ),
      ),
    );
  }
}

class _CoveredPage extends AnimatedWidget {
  const _CoveredPage({required Animation<double> amount, required this.child})
      : super(listenable: amount);

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final amount = (listenable as Animation<double>).value;
    final direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return ColoredBox(
      color: amount > 0
          ? Theme.of(context).scaffoldBackgroundColor
          : Colors.transparent,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          color: Colors.black.withValues(
            alpha: CardBackPageTransitionsBuilder._scrim * amount,
          ),
        ),
        child: FractionalTranslation(
          translation: Offset(
            -CardBackPageTransitionsBuilder._coveredShift * amount * direction,
            0,
          ),
          child: child,
        ),
      ),
    );
  }
}
