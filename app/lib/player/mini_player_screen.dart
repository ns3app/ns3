import 'package:flutter/material.dart';

import '../models.dart';
import '../widgets/glow_button.dart';
import 'player_sheet_controller.dart';

/// Floating pill Mini Player (`68dp` height, `50x50dp` empty artwork slot)
/// hosted persistently inside [PlayerMorphHost].
///
/// Fades content out rapidly (`t` in `[0.0, 0.16]`) and disables pointer hit
/// tests past `t = 0.16` so it never collides with the growing artwork or
/// Now Playing controls.
class MiniPlayerScreen extends StatelessWidget {
  final Animation<double> progress;
  final GlobalKey artworkSlotKey;
  final VoidCallback onExpand;
  final VoidCallback? onSkipNext;
  final VoidCallback? onSkipPrevious;
  final Track track;
  final bool playing;
  final bool loading;
  final String? error;
  final VoidCallback onTogglePlay;
  final VoidCallback onRetry;
  final double miniHeight;
  final double bottomSafeArea;
  final ValueNotifier<double>? horizontalOffset;

  const MiniPlayerScreen({
    super.key,
    required this.progress,
    required this.artworkSlotKey,
    required this.onExpand,
    this.onSkipNext,
    this.onSkipPrevious,
    required this.track,
    required this.playing,
    required this.loading,
    required this.error,
    required this.onTogglePlay,
    required this.onRetry,
    this.miniHeight = 68.0,
    this.bottomSafeArea = 0.0,
    this.horizontalOffset,
  });

  static const double artworkSize = 50.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final staticContent = Padding(
      padding: EdgeInsets.only(bottom: bottomSafeArea),
      child: SizedBox(
        height: miniHeight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(9, 9, 6, 9),
          child: Row(
            children: [
              // Empty target slot for the shared floating artwork at t == 0.0.
              SizedBox(
                key: artworkSlotKey,
                width: artworkSize,
                height: artworkSize,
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
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: scheme.onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      error ??
                          (track.artists.isEmpty
                              ? 'Unknown artist'
                              : track.artists),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: error != null
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                        fontSize: 13,
                        height: 1.15,
                      ),
                    ),
                  ],
                ),
              ),
              if (loading)
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.3,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                )
              else if (error != null)
                GlowIconButton(
                  tooltip: 'Retry',
                  glowColor: scheme.error,
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 22,
                    color: scheme.error,
                  ),
                  onPressed: onRetry,
                )
              else
                GlowIconButton(
                  tooltip: playing ? 'Pause' : 'Play',
                  glowColor: scheme.primary,
                  icon: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 28,
                    color: scheme.onSurface,
                  ),
                  onPressed: onTogglePlay,
                ),
            ],
          ),
        ),
      ),
    );

    final offsetNotifier = horizontalOffset;
    final interactiveContent = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onExpand,
      onHorizontalDragUpdate: (details) {
        if (offsetNotifier == null) return;
        offsetNotifier.value =
            (offsetNotifier.value + details.delta.dx).clamp(-48.0, 48.0);
      },
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0.0;
        final dx = offsetNotifier?.value ?? 0.0;
        if (velocity < -400 || dx < -34) {
          onSkipNext?.call();
        } else if (velocity > 400 || dx > 34) {
          onSkipPrevious?.call();
        }
        if (offsetNotifier != null) offsetNotifier.value = 0.0;
      },
      onHorizontalDragCancel: () {
        if (offsetNotifier != null) offsetNotifier.value = 0.0;
      },
      child: offsetNotifier == null
          ? staticContent
          : ValueListenableBuilder<double>(
              valueListenable: offsetNotifier,
              child: staticContent,
              builder: (context, dx, child) => dx == 0.0
                  ? child!
                  : Transform.translate(offset: Offset(dx, 0), child: child),
            ),
    );

    return AnimatedBuilder(
      animation: progress,
      child: interactiveContent,
      builder: (context, child) {
        final t = progress.value;
        final opacity = 1.0 - PlayerSheetController.intervalOf(t, 0.0, 0.16);
        return IgnorePointer(
          ignoring: t > 0.16,
          child: opacity >= 0.999
              ? child
              : Opacity(opacity: opacity, child: child),
        );
      },
    );
  }
}
