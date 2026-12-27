import 'dart:async';

import 'package:flutter/material.dart';

import '../screens/player_screen.dart';
import '../services/player_controller.dart';
import 'cover_art.dart';
import 'glow_button.dart';

/// Compact full-width playback content shown above the bottom navigation.
/// It shares the bottom bar's frosted surface so the two are seamless.
///
/// Gestures:
/// - Tap or swipe up: morph-open full Now Playing screen
/// - Swipe left / right: next / previous track
/// - Swipe down: fade out then collapse the whole mini player and stop
class MiniPlayer extends StatefulWidget {
  const MiniPlayer({super.key});

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer>
    with SingleTickerProviderStateMixin {
  /// Total height of the mini player content row (10 + 48 + 10).
  static const double _fullHeight = 68;

  /// Drag distance needed to collapse completely.
  static const double _collapseDistance = 96;

  /// Portion of the collapse used for fading before any height shrinks.
  static const double _fadePortion = 0.45;

  double _dragDx = 0;
  late final AnimationController _collapse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  @override
  void initState() {
    super.initState();
    _collapse.addStatusListener(_onCollapseStatus);
    PlayerController.instance.addListener(_onPlayerChanged);
  }

  @override
  void dispose() {
    PlayerController.instance.removeListener(_onPlayerChanged);
    _collapse.removeStatusListener(_onCollapseStatus);
    _collapse.dispose();
    super.dispose();
  }

  void _onCollapseStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      unawaited(PlayerController.instance.stop());
    }
  }

  void _onPlayerChanged() {
    // Bring the mini player back when playback starts again after a dismissal.
    if (PlayerController.instance.playing && _collapse.value > 0.5) {
      _collapse.reverse();
    }
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (details.delta.dy > 0) {
      _collapse.value =
          (_collapse.value + details.delta.dy / _collapseDistance)
              .clamp(0.0, 1.0);
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (velocity < -300) {
      PlayerScreen.open(context);
      return;
    }
    if (velocity > 360 || _collapse.value > 0.35) {
      _collapse.forward();
    } else {
      _collapse.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: PlayerController.instance,
      builder: (context, _) {
        final controller = PlayerController.instance;
        final track = controller.current;
        if (track == null) return const SizedBox.shrink();

        final theme = Theme.of(context);
        final scheme = theme.colorScheme;

        return AnimatedBuilder(
          animation: _collapse,
          child: GestureDetector(
            onTap: () => PlayerScreen.open(context),
            onHorizontalDragUpdate: (details) {
              setState(() => _dragDx += details.delta.dx);
            },
            onHorizontalDragEnd: (details) {
              final velocity = details.primaryVelocity ?? 0;
              if (_dragDx < -60 || velocity < -350) {
                controller.next();
              } else if (_dragDx > 60 || velocity > 350) {
                controller.previous();
              }
              setState(() => _dragDx = 0);
            },
            onHorizontalDragCancel: () => setState(() => _dragDx = 0),
            onVerticalDragUpdate: _onVerticalDragUpdate,
            onVerticalDragEnd: _onVerticalDragEnd,
            onVerticalDragCancel: () => _collapse.reverse(),
            child: Transform.translate(
              offset: Offset(_dragDx.clamp(-42.0, 42.0), 0),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                child: Row(
                  children: [
                    Hero(
                      tag: ns3ArtworkHeroTag,
                      flightShuttleBuilder: artworkHeroFlightShuttle,
                      child: CoverArt(
                        url: track.images,
                        size: 48,
                        radius: 12,
                        fallback: Icons.music_note_rounded,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            track.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            controller.error ??
                                (track.artists.isEmpty
                                    ? 'Unknown artist'
                                    : track.artists),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: controller.error != null
                                  ? scheme.error
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (controller.loading)
                      const SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2.5),
                          ),
                        ),
                      )
                    else if (controller.error != null)
                      GlowIconButton(
                        tooltip: 'Retry',
                        glowColor: scheme.error,
                        icon: Icon(
                          Icons.refresh_rounded,
                          size: 24,
                          color: scheme.error,
                        ),
                        onPressed: controller.retryCurrent,
                      )
                    else
                      GlowIconButton(
                        tooltip: controller.playing ? 'Pause' : 'Play',
                        icon: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 180),
                          transitionBuilder: (child, anim) => ScaleTransition(
                            scale: anim,
                            child: child,
                          ),
                          child: Icon(
                            controller.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            key: ValueKey(controller.playing),
                            size: 28,
                          ),
                        ),
                        onPressed: controller.toggle,
                      ),
                  ],
                ),
              ),
            ),
          ),
          builder: (context, child) {
            final t = _collapse.value;
            // Fade completely before shrinking height, so content never
            // overlaps the navigation bar while collapsing.
            final opacity = 1 - (t / _fadePortion).clamp(0.0, 1.0);
            final shrink = ((t - _fadePortion) / (1 - _fadePortion))
                .clamp(0.0, 1.0);
            return ClipRect(
              child: SizedBox(
                height: _fullHeight * (1 - shrink),
                child: Opacity(opacity: opacity, child: child),
              ),
            );
          },
        );
      },
    );
  }
}
