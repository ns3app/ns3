import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/artwork_cache.dart';

/// Hero tag shared by the mini player thumbnail and the Now Playing artwork.
const String ns3ArtworkHeroTag = 'ns3-now-playing-art';

/// Smooth border-radius + shadow morph between MiniPlayer thumbnail and
/// full-screen Now Playing artwork.
Widget artworkHeroFlightShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection flightDirection,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final toHero = toHeroContext.widget as Hero;
  final radiusTween = flightDirection == HeroFlightDirection.push
      ? Tween<double>(begin: 11, end: 28)
      : Tween<double>(begin: 28, end: 11);
  return AnimatedBuilder(
    animation: animation,
    builder: (context, child) {
      final t = Curves.easeOutCubic.transform(animation.value);
      final r = radiusTween.transform(t);
      return Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(r),
        clipBehavior: Clip.antiAlias,
        elevation: 6 + 10 * t,
        shadowColor: Colors.black.withValues(alpha: 0.35),
        child: child,
      );
    },
    child: toHero.child,
  );
}

/// Quantized decode size for thumbnails so the same artwork is not decoded
/// multiple times at slightly different sizes.
int coverCacheExtent(double logicalSize, double devicePixelRatio) {
  final pixels = (logicalSize * devicePixelRatio).ceil();
  if (pixels <= 160) return 160;
  if (pixels <= 320) return 320;
  return 512;
}

String? _localCoverPath(String url) {
  final value = url.trim();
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

/// Smooth border-radius + instant preview flight shuttle for album/playlist
/// artwork Hero transitions (both push and predictive-back pop).
Widget collectionCoverFlightShuttle({
  required BuildContext flightContext,
  required Animation<double> animation,
  required HeroFlightDirection flightDirection,
  required BuildContext fromHeroContext,
  required BuildContext toHeroContext,
  required double cardRadius,
  required double headerRadius,
}) {
  final push = flightDirection == HeroFlightDirection.push;
  final cardChild =
      ((push ? fromHeroContext : toHeroContext).widget as Hero).child;
  final headerChild =
      ((push ? toHeroContext : fromHeroContext).widget as Hero).child;
  final radiusAnim = BorderRadiusTween(
    begin: BorderRadius.circular(cardRadius),
    end: BorderRadius.circular(headerRadius),
  ).chain(CurveTween(curve: Curves.easeInOutCubic));
  final content = push
      ? Stack(
          fit: StackFit.expand,
          children: [
            cardChild,
            AnimatedBuilder(
              animation: animation,
              child: headerChild,
              builder: (context, child) => Opacity(
                opacity: const Interval(
                  0.15,
                  0.75,
                  curve: Curves.easeOut,
                ).transform(animation.value),
                child: child,
              ),
            ),
          ],
        )
      : headerChild;
  return AnimatedBuilder(
    animation: animation,
    child: content,
    builder: (context, child) => ClipRRect(
      borderRadius: radiusAnim.evaluate(animation) ?? BorderRadius.zero,
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );
}

/// Cover artwork wrapped for seamless Hero flight across push and predictive
/// back swipes: rounding and drop shadow stay outside the [Hero] so corners
/// interpolate cleanly with zero double-clipping or shadow ghosting.
class HeroCoverArt extends StatelessWidget {
  final String? heroTag;
  final double heroCardRadius;
  final double heroHeaderRadius;
  final bool isHeader;
  final String url;
  final double size;
  final IconData fallback;
  final double radius;
  final bool elevated;

  const HeroCoverArt({
    super.key,
    required this.url,
    this.heroTag,
    this.heroCardRadius = 12,
    this.heroHeaderRadius = 28,
    this.isHeader = false,
    this.size = 48,
    this.fallback = Icons.music_note_rounded,
    this.radius = 8,
    this.elevated = false,
  });

  @override
  Widget build(BuildContext context) {
    final tag = heroTag;
    if (tag == null || tag.isEmpty) {
      return CoverArt(
        url: url,
        size: size,
        fallback: fallback,
        radius: radius,
        elevated: elevated,
      );
    }

    final hero = Hero(
      tag: tag,
      // Predictive back on Android shrinks and slides the leaving route as a
      // rounded card; running a separate unscaled Overlay Hero flight during
      // that gesture causes the artwork to poke out or duplicate. Tap pushes
      // and back-button pops still run the full Hero flight cleanly.
      transitionOnUserGestures: false,
      flightShuttleBuilder: isHeader
          ? (flightContext, animation, direction, fromCtx, toCtx) =>
              collectionCoverFlightShuttle(
                flightContext: flightContext,
                animation: animation,
                flightDirection: direction,
                fromHeroContext: fromCtx,
                toHeroContext: toCtx,
                cardRadius: heroCardRadius,
                headerRadius: heroHeaderRadius,
              )
          : null,
      child: SizedBox.square(
        dimension: size,
        child: CoverArt(
          url: url,
          size: size,
          fallback: fallback,
          radius: 0,
        ),
      ),
    );

    final clipped = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      child: hero,
    );

    if (!elevated) return clipped;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.24),
            blurRadius: 16,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: clipped,
    );
  }
}

/// Network cover image with a graceful placeholder and fast cached decoding.
class CoverArt extends StatelessWidget {
  final String url;
  final double size;
  final IconData fallback;
  final double radius;
  final bool elevated;

