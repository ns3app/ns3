import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'artwork_palette_extractor.dart';
import 'scalloped_blob_painter.dart';

/// Animated Material 3 Expressive scalloped blob background driven by the
/// current song's artwork palette.
///
/// - **Ambient controller (24s repeating):** slow 360° drift + gentle lobe
///   breathing; pauses smoothly when [isPlaying] is `false`.
/// - **Track-change impulse controller (650ms one-shot, `easeOutCubic`):**
///   triggered whenever [trackId] or [skipDirection] changes; adds a `+60°`
///   (next) or `-60°` (previous) rotational kick, a `1.0 -> 1.12 -> 1.0` scale
///   swell, a temporary lobe amplitude surge, and a `Color.lerp` palette
///   crossfade over the same 650ms window.
class AnimatedArtworkBlobBackground extends StatefulWidget {
  final String trackId;
  final ImageProvider? artwork;
  final bool isPlaying;
  final int skipDirection;
  final int lobeCount;
  final double opacity;
  final bool darken;
  final Widget? child;

  const AnimatedArtworkBlobBackground({
    super.key,
    required this.trackId,
    required this.artwork,
    required this.isPlaying,
    this.skipDirection = 1,
    this.lobeCount = 9,
    this.opacity = 1.0,
    this.darken = false,
    this.child,
  });

  @override
  State<AnimatedArtworkBlobBackground> createState() =>
      _AnimatedArtworkBlobBackgroundState();
}

