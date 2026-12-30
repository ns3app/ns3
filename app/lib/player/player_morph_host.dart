import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'artwork_rect_tracker.dart';
import 'player_sheet_controller.dart';

/// Persistent overlay orchestrator replicating the floating-pill Mini Player
/// <-> full-screen Now Playing vertical drag morph inside a single root `Stack`.
///
/// Never uses `Navigator.push` or `showModalBottomSheet`, never calls `setState`
/// inside drag or animation ticks, and passes [sharedArtwork] via
/// `AnimatedBuilder.child` so the image decoder never rebuilds per frame.
class PlayerMorphHost extends StatefulWidget {
  final PlayerSheetController controller;
  final ArtworkRectTracker rectTracker;
  final Widget sharedArtwork;
  final Widget miniPlayer;
  final Widget nowPlaying;
  final Widget? bottomNavigationBar;
  final double miniHeight;
  final double navBarHeight;
  final double collapsedBottomGap;
  final double collapsedHorizontalMargin;
  final Color miniSurfaceColor;
  final double miniSurfaceOpacity;
  final double miniBlurSigma;
  final Color gradientTopColor;
  final Color gradientMidColor;
  final Color gradientBottomColor;
  final ValueListenable<double>? sharedArtworkOpacity;
  final ValueListenable<double>? miniDismissProgress;
  final VoidCallback? onMiniDismissed;
  final ValueListenable<double>? miniHorizontalOffset;
  final ValueListenable<double>? fullHorizontalOffset;

  const PlayerMorphHost({
    super.key,
    required this.controller,
    required this.rectTracker,
    required this.sharedArtwork,
    required this.miniPlayer,
    required this.nowPlaying,
    this.bottomNavigationBar,
    this.miniHeight = 68.0,
    this.navBarHeight = 0.0,
    this.collapsedBottomGap = 6.0,
    this.collapsedHorizontalMargin = 10.0,
    this.miniSurfaceColor = const Color(0xFF2A2324),
    this.miniSurfaceOpacity = 0.55,
    this.miniBlurSigma = 18.0,
    this.gradientTopColor = const Color(0xFF5A1214),
    this.gradientMidColor = const Color(0xFF2B281B),
    this.gradientBottomColor = const Color(0xFF0E0E0D),
    this.sharedArtworkOpacity,
    this.miniDismissProgress,
    this.onMiniDismissed,
    this.miniHorizontalOffset,
    this.fullHorizontalOffset,
  });

  @override
  State<PlayerMorphHost> createState() => _PlayerMorphHostState();
}

