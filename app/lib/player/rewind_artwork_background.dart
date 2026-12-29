import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/artwork_cache.dart';

/// Rewind-inspired Now Playing background: pure black canvas, strongly blurred
/// album artwork (`sigma = 46`), slow Ken Burns zoom drift (paused when audio
/// is paused or reduced motion is enabled), and the `0.45 -> 0.80` vertical
/// readability gradient.
///
/// On song change, cross-fades the outgoing and incoming blurred artworks with
/// a directional slide mirroring Rewind's next/previous slide transition.
class RewindArtworkBackground extends StatefulWidget {
  final String trackId;
  final String artworkUrl;
  final bool isPlaying;
  final int skipDirection;
  final bool darken;
  final double opacity;

  const RewindArtworkBackground({
    super.key,
    required this.trackId,
    required this.artworkUrl,
    required this.isPlaying,
    this.skipDirection = 1,
    this.darken = false,
    this.opacity = 1.0,
  });

  @override
  State<RewindArtworkBackground> createState() =>
      _RewindArtworkBackgroundState();
}

class _RewindArtworkBackgroundState extends State<RewindArtworkBackground>
    with TickerProviderStateMixin {
  static const double _blurSigma = 46.0;
  static const double _slidePx = 28.0;

  late final AnimationController _ambientCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  );
  late final AnimationController _switchCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
    value: 1.0,
  )..addStatusListener(_onSwitchStatus);
  late final CurvedAnimation _switchEase = CurvedAnimation(
    parent: _switchCtrl,
    curve: Curves.easeOutCubic,
  );
  late final Listenable _merged = Listenable.merge([
    _ambientCtrl,
    _switchCtrl,
  ]);

  String _activeUrl = '';
  String? _outgoingUrl;
  double _activeDirection = 1.0;
  bool _disableAnimations = false;

  @override
  void initState() {
    super.initState();
    _activeUrl = widget.artworkUrl.trim();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disable = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (disable != _disableAnimations) {
      _disableAnimations = disable;
      if (_disableAnimations) {
        _ambientCtrl.stop(canceled: false);
        _outgoingUrl = null;
        _switchCtrl.value = 1.0;
      } else {
        _syncAmbient();
      }
    } else {
      _syncAmbient();
    }
  }

  @override
  void didUpdateWidget(RewindArtworkBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextUrl = widget.artworkUrl.trim();
    final trackChanged = widget.trackId != oldWidget.trackId;
    final urlChanged = nextUrl != _activeUrl;

    if (trackChanged || urlChanged) {
      if (_disableAnimations) {
        _activeUrl = nextUrl;
        _outgoingUrl = null;
        _switchCtrl.value = 1.0;
      } else {
        _outgoingUrl = _activeUrl;
        _activeUrl = nextUrl;
        _activeDirection = widget.skipDirection < 0 ? -1.0 : 1.0;
        _switchCtrl.forward(from: 0.0);
      }
    }
    if (widget.isPlaying != oldWidget.isPlaying) {
      _syncAmbient();
    }
  }

  void _onSwitchStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _outgoingUrl != null) {
      setState(() => _outgoingUrl = null);
    }
  }

  void _syncAmbient() {
    final shouldRun =
        !_disableAnimations && widget.isPlaying && TickerMode.valuesOf(context).enabled;
    if (!shouldRun) {
      if (_ambientCtrl.isAnimating) _ambientCtrl.stop(canceled: false);
    } else if (!_ambientCtrl.isAnimating) {
      _ambientCtrl.repeat();
    }
  }

  @override
  void dispose() {
    _switchCtrl.removeStatusListener(_onSwitchStatus);
    _switchEase.dispose();
    _ambientCtrl.dispose();
    _switchCtrl.dispose();
    super.dispose();
  }

  ImageProvider? _providerFor(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final thumb = thumbnailArtworkUrl(trimmed);
      return ResizeImage(NetworkImage(thumb), width: 240, height: 240);
    }
    final localPath = _localPathFor(trimmed);
    if (localPath == null) return null;
    return ResizeImage(FileImage(File(localPath)), width: 240, height: 240);
  }

  static String? _localPathFor(String value) {
    if (value.startsWith('file://')) {
      try {
        return Uri.parse(value).toFilePath();
      } catch (_) {
        return null;
      }
    }
    if (value.startsWith('/')) return value;
    return null;
  }

  Widget _fallbackGradient(ColorScheme scheme) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary.withValues(alpha: 0.28),
              Colors.black,
              scheme.tertiary.withValues(alpha: 0.22),
            ],
          ),
        ),
        child: const SizedBox.expand(),
      );

  Widget _blurredArtworkLayer({
    required String keyId,
    required String url,
    required double opacity,
    required double slideDx,
    required double kenBurnsScale,
    required ColorScheme scheme,
  }) {
    final alpha = opacity.clamp(0.0, 1.0);
    if (alpha <= 0.005) return const SizedBox.shrink();
    final provider = _providerFor(url);
    final art = provider == null
        ? _fallbackGradient(scheme)
        : ImageFiltered(
            imageFilter: ui.ImageFilter.blur(
              sigmaX: _blurSigma,
              sigmaY: _blurSigma,
            ),
            child: Image(
              image: provider,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              gaplessPlayback: true,
              filterQuality: FilterQuality.low,
              errorBuilder: (_, __, ___) => _fallbackGradient(scheme),
            ),
          );
    final transformed = Transform.translate(
      offset: Offset(slideDx, 0),
      child: Transform.scale(
        scale: kenBurnsScale,
        child: art,
      ),
    );
    return KeyedSubtree(
      key: ValueKey('np-rw-bg-$keyId-$url'),
      child: alpha >= 0.999
          ? transformed
          : Opacity(opacity: alpha, child: transformed),
    );
  }

  @override
  Widget build(BuildContext context) {
    final outerOpacity = widget.opacity.clamp(0.0, 1.0);
    if (outerOpacity <= 0.005) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final topAlpha = widget.darken ? 0.56 : 0.45;
    final bottomAlpha = widget.darken ? 0.86 : 0.80;

    final body = ClipRect(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _merged,
          builder: (context, _) {
            final t = _disableAnimations ? 0.0 : _ambientCtrl.value * 2 * math.pi;
            final kenBurnsScale = 1.18 + 0.06 * math.sin(t);
            final p = _disableAnimations ? 1.0 : _switchEase.value.clamp(0.0, 1.0);
            final outgoing = _outgoingUrl;
            final transitioning = outgoing != null && p < 0.999;

            return ColoredBox(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (transitioning)
                    _blurredArtworkLayer(
                      keyId: 'out',
                      url: outgoing,
                      opacity: 1.0 - p,
                      slideDx: -_activeDirection * _slidePx * p,
                      kenBurnsScale: kenBurnsScale,
                      scheme: scheme,
                    ),
                  _blurredArtworkLayer(
                    keyId: 'in',
                    url: _activeUrl,
                    opacity: transitioning ? p : 1.0,
                    slideDx:
                        transitioning ? _activeDirection * _slidePx * (1.0 - p) : 0.0,
                    kenBurnsScale: kenBurnsScale,
                    scheme: scheme,
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: topAlpha),
                          Colors.black.withValues(alpha: bottomAlpha),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );

    if (outerOpacity >= 0.999) return body;
    return Opacity(opacity: outerOpacity, child: body);
  }
}
