import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../services/artwork_palette.dart';

/// Pure-Flutter Material 3 Expressive shapes used in
/// `_RewindBackdrop._material`.
enum RewindShapeKind {
  /// 10-point softly rounded starburst (`AppShapes.badge`).
  softBurst,

  /// 12-lobed gently scalloped cookie (`AppShapes.brand`).
  cookie12Sided,

  /// 9-lobed plump scalloped cookie (`AppShapes.artist`).
  cookie9Sided,
}

/// Colors for one flat tonal Rewind / Now Playing background state, with four
/// distinct colors for the four orbiting Material 3 Expressive shapes.
@immutable
class RewindBackdropPalette {
  final Color background;
  final Color foreground;
  final Color accent;
  final List<Color> shapeColors;

  const RewindBackdropPalette({
    required this.background,
    required this.foreground,
    required this.accent,
    this.shapeColors = const [],
  });

  static const RewindBackdropPalette fallback = RewindBackdropPalette(
    background: Color(0xFF3E4B73),
    foreground: Colors.white,
    accent: Color(0xFFB5C4FF),
    shapeColors: [
      Color(0x2E8BA4FF), // top-right softBurst
      Color(0x2BC39BFF), // bottom-left cookie12Sided
      Color(0x7A7FE0D8), // bottom-right cookie9Sided
      Color(0x70FFBF9B), // top-left softBurst
    ],
  );

  List<Color> get resolvedShapeColors {
    if (shapeColors.length >= 4) return shapeColors;
    return [
      foreground.withValues(alpha: 0.14),
      foreground.withValues(alpha: 0.12),
      accent.withValues(alpha: 0.44),
      accent.withValues(alpha: 0.38),
    ];
  }

