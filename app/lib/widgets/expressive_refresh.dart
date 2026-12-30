import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Material 3 Expressive pull-to-refresh indicator with a contained tonal badge
/// and a smoothly morphing rounded polygon shape (clover → scalloped cookie →
/// soft diamond → flower), haptic threshold tick, and springy enter/exit.
class ExpressiveRefreshIndicator extends StatefulWidget {
  final Widget child;
  final Future<void> Function() onRefresh;

  /// Top offset below which the floating indicator emerges (e.g. header height).
  final double edgeOffset;

  /// Vertical pull distance required to arm a refresh.
  final double threshold;

  const ExpressiveRefreshIndicator({
    super.key,
    required this.child,
    required this.onRefresh,
    this.edgeOffset = 0,
    this.threshold = 72,
  });

  @override
  State<ExpressiveRefreshIndicator> createState() =>
      _ExpressiveRefreshIndicatorState();
}

class _ExpressiveRefreshIndicatorState extends State<ExpressiveRefreshIndicator>
    with TickerProviderStateMixin {
  static const double _badgeSize = 46;
  static const double _maxPull = 132;
  static const double _restingDrop = 56;
  static const Duration _minRefreshDisplay = Duration(milliseconds: 480);

  double _pull = 0;
  bool _armed = false;
  bool _refreshing = false;
  bool _userDragging = false;

  /// Morph & rotation cycle while actively refreshing.
  late final AnimationController _spinCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  /// Smooth exit / settle controller for releasing the indicator.
  late final AnimationController _settleCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );
  double _settleStartPull = 0;
  double _settleTargetPull = 0;

  @override
  void initState() {
    super.initState();
    _settleCtrl.addListener(_onSettleTick);
  }

  @override
  void dispose() {
    _settleCtrl.removeListener(_onSettleTick);
    _settleCtrl.dispose();
    _spinCtrl.dispose();
    super.dispose();
  }

  void _onSettleTick() {
    if (!mounted) return;
    final t = Curves.easeOutCubic.transform(_settleCtrl.value);
    setState(() {
      _pull = _settleStartPull + (_settleTargetPull - _settleStartPull) * t;
    });
  }

  void _animatePullTo(double target, {Duration? duration}) {
    _settleStartPull = _pull;
    _settleTargetPull = target;
    _settleCtrl.duration = duration ?? const Duration(milliseconds: 260);
    _settleCtrl.forward(from: 0);
  }

  void _updatePull(double next) {
    final clamped = next.clamp(0.0, _maxPull);
    if ((clamped - _pull).abs() < 0.1) return;
    final nowArmed = clamped >= widget.threshold;
    if (nowArmed && !_armed) {
      HapticFeedback.selectionClick();
    }
    setState(() {
      _pull = clamped;
      _armed = nowArmed;
    });
  }

  Future<void> _triggerRefresh() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _armed = false;
    });
    _animatePullTo(_restingDrop, duration: const Duration(milliseconds: 220));
    _spinCtrl.repeat();
    final started = DateTime.now();
    try {
      await widget.onRefresh();
    } catch (_) {
    } finally {
      final elapsed = DateTime.now().difference(started);
      if (elapsed < _minRefreshDisplay) {
        await Future<void>.delayed(_minRefreshDisplay - elapsed);
      }
      if (mounted) {
        // Keep the morph gently running during the 260ms exit slide instead of
        // freezing mid-shape, then stop once hidden.
        _animatePullTo(0, duration: const Duration(milliseconds: 260));
        await Future<void>.delayed(const Duration(milliseconds: 260));
        if (mounted) {
          _spinCtrl.stop();
          setState(() => _refreshing = false);
        }
      }
    }
  }

  bool _onNotification(ScrollNotification notification) {
    // Only respond to the primary vertical scroll view (ignore nested carousels).
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (_refreshing) return false;

    if (notification is ScrollStartNotification) {
      _userDragging = notification.dragDetails != null;
      if (_userDragging) _settleCtrl.stop();
    } else if (notification is ScrollUpdateNotification) {
      final pixels = notification.metrics.pixels;
      if (notification.dragDetails != null) {
        _userDragging = true;
        _settleCtrl.stop();
        if (pixels < 0) {
          // BouncingScrollPhysics overscroll above the top edge.
          _updatePull(-pixels);
        } else if (_pull > 0) {
          _updatePull(0);
        }
      } else if (_userDragging) {
        // Finger lifted mid-overscroll.
        _userDragging = false;
        if (_armed) {
          unawaited(_triggerRefresh());
        } else if (_pull > 0) {
          _animatePullTo(0);
        }
      }
    } else if (notification is OverscrollNotification) {
      if (notification.dragDetails != null && notification.overscroll < 0) {
        // ClampingScrollPhysics overscroll above the top edge.
        _userDragging = true;
        _settleCtrl.stop();
        _updatePull(_pull - notification.overscroll * 0.6);
      }
    } else if (notification is ScrollEndNotification) {
      _userDragging = false;
      if (_armed) {
        unawaited(_triggerRefresh());
      } else if (_pull > 0) {
        _animatePullTo(0);
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final progress = (_pull / widget.threshold).clamp(0.0, 1.0);
    final visible = _pull > 0.5 || _refreshing;

    // Gentle overshoot scale when armed, smooth collapse back to 0 when idle.
    final scale = _refreshing
        ? 1.0
        : (Curves.easeOutCubic.transform(progress) * (_armed ? 1.08 : 1.0));
    final opacity = _refreshing ? 1.0 : (progress * 1.4).clamp(0.0, 1.0);
    final badgeTop = widget.edgeOffset + _pull - _badgeSize * 0.72;

    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _onNotification,
          child: widget.child,
        ),
        if (visible)
          Positioned(
            top: badgeTop,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: Opacity(
                  opacity: opacity,
                  child: Transform.scale(
                    scale: scale,
                    child: Container(
                      width: _badgeSize,
                      height: _badgeSize,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.24),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: AnimatedBuilder(
                        animation: _spinCtrl,
                        builder: (context, _) {
                          final phase = _refreshing
                              ? _spinCtrl.value * 4.0
                              : progress * 1.6;
                          final angle = _refreshing
                              ? _spinCtrl.value * math.pi * 2.0
                              : progress * math.pi * 1.25;
                          return CustomPaint(
                            painter: _ExpressiveShapePainter(
                              color: scheme.onPrimaryContainer,
                              phase: phase,
                              angle: angle,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Draws a smooth Material 3 Expressive morphing polygon inside the badge.
class _ExpressiveShapePainter extends CustomPainter {
  final Color color;
  final double phase; // 0..4 cycles through 4 expressive shapes
  final double angle;

  _ExpressiveShapePainter({
    required this.color,
    required this.phase,
    required this.angle,
  });

  // Phase-aligned symmetric harmonics so every morph keeps clean rotational
  // symmetry at every frame (no odd/even 7+4 interference blob/dent):
  //   8 <-> 4 (4-fold), 4 <-> 12 (4-fold), 12 <-> 6 (6-fold), 6 <-> 8 (2-fold).
  // (lobe count, amplitude, angular offset)
  static const List<(double, double, double)> _shapes = [
    (8.0, 0.12, 0.0), // Soft 8-lobe Sunny burst
    (4.0, 0.12, 0.0), // Symmetric 4-lobe Clover
    (12.0, 0.075, 0.0), // Scalloped 12-lobe Cookie
    (6.0, 0.105, 0.0), // Balanced 6-lobe Flower
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = math.min(size.width, size.height) * 0.26;
    final idxA = phase.floor() % _shapes.length;
    final idxB = (idxA + 1) % _shapes.length;
    final frac = Curves.easeInOutCubic.transform(phase - phase.floor());

    final a = _shapes[idxA];
    final b = _shapes[idxB];

    const samples = 96;
    final path = Path();
    for (var i = 0; i <= samples; i++) {
      final theta = (i / samples) * math.pi * 2.0;
      final rA = 1.0 + a.$2 * math.cos(a.$1 * theta + a.$3);
      final rB = 1.0 + b.$2 * math.cos(b.$1 * theta + b.$3);
      final r = baseR * (rA + (rB - rA) * frac);
      final pt = Offset(
        center.dx + r * math.cos(theta + angle),
        center.dy + r * math.sin(theta + angle),
      );
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ExpressiveShapePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.phase != phase ||
      oldDelegate.angle != angle;
}
