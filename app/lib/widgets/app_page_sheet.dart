import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;

import '../routes/page_transitions.dart';

/// Elevated grouped sheet surface color for the floating page sheet
/// (`#1C1C1E` in dark mode, `#F2F2F7` in light mode) so the sheet reads as a
/// distinct floating layer over the page behind it.
Color appPageSheetColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF1C1C1E)
        : const Color(0xFFF2F2F7);

/// Marks pages hosted inside [showAppPageSheet] so headers and sub-pages
/// adopt the sheet's compact chrome and can dismiss the whole sheet.
class AppPageSheetScope extends InheritedWidget {
  const AppPageSheetScope({
    super.key,
    required this.close,
    required super.child,
  });

  /// Dismisses the entire page sheet.
  final VoidCallback close;

  static AppPageSheetScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppPageSheetScope>();

  @override
  bool updateShouldNotify(AppPageSheetScope oldWidget) => false;
}

/// Presents [builder] as a floating page sheet rising over the current
/// screen (including mini player & bottom navigation bar):
/// - Top rounded `38dp` sheet resting `10dp` below the status bar.
/// - Nested `Navigator` so sub-pages open inside the sheet.
/// - Drag down at the top of the root list, tap the round glass Close (`×`)
///   button, tap the dimmed top strip, or swipe predictive Back to dismiss.
Future<T?> showAppPageSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final route = _AppPageSheetRoute<T>(
    builder: builder,
    barrierColor: Colors.black.withValues(alpha: dark ? 0.50 : 0.30),
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    reducedMotion: MediaQuery.disableAnimationsOf(context),
    capturedThemes: InheritedTheme.capture(
      from: context,
      to: navigator.context,
    ),
  );
  return navigator.push(route);
}

class _AppPageSheetRoute<T> extends PopupRoute<T> with SteadyStartRoute<T> {
  _AppPageSheetRoute({
    required this.builder,
    required this.barrierColor,
    required this.barrierLabel,
    required this.reducedMotion,
    required this.capturedThemes,
  });

  static const double _backGesturePreview = 0.25;

  static final SpringDescription _standardSpring =
      SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 350),
    bounce: 0,
  );
  static final SpringDescription _fastSpring =
      SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 250),
    bounce: 0,
  );

  static const Duration _openDuration = Duration(milliseconds: 500);
  static const Duration _closeDuration = Duration(milliseconds: 260);
  static const Curve _openCurve = Cubic(0.22, 1.0, 0.36, 1.0);
  static const Curve _closeCurve = Cubic(0.4, 0.0, 1.0, 1.0);

  final WidgetBuilder builder;
  final bool reducedMotion;
  final CapturedThemes capturedThemes;

  bool Function()? _canPopInner;
  _PageSheetBackGesture? _backGesture;
  bool _backGestureActive = false;
  bool _followsFinger = false;

  @override
  final Color barrierColor;

  @override
  final String barrierLabel;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration =>
      reducedMotion ? Duration.zero : _openDuration;

  @override
  Duration get reverseTransitionDuration =>
      reducedMotion ? Duration.zero : _closeDuration;

  late final CurvedAnimation _eased = CurvedAnimation(
    parent: animation!,
    curve: _openCurve,
    reverseCurve: _closeCurve,
  );

  @override
  void install() {
    super.install();
    WidgetsBinding.instance.addObserver(
      _backGesture = _PageSheetBackGesture(this),
    );
  }

  double get _height => subtreeContext?.size?.height ?? 0;

  double get _slideOffset =>
      1.0 - (_followsFinger ? animation!.value : _eased.value);

  /// Moves the sheet down by [delta] px; returns overflow to scroll the list.
  double _dragBy(double delta) {
    final controller = this.controller!;
    final height = _height;
    if (height <= 0 || !isCurrent) return delta;
    _followsFinger = true;
    final next = controller.value - delta / height;
    if (next >= 1.0) {
      controller.value = 1.0;
      _followsFinger = false;
      return (1.0 - next) * height;
    }
    controller.value = math.max(next, 0.0);
    return 0.0;
  }

  /// Releases a drag with downward [velocity] (px/s): quick flick or > 1/3
  /// dismissed closes smoothly; otherwise springs back open.
  void _release(double velocity) {
    if (!_followsFinger) return;
    final controller = this.controller!;
    final height = _height;
    final offset = (1.0 - controller.value) * height;
    final unitVelocity = height > 0 ? -velocity / height : 0.0;
    final dismiss =
        isCurrent &&
        (velocity > 700 || (velocity > -300 && offset > height / 3));
    if (dismiss) {
      navigator!.pop();
      if (!reducedMotion) {
        controller.animateBackWith(
          SpringSimulation(_fastSpring, controller.value, 0.0, unitVelocity),
        );
      }
      return;
    }
    if (reducedMotion || controller.value >= 1.0) {
      controller.value = 1.0;
      _followsFinger = false;
      return;
    }
    controller
        .animateWith(
          SpringSimulation(_standardSpring, controller.value, 1.0, unitVelocity),
        )
        .then((_) {
          if (!isActive) return;
          controller.value = 1.0;
          _followsFinger = false;
        });
  }

  bool _startBackGesture(PredictiveBackEvent event) {
    if (event.isButtonEvent ||
        !isCurrent ||
        reducedMotion ||
        (_canPopInner?.call() ?? false) ||
        popDisposition != RoutePopDisposition.pop ||
        !(controller?.isCompleted ?? false)) {
      return false;
    }
    _backGestureActive = true;
    _followsFinger = true;
    navigator?.didStartUserGesture();
    _updateBackGesture(event);
    return true;
  }

  void _updateBackGesture(PredictiveBackEvent event) {
    if (!_backGestureActive || !isCurrent) return;
    controller?.value =
        (1.0 - _backGesturePreview * event.progress).clamp(0.0, 1.0);
  }

  void _commitBackGesture() {
    if (!_backGestureActive) return;
    _backGestureActive = false;
    final nav = navigator;
    if (isCurrent) {
      nav?.pop();
      if (!reducedMotion && controller != null) {
        controller!.animateBackWith(
          SpringSimulation(_fastSpring, controller!.value, 0.0, 0.0),
        );
      }
    } else if (isActive) {
      controller?.value = 1.0;
      _followsFinger = false;
    }
    nav?.didStopUserGesture();
  }

  void _cancelBackGesture() {
    if (!_backGestureActive) return;
    _backGestureActive = false;
    navigator?.didStopUserGesture();
    if (!isActive || controller == null) return;
    if (reducedMotion) {
      controller!.value = 1.0;
      _followsFinger = false;
      return;
    }
    controller!
        .animateWith(
          SpringSimulation(_standardSpring, controller!.value, 1.0, 0.0),
        )
        .then((_) {
          if (!isActive) return;
          controller!.value = 1.0;
          _followsFinger = false;
        });
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) =>
      capturedThemes.wrap(_AppPageSheet(route: this));

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      AnimatedBuilder(
        animation: animation,
        builder: (context, child) => FractionalTranslation(
          translation: Offset(0.0, _slideOffset),
          child: child,
        ),
        child: child,
      );

  @override
  void dispose() {
    if (_backGesture case final observer?) {
      WidgetsBinding.instance.removeObserver(observer);
    }
    _canPopInner = null;
    _eased.dispose();
    super.dispose();
  }
}