class _AnimatedArtworkBlobBackgroundState
    extends State<AnimatedArtworkBlobBackground> with TickerProviderStateMixin {
  static const double _baseLobeAmplitude = 0.088;
  static const double _breathAmplitude = 0.016;
  static const double _surgeAmplitude = 0.048;
  static const double _impulseRotationRad = math.pi / 3.0; // 60 degrees

  late final AnimationController _ambientCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  );
  late final AnimationController _impulseCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
    value: 1.0,
  );
  late final CurvedAnimation _impulseEase = CurvedAnimation(
    parent: _impulseCtrl,
    curve: Curves.easeOutCubic,
  );
  late final Listenable _merged = Listenable.merge([
    _ambientCtrl,
    _impulseCtrl,
  ]);
  final Path _sharedPath = Path();

  BlobArtworkPalette _fromPalette = BlobArtworkPalette.fallback;
  BlobArtworkPalette _toPalette = BlobArtworkPalette.fallback;
  double _settledRotationOffset = 0.0;
  double _activeImpulseRad = 0.0;
  bool _disableAnimations = false;
  String _requestedTrackId = '';

  @override
  void initState() {
    super.initState();
    final cached = ArtworkPaletteExtractorService.instance.peek(widget.trackId);
    if (cached != null) {
      _fromPalette = cached;
      _toPalette = cached;
    }
    unawaited(_loadPalette(widget.trackId, widget.artwork, initial: true));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disable = MediaQuery.disableAnimationsOf(context);
    if (disable != _disableAnimations) {
      _disableAnimations = disable;
      if (_disableAnimations) {
        _ambientCtrl.stop(canceled: false);
        _settledRotationOffset += _activeImpulseRad * _impulseEase.value;
        _activeImpulseRad = 0.0;
        _fromPalette = _toPalette;
        _impulseCtrl.value = 1.0;
      } else {
        _syncAmbient();
      }
    } else {
      _syncAmbient();
    }
  }

  @override
  void didUpdateWidget(AnimatedArtworkBlobBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    final trackChanged = widget.trackId != oldWidget.trackId;
    final dirChanged = widget.skipDirection != oldWidget.skipDirection;

    if (trackChanged || dirChanged) {
      _triggerImpulse(
        trackChanged: trackChanged,
        direction: widget.skipDirection,
      );
    }
    if (trackChanged || widget.artwork != oldWidget.artwork) {
      unawaited(_loadPalette(widget.trackId, widget.artwork));
    }
    if (widget.isPlaying != oldWidget.isPlaying) {
      _syncAmbient();
    }
  }

  void _syncAmbient() {
    if (_disableAnimations || !widget.isPlaying) {
      if (_ambientCtrl.isAnimating) {
        _ambientCtrl.stop(canceled: false);
      }
    } else if (!_ambientCtrl.isAnimating) {
      _ambientCtrl.repeat();
    }
  }

  void _triggerImpulse({required bool trackChanged, required int direction}) {
    if (_disableAnimations) {
      _settledRotationOffset += _activeImpulseRad * _impulseEase.value;
      _activeImpulseRad = 0.0;
      _fromPalette = _toPalette;
      _impulseCtrl.value = 1.0;
      return;
    }

    // Bake any in-flight impulse angle before kicking off a new boost so rapid
    // skips stack smoothly instead of snapping backward.
    _settledRotationOffset =
        (_settledRotationOffset + _activeImpulseRad * _impulseEase.value) %
            (math.pi * 2.0);
    final sign = direction < 0 ? -1.0 : (direction > 0 ? 1.0 : 0.0);
    _activeImpulseRad = sign * _impulseRotationRad;
    _fromPalette = _currentPalette();
    if (trackChanged) {
      final instant =
          ArtworkPaletteExtractorService.instance.peek(widget.trackId);
      if (instant != null) _toPalette = instant;
    }
    _impulseCtrl.forward(from: 0.0);
  }

  Future<void> _loadPalette(
    String trackId,
    ImageProvider? artwork, {
    bool initial = false,
  }) async {
    _requestedTrackId = trackId;
    final extracted = await ArtworkPaletteExtractorService.instance.extract(
      trackKey: trackId,
      imageProvider: artwork,
    );
    if (!mounted || _requestedTrackId != trackId) return;
    if (extracted == _toPalette) return;

    if (initial || _disableAnimations) {
      setState(() {
        _fromPalette = extracted;
        _toPalette = extracted;
      });
      return;
    }

    _fromPalette = _currentPalette();
    _toPalette = extracted;
    if (_impulseCtrl.isAnimating && _impulseCtrl.value < 0.5) {
      // Blend smoothly into the already running track-change crossfade.
      return;
    }
    // Crossfade palette without adding an extra spin once impulse already ran.
    _settledRotationOffset =
        (_settledRotationOffset + _activeImpulseRad * _impulseEase.value) %
            (math.pi * 2.0);
    _activeImpulseRad = 0.0;
    _impulseCtrl.forward(from: 0.0);
  }

  BlobArtworkPalette _currentPalette() {
    if (_disableAnimations) return _toPalette;
    return BlobArtworkPalette.lerp(_fromPalette, _toPalette, _impulseEase.value);
  }

  @override
  void dispose() {
    _impulseEase.dispose();
    _ambientCtrl.dispose();
    _impulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final background = RepaintBoundary(
      child: AnimatedBuilder(
        animation: _merged,
        builder: (context, _) {
          final amb = _disableAnimations ? 0.0 : _ambientCtrl.value;
          final rawImp = _disableAnimations ? 1.0 : _impulseCtrl.value;
          final easedImp = _disableAnimations ? 1.0 : _impulseEase.value;

          final ambientAngle = amb * math.pi * 2.0;
          final impulseAngle = _activeImpulseRad * easedImp;
          final rotation = ambientAngle + _settledRotationOffset + impulseAngle;

          // Smooth single swell curve: 1.0 -> 1.12 -> 1.0 during the 650ms kick.
          final impPulse = math.sin(rawImp * math.pi);
          final radiusScale = _disableAnimations ? 1.0 : 1.0 + 0.12 * impPulse;
          final lobeBreath =
              _disableAnimations ? 0.0 : _breathAmplitude * math.sin(amb * math.pi * 4.0);
          final lobeSurge = _disableAnimations ? 0.0 : _surgeAmplitude * impPulse;
          final palette = _currentPalette();

          return CustomPaint(
            painter: ScallopedBlobPainter(
              rotationAngle: rotation,
              baseRadiusScale: radiusScale,
              lobeAmplitude: _baseLobeAmplitude + lobeBreath + lobeSurge,
              baseColor: palette.baseColor,
              blobColor: palette.blobColor,
              lobeCount: widget.lobeCount,
              opacity: widget.opacity,
              darken: widget.darken,
              reusablePath: _sharedPath,
            ),
            child: const SizedBox.expand(),
          );
        },
      ),
    );

    if (widget.child == null) return background;
    return Stack(
      fit: StackFit.expand,
      children: [
        background,
        widget.child!,
      ],
    );
  }
}