  const CoverArt({
    super.key,
    required this.url,
    this.size = 48,
    this.fallback = Icons.music_note_rounded,
    this.radius = 8,
    this.elevated = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      width: size,
      height: size,
      color: scheme.surfaceContainerHighest,
      child: Icon(fallback, size: size * 0.45, color: scheme.onSurfaceVariant),
    );
    final cacheExtent = coverCacheExtent(
      size,
      MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0,
    );

    final localPath = _localCoverPath(url);
    Widget imageWidget;
    if (url.isEmpty) {
      imageWidget = placeholder;
    } else if (localPath != null) {
      imageWidget = Image.file(
        File(localPath),
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: cacheExtent,
        cacheHeight: cacheExtent,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => placeholder,
      );
    } else {
      imageWidget = Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: cacheExtent,
        cacheHeight: cacheExtent,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => placeholder,
        frameBuilder: (context, child, frame, wasSync) {
          if (wasSync) return child;
          return Stack(
            fit: StackFit.passthrough,
            children: [
              placeholder,
              AnimatedOpacity(
                opacity: frame == null ? 0.0 : 1.0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                child: child,
              ),
            ],
          );
        },
      );
    }
    final image = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: imageWidget,
    );

    if (!elevated) return image;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.24),
            blurRadius: 16,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: image,
    );
  }
}

/// Large square artwork that paints the fast thumbnail immediately on frame 0
/// and smoothly crossfades into crisp 1080p art (plus smooth track transitions).
class ArtworkView extends StatefulWidget {
  final String url;

  const ArtworkView({super.key, required this.url});

  @override
  State<ArtworkView> createState() => _ArtworkViewState();
}

class _ArtworkViewState extends State<ArtworkView> {
  @override
  void initState() {
    super.initState();
    ArtworkCache.instance.pin(widget.url);
  }

  @override
  void didUpdateWidget(ArtworkView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url) {
      ArtworkCache.instance.pin(widget.url);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final side = math.min(constraints.maxWidth, constraints.maxHeight);
        if (side <= 0) return const SizedBox.shrink();
        final fullUrl = originalArtworkUrl(widget.url);
        final thumbUrl = thumbnailArtworkUrl(widget.url);
        final localPath = _localCoverPath(widget.url);
        final placeholderIcon = Icon(
          Icons.music_note_rounded,
          size: side * 0.3,
          color: scheme.onSurfaceVariant,
        );

        return Center(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 280),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeIn,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(animation),
                child: child,
              ),
            ),
            child: Container(
              key: ValueKey(widget.url),
              width: side,
              height: side,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(28),
                color: scheme.surfaceContainerHighest,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.36),
                    blurRadius: 34,
                    offset: const Offset(0, 16),
                  ),
                ],
              ),
              child: widget.url.isEmpty
                  ? placeholderIcon
                  : localPath != null
                      ? Image.file(
                          File(localPath),
                          fit: BoxFit.cover,
                          cacheWidth: 1080,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => Center(
                            child: placeholderIcon,
                          ),
                        )
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            // Fast thumbnail preview (already cached from list row).
                            Image.network(
                              thumbUrl,
                              fit: BoxFit.cover,
                              cacheWidth: 240,
                              cacheHeight: 240,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) => Center(
                                child: placeholderIcon,
                              ),
                            ),
                            // Crisp 1080p image fades in smoothly over the thumbnail.
                            Image.network(
                              fullUrl,
                              fit: BoxFit.cover,
                              cacheWidth: 1080,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) =>
                                  const SizedBox.shrink(),
                              frameBuilder: (context, child, frame, wasSync) {
                                if (wasSync) return child;
                                return AnimatedOpacity(
                                  opacity: frame == null ? 0 : 1,
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOut,
                                  child: child,
                                );
                              },
                            ),
                          ],
                        ),
            ),
          ),
        );
      },
    );
  }
}

/// Blurred, tinted ambient backdrop that crossfades smoothly between tracks.
class ArtworkBackdrop extends StatelessWidget {
  final String url;
  final double blur;

  const ArtworkBackdrop({super.key, required this.url, this.blur = 48});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer.withValues(alpha: 0.6),
            scheme.surface,
            scheme.tertiaryContainer.withValues(alpha: 0.4),
          ],
        ),
      ),
    );

    final localPath = _localCoverPath(url);
    return Stack(
      fit: StackFit.expand,
      children: [
        fallback,
        if (url.isNotEmpty)
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 450),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            child: Transform.scale(
              key: ValueKey('bg-$url'),
              scale: 1.18,
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: blur,
                  sigmaY: blur,
                  tileMode: ui.TileMode.clamp,
                ),
                child: localPath != null
                    ? Image.file(
                        File(localPath),
                        fit: BoxFit.cover,
                        width: double.infinity,
                        height: double.infinity,
                        cacheWidth: 160,
                        cacheHeight: 160,
                        gaplessPlayback: true,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      )
                    : Image.network(
                        thumbnailArtworkUrl(url),
                        fit: BoxFit.cover,
                        width: double.infinity,
                        height: double.infinity,
                        cacheWidth: 160,
                        cacheHeight: 160,
                        gaplessPlayback: true,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      ),
              ),
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                scheme.surface.withValues(alpha: 0.30),
                scheme.surface.withValues(alpha: 0.64),
                scheme.surface.withValues(alpha: 0.96),
              ],
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
        ),
      ],
    );
  }
}