class _PageSheetBackGesture with WidgetsBindingObserver {
  _PageSheetBackGesture(this.route);

  final _AppPageSheetRoute<Object?> route;

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) =>
      route._startBackGesture(backEvent);

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) =>
      route._updateBackGesture(backEvent);

  @override
  void handleCommitBackGesture() => route._commitBackGesture();

  @override
  void handleCancelBackGesture() => route._cancelBackGesture();
}

class _AppPageSheet extends StatefulWidget {
  const _AppPageSheet({required this.route});

  final _AppPageSheetRoute<Object?> route;

  @override
  State<_AppPageSheet> createState() => _AppPageSheetState();
}

class _AppPageSheetState extends State<_AppPageSheet> {
  static const double _topGap = 10.0;
  static const double _radius = 36.0;

  final _navigatorKey = GlobalKey<NavigatorState>();
  late final _scroll = _SheetScrollController(widget.route);

  @override
  void initState() {
    super.initState();
    widget.route._canPopInner =
        () => _navigatorKey.currentState?.canPop() ?? false;
  }

  void _close() {
    if (widget.route.isCurrent) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    widget.route._canPopInner = null;
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final theme = Theme.of(context);
    final sheetColor = appPageSheetColor(context);
    final sheetTheme = theme.copyWith(
      scaffoldBackgroundColor: sheetColor,
      colorScheme: theme.colorScheme.copyWith(surface: sheetColor),
      appBarTheme: theme.appBarTheme.copyWith(backgroundColor: sheetColor),
    );
    return Padding(
      padding: EdgeInsets.only(top: media.padding.top + _topGap),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(_radius)),
        child: ColoredBox(
          color: sheetColor,
          child: LayoutBuilder(
            builder: (context, constraints) => MediaQuery(
              data: media
                  .removePadding(removeTop: true)
                  .removeViewPadding(removeTop: true)
                  .copyWith(size: constraints.biggest),
              child: Theme(
                data: sheetTheme,
                child: AppPageSheetScope(
                  close: _close,
                  child: HeroControllerScope.none(
                    child: NavigatorPopHandler<Object?>(
                      onPopWithResult: (_) =>
                          _navigatorKey.currentState?.maybePop(),
                      child: Navigator(
                        key: _navigatorKey,
                        onGenerateInitialRoutes: (_, __) => [
                          SteadyPageRoute<void>(
                            builder: (context) => PrimaryScrollController(
                              controller: _scroll,
                              child: widget.route.builder(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetScrollController extends ScrollController {
  _SheetScrollController(this.sheet);

  final _AppPageSheetRoute<Object?> sheet;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) =>
      _SheetScrollPosition(
        sheet: sheet,
        physics: physics,
        context: context,
        oldPosition: oldPosition,
        initialPixels: initialScrollOffset,
        keepScrollOffset: keepScrollOffset,
        debugLabel: debugLabel,
      );
}

class _SheetScrollPosition extends ScrollPositionWithSingleContext {
  _SheetScrollPosition({
    required this.sheet,
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    super.keepScrollOffset,
    super.debugLabel,
  });

  final _AppPageSheetRoute<Object?> sheet;
  bool _movesSheet = false;

  @override
  void applyUserOffset(double delta) {
    if (axis == Axis.vertical &&
        (_movesSheet || (delta > 0 && pixels <= minScrollExtent))) {
      final rest = sheet._dragBy(delta);
      _movesSheet = sheet._followsFinger;
      if (rest != 0) super.applyUserOffset(rest);
      return;
    }
    super.applyUserOffset(delta);
  }

  @override
  void goBallistic(double velocity) {
    if (_movesSheet) {
      _movesSheet = false;
      sheet._release(-velocity);
      super.goBallistic(0);
      return;
    }
    super.goBallistic(velocity);
  }

  @override
  void dispose() {
    if (_movesSheet) sheet._release(0);
    super.dispose();
  }
}

/// Pinned page sheet header:
/// - Root page (`isSubPage == false`): left-aligned `22dp` bold title + round
///   frosted glass Close (`×`) button on the right.
/// - Sub-page (`isSubPage == true`): round frosted glass Back (`←`) button on
///   the left + centered `17dp` title.
class AppSheetHeader extends StatelessWidget {
  const AppSheetHeader({
    super.key,
    required this.title,
    this.isSubPage = false,
    this.trailing,
  });

  final String title;
  final bool isSubPage;
  final Widget? trailing;

  static const double _buttonSize = 42.0;
  static const double _topPad = 14.0;
  static const double _bottomPad = 10.0;

  @override
  Widget build(BuildContext context) {
    final scope = AppPageSheetScope.maybeOf(context);
    final theme = Theme.of(context);
    final color = theme.scaffoldBackgroundColor;
    final titleStyle = isSubPage
        ? theme.textTheme.titleMedium?.copyWith(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: theme.colorScheme.onSurface,
          )
        : theme.textTheme.titleLarge?.copyWith(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: theme.colorScheme.onSurface,
          );
    final extent = _topPad + _buttonSize + _bottomPad;

    final row = isSubPage
        ? NavigationToolbar(
            leading: _SheetGlassCircleButton(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Back',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            middle: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: titleStyle,
            ),
            trailing: trailing,
            middleSpacing: 12,
          )
        : Row(
            children: [
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: titleStyle,
                ),
              ),
              if (trailing != null) ...[
                trailing!,
                const SizedBox(width: 10),
              ],
              _SheetGlassCircleButton(
                icon: Icons.close_rounded,
                tooltip: 'Close',
                onPressed: scope?.close ?? () => Navigator.maybePop(context),
              ),
            ],
          );

    return SliverPersistentHeader(
      pinned: true,
      delegate: _SheetHeaderDelegate(
        extent: extent,
        color: color,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, _topPad, 16, _bottomPad),
          child: SizedBox(height: _buttonSize, child: row),
        ),
      ),
    );
  }
}

class _SheetHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _SheetHeaderDelegate({
    required this.extent,
    required this.color,
    required this.child,
  });

  final double extent;
  final Color color;
  final Widget child;

  @override
  double get minExtent => extent;

  @override
  double get maxExtent => extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) =>
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: [0.0, 1.0 - AppSheetHeader._bottomPad / extent, 1.0],
            colors: [color, color, color.withValues(alpha: 0.0)],
          ),
        ),
        child: child,
      );

  @override
  bool shouldRebuild(_SheetHeaderDelegate oldDelegate) =>
      oldDelegate.extent != extent ||
      oldDelegate.color != color ||
      oldDelegate.child != child;
}

class _SheetGlassCircleButton extends StatelessWidget {
  const _SheetGlassCircleButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final bg = dark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.06);
    return SizedBox.square(
      dimension: AppSheetHeader._buttonSize,
      child: ClipOval(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: Material(
            color: bg,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: IconButton(
              tooltip: tooltip,
              onPressed: onPressed,
              padding: EdgeInsets.zero,
              icon: Icon(icon, size: 21, color: scheme.onSurface),
            ),
          ),
        ),
      ),
    );
  }
}
