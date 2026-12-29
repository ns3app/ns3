import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models.dart';
import '../services/artwork_palette.dart';
import 'live_lyrics_view.dart';

/// Opens the Apple Music-inspired Live Lyrics modal sheet with the same pure
/// GPU 4-quadrant animated mesh backdrop used on Now Playing.
Future<void> showLyricsSheet(BuildContext context, Track track) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.65),
    builder: (_) => _LyricsSheetHost(track: track),
  );
}

class _LyricsSheetHost extends StatefulWidget {
  final Track track;
  const _LyricsSheetHost({required this.track});

  @override
  State<_LyricsSheetHost> createState() => _LyricsSheetHostState();
}

class _LyricsSheetHostState extends State<_LyricsSheetHost>
    with TickerProviderStateMixin {
  ArtworkPalette _palette = ArtworkPalette.fallback;
  ArtworkPalette _fromPalette = ArtworkPalette.fallback;
  ArtworkPalette _toPalette = ArtworkPalette.fallback;
  bool _fullscreen = false;
  late final AnimationController _ambientCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 26),
  )..repeat();
  late final AnimationController _palCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    value: 1.0,
  );

  @override
  void initState() {
    super.initState();
    final cached = ArtworkPaletteExtractor.instance.peekCached(
      widget.track.images,
    );
    if (cached != null) {
      _palette = cached;
      _fromPalette = cached;
      _toPalette = cached;
    }
    if (widget.track.images.isNotEmpty) {
      ArtworkPaletteExtractor.instance.extract(widget.track.images).then((p) {
        if (!mounted || p.sameAs(_toPalette)) return;
        _fromPalette =
            ArtworkPalette.lerp(_fromPalette, _toPalette, _palCtrl.value);
        _toPalette = p;
        setState(() => _palette = p);
        _palCtrl.forward(from: 0.0);
      });
    }
  }

  @override
  void dispose() {
    _ambientCtrl.dispose();
    _palCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radius = _fullscreen ? 0.0 : 28.0;

    return AnimatedFractionallySizedBox(
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutCubic,
      heightFactor: _fullscreen ? 1.0 : 0.88,
      child: ClipRRect(
        borderRadius: BorderRadius.vertical(top: Radius.circular(radius)),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Pure GPU 4-quadrant animated mesh backdrop (zero ImageFiltered).
            AnimatedBuilder(
              animation: Listenable.merge([_ambientCtrl, _palCtrl]),
              builder: (context, _) {
                final pal = ArtworkPalette.lerp(
                  _fromPalette,
                  _toPalette,
                  Curves.easeInOutCubic.transform(_palCtrl.value),
                );
                return CustomPaint(
                  painter: _SheetMeshPainter(
                    palette: pal,
                    phase: _ambientCtrl.value * 2 * math.pi,
                  ),
                );
              },
            ),

            // Subtle dark contrast scrim so white TTML lyrics stay razor-sharp.
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.34),
                    Colors.black.withValues(alpha: 0.44),
                    Colors.black.withValues(alpha: 0.62),
                  ],
                  stops: const [0.0, 0.52, 1.0],
                ),
              ),
            ),

            // Sheet grabber + LiveLyricsView
            SafeArea(
              top: _fullscreen,
              bottom: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
                child: Column(
                  children: [
                    if (!_fullscreen)
                      Container(
                        width: 38,
                        height: 4.5,
                        margin: const EdgeInsets.only(bottom: 10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.28),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    Expanded(
                      child: LiveLyricsView(
                        track: widget.track,
                        palette: _palette,
                        fullscreen: _fullscreen,
                        onToggleFullscreen: () =>
                            setState(() => _fullscreen = !_fullscreen),
                        onClose: () => Navigator.of(context).pop(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetMeshPainter extends CustomPainter {
  final ArtworkPalette palette;
  final double phase;

  const _SheetMeshPainter({
    required this.palette,
    required this.phase,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = size.width;
    final h = size.height;
    final maxSide = math.max(w, h);
    final mesh = palette.resolvedMesh;

    final baseRect = Offset.zero & size;
    canvas.drawRect(
      baseRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment(-0.4 + 0.5 * math.sin(phase), -1.0),
          end: Alignment(0.4 - 0.5 * math.cos(phase), 1.0),
          colors: [mesh[0], palette.dominant, palette.secondary],
          stops: const [0.0, 0.48, 1.0],
        ).createShader(baseRect),
    );

    void drawLobe(
      Offset center,
      double rx,
      double ry,
      Color color,
      double alpha,
    ) {
      final rect = Rect.fromCenter(
        center: center,
        width: rx * 2.0,
        height: ry * 2.0,
      );
      canvas.drawOval(
        rect,
        Paint()
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: alpha),
              color.withValues(alpha: alpha * 0.44),
              color.withValues(alpha: 0.0),
            ],
            stops: const [0.0, 0.48, 1.0],
          ).createShader(rect),
      );
    }

    drawLobe(
      Offset(
        w * (0.16 + 0.24 * math.sin(phase)),
        h * (0.16 + 0.16 * math.cos(phase * 2.0)),
      ),
      maxSide * 0.68,
      maxSide * 0.58,
      mesh[0],
      0.86,
    );
    drawLobe(
      Offset(
        w * (0.88 + 0.20 * math.cos(phase)),
        h * (0.28 + 0.20 * math.sin(phase * 2.0)),
      ),
      maxSide * 0.66,
      maxSide * 0.60,
      mesh[1],
      0.82,
    );
    drawLobe(
      Offset(
        w * (0.18 + 0.26 * math.cos(phase + 1.4)),
        h * (0.78 + 0.14 * math.sin(phase)),
      ),
      maxSide * 0.74,
      maxSide * 0.60,
      mesh[2],
      0.88,
    );
    drawLobe(
      Offset(
        w * (0.84 + 0.22 * math.sin(phase + 0.9)),
        h * (0.84 + 0.12 * math.cos(phase)),
      ),
      maxSide * 0.68,
      maxSide * 0.62,
      mesh[3],
      0.84,
    );
  }

  @override
  bool shouldRepaint(covariant _SheetMeshPainter old) =>
      old.phase != phase || !old.palette.sameAs(palette);
}
