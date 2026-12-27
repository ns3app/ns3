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
    this.miniHeight = 60.0,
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

  late final AnimationController _dismissCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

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
    _dismissCtrl.addListener(_mirrorDismissToExternal);
    widget.miniDismissProgress?.addListener(_syncDismissFromExternal);
    final initial = widget.miniDismissProgress?.value ?? 0.0;
    if (initial > 0.0) _dismissCtrl.value = initial.clamp(0.0, 1.0);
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
    if (ext is ValueNotifier<double> && (ext.value - _dismissCtrl.value).abs() > 0.0005) {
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
    widget.miniDismissProgress?.removeListener(_syncDismissFromExternal);
    _dismissCtrl.removeListener(_mirrorDismissToExternal);
    _dismissCtrl.dispose();
    super.dispose();
  }

  void _onDragStart(DragStartDetails details) {
    widget.controller.stopAnimation();
    if (_dismissCommitInFlight) {
      _dismissToken++;
      _dismissCommitInFlight = false;
    }
    _dismissCtrl.stop();
    _verticalModeLocked = false;
    _dismissingMini = _dismissCtrl.value > 0.005;
    if (_dismissingMini) _verticalModeLocked = true;
    _pendingDy = 0.0;
    _dragStartGlobalY = details.globalPosition.dy;
    _dragStartT = widget.controller.value;
    _dragStartDismiss = _dismissCtrl.value;
  }

  void _onDragUpdate(DragUpdateDetails details) {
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

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0.0;
    if (_dismissingMini) {
      _dismissingMini = false;
      _verticalModeLocked = false;
      _pendingDy = 0.0;
      if (velocity > 350.0 || _dismissCtrl.value > 0.35) {
        _animateDismissToStop(velocity: velocity);
      } else {
        _animateDismissBack();
      }
      return;
    }
    _verticalModeLocked = false;
    _pendingDy = 0.0;
    if (_dismissCtrl.value > 0.001) {
      _animateDismissBack();
    }
    widget.controller.handleDragEnd(velocity);
  }

  void _onDragCancel() {
    _verticalModeLocked = false;
    _pendingDy = 0.0;
    if (_dismissingMini) {
      _dismissingMini = false;
      _animateDismissBack();
      return;
    }
    if (_dismissCtrl.value > 0.001) {
      _animateDismissBack();
    }
    widget.controller.handleDragEnd(0.0);
  }

  /// Top radius morphs `18 -> 28` smoothly early (`[0.0, 0.25]`), holds `28`
  /// mid-drag, then flattens `28 -> 0` over `[0.72, 1.0]`.
  double _topCornerRadius(double t) {
    if (t <= 0.25) {
      final p = (t / 0.25).clamp(0.0, 1.0);
      return ui.lerpDouble(18.0, 28.0, Curves.easeOut.transform(p))!;
    }
    if (t <= 0.72) return 28.0;
    final p = ((t - 0.72) / 0.28).clamp(0.0, 1.0);
    return ui.lerpDouble(28.0, 0.0, Curves.easeInOut.transform(p))!;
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

          // Horizontal margin collapses 10dp -> 0dp smoothly over [0.0, 0.22].
          final marginT = Curves.easeOut.transform(
            PlayerSheetController.intervalOf(t, 0.0, 0.22),
          );
          final horizontalMargin =
              ui.lerpDouble(widget.collapsedHorizontalMargin, 0.0, marginT)!;

          // Bottom corners flatten 18dp -> 0dp by t = 0.22; top goes 18 -> 28 -> 0.
          final bottomCornerT = PlayerSheetController.intervalOf(t, 0.0, 0.22);
          final topRadius = _topCornerRadius(t);
          final bottomRadius = ui.lerpDouble(18.0, 0.0, bottomCornerT)!;

          final sheetBottom = ui.lerpDouble(collapsedBottom, 0.0, t)!;
          final sheetHeight = math.max(
            0.0,
            ui.lerpDouble(collapsedHeight, screenH, t)!,
          );

          // At rest (t == 0.0), keep the exact frosted nav-bar match (sigma=18,
          // 0.55 translucency). While dragging up, ramp opacity quickly to 1.0
          // over [0.0, 0.14] so the live expanding BackdropFilter unmounts early
          // (eliminating the mid-drag GPU stall on Android Impeller!).
          final surfaceRamp = Curves.easeOutCubic.transform(
            PlayerSheetController.intervalOf(t, 0.0, 0.14),
          );
          final midDragAlpha =
              ui.lerpDouble(widget.miniSurfaceOpacity, 1.0, surfaceRamp)! *
              dismissTintAlpha;
          final showBlur =
              widget.miniBlurSigma > 0.2 && t < 0.15 && mt < 0.92;

          // Shift smoothly from the frosted surface tint into the rich artwork
          // gradient so Light & Dark modes avoid a washed-out gray mid-drag.
          final colorT = Curves.easeOutCubic.transform(
            PlayerSheetController.intervalOf(t, 0.0, 0.42),
          );
          final gradTop = Color.lerp(
            widget.miniSurfaceColor,
            widget.gradientTopColor,
            colorT,
          )!.withValues(alpha: midDragAlpha);
          final gradMid = Color.lerp(
            widget.miniSurfaceColor,
            widget.gradientMidColor,
            colorT,
          )!.withValues(alpha: midDragAlpha);
          final gradBottom = Color.lerp(
            widget.miniSurfaceColor,
            widget.gradientBottomColor,
            colorT,
          )!.withValues(alpha: midDragAlpha);

          final scrimAlpha = 0.46 * t;

          // 1:1 linear artwork interpolation matches the finger-driven sheet
          // height smoothly from mini slot to hero slot with zero ceiling slam.
          final miniRect = widget.rectTracker.miniRect(
            screenSize: screenSize,
            padding: padding,
          );
          final fullRect = widget.rectTracker.fullRect(
            screenSize: screenSize,
            padding: padding,
          );
          final rawArtRect = Rect.lerp(miniRect, fullRect, t)!;
          final maxArtSide = math.max(
            miniRect.width,
            math.max(0.0, sheetHeight - 8.0),
          );
          final artSide = math.min(rawArtRect.width, maxArtSide);
          final maxArtTop = math.max(4.0, sheetHeight - artSide - 4.0);
          final artTop = math.min(rawArtRect.top, maxArtTop);
          final artLeft = rawArtRect.left + (rawArtRect.width - artSide) / 2.0;
          final artDx = t <= 0.02
              ? (widget.miniHorizontalOffset?.value ?? 0.0)
              : (widget.fullHorizontalOffset?.value ?? 0.0) * t;
          final artRect = Rect.fromLTWH(artLeft + artDx, artTop, artSide, artSide);
          final artRadius = ui.lerpDouble(10.0, 16.0, t)!;
          final shadowT = Curves.easeOut.transform(t);
          final modeArtAlpha = widget.sharedArtworkOpacity?.value ?? 1.0;
          final artVisible =
              dismissContentAlpha * ui.lerpDouble(1.0, modeArtAlpha, t)!;

          // Slide bottom nav bar smoothly off-screen with NO Opacity saveLayer
          // wrapping its BackdropFilter (eliminates the first-swipe-up stall!).
          final navSlideY = widget.navBarHeight * t;
          final navBarNode = cachedNavBar != null && widget.navBarHeight > 0.0
              ? Positioned(
                  key: const ValueKey('morph-nav'),
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: t > 0.05,
                    child: Visibility(
                      visible: t < 0.98,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: Transform.translate(
                        offset: Offset(0, navSlideY),
                        child: cachedNavBar,
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(key: ValueKey('morph-nav'));

          final sheetNode = Positioned(
            key: const ValueKey('morph-sheet'),
            left: horizontalMargin,
            right: horizontalMargin,
            bottom: sheetBottom,
            height: sheetHeight,
            child: Transform.translate(
              offset: Offset(0, dismissTranslateY),
              child: Transform.scale(
                scale: dismissScale,
                alignment: Alignment.center,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  dragStartBehavior: DragStartBehavior.down,
                  onVerticalDragStart: _onDragStart,
                  onVerticalDragUpdate: _onDragUpdate,
                  onVerticalDragEnd: _onDragEnd,
                  onVerticalDragCancel: _onDragCancel,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(topRadius),
                        bottom: Radius.circular(bottomRadius),
                      ),
                      // Keep the outer pill shadow at rest only — resizing a
                      // BlurStyle.outer MaskFilter every frame stalls Impeller.
                      boxShadow: t < 0.015 && dismissTintAlpha > 0.05
                          ? [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: 0.22 * dismissTintAlpha,
                                ),
                                blurRadius: 16,
                                blurStyle: BlurStyle.outer,
                              ),
                            ]
                          : null,
                    ),
                    child: ClipRRect(
                      key: widget.rectTracker.hostKey,
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(topRadius),
                        bottom: Radius.circular(bottomRadius),
                      ),
                      clipBehavior: (topRadius > 0.01 || bottomRadius > 0.01)
                          ? Clip.hardEdge
                          : Clip.none,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          // Fixed keyed slots ensure toggling blur/artwork/scrim
                          // NEVER shifts sibling Positioned elements or remounts
                          // NowPlayingScreen / MiniPlayerScreen / SharedArtwork
                          // mid-drag (which caused the 200-300ms freeze at t=0.15!).
                          if (showBlur)
                            Positioned.fill(
                              key: const ValueKey('morph-blur'),
                              child: BackdropFilter.grouped(
                                filter: ui.ImageFilter.blur(
                                  sigmaX: widget.miniBlurSigma,
                                  sigmaY: widget.miniBlurSigma,
                                ),
                                child: const SizedBox.expand(),
                              ),
                            )
                          else
                            const SizedBox.shrink(key: ValueKey('morph-blur')),

                          // Surface tint / artwork gradient painted AFTER blur.
                          Positioned.fill(
                            key: const ValueKey('morph-gradient'),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [gradTop, gradMid, gradBottom],
                                  stops: const [0.0, 0.56, 1.0],
                                ),
                              ),
                            ),
                          ),

                          // Full Now Playing laid out at exact viewport size.
                          Positioned(
                            key: const ValueKey('morph-now-playing'),
                            left: 0,
                            top: 0,
                            width: screenW,
                            height: screenH,
                            child: widget.nowPlaying,
                          ),

                          // Collapsed floating pill Mini Player pinned to top.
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

                          // Single shared floating artwork morphing 1:1 with finger.
                          // Skip Opacity saveLayer when fully opaque (most frames).
                          if (artVisible > 0.01)
                            Positioned.fromRect(
                              key: const ValueKey('morph-artwork'),
                              rect: artRect,
                              child: IgnorePointer(
                                child: Builder(
                                  builder: (_) {
                                    final artBox = DecoratedBox(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          artRadius,
                                        ),
                                        boxShadow: shadowT > 0.01
                                            ? [
                                                BoxShadow(
                                                  color: Colors.black
                                                      .withValues(
                                                        alpha: 0.40 * shadowT,
                                                      ),
                                                  blurRadius: 30.0,
                                                  offset: Offset(
                                                    0,
                                                    14.0 * shadowT,
                                                  ),
                                                ),
                                              ]
                                            : null,
                                      ),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(
                                          artRadius,
                                        ),
                                        clipBehavior: Clip.hardEdge,
                                        child: artworkChild,
                                      ),
                                    );
                                    return artVisible >= 0.999
                                        ? artBox
                                        : Opacity(
                                            opacity: artVisible,
                                            child: artBox,
                                          );
                                  },
                                ),
                              ),
                            )
                          else
                            const SizedBox.shrink(
                              key: ValueKey('morph-artwork'),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          // Fixed z-order & fixed keyed slots [scrim, sheetNode, navBarNode]:
          // Because (navBarTop - sheetBottom) == 6 * (1 - t) >= 0 across the
          // entire expand/collapse morph, they never overlap while expanding,
          // the upward tab glow stays unclipped, AND toggling scrim never
          // shifts/remounts sheetNode or navBarNode mid-drag.
          return Stack(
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
              sheetNode,
              navBarNode,
            ],
          );
        },
      ),
    );
  }
}