  bool sameAs(RewindBackdropPalette other) {
    if (background != other.background ||
        foreground != other.foreground ||
        accent != other.accent) {
      return false;
    }
    final a = resolvedShapeColors;
    final b = other.resolvedShapeColors;
    for (var i = 0; i < 4; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static RewindBackdropPalette lerp(
    RewindBackdropPalette a,
    RewindBackdropPalette b,
    double t,
  ) {
    final sa = a.resolvedShapeColors;
    final sb = b.resolvedShapeColors;
    return RewindBackdropPalette(
      background: Color.lerp(a.background, b.background, t) ?? b.background,
      foreground: Color.lerp(a.foreground, b.foreground, t) ?? b.foreground,
      accent: Color.lerp(a.accent, b.accent, t) ?? b.accent,
      shapeColors: List<Color>.generate(
        4,
        (i) => Color.lerp(sa[i], sb[i], t) ?? sb[i],
        growable: false,
      ),
    );
  }

  static double _hueDist(double a, double b) {
    final d = (a - b).abs() % 360.0;
    return d > 180.0 ? 360.0 - d : d;
  }

  /// Picks a real hue from [candidate] when it is vivid enough and separated
  /// from [usedHues], otherwise falls back to a harmonious offset from
  /// [baseHue] so every shape gets its own distinct color even on B&W covers.
  static Color _pickShapeColor({
    required Color candidate,
    required double baseHue,
    required double fallbackOffset,
    required double minSat,
    required double maxSat,
    required double lightness,
    required double alpha,
    required List<double> usedHues,
    required bool mono,
  }) {
    final hsl = HSLColor.fromColor(candidate);
    final tooClose =
        usedHues.any((h) => _hueDist(hsl.hue, h) < 24.0);
    final useCandidate = !mono && hsl.saturation >= 0.14 && !tooClose;
    double chosenHue;
    double chosenSat;
    if (useCandidate) {
      chosenHue = hsl.hue;
      chosenSat = hsl.saturation.clamp(minSat, maxSat);
    } else {
      chosenHue = (baseHue + fallbackOffset) % 360.0;
      if (chosenHue < 0) chosenHue += 360.0;
      var step = 0;
      while (usedHues.any((h) => _hueDist(chosenHue, h) < 22.0) && step < 8) {
        chosenHue = (chosenHue + (fallbackOffset >= 0 ? 31.0 : -31.0)) % 360.0;
        if (chosenHue < 0) chosenHue += 360.0;
        step++;
      }
      chosenSat = mono ? (minSat * 0.85).clamp(0.24, 0.42) : ((minSat + maxSat) * 0.52);
    }
    usedHues.add(chosenHue);
    return HSLColor.fromAHSL(alpha, chosenHue, chosenSat, lightness).toColor();
  }

  /// Derives a rich, flat Material 3 Expressive tonal backdrop plus 4 distinct
  /// artwork-derived shape colors while keeping white foreground text crisp at
  /// >= 4.5:1 contrast.
  factory RewindBackdropPalette.fromArtworkPalette(
    ArtworkPalette palette, {
    Color fallbackHueSource = const Color(0xFF5D76A8),
    bool darken = false,
  }) {
    final dom = HSLColor.fromColor(palette.dominant);
    final fallbackHsl = HSLColor.fromColor(fallbackHueSource);

    // Keep neutral/B&W covers tasteful by softly borrowing the theme hue.
    final mono = dom.saturation < 0.08;
    final hue = mono ? fallbackHsl.hue : dom.hue;
    final sat = mono ? 0.24 : (dom.saturation * 0.68).clamp(0.24, 0.48);

    // Clamped mid-dark lightness gives vibrant dusty M3 tone while keeping
    // white Now Playing typography & icons razor-legible.
    var bgLightness = darken ? 0.22 : 0.30;
    if (hue >= 45 && hue <= 165) {
      bgLightness -= 0.04;
    }
    final bgColor = HSLColor.fromAHSL(1.0, hue, sat, bgLightness).toColor();

    final mesh = palette.resolvedMesh;
    final usedHues = <double>[hue];
    final bigLight = darken ? 0.56 : 0.66;
    final smallLight = darken ? 0.60 : 0.72;

    final shape0 = _pickShapeColor(
      candidate: mesh[1],
      baseHue: hue,
      fallbackOffset: 28.0,
      minSat: 0.38,
      maxSat: 0.68,
      lightness: bigLight,
      alpha: darken ? 0.14 : 0.20,
      usedHues: usedHues,
      mono: mono,
    );
    final shape1 = _pickShapeColor(
      candidate: mesh[2],
      baseHue: hue,
      fallbackOffset: -36.0,
      minSat: 0.36,
      maxSat: 0.66,
      lightness: bigLight,
      alpha: darken ? 0.13 : 0.18,
      usedHues: usedHues,
      mono: mono,
    );
    final shape2 = _pickShapeColor(
      candidate: palette.accent,
      baseHue: hue,
      fallbackOffset: 68.0,
      minSat: 0.44,
      maxSat: 0.74,
      lightness: smallLight,
      alpha: darken ? 0.38 : 0.50,
      usedHues: usedHues,
      mono: mono,
    );
    final shape3 = _pickShapeColor(
      candidate: palette.secondary,
      baseHue: hue,
      fallbackOffset: -72.0,
      minSat: 0.42,
      maxSat: 0.70,
      lightness: smallLight,
      alpha: darken ? 0.34 : 0.46,
      usedHues: usedHues,
      mono: mono,
    );

    return RewindBackdropPalette(
      background: bgColor,
      foreground: Colors.white,
      accent: HSLColor.fromColor(shape2).withAlpha(1.0).toColor(),
      shapeColors: [shape0, shape1, shape2, shape3],
    );
  }

  /// Rich dark-tonal cycling palette for the multi-slide Rewind story (each
  /// slide also gives all 4 floating shapes distinct harmonious colors).
  static List<RewindBackdropPalette> storyCycle(ColorScheme scheme) {
    final p = HSLColor.fromColor(scheme.primary).hue;
    final s = HSLColor.fromColor(scheme.secondary).hue;
    final t = HSLColor.fromColor(scheme.tertiary).hue;
    RewindBackdropPalette tone(double rawHue, double sat, double light) {
      final h = rawHue % 360.0;
      Color tint(double offset, double sBoost, double l, double a) {
        final shifted = (h + offset + 360.0) % 360.0;
        return HSLColor.fromAHSL(
          a,
          shifted,
          (sat + sBoost).clamp(0.34, 0.66),
          l,
        ).toColor();
      }

      return RewindBackdropPalette(
        background: HSLColor.fromAHSL(1.0, h, sat, light).toColor(),
        foreground: Colors.white,
        accent: tint(62, 0.16, 0.72, 1.0),
        shapeColors: [
          tint(30, 0.14, 0.66, 0.18),
          tint(-38, 0.12, 0.66, 0.16),
          tint(68, 0.20, 0.72, 0.46),
          tint(-74, 0.18, 0.70, 0.42),
        ],
      );
    }

    return [
      tone(p, 0.34, 0.31),
      tone(t, 0.32, 0.30),
      tone(s, 0.30, 0.31),
      tone(p + 28, 0.36, 0.29),
      tone(t - 24, 0.32, 0.30),
      tone(s + 36, 0.28, 0.30),
    ];
  }
}

/// Paints one Material 3 Expressive scalloped/burst shape centered in its box.
/// Geometry is cached per [RewindShapeKind] at unit radius so steady-state
/// animation does zero trigonometry or path allocation.
class ExpressiveShapePainter extends CustomPainter {
  static final Map<RewindShapeKind, Path> _unitPaths = {};

  final RewindShapeKind kind;
  final Color color;

  ExpressiveShapePainter({
    required this.kind,
    required this.color,
    Path? reusablePath,
  });

  static Path _unitPathFor(RewindShapeKind kind) {
    final cached = _unitPaths[kind];
    if (cached != null) return cached;

    final int lobes;
    final double amp;
    final double posPow;
    final double negPow;
    switch (kind) {
      case RewindShapeKind.softBurst:
        lobes = 10;
        amp = 0.115;
        posPow = 0.90;
        negPow = 0.90;
      case RewindShapeKind.cookie12Sided:
        lobes = 12;
        amp = 0.068;
        posPow = 0.78;
        negPow = 1.05;
      case RewindShapeKind.cookie9Sided:
        lobes = 9;
        amp = 0.085;
        posPow = 0.75;
        negPow = 1.08;
    }

    final samples = lobes * 4;
    final midR = 1.0 - amp;
    final xs = List<double>.filled(samples, 0.0);
    final ys = List<double>.filled(samples, 0.0);

    for (var i = 0; i < samples; i++) {
      final theta = (i / samples) * math.pi * 2.0;
      final wave = math.cos(lobes * theta);
      final shaped =
          wave >= 0 ? math.pow(wave, posPow) : -math.pow(-wave, negPow);
      final r = midR + amp * shaped;
      xs[i] = r * math.cos(theta);
      ys[i] = r * math.sin(theta);
    }

    final path = Path()..moveTo(xs[0], ys[0]);
    for (var i = 0; i < samples; i++) {
      final p0 = (i - 1 + samples) % samples;
      final p1 = i;
      final p2 = (i + 1) % samples;
      final p3 = (i + 2) % samples;
      path.cubicTo(
        xs[p1] + (xs[p2] - xs[p0]) / 6.0,
        ys[p1] + (ys[p2] - ys[p0]) / 6.0,
        xs[p2] - (xs[p3] - xs[p1]) / 6.0,
        ys[p2] - (ys[p3] - ys[p1]) / 6.0,
        xs[p2],
        ys[p2],
      );
    }
    path.close();
    _unitPaths[kind] = path;
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || color.a <= 0.002) return;

    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    final outerR = math.min(size.width, size.height) * 0.5;
    final unitPath = _unitPathFor(kind);

    canvas
      ..save()
      ..translate(cx, cy)
      ..scale(outerR, outerR)
      ..drawPath(
        unitPath,
        Paint()
          ..color = color
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(ExpressiveShapePainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color;
}

/// Geometry-only specification cached per viewport size so continuous orbiting
/// avoids recomputing pairwise spacing every frame.
class _ShapeGeo {
  final int idx;
  final RewindShapeKind kind;
  final double size;
  final Offset baseCenter;
  final Offset orbit;
  final double orbitRate;
  final double spinRate;
  final double breatheRate;
  final double phaseOffset;

  const _ShapeGeo({
    required this.idx,
    required this.kind,
    required this.size,
    required this.baseCenter,
    required this.orbit,
    required this.orbitRate,
    required this.spinRate,
    required this.breatheRate,
    required this.phaseOffset,
  });
}

double _lastLayoutW = -1.0;
double _lastLayoutH = -1.0;
List<_ShapeGeo>? _lastLayoutGeos;

/// Computes guaranteed non-overlapping positions/sizes for all 4 shapes for
/// any viewport `(w, h)` so no pair can overlap at any orbit/breathe phase.
List<_ShapeGeo> _layoutNonOverlappingGeos(double w, double h) {
  final cached = _lastLayoutGeos;
  if (cached != null && _lastLayoutW == w && _lastLayoutH == h) {
    return cached;
  }
  final short = math.min(w, h);
  final rawSizes = [
    (short * 0.78).clamp(96.0, 320.0),
    (short * 0.62).clamp(80.0, 250.0),
    (short * 0.24).clamp(44.0, 100.0),
    (short * 0.145).clamp(32.0, 62.0),
  ];
  final rawOrbits = [
    Offset((short * 0.045).clamp(6.0, 18.0), (short * 0.036).clamp(5.0, 14.0)),
    Offset((short * 0.040).clamp(5.0, 16.0), (short * 0.045).clamp(6.0, 18.0)),
    Offset((short * 0.034).clamp(4.0, 14.0), (short * 0.042).clamp(5.0, 16.0)),
    Offset((short * 0.036).clamp(4.0, 14.0), (short * 0.030).clamp(4.0, 12.0)),
  ];
  final centers = [
    Offset(w * 0.86, h * 0.08), // top-right giant softBurst
    Offset(w * 0.14, h * 0.94), // bottom-left large cookie12Sided
    Offset(w * 0.87, h * 0.76), // lower-right medium cookie9Sided
    Offset(w * 0.14, h * 0.24), // upper-left small softBurst
  ];

  // Iteratively shrink if an ultra-compact viewport brings any pair closer
  // than their worst-case swept radii plus a clean 12dp breathing gap.
  const minGap = 12.0;
  var scale = 1.0;
  for (var iter = 0; iter < 16; iter++) {
    var ok = true;
    for (var i = 0; i < 4 && ok; i++) {
      final ri = (rawSizes[i] * 0.5 * 1.075 + rawOrbits[i].distance) * scale;
      for (var j = i + 1; j < 4; j++) {
        final rj = (rawSizes[j] * 0.5 * 1.075 + rawOrbits[j].distance) * scale;
        if ((centers[i] - centers[j]).distance < ri + rj + minGap) {
          ok = false;
          break;
        }
      }
    }
    if (ok) break;
    scale *= 0.88;
  }

  final geos = <_ShapeGeo>[
    _ShapeGeo(
      idx: 0,
      kind: RewindShapeKind.softBurst,
      size: rawSizes[0] * scale,
      baseCenter: centers[0],
      orbit: rawOrbits[0] * scale,
      orbitRate: 0.38,
      spinRate: 0.18,
      breatheRate: 0.65,
      phaseOffset: 0.0,
    ),
    _ShapeGeo(
      idx: 1,
      kind: RewindShapeKind.cookie12Sided,
      size: rawSizes[1] * scale,
      baseCenter: centers[1],
      orbit: rawOrbits[1] * scale,
      orbitRate: 0.46,
      spinRate: -0.16,
      breatheRate: 0.58,
      phaseOffset: 1.4,
    ),
    _ShapeGeo(
      idx: 2,
      kind: RewindShapeKind.cookie9Sided,
      size: rawSizes[2] * scale,
      baseCenter: centers[2],
      orbit: rawOrbits[2] * scale,
      orbitRate: 0.64,
      spinRate: 0.42,
      breatheRate: 0.90,
      phaseOffset: 2.7,
    ),
    _ShapeGeo(
      idx: 3,
      kind: RewindShapeKind.softBurst,
      size: rawSizes[3] * scale,
      baseCenter: centers[3],
      orbit: rawOrbits[3] * scale,
      orbitRate: 0.56,
      spinRate: -0.52,
      breatheRate: 0.82,
      phaseOffset: 4.1,
    ),
  ];
  _lastLayoutW = w;
  _lastLayoutH = h;
  _lastLayoutGeos = geos;
  return geos;
}

/// One freely roaming, bouncing shape inside [RewindShapePhysics].
class RewindShapeBody {
  final int idx;
  final RewindShapeKind kind;
  double size;
  double maxRadius;
  Offset pos;
  Offset vel;
  double minSpeed;
  double maxSpeed;
  final double spinRate;
  final double breatheRate;
  final double phaseOffset;

  RewindShapeBody({
    required this.idx,
    required this.kind,
    required this.size,
    required this.maxRadius,
    required this.pos,
    required this.vel,
    required this.minSpeed,
    required this.maxSpeed,
    required this.spinRate,
    required this.breatheRate,
    required this.phaseOffset,
  });

  double get mass => math.max(1.0, maxRadius * maxRadius);
}

/// Smooth elastic 2D physics simulation for the 4 Now Playing background
/// shapes: each shape roams freely across the entire viewport, bounces off all
/// 4 screen edges, and bounces elastically off other shapes with strict
/// non-overlapping separation at every frame.
class RewindShapePhysics {
  static const double breatheAmp = 0.055;
  static const double minGap = 6.0;
  static const List<RewindShapeKind> _kinds = [
    RewindShapeKind.softBurst,
    RewindShapeKind.cookie12Sided,
    RewindShapeKind.cookie9Sided,
    RewindShapeKind.softBurst,
  ];
  static const List<double> _spinRates = [0.18, -0.16, 0.36, -0.44];
  static const List<double> _breatheRates = [0.62, 0.54, 0.86, 0.78];
  static const List<double> _phases = [0.0, 1.4, 2.7, 4.1];
  static const List<Offset> _initialNormPos = [
    Offset(0.76, 0.16),
    Offset(0.24, 0.84),
    Offset(0.80, 0.74),
    Offset(0.20, 0.28),
  ];
  static const List<Offset> _initialDirs = [
    Offset(-0.74, 0.67),
    Offset(0.78, -0.63),
    Offset(-0.56, -0.83),
    Offset(0.84, 0.54),
  ];
  static const List<double> _baseSpeeds = [19.0, 23.0, 32.0, 36.0];

  Size _size = Size.zero;
  List<RewindShapeBody> _bodies = const [];

  Size get size => _size;
  List<RewindShapeBody> get bodies => _bodies;

  void ensureSize(Size nextSize) {
    final w = math.max(1.0, nextSize.width);
    final h = math.max(1.0, nextSize.height);
    if (_bodies.isNotEmpty &&
        (_size.width - w).abs() < 0.5 &&
        (_size.height - h).abs() < 0.5) {
      return;
    }

    final short = math.min(w, h);
    final rawSizes = [
      (short * 0.62).clamp(84.0, 250.0),
      (short * 0.48).clamp(70.0, 195.0),
      (short * 0.23).clamp(44.0, 96.0),
      (short * 0.15).clamp(32.0, 62.0),
    ];

    // Ensure every shape fits comfortably inside both dimensions and the 4
    // shapes leave roaming space without crowding on compact screens.
    var scale = 1.0;
    for (var iter = 0; iter < 20; iter++) {
      final largestD = rawSizes[0] * scale * (1.0 + breatheAmp);
      final fitsEdges = largestD <= math.min(w, h) * 0.74;
      final totalArea = rawSizes.fold<double>(
        0.0,
        (sum, s) {
          final r = s * scale * 0.5 * (1.0 + breatheAmp) + minGap * 0.5;
          return sum + math.pi * r * r;
        },
      );
      final fitsArea = totalArea <= w * h * 0.48;
      if (fitsEdges && fitsArea) break;
      scale *= 0.90;
    }

    final speedScale = (short / 390.0).clamp(0.75, 1.35);
    final hadBodies = _bodies.isNotEmpty && _size.width > 0 && _size.height > 0;
    final prevW = _size.width;
    final prevH = _size.height;
    _size = Size(w, h);

    if (!hadBodies) {
      _bodies = List<RewindShapeBody>.generate(4, (i) {
        final s = rawSizes[i] * scale;
        final maxR = s * 0.5 * (1.0 + breatheAmp);
        final speed = _baseSpeeds[i] * speedScale;
        final dir = _initialDirs[i];
        final dirLen = math.max(1e-4, dir.distance);
        return RewindShapeBody(
          idx: i,
          kind: _kinds[i],
          size: s,
          maxRadius: maxR,
          pos: Offset(
            (_initialNormPos[i].dx * w).clamp(maxR, math.max(maxR, w - maxR)),
            (_initialNormPos[i].dy * h).clamp(maxR, math.max(maxR, h - maxR)),
          ),
          vel: Offset(dir.dx / dirLen * speed, dir.dy / dirLen * speed),
          minSpeed: speed * 0.78,
          maxSpeed: speed * 1.45,
          spinRate: _spinRates[i],
          breatheRate: _breatheRates[i],
          phaseOffset: _phases[i],
        );
      }, growable: false);
    } else {
      for (var i = 0; i < _bodies.length; i++) {
        final b = _bodies[i];
        final s = rawSizes[i] * scale;
        final maxR = s * 0.5 * (1.0 + breatheAmp);
        final speed = _baseSpeeds[i] * speedScale;
        b.size = s;
        b.maxRadius = maxR;
        b.minSpeed = speed * 0.78;
        b.maxSpeed = speed * 1.45;
        b.pos = Offset(
          b.pos.dx / prevW * w,
          b.pos.dy / prevH * h,
        );
      }
    }

    _resolveCollisionsAndWalls();
  }

  void step(double dt) {
    if (_bodies.isEmpty || _size.isEmpty) return;
    final safeDt = dt.clamp(0.0, 0.05);
    if (safeDt <= 0.0) return;

    for (final b in _bodies) {
      b.pos += b.vel * safeDt;
    }
    _resolveCollisionsAndWalls();
    for (final b in _bodies) {
      final speed = b.vel.distance;
      if (speed < 1e-4) {
        final dir = _initialDirs[b.idx];
        final len = math.max(1e-4, dir.distance);
        b.vel = Offset(dir.dx / len * b.minSpeed, dir.dy / len * b.minSpeed);
      } else if (speed < b.minSpeed) {
        b.vel = b.vel * (b.minSpeed / speed);
      } else if (speed > b.maxSpeed) {
        b.vel = b.vel * (b.maxSpeed / speed);
      }
    }
  }

  void _resolveCollisionsAndWalls() {
    final w = _size.width;
    final h = _size.height;
    final count = _bodies.length;

    for (var pass = 0; pass < 3; pass++) {
      // 1. Elastic wall bounces keeping every shape cleanly inside the screen.
      for (final b in _bodies) {
        final r = b.maxRadius;
        final maxX = math.max(r, w - r);
        final maxY = math.max(r, h - r);
        var x = b.pos.dx;
        var y = b.pos.dy;
        var vx = b.vel.dx;
        var vy = b.vel.dy;

        if (x < r) {
          x = r;
          vx = vx.abs();
        } else if (x > maxX) {
          x = maxX;
          vx = -vx.abs();
        }
        if (y < r) {
          y = r;
          vy = vy.abs();
        } else if (y > maxY) {
          y = maxY;
          vy = -vy.abs();
        }
        b.pos = Offset(x, y);
        b.vel = Offset(vx, vy);
      }

      // 2. Pairwise elastic collisions + positional separation (zero overlap).
      for (var i = 0; i < count; i++) {
        final a = _bodies[i];
        for (var j = i + 1; j < count; j++) {
          final b = _bodies[j];
          final minDist = a.maxRadius + b.maxRadius + minGap;
          final delta = b.pos - a.pos;
          final dist = delta.distance;
          if (dist >= minDist) continue;

          final nx = dist > 1e-4 ? delta.dx / dist : 1.0;
          final ny = dist > 1e-4 ? delta.dy / dist : 0.0;
          final invMa = 1.0 / a.mass;
          final invMb = 1.0 / b.mass;
          final invSum = invMa + invMb;
          final overlap = minDist - dist;

          // Push apart inversely proportional to mass so pairs never overlap.
          a.pos -= Offset(nx * overlap * (invMa / invSum),
              ny * overlap * (invMa / invSum));
          b.pos += Offset(nx * overlap * (invMb / invSum),
              ny * overlap * (invMb / invSum));

          // Only apply velocity impulse while approaching.
          if (pass == 0) {
            final rvx = b.vel.dx - a.vel.dx;
            final rvy = b.vel.dy - a.vel.dy;
            final velAlongNormal = rvx * nx + rvy * ny;
            if (velAlongNormal < 0.0) {
              final impulse = (-2.0 * velAlongNormal) / invSum;
              a.vel -= Offset(nx * impulse * invMa, ny * impulse * invMa);
              b.vel += Offset(nx * impulse * invMb, ny * impulse * invMb);
            }
          }
        }
      }
    }
  }
}

/// Single-pass painter for the free-roaming bouncing Now Playing shapes.
/// Zero horizontal slide/kick on song change — shapes only drift, bounce off
/// edges and each other, and smoothly rotate slightly extra in place.
class RewindRoamingShapesPainter extends CustomPainter {
  final RewindBackdropPalette palette;
  final RewindShapePhysics physics;
  final double elapsedSeconds;
  final double spinOffset;

  const RewindRoamingShapesPainter({
    required this.palette,
    required this.physics,
    required this.elapsedSeconds,
    required this.spinOffset,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    physics.ensureSize(size);

    final paint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    paint.color = palette.background;
    canvas.drawRect(Offset.zero & size, paint);

    final shapeColors = palette.resolvedShapeColors;
    for (final b in physics.bodies) {
      final color = shapeColors[b.idx];
      if (color.a <= 0.002) continue;
      final rot = elapsedSeconds * b.spinRate + spinOffset * 0.72;
      final scale = 1.0 +
          RewindShapePhysics.breatheAmp *
              math.sin(elapsedSeconds * b.breatheRate + b.phaseOffset);
      final outerR = b.size * 0.5 * scale;
      paint.color = color;

      canvas
        ..save()
        ..translate(b.pos.dx, b.pos.dy)
        ..rotate(rot)
        ..scale(outerR, outerR)
        ..drawPath(ExpressiveShapePainter._unitPathFor(b.kind), paint)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(RewindRoamingShapesPainter oldDelegate) =>
      oldDelegate.elapsedSeconds != elapsedSeconds ||
      oldDelegate.spinOffset != spinOffset ||
      !oldDelegate.palette.sameAs(palette);
}

/// Exposes the computed resting bounding boxes of the 4 shapes for a given
/// viewport size so layout tests can verify strict pairwise non-overlap.
@visibleForTesting
List<Rect> debugRewindShapeBounds(Size size) {
  final geos = _layoutNonOverlappingGeos(
    math.max(1.0, size.width),
    math.max(1.0, size.height),
  );
  return [
    for (final s in geos)
      Rect.fromCenter(center: s.baseCenter, width: s.size, height: s.size),
  ];
}

/// Paints the flat tonal backdrop and all 4 orbiting Material 3 Expressive
/// shapes in a single canvas pass (zero nested `Transform` / `RepaintBoundary`
/// layers so sibling `Opacity`/`Visibility` changes can never glitch or cull
/// individual shapes on the GPU compositor).
class RewindShapesCanvasPainter extends CustomPainter {
  final RewindBackdropPalette palette;
  final double elapsedSeconds;
  final double spinOffset;
  final double leanProgress;

  const RewindShapesCanvasPainter({
    required this.palette,
    required this.elapsedSeconds,
    required this.spinOffset,
    required this.leanProgress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = math.max(1.0, size.width);
    final h = math.max(1.0, size.height);
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    paint.color = palette.background;
    canvas.drawRect(Offset.zero & size, paint);

    final shapeColors = palette.resolvedShapeColors;
    final geos = _layoutNonOverlappingGeos(w, h);
    // Uniform horizontal lean keeps pairwise distances invariant even at peak
    // slide-next transition so shapes never collide mid-skip.
    final leanDx = -leanProgress * math.min(w, h) * 0.055;

    for (final s in geos) {
      final color = shapeColors[s.idx];
      if (color.a <= 0.002) continue;
      final orbitPhase = elapsedSeconds * s.orbitRate + s.phaseOffset;
      final dx = math.sin(orbitPhase) * s.orbit.dx + leanDx;
      final dy = math.cos(orbitPhase * 0.87) * s.orbit.dy;
      final rot = elapsedSeconds * s.spinRate + spinOffset * 0.5;
      final scale = 1.0 +
          0.075 * math.sin(elapsedSeconds * s.breatheRate + s.phaseOffset);
      final outerR = s.size * 0.5 * scale;
      paint.color = color;

      canvas
        ..save()
        ..translate(s.baseCenter.dx + dx, s.baseCenter.dy + dy)
        ..rotate(rot)
        ..scale(outerR, outerR)
        ..drawPath(ExpressiveShapePainter._unitPathFor(s.kind), paint)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(RewindShapesCanvasPainter oldDelegate) =>
      oldDelegate.elapsedSeconds != elapsedSeconds ||
      oldDelegate.spinOffset != spinOffset ||
      oldDelegate.leanProgress != leanProgress ||
      !oldDelegate.palette.sameAs(palette);
}

/// Renders 4 orbiting Material 3 Expressive Rewind shapes over
/// a flat tonal background (zero blur) using continuous monotonic phase time so
/// the orbit, spin, and breathing loop endlessly with zero seam or snapback,
/// and mathematically guarantees no two shapes ever overlap.
class _RewindShapesCanvas extends StatelessWidget {
  final RewindBackdropPalette palette;
  final double elapsedSeconds;
  final double spinOffset;
  final double leanProgress;
  final List<Path> sharedPaths;

  const _RewindShapesCanvas({
    required this.palette,
    required this.elapsedSeconds,
    required this.spinOffset,
    required this.leanProgress,
    required this.sharedPaths,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: CustomPaint(
        painter: RewindShapesCanvasPainter(
          palette: palette,
          elapsedSeconds: elapsedSeconds,
          spinOffset: spinOffset,
          leanProgress: leanProgress,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// PageController-driven Rewind backdrop for story slides.
class RewindPagedShapesBackdrop extends StatefulWidget {
  final PageController pages;
  final List<RewindBackdropPalette> palettes;

  const RewindPagedShapesBackdrop({
    super.key,
    required this.pages,
    required this.palettes,
  });

  @override
  State<RewindPagedShapesBackdrop> createState() =>
      _RewindPagedShapesBackdropState();
}

class _RewindPagedShapesBackdropState extends State<RewindPagedShapesBackdrop>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  final ValueNotifier<double> _time = ValueNotifier<double>(0.0);
  Duration? _lastTick;
  late Listenable _merged = Listenable.merge([widget.pages, _time]);
  final List<Path> _paths = List<Path>.generate(4, (_) => Path());
  bool _running = false;

  void _onTick(Duration elapsed) {
    final prev = _lastTick;
    _lastTick = elapsed;
    if (prev == null) return;
    final dt = ((elapsed - prev).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _time.value += dt;
  }

  @override
  void didUpdateWidget(RewindPagedShapesBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pages, widget.pages)) {
      _merged = Listenable.merge([widget.pages, _time]);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final run = !(MediaQuery.maybeDisableAnimationsOf(context) ?? false) &&
        TickerMode.valuesOf(context).enabled;
    if (run != _running) {
      _running = run;
      _lastTick = null;
      if (run) {
        if (!_ticker.isActive) _ticker.start();
      } else {
        if (_ticker.isActive) _ticker.stop();
      }
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  double get _page {
    if (widget.pages.hasClients && widget.pages.position.haveDimensions) {
      return widget.pages.page ?? 0.0;
    }
    return widget.pages.initialPage.toDouble();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _merged,
          builder: (context, _) {
            if (widget.palettes.isEmpty) {
              return _RewindShapesCanvas(
                palette: RewindBackdropPalette.fallback,
                elapsedSeconds: _running ? _time.value : 0.0,
                spinOffset: 0.0,
                leanProgress: 0.0,
                sharedPaths: _paths,
              );
            }
            final last = widget.palettes.length - 1;
            final page = _page.clamp(0.0, last.toDouble());
            final from = page.floor();
            final to = math.min(from + 1, last);
            final blend = page - from;
            final palette = RewindBackdropPalette.lerp(
              widget.palettes[from],
              widget.palettes[to],
              blend,
            );
            return _RewindShapesCanvas(
              palette: palette,
              elapsedSeconds: _running ? _time.value : 0.0,
              spinOffset: page,
              leanProgress: page,
              sharedPaths: _paths,
            );
          },
        ),
      ),
    );
  }
}

/// Now Playing background using Material 3 Expressive Rewind
/// shapes (flat tonal color + 4 freely roaming, non-overlapping scalloped/burst
/// shapes that bounce softly off screen edges and each other, zero blur).
///
/// Whenever [trackId] changes (next or previous), the background cross-fades to
/// the new track's artwork-derived tonal palette while all 4 shapes gently
/// rotate forward in place with zero sideways/backwards jump.
class RewindNowPlayingBackground extends StatefulWidget {
  final String trackId;
  final String artworkUrl;
  final bool isPlaying;
  final int skipDirection;
  final bool darken;
  final double opacity;

  const RewindNowPlayingBackground({
    super.key,
    required this.trackId,
    required this.artworkUrl,
    required this.isPlaying,
    this.skipDirection = 1,
    this.darken = false,
    this.opacity = 1.0,
  });

  @override
  State<RewindNowPlayingBackground> createState() =>
      _RewindNowPlayingBackgroundState();
}

class _RewindNowPlayingBackgroundState extends State<RewindNowPlayingBackground>
    with TickerProviderStateMixin {
  late final Ticker _ambientTicker = createTicker(_onAmbientTick);
  final ValueNotifier<double> _ambientTime = ValueNotifier<double>(0.0);
  Duration? _lastTick;

  late final AnimationController _switchCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
    value: 1.0,
  );
  late final CurvedAnimation _switchEase = CurvedAnimation(
    parent: _switchCtrl,
    curve: Curves.easeOutCubic,
  );
  late final Listenable _merged = Listenable.merge([
    _ambientTime,
    _switchCtrl,
  ]);
  final RewindShapePhysics _physics = RewindShapePhysics();

  RewindBackdropPalette _fromPalette = RewindBackdropPalette.fallback;
  RewindBackdropPalette _toPalette = RewindBackdropPalette.fallback;
  double _fromSpinPage = 0.0;
  double _toSpinPage = 0.0;
  String _requestedUrl = '';
  Color _fallbackHueSource = const Color(0xFF5D76A8);
  bool _disableAnimations = false;

  void _onAmbientTick(Duration elapsed) {
    final prev = _lastTick;
    _lastTick = elapsed;
    if (prev == null) return;
    final dt = ((elapsed - prev).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _physics.step(dt);
    _ambientTime.value += dt;
  }

  @override
  void initState() {
    super.initState();
    _loadPalette(widget.artworkUrl, initial: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _fallbackHueSource = Theme.of(context).colorScheme.primary;
    final disable = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (disable != _disableAnimations) {
      _disableAnimations = disable;
      if (_disableAnimations) {
        _lastTick = null;
        if (_ambientTicker.isActive) _ambientTicker.stop();
        _fromPalette = _toPalette;
        _fromSpinPage = _toSpinPage;
        _switchCtrl.value = 1.0;
      } else {
        _syncAmbient();
      }
    } else {
      _syncAmbient();
    }
  }

  @override
  void didUpdateWidget(RewindNowPlayingBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    final trackChanged = widget.trackId != oldWidget.trackId;
    final urlChanged = widget.artworkUrl != oldWidget.artworkUrl;
    final darkenChanged = widget.darken != oldWidget.darken;

    if (trackChanged) {
      _triggerTrackSpin();
    }
    if (trackChanged || urlChanged || darkenChanged) {
      _loadPalette(
        widget.artworkUrl,
        animateIfChanged: !trackChanged,
      );
    }
    if (widget.isPlaying != oldWidget.isPlaying ||
        widget.opacity != oldWidget.opacity) {
      _syncAmbient();
    }
  }

  void _triggerTrackSpin() {
    if (_disableAnimations) {
      _fromPalette = _toPalette;
      _fromSpinPage = _toSpinPage;
      _switchCtrl.value = 1.0;
      return;
    }
    final currentSpin = _currentSpinPage();
    _fromPalette = _currentPalette();
    _fromSpinPage = currentSpin;
    // Always add a gentle forward round spin in place on song change — zero
    // horizontal lean or backwards kick on next or previous skips.
    _toSpinPage = currentSpin + 1.0;
    final instant =
        ArtworkPaletteExtractor.instance.peekCached(widget.artworkUrl);
    if (instant != null) {
      _toPalette = RewindBackdropPalette.fromArtworkPalette(
        instant,
        fallbackHueSource: _fallbackHueSource,
        darken: widget.darken,
      );
    }
    _switchCtrl.forward(from: 0.0);
  }

  void _loadPalette(
    String rawUrl, {
    bool initial = false,
    bool animateIfChanged = true,
  }) {
    _requestedUrl = rawUrl;
    final instant = ArtworkPaletteExtractor.instance.peekCached(rawUrl);
    if (instant != null) {
      final mapped = RewindBackdropPalette.fromArtworkPalette(
        instant,
        fallbackHueSource: _fallbackHueSource,
        darken: widget.darken,
      );
      if (initial || _disableAnimations) {
        _fromPalette = mapped;
        _toPalette = mapped;
      } else {
        _toPalette = mapped;
      }
    }
    if (rawUrl.isEmpty) {
      if (initial || _disableAnimations) {
        _fromPalette = RewindBackdropPalette.fallback;
        _toPalette = RewindBackdropPalette.fallback;
      } else {
        _fromPalette = _currentPalette();
        _toPalette = RewindBackdropPalette.fallback;
        if (animateIfChanged && !_switchCtrl.isAnimating) {
          _fromSpinPage = _currentSpinPage();
          _toSpinPage = _fromSpinPage;
          _switchCtrl.forward(from: 0.0);
        }
      }
      return;
    }
    ArtworkPaletteExtractor.instance.extract(rawUrl).then((extracted) {
      if (!mounted || _requestedUrl != rawUrl) return;
      final mapped = RewindBackdropPalette.fromArtworkPalette(
        extracted,
        fallbackHueSource: _fallbackHueSource,
        darken: widget.darken,
      );
      if (mapped.sameAs(_toPalette)) return;
      if (initial || _disableAnimations) {
        setState(() {
          _fromPalette = mapped;
          _toPalette = mapped;
        });
        return;
      }
      _fromPalette = _currentPalette();
      _toPalette = mapped;
      if (animateIfChanged && !_switchCtrl.isAnimating) {
        _fromSpinPage = _currentSpinPage();
        _toSpinPage = _fromSpinPage;
        _switchCtrl.forward(from: 0.0);
      }
    });
  }

  void _syncAmbient() {
    final shouldRun = !_disableAnimations &&
        widget.isPlaying &&
        widget.opacity > 0.005 &&
        TickerMode.valuesOf(context).enabled;
    if (!shouldRun) {
      _lastTick = null;
      if (_ambientTicker.isActive) _ambientTicker.stop();
    } else if (!_ambientTicker.isActive) {
      _lastTick = null;
      _ambientTicker.start();
    }
  }

  RewindBackdropPalette _currentPalette() {
    if (_disableAnimations) return _toPalette;
    return RewindBackdropPalette.lerp(
      _fromPalette,
      _toPalette,
      _switchEase.value.clamp(0.0, 1.0),
    );
  }

  double _currentSpinPage() {
    if (_disableAnimations) return _toSpinPage;
    return ui.lerpDouble(
          _fromSpinPage,
          _toSpinPage,
          _switchEase.value.clamp(0.0, 1.0),
        ) ??
        _toSpinPage;
  }

  @override
  void dispose() {
    _ambientTicker.dispose();
    _ambientTime.dispose();
    _switchEase.dispose();
    _switchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final outerOpacity = widget.opacity.clamp(0.0, 1.0);
    final visible = outerOpacity > 0.005;

    final body = RepaintBoundary(
      child: AnimatedBuilder(
        animation: _merged,
        builder: (context, _) {
          final elapsedSeconds = _disableAnimations ? 0.0 : _ambientTime.value;
          return ClipRect(
            key: const ValueKey('np-rewind-shapes-bg'),
            child: CustomPaint(
              painter: RewindRoamingShapesPainter(
                palette: _currentPalette(),
                physics: _physics,
                elapsedSeconds: elapsedSeconds,
                spinOffset: _currentSpinPage(),
              ),
              child: const SizedBox.expand(),
            ),
          );
        },
      ),
    );

    // Keep the exact same Visibility -> Opacity -> RepaintBoundary tree across
    // all opacity values so crossing 0.005 or 0.999 never remounts the canvas.
    // RenderOpacity skips saveLayer completely when opacity == 1.0.
    return Visibility(
      visible: visible,
      maintainSize: true,
      maintainAnimation: true,
      maintainState: true,
      child: Opacity(opacity: outerOpacity, child: body),
    );
  }
}
