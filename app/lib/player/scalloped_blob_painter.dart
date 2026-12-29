import 'dart:math' as math;

import 'package:flutter/rendering.dart';

/// Paints a smooth Material 3 Expressive Cookie / SoftBurst scalloped organic
/// shape (8–10 lobes) using polar coordinates converted to closed cubic Bezier
/// curves. Reuses a single [Path] instance across frames for zero GC churn.
class ScallopedBlobPainter extends CustomPainter {
  final double rotationAngle;
  final double baseRadiusScale;
  final double lobeAmplitude;
  final Color baseColor;
  final Color blobColor;
  final int lobeCount;
  final double opacity;
  final bool darken;
  final Path _path;

  ScallopedBlobPainter({
    required this.rotationAngle,
    required this.baseRadiusScale,
    required this.lobeAmplitude,
    required this.baseColor,
    required this.blobColor,
    this.lobeCount = 9,
    this.opacity = 1.0,
    this.darken = false,
    Path? reusablePath,
  }) : _path = reusablePath ?? Path();

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = opacity.clamp(0.0, 1.0);
    if (alpha <= 0.005 || size.isEmpty) return;

    final rect = Offset.zero & size;
    final bgColor = baseColor.withValues(alpha: alpha);
    canvas.drawRect(rect, Paint()..color = bgColor);

    final lobes = lobeCount.clamp(8, 10);
    final samples = lobes * 4;
    final minDim = math.min(size.width, size.height);
    final maxDim = math.max(size.width, size.height);
    // Large enough to frame the artwork and controls with gentle scalloped edges
    // sweeping organically across the portrait/landscape canvas.
    final baseR = (minDim * 0.58 + maxDim * 0.14) * baseRadiusScale;
    final amp = lobeAmplitude.clamp(0.02, 0.22);
    final cx = size.width * 0.5;
    final cy = size.height * 0.42;

    final xs = List<double>.filled(samples, 0.0);
    final ys = List<double>.filled(samples, 0.0);
    for (var i = 0; i < samples; i++) {
      final theta = (i / samples) * math.pi * 2.0;
      final wave = math.cos(lobes * theta);
      // Softly rounded crest & slightly tucked valley (M3 Expressive Cookie).
      final shaped = wave >= 0 ? math.pow(wave, 0.85) : -math.pow(-wave, 0.92);
      final r = baseR * (1.0 + amp * shaped);
      final rotated = theta + rotationAngle;
      xs[i] = cx + r * math.cos(rotated);
      ys[i] = cy + r * math.sin(rotated);
    }

    // Catmull-Rom to cubic Bezier conversion on a closed ring yields tangent-
    // continuous scalloped curves with zero corners or allocations per segment.
    _path.reset();
    _path.moveTo(xs[0], ys[0]);
    for (var i = 0; i < samples; i++) {
      final p0 = (i - 1 + samples) % samples;
      final p1 = i;
      final p2 = (i + 1) % samples;
      final p3 = (i + 2) % samples;
      final c1x = xs[p1] + (xs[p2] - xs[p0]) / 6.0;
      final c1y = ys[p1] + (ys[p2] - ys[p0]) / 6.0;
      final c2x = xs[p2] - (xs[p3] - xs[p1]) / 6.0;
      final c2y = ys[p2] - (ys[p3] - ys[p1]) / 6.0;
      _path.cubicTo(c1x, c1y, c2x, c2y, xs[p2], ys[p2]);
    }
    _path.close();

    final blobBounds = Rect.fromCircle(
      center: Offset(cx, cy),
      radius: baseR * (1.0 + amp),
    );
    final innerBlob = blobColor.withValues(alpha: alpha);
    final edgeBlob = Color.lerp(baseColor, blobColor, 0.55)!
        .withValues(alpha: alpha * 0.92);
    canvas.drawPath(
      _path,
      Paint()
        ..style = PaintingStyle.fill
        ..isAntiAlias = true
        ..shader = RadialGradient(
          center: const Alignment(-0.14, -0.18),
          radius: 1.05,
          colors: [innerBlob, edgeBlob],
          stops: const [0.0, 1.0],
        ).createShader(blobBounds),
    );

    // Subtle tonal depth vignette so white text & controls stay razor-legible.
    final topDark = (darken ? 0.24 : 0.06) * alpha;
    final bottomDark = (darken ? 0.36 : 0.24) * alpha;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.fromRGBO(0, 0, 0, topDark),
            const Color.fromRGBO(0, 0, 0, 0.0),
            Color.fromRGBO(0, 0, 0, bottomDark),
          ],
          stops: const [0.0, 0.44, 1.0],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(ScallopedBlobPainter oldDelegate) =>
      oldDelegate.rotationAngle != rotationAngle ||
      oldDelegate.baseRadiusScale != baseRadiusScale ||
      oldDelegate.lobeAmplitude != lobeAmplitude ||
      oldDelegate.baseColor != baseColor ||
      oldDelegate.blobColor != blobColor ||
      oldDelegate.lobeCount != lobeCount ||
      oldDelegate.opacity != opacity ||
      oldDelegate.darken != darken;
}
