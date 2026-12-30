import 'package:flutter/material.dart';

/// Reusable borderless tap/hover wrapper with the same soft radial accent glow
/// used in the bottom navigation bar (no outline border, no hard circle splash).
class GlowSurface extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final String? tooltip;
  final Color? glowColor;
  final double glowSize;
  final EdgeInsetsGeometry padding;
  final bool subtleScale;

  const GlowSurface({
    super.key,
    required this.child,
    this.onTap,
    this.tooltip,
    this.glowColor,
    this.glowSize = 68,
    this.padding = EdgeInsets.zero,
    this.subtleScale = true,
  });

  @override
  State<GlowSurface> createState() => _GlowSurfaceState();
}

class _GlowSurfaceState extends State<GlowSurface>
    with SingleTickerProviderStateMixin {
  late final AnimationController _glowCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 110),
    reverseDuration: const Duration(milliseconds: 460),
  );
  // Note: Curvature on reverse uses reverseCurve.flipped (1 - f(1 - t)), so
  // easeInQuad stays bright through the middle before fading gently out.
  late final Animation<double> _glowAnim = CurvedAnimation(
    parent: _glowCtrl,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeInQuad,
  );

  bool _hovered = false;
  bool _pressed = false;
  bool _pulsing = false;
  int _pulseToken = 0;

  @override
  void dispose() {
    _glowCtrl.dispose();
    super.dispose();
  }

  bool get _enabled => widget.onTap != null;

  void _handleTapDown(TapDownDetails _) {
    if (!_enabled) return;
    _pressed = true;
    _glowCtrl.forward();
  }

  void _handleTapCancel() {
    _pressed = false;
    if (!_hovered && !_pulsing) {
      _glowCtrl.reverse();
    } else if (_hovered && !_pulsing) {
      _glowCtrl.animateTo(0.75, curve: Curves.easeOut);
    }
  }

  Future<void> _handleTap() async {
    if (!_enabled) return;
    _pressed = false;
    widget.onTap!();
    if (!mounted) return;
    final token = ++_pulseToken;
    _pulsing = true;
    if (_glowCtrl.value < 1.0) {
      await _glowCtrl.forward();
    }
    if (!mounted || token != _pulseToken) return;
    // Brief peak hold so quick taps visibly bloom like a hover/press glow.
    await Future<void>.delayed(const Duration(milliseconds: 90));
    if (!mounted || token != _pulseToken) return;
    _pulsing = false;
    if (!_pressed) {
      if (_hovered) {
        _glowCtrl.animateTo(0.75, curve: Curves.easeOut);
      } else {
        _glowCtrl.reverse();
      }
    }
  }

  void _setHovered(bool value) {
    if (!_enabled || _hovered == value) return;
    _hovered = value;
    if (value) {
      if (!_pressed && !_pulsing) {
        _glowCtrl.animateTo(0.75, curve: Curves.easeOut);
      }
    } else if (!_pressed && !_pulsing) {
      _glowCtrl.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final glowColor = widget.glowColor ?? Theme.of(context).colorScheme.primary;
    Widget content = MouseRegion(
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _handleTapDown,
        onTapCancel: _handleTapCancel,
        onTap: _enabled ? _handleTap : null,
        child: AnimatedBuilder(
          animation: _glowAnim,
          builder: (context, child) {
            final g = _glowAnim.value;
            final scale = widget.subtleScale ? 1.0 + g * 0.045 : 1.0;
            return Padding(
              padding: widget.padding,
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _RadialGlowPainter(
                          color: glowColor,
                          intensity: g,
                          radius: widget.glowSize * 0.5 * (0.78 + 0.30 * g),
                        ),
                      ),
                    ),
                  ),
                  Transform.scale(scale: scale, child: child),
                ],
              ),
            );
          },
          child: widget.child,
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      content = Tooltip(message: widget.tooltip!, child: content);
    }
    return content;
  }
}

/// Paints a soft radial glow directly onto the canvas without `OverflowBox`
/// or extra compositing layers (safe under Flutter 3.50 Android Impeller).
class _RadialGlowPainter extends CustomPainter {
  final Color color;
  final double intensity;
  final double radius;

  const _RadialGlowPainter({
    required this.color,
    required this.intensity,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (intensity <= 0.005 || radius <= 0.5) return;
    final center = size.center(Offset.zero);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: 0.48 * intensity),
          color.withValues(alpha: 0.22 * intensity),
          color.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.52, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(_RadialGlowPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.intensity != intensity ||
      oldDelegate.radius != radius;
}

/// Borderless icon button with soft radial glow on tap/hover.
class GlowIconButton extends StatelessWidget {
  final Widget icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;
  final double glowSize;
  final Color? glowColor;

  const GlowIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.size = 44,
    this.glowSize = 60,
    this.glowColor,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: tooltip,
      child: GlowSurface(
        onTap: onPressed,
        tooltip: tooltip,
        glowSize: glowSize,
        glowColor: glowColor,
        child: SizedBox(
          width: size,
          height: size,
          child: Center(
            child: Opacity(opacity: enabled ? 1.0 : 0.42, child: icon),
          ),
        ),
      ),
    );
  }
}

/// Borderless text (or icon + text) action button with soft radial glow.
class GlowTextButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final Color? color;
  final Color? glowColor;
  final EdgeInsetsGeometry padding;
  final TextStyle? textStyle;

  const GlowTextButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.color,
    this.glowColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    this.textStyle,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = color ?? scheme.primary;
    final enabled = onPressed != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: GlowSurface(
        onTap: onPressed,
        glowColor: glowColor ?? fg,
        glowSize: 64,
        padding: padding,
        child: Opacity(
          opacity: enabled ? 1.0 : 0.42,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                maxLines: 1,
                style: (textStyle ??
                        const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ))
                    .copyWith(color: fg),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