class _PlayerMorphHostState extends State<PlayerMorphHost>
    with SingleTickerProviderStateMixin {
  static const double _miniDismissDistance = 96.0;
  static const double _intentThreshold = 4.0;
  static const double _expandedCollapseThreshold = 10.0;
  static final Object _miniDragSource = Object();
  static final Object _fullDragSource = Object();

  late final AnimationController _dismissCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  final Set<int> _downPointers = {};
  Object? _activeDragSource;
  bool _idleCheckScheduled = false;
  bool _verticalModeLocked = false;
  bool _dismissingMini = false;
  bool _dismissCommitInFlight = false;
  int _dismissToken = 0;
  double _pendingDy = 0.0;
  double _dragStartGlobalY = 0.0;
  double _dragStartT = 0.0;
  double _dragStartDismiss = 0.0;
  double _activeTravelDistance = 400.0;

  late Listenable _mergedAnimation = _buildMerged();

  @override
  void initState() {
    super.initState();
    widget.rectTracker.canMeasureMini = _canMeasureMini;
    widget.rectTracker.canMeasureFull = _canMeasureFull;
    widget.controller.isExpandedNotifier.addListener(_onExpandedChanged);
    _dismissCtrl.addListener(_mirrorDismissToExternal);
    widget.miniDismissProgress?.addListener(_syncDismissFromExternal);
    final initial = widget.miniDismissProgress?.value ?? 0.0;
    if (initial > 0.0) _dismissCtrl.value = initial.clamp(0.0, 1.0);
  }

  bool _canMeasureMini() =>
      widget.controller.value <= 0.01 &&
      _dismissCtrl.value <= 0.001 &&
      (widget.miniHorizontalOffset?.value ?? 0.0).abs() <= 0.5;

  bool _canMeasureFull() =>
      widget.controller.value >= 0.99 &&
      (widget.fullHorizontalOffset?.value ?? 0.0).abs() <= 0.5 &&
      (widget.sharedArtworkOpacity?.value ?? 1.0) >= 0.99;

  void _onExpandedChanged() {
    if (widget.controller.isExpandedNotifier.value) {
      widget.rectTracker.scheduleMeasure();
    }
  }

  Listenable _buildMerged() {
    return Listenable.merge([
      widget.controller.animation,
      widget.rectTracker.revision,
      _dismissCtrl,
      if (widget.sharedArtworkOpacity != null) widget.sharedArtworkOpacity!,
      if (widget.miniHorizontalOffset != null) widget.miniHorizontalOffset!,
      if (widget.fullHorizontalOffset != null) widget.fullHorizontalOffset!,
    ]);
  }

  void _mirrorDismissToExternal() {
    final ext = widget.miniDismissProgress;
    if (ext is ValueNotifier<double> &&
        ((_dismissCtrl.value == 0.0 && ext.value != 0.0) ||
            (_dismissCtrl.value == 1.0 && ext.value != 1.0) ||
            (ext.value - _dismissCtrl.value).abs() > 0.0005)) {
      ext.value = _dismissCtrl.value;
    }
  }

  void _syncDismissFromExternal() {
    final ext = widget.miniDismissProgress;
    if (ext == null) return;
    if ((ext.value - _dismissCtrl.value).abs() > 0.001) {
      if (ext.value <= 0.001) {
        _dismissToken++;
        _dismissCommitInFlight = false;
        _dismissCtrl.stop();
      }
      _dismissCtrl.value = ext.value.clamp(0.0, 1.0);
    }
  }

  @override
  void didUpdateWidget(PlayerMorphHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.miniDismissProgress != widget.miniDismissProgress) {
      oldWidget.miniDismissProgress?.removeListener(_syncDismissFromExternal);
      widget.miniDismissProgress?.addListener(_syncDismissFromExternal);
      _syncDismissFromExternal();
    }
    if (oldWidget.rectTracker != widget.rectTracker) {
      if (oldWidget.rectTracker.canMeasureMini == _canMeasureMini) {
        oldWidget.rectTracker.canMeasureMini = null;
      }
      if (oldWidget.rectTracker.canMeasureFull == _canMeasureFull) {
        oldWidget.rectTracker.canMeasureFull = null;
      }
      widget.rectTracker.canMeasureMini = _canMeasureMini;
      widget.rectTracker.canMeasureFull = _canMeasureFull;
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.isExpandedNotifier.removeListener(_onExpandedChanged);
      widget.controller.isExpandedNotifier.addListener(_onExpandedChanged);
    }
    if (oldWidget.controller != widget.controller ||
        oldWidget.rectTracker != widget.rectTracker ||
        oldWidget.sharedArtworkOpacity != widget.sharedArtworkOpacity ||
        oldWidget.miniHorizontalOffset != widget.miniHorizontalOffset ||
        oldWidget.fullHorizontalOffset != widget.fullHorizontalOffset) {
      _mergedAnimation = _buildMerged();
    }
  }

  @override
  void dispose() {
    _dismissToken++;
    widget.controller.isExpandedNotifier.removeListener(_onExpandedChanged);
    if (widget.rectTracker.canMeasureMini == _canMeasureMini) {
      widget.rectTracker.canMeasureMini = null;
    }
    if (widget.rectTracker.canMeasureFull == _canMeasureFull) {
      widget.rectTracker.canMeasureFull = null;
    }
    widget.miniDismissProgress?.removeListener(_syncDismissFromExternal);
    _dismissCtrl.removeListener(_mirrorDismissToExternal);
    _dismissCtrl.dispose();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    _downPointers.add(event.pointer);
  }

  void _onPointerUpOrCancel(PointerEvent event) {
    _downPointers.remove(event.pointer);
    if (_downPointers.isEmpty) {
      _scheduleIdleSettleCheck();
    }
  }

  void _scheduleIdleSettleCheck() {
    if (!mounted || _idleCheckScheduled) return;
    _idleCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _idleCheckScheduled = false;
      if (!mounted || _downPointers.isNotEmpty) return;
      final t = widget.controller.value;
      if (!widget.controller.isAnimating && t > 0.001 && t < 0.999) {
        _activeDragSource = null;
        _verticalModeLocked = false;
        _dismissingMini = false;
        _pendingDy = 0.0;
        widget.controller.handleDragEnd(0.0);
      }
      if (_dismissCtrl.value > 0.001 &&
          _dismissCtrl.value < 0.999 &&
          !_dismissCtrl.isAnimating &&
          !_dismissCommitInFlight) {
        _dismissingMini = false;
        _animateDismissBack();
      }
    });
  }

  void _onDragStartFor(Object source, DragStartDetails details) {
    if (_activeDragSource != null && !identical(_activeDragSource, source)) {
      return;
    }
    _activeDragSource = source;
    widget.controller.stopAnimation();
    if (_dismissCommitInFlight) {
      _dismissToken++;
      _dismissCommitInFlight = false;
    }
    _dismissCtrl.stop();
    _verticalModeLocked = false;
    _dismissingMini =
        widget.controller.isCollapsed && _dismissCtrl.value > 0.005;
    if (_dismissingMini) _verticalModeLocked = true;
    _pendingDy = 0.0;
    _dragStartGlobalY = details.globalPosition.dy;
    _dragStartT = widget.controller.value;
    _dragStartDismiss = _dismissCtrl.value;
  }

  void _onDragUpdateFor(Object source, DragUpdateDetails details) {
    if (!identical(_activeDragSource, source)) return;
    final dy = details.delta.dy;
    final globalY = details.globalPosition.dy;
    final totalDy = globalY - _dragStartGlobalY;
    final canDismiss = widget.onMiniDismissed != null;

    if (!_verticalModeLocked) {
      if (canDismiss && widget.controller.isCollapsed) {
        // Start upward expands immediately on pixel 1 (zero extra deadzone);
        // keep the 4px wobble guard only for downward dismiss gestures.
        if (dy < 0 && _pendingDy <= 0.0) {
          _verticalModeLocked = true;
          _dismissingMini = false;
          _pendingDy = 0.0;
          widget.controller.jumpTo(
            _dragStartT + (-totalDy / _activeTravelDistance),
          );
          return;
        }
        _pendingDy += dy;
        if (_pendingDy.abs() < _intentThreshold) return;
        _verticalModeLocked = true;
        if (_pendingDy > 0) {
          _dismissingMini = true;
          _dismissCtrl.value =
              (_dragStartDismiss + totalDy / _miniDismissDistance).clamp(
            0.0,
            1.0,
          );
          _pendingDy = 0.0;
          return;
        }
        _dismissingMini = false;
        _pendingDy = 0.0;
        widget.controller.jumpTo(
          _dragStartT + (-totalDy / _activeTravelDistance),
        );
        return;
      }
      // Require a small downward drag intent before pulling a fully-expanded
      // Now Playing sheet off t=1.0 so slight thumb wobbles on transport
      // buttons never bounce the sheet or clip the bottom mode icons.
      if (widget.controller.isExpanded) {
        if (totalDy <= 0.0) {
          _pendingDy = 0.0;
          return;
        }
        _pendingDy += dy;
        if (totalDy < _expandedCollapseThreshold) return;
        _verticalModeLocked = true;
        _dismissingMini = false;
        _pendingDy = 0.0;
        _dragStartGlobalY = globalY;
        _dragStartT = widget.controller.value;
        return;
      }
      _verticalModeLocked = true;
      _dismissingMini = false;
    }

    if (_dismissingMini) {
      final next = _dragStartDismiss + totalDy / _miniDismissDistance;
      if (next <= 0.0 && dy < 0.0) {
        _dismissCtrl.value = 0.0;
        _dismissingMini = false;
        _dragStartGlobalY = globalY;
        _dragStartT = 0.0;
        _dragStartDismiss = 0.0;
        widget.controller.jumpTo((-dy / _activeTravelDistance).clamp(0.0, 1.0));
        return;
      }
      _dismissCtrl.value = next.clamp(0.0, 1.0);
      return;
    }

    // Track absolute global finger position so resizing the sheet never feeds
    // back into delta.dy (eliminates drift/jitter/snapback mid-drag).
    widget.controller.jumpTo(
      _dragStartT + (-totalDy / _activeTravelDistance),
    );
  }

  void _animateDismissToStop({double velocity = 0.0}) {
    final remaining = (1.0 - _dismissCtrl.value).clamp(0.0, 1.0);
    final speedBoost = (velocity.abs() / 1600.0).clamp(0.0, 0.45);
    final ms = (200.0 * remaining * (1.0 - speedBoost)).round().clamp(90, 210);
    final token = ++_dismissToken;
    _dismissCommitInFlight = true;
    _dismissCtrl
        .animateTo(
      1.0,
      duration: Duration(milliseconds: ms),
      curve: Curves.easeInCubic,
    )
        .then((_) {
      if (!mounted || token != _dismissToken) return;
      _dismissCommitInFlight = false;
      widget.onMiniDismissed?.call();
    }, onError: (_) {});
  }

  void _animateDismissBack() {
    final ms = (220.0 * _dismissCtrl.value.clamp(0.25, 1.0)).round().clamp(
          110,
          220,
        );
    _dismissCtrl.animateTo(
      0.0,
      duration: Duration(milliseconds: ms),
      curve: Curves.easeOutCubic,
    );
  }

  void _onDragEndFor(Object source, DragEndDetails details) {
    if (!identical(_activeDragSource, source)) return;
    _activeDragSource = null;
    final velocity = details.primaryVelocity ?? 0.0;
    final wasDismissing = _dismissingMini;
    _dismissingMini = false;
    _verticalModeLocked = false;
    _pendingDy = 0.0;
    if (wasDismissing) {
      if (velocity > 350.0 || _dismissCtrl.value > 0.35) {
        _animateDismissToStop(velocity: velocity);
      } else {
        _animateDismissBack();
      }
      if (widget.controller.value > 0.001 &&
          widget.controller.value < 0.999) {
        widget.controller.handleDragEnd(0.0);
      }
      return;
    }
    if (_dismissCtrl.value > 0.001) {
      _animateDismissBack();
    }
    widget.controller.handleDragEnd(velocity);
  }

  void _onDragCancelFor(Object source) {
    if (!identical(_activeDragSource, source)) return;
    _activeDragSource = null;
    final wasDismissing = _dismissingMini;
    _dismissingMini = false;
    _verticalModeLocked = false;
    _pendingDy = 0.0;
    if (wasDismissing) {
      _animateDismissBack();
    } else if (_dismissCtrl.value > 0.001) {
      _animateDismissBack();
    }
    if (widget.controller.value > 0.001 && widget.controller.value < 0.999) {
      widget.controller.handleDragEnd(0.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final screenSize = mq.size;
    final padding = mq.viewPadding;
    final screenW = math.max(1.0, screenSize.width);
    final screenH = math.max(1.0, screenSize.height);
    final collapsedHeight = widget.miniHeight.clamp(0.0, screenH);
    final collapsedBottom = widget.navBarHeight + widget.collapsedBottomGap;
    _activeTravelDistance = math.max(
      1.0,
      screenH - collapsedHeight - collapsedBottom,
    );
    widget.controller.travelDistance = _activeTravelDistance;

    widget.rectTracker.updateMetrics(
      screenSize: screenSize,
      padding: padding,
      orientation: mq.orientation,
    );

    final cachedNavBar = widget.bottomNavigationBar;

    return ValueListenableBuilder<bool>(
      valueListenable: widget.controller.isExpandedNotifier,
      builder: (context, isExpanded, child) {
        return PopScope(
          canPop: !isExpanded,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) widget.controller.handleBack();
          },
          child: child!,
        );
      },
      child: AnimatedBuilder(
        animation: _mergedAnimation,
        child: widget.sharedArtwork,
        builder: (context, artworkChild) {
          final t = widget.controller.value;
          final mt = _dismissCtrl.value;

          // Swipe-down dismiss smoothly slides the frosted pill down behind
          // the frosted nav bar with subtle scale & late fade once tucked under.
          final dismissTranslateY =
              mt * (collapsedHeight + widget.collapsedBottomGap + 12.0);
          final dismissScale = ui.lerpDouble(1.0, 0.94, mt)!;
          final dismissTintAlpha =
              1.0 - PlayerSheetController.intervalOf(mt, 0.68, 1.0);
          final dismissContentAlpha =
              1.0 - PlayerSheetController.intervalOf(mt, 0.15, 0.90);

          // Apple Music two-stage morph over the FULL screen:
          // 1) Over [0.0, 0.20], melt the floating mini pill frosted surface,
          //    blur, shadow, and bottom nav bar completely transparent so only
          //    the crisp floating artwork remains over the subtly dimmed app.
          // 2) Over [0.18, 0.84], fade the full-screen Now Playing background
          //    and controls in uniformly from top edge to bottom edge (zero
          //    mid-screen clipping box leaving top/bottom parts exposed).
          final miniOutT = Curves.easeOut.transform(
            PlayerSheetController.intervalOf(t, 0.0, 0.20),
          );
          final showMiniSurface = t < 0.22;
          final miniAlpha = showMiniSurface
              ? widget.miniSurfaceOpacity * (1.0 - miniOutT) * dismissTintAlpha
              : 0.0;
          final miniSigma = widget.miniBlurSigma * (1.0 - miniOutT);
          final showBlur = showMiniSurface && miniSigma > 0.5 && mt < 0.92;
          final showMiniPill = t < 0.24;

          final scrimAlpha = 0.28 *
              Curves.easeOut.transform(
                PlayerSheetController.intervalOf(t, 0.0, 0.24),
              );

          // 1:1 linear artwork interpolation in full-screen viewport space so
          // the artwork glides cleanly from mini slot to hero slot while the
          // full-screen Now Playing fades in uniformly underneath.
          final miniTop = screenH - collapsedBottom - collapsedHeight;
          final miniFallback = Rect.fromLTWH(
            widget.collapsedHorizontalMargin + 9.0,
            miniTop + 9.0,
            50.0,
            50.0,
          );
          final miniRect = widget.rectTracker.miniRect(
            screenSize: screenSize,
            padding: padding,
            fallback: miniFallback,
          );
          final fullRect = widget.rectTracker.fullRect(
            screenSize: screenSize,
            padding: padding,
          );
          // Artwork completes its curved right-side arc over [0.0, 0.74] and
          // locks at fullRect before Now Playing controls begin fading in
          // (and reverses cleanly: controls vanish first over [1.0, 0.74] so
          // the descending artwork never overlaps title/artist text).
          // One unified easeInOutCubic + C-infinity right-edge soft clamp keeps
          // both opening and closing buttery smooth with zero speed kink.
          final artP = PlayerSheetController.intervalOf(t, 0.0, 0.74);
          final artEased = Curves.easeInOutCubic.transform(artP);
          final arc = math.sin(artP * math.pi);

          final artW = ui.lerpDouble(miniRect.width, fullRect.width, artEased)!;
          final artH =
              ui.lerpDouble(miniRect.height, fullRect.height, artEased)!;
          final baseCx = ui.lerpDouble(
            miniRect.center.dx,
            fullRect.center.dx,
            artEased,
          )!;
          final baseCy = ui.lerpDouble(
            miniRect.center.dy,
            fullRect.center.dy,
            artEased,
          )!;
          final desiredSwing = math.min(screenW * 0.38, 152.0);
          final rightRoom = math.max(
            0.0,
            (screenW - 18.0) - (baseCx + artW * 0.5),
          );
          final swingRight =
              arc * (desiredSwing * rightRoom / (desiredSwing + rightRoom + 1.0));
          final baseArtRect = Rect.fromCenter(
            center: Offset(baseCx + swingRight, baseCy),
            width: artW,
            height: artH,
          );
          final tiltAngle = 0.048 * arc;
          final artDx = t <= 0.02
              ? (widget.miniHorizontalOffset?.value ?? 0.0)
              : (widget.fullHorizontalOffset?.value ?? 0.0) * t;
          var artRect = baseArtRect.shift(Offset(artDx, 0));
          if (mt > 0.001) {
            final pillCenterX = screenW / 2.0;
            final pillCenterY = miniTop + collapsedHeight / 2.0;
            artRect = Rect.fromLTWH(
              pillCenterX + (artRect.left - pillCenterX) * dismissScale,
              pillCenterY +
                  (artRect.top - pillCenterY) * dismissScale +
                  dismissTranslateY,
              artRect.width * dismissScale,
              artRect.height * dismissScale,
            );
          }

          final modeArtAlpha = widget.sharedArtworkOpacity?.value ?? 1.0;
          // When Queue or Lyrics mode is active (modeArtAlpha near 0), keep the
          // hero artwork hidden until Now Playing content has faded out so it
          // never ghosts through the Queue/Lyrics list while collapsing.
          final collapseArtReveal = modeArtAlpha < 0.99
              ? (t <= 0.30
                  ? Curves.easeOut.transform((1.0 - (t / 0.30)).clamp(0.0, 1.0))
                  : 0.0)
              : 1.0;
          final effectiveArtAlpha =
              math.max(modeArtAlpha, collapseArtReveal).clamp(0.0, 1.0);
          final artVisible = dismissContentAlpha * effectiveArtAlpha;

          // Bottom nav fades completely transparent in-place inside app_shell
          // (without wrapping its BackdropFilter in an Opacity saveLayer), then
          // hides once fully faded at t >= 0.24.
          final navBarNode = cachedNavBar != null && widget.navBarHeight > 0.0
              ? Positioned(
                  key: const ValueKey('morph-nav'),
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: t > 0.05,
                    child: Visibility(
                      visible: t < 0.24,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: cachedNavBar,
                    ),
                  ),
                )
              : const SizedBox.shrink(key: ValueKey('morph-nav'));

          // Full-screen Now Playing layer (never clipped to a growing mini box)
          // so background and top-to-bottom controls emerge uniformly together.
          final nowPlayingNode = Positioned.fill(
            key: const ValueKey('morph-now-playing'),
            child: IgnorePointer(
              ignoring: t <= 0.05,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onVerticalDragStart: (d) =>
                    _onDragStartFor(_fullDragSource, d),
                onVerticalDragUpdate: (d) =>
                    _onDragUpdateFor(_fullDragSource, d),
                onVerticalDragEnd: (d) => _onDragEndFor(_fullDragSource, d),
                onVerticalDragCancel: () => _onDragCancelFor(_fullDragSource),
                child: widget.nowPlaying,
              ),
            ),
          );

          // Anchored floating Mini Player pill (68dp) melts smoothly away over
          // [0.0, 0.20] without resizing its BackdropFilter every frame.
          final miniPillNode = Positioned(
            key: const ValueKey('morph-mini-pill'),
            left: widget.collapsedHorizontalMargin,
            right: widget.collapsedHorizontalMargin,
            bottom: collapsedBottom,
            height: collapsedHeight,
            child: IgnorePointer(
              ignoring: t > 0.16,
              child: Visibility(
                visible: showMiniPill,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Transform.translate(
                  offset: Offset(0, dismissTranslateY),
                  child: Transform.scale(
                    scale: dismissScale,
                    alignment: Alignment.center,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onVerticalDragStart: (d) =>
                          _onDragStartFor(_miniDragSource, d),
                      onVerticalDragUpdate: (d) =>
                          _onDragUpdateFor(_miniDragSource, d),
                      onVerticalDragEnd: (d) =>
                          _onDragEndFor(_miniDragSource, d),
                      onVerticalDragCancel: () =>
                          _onDragCancelFor(_miniDragSource),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(18.0),
                          boxShadow: showMiniSurface &&
                                  (1.0 - miniOutT) * dismissTintAlpha > 0.05
                              ? [
                                  BoxShadow(
                                    color: Colors.black.withValues(
                                      alpha: 0.22 *
                                          (1.0 - miniOutT) *
                                          dismissTintAlpha,
                                    ),
                                    blurRadius: 16,
                                    blurStyle: BlurStyle.outer,
                                  ),
                                ]
                              : null,
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(18.0),
                          clipBehavior: Clip.hardEdge,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (showBlur)
                                Positioned.fill(
                                  key: const ValueKey('morph-blur'),
                                  child: BackdropFilter.grouped(
                                    filter: ui.ImageFilter.blur(
                                      sigmaX: miniSigma,
                                      sigmaY: miniSigma,
                                    ),
                                    child: const SizedBox.expand(),
                                  ),
                                )
                              else
                                const SizedBox.shrink(
                                  key: ValueKey('morph-blur'),
                                ),
                              if (miniAlpha > 0.002)
                                Positioned.fill(
                                  key: const ValueKey('morph-mini-tint'),
                                  child: ColoredBox(
                                    color: widget.miniSurfaceColor.withValues(
                                      alpha: miniAlpha,
                                    ),
                                  ),
                                )
                              else
                                const SizedBox.shrink(
                                  key: ValueKey('morph-mini-tint'),
                                ),
                              Positioned(
                                key: const ValueKey('morph-mini-player'),
                                left: 0,
                                right: 0,
                                top: 0,
                                child: dismissContentAlpha >= 0.999
                                    ? widget.miniPlayer
                                    : Opacity(
                                        opacity: dismissContentAlpha,
                                        child: widget.miniPlayer,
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
          );

          // Keep SharedMorphArtwork mounted via Visibility so switching
          // between Artwork and Lyrics/Queue modes never disposes or remounts
          // the hero artwork decoder.
          final rotatedArt = tiltAngle.abs() > 0.0005
              ? Transform.rotate(angle: tiltAngle, child: artworkChild)
              : artworkChild!;
          final artworkNode = Positioned.fromRect(
            key: const ValueKey('morph-artwork'),
            rect: artRect,
            child: IgnorePointer(
              child: Visibility(
                visible: artVisible > 0.01,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: artVisible >= 0.999
                    ? rotatedArt
                    : Opacity(
                        opacity: artVisible,
                        child: rotatedArt,
                      ),
              ),
            ),
          );

          // Fixed z-order & fixed keyed slots ensure zero remounts mid-drag,
          // keep full-screen Now Playing unclipped edge-to-edge, and keep the
          // dismissing mini pill + artwork tucked behind the bottom nav bar.
          return Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUpOrCancel,
            onPointerCancel: _onPointerUpOrCancel,
            child: Stack(
              key: widget.rectTracker.hostKey,
              fit: StackFit.expand,
              children: [
                if (scrimAlpha > 0.002)
                  Positioned.fill(
                    key: const ValueKey('morph-scrim'),
                    child: IgnorePointer(
                      ignoring: t < 0.05,
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: scrimAlpha),
                      ),
                    ),
                  )
                else
                  const SizedBox.shrink(key: ValueKey('morph-scrim')),
                nowPlayingNode,
                miniPillNode,
                artworkNode,
                navBarNode,
              ],
            ),
          );
        },
      ),
    );
  }
}
