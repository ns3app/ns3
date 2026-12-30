import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'glow_button.dart';

/// ns3 brand mark using the official logo asset.
///
/// By default this renders the logo on its green tile. With
/// [transparent] set, no tile/background is drawn: the transparent
/// artwork is used instead, picking the dark-letter variant in light
/// theme (so the white `ns` stays visible) and the white-letter
/// variant in dark theme.
class Ns3Logo extends StatelessWidget {
  final double size;
  final bool transparent;

  const Ns3Logo({super.key, this.size = 48, this.transparent = false});

  @override
  Widget build(BuildContext context) {
    if (transparent) {
      final isLight = Theme.of(context).brightness == Brightness.light;
      return Image.asset(
        isLight
            ? 'assets/images/logo-transparent-dark.png'
            : 'assets/images/logo-transparent.png',
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
      );
    }
    final radius = size * 0.24;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: const Color(0xFF1E4E4F),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1E4E4F).withValues(alpha: 0.38),
            blurRadius: size * 0.32,
            offset: Offset(0, size * 0.10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        'assets/images/logo.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
      ),
    );
  }
}

/// Collapsing tab header: 120dp expanded bar with a left-aligned 28dp bold
/// title that shrinks continuously to a 56dp bar / 20dp title as the first
/// 64dp of content is scrolled, and returns as you scroll back to the top.
class BigHeader extends StatelessWidget {
  final String title;
  final Widget? leading;
  final Widget? trailing;
  final double? collapsedTrailingReserve;

  /// 0 = fully expanded (120dp / 28dp title), 1 = collapsed (56dp / 20dp).
  final ValueListenable<double> progress;

  const BigHeader({
    super.key,
    required this.title,
    required this.progress,
    this.leading,
    this.trailing,
    this.collapsedTrailingReserve,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final top = MediaQuery.viewPaddingOf(context).top;
    return ValueListenableBuilder<double>(
      valueListenable: progress,
      builder: (context, t, _) {
        // One continuous frosted panel across the status bar and header:
        // content scrolls behind both with no seam in between.
        final height = top + 120 - 64 * t;
        final fontSize = 28 - 8 * t;
        // Expanded: solid screen color (no frost), matching content below.
        // Collapsed: subtle frosted tint matching the bottom nav.
        final tint =
            Color.lerp(scheme.surface, scheme.surfaceContainerHigh, t)!;
        final alpha = 1.0 - 0.45 * t;
        final titleStyle = theme.textTheme.headlineMedium?.copyWith(
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.7 + 0.4 * t,
          color: scheme.onSurface,
        );
        final titleWidget = Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textScaler: MediaQuery.textScalerOf(
            context,
          ).clamp(maxScaleFactor: 1.25),
          style: titleStyle,
        );

        Widget content;
        if (leading == null) {
          content = Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 16, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: titleWidget),
                if (trailing != null) ...[
                  const SizedBox(width: 12),
                  trailing!,
                ],
              ],
            ),
          );
        } else {
          final trailingReserve =
              collapsedTrailingReserve ?? (trailing == null ? 0.0 : 52.0);
          content = Padding(
            padding: EdgeInsets.only(top: top),
            child: Stack(
              children: [
                Positioned(
                  left: 4,
                  right: 6,
                  top: 0,
                  height: 56,
                  child: Row(
                    children: [
                      leading!,
                      const Spacer(),
                      if (trailing != null) trailing!,
                    ],
                  ),
                ),
                Positioned(
                  left: ui.lerpDouble(24.0, 56.0, t)!,
                  right: ui.lerpDouble(16.0, 16.0 + trailingReserve, t)!,
                  bottom: 16,
                  child: titleWidget,
                ),
              ],
            ),
          );
        }

        final panel = ColoredBox(
          color: tint.withValues(alpha: alpha),
          child: content,
        );
        return SizedBox(
          height: height,
          child: t <= 0.004
              ? panel
              : ClipRect(
                  child: BackdropFilter.grouped(
                    filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                    child: panel,
                  ),
                ),
        );
      },
    );
  }
}

/// Borderless glowing back button for sub-screens using [BigHeader].
class BigHeaderBackButton extends StatelessWidget {
  final VoidCallback? onPressed;

  const BigHeaderBackButton({super.key, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return GlowIconButton(
      tooltip: 'Back',
      icon: const Icon(Icons.arrow_back_rounded),
      onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
    );
  }
}

/// Scroll-linked header collapse: follows scroll offset from
/// the top (0 → 64px maps to expanded → collapsed), no direction snapping.
mixin CollapsingHeaderScroll<T extends StatefulWidget> on State<T> {
  final ValueNotifier<double> headerProgress = ValueNotifier(0);

  @override
  void dispose() {
    headerProgress.dispose();
    super.dispose();
  }

  bool onHeaderScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final next = (notification.metrics.pixels / 64).clamp(0.0, 1.0);
    if ((next - headerProgress.value).abs() > 0.004) {
      headerProgress.value = next;
    }
    return false;
  }

  void resetHeader() {
    headerProgress.value = 0;
  }
}

/// Section heading with an optional trailing action.
class SectionHeader extends StatelessWidget {
  final String title;
  final Widget? action;

  const SectionHeader(this.title, {super.key, this.action});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
            ),
          ),
          if (action != null) action!,
        ],
      ),
    );
  }
}

/// Compact text button used as a section header action ("See all").
class SectionLink extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;

  const SectionLink({super.key, required this.label, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return GlowTextButton(
      label: label,
      onPressed: onPressed,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    );
  }
}

/// Friendly empty state with an icon inside a tinted circle.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 40, color: scheme.primary),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    );
  }
}

/// Error state with an optional retry button.
class ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;

  const ErrorState({super.key, required this.message, this.onRetry});

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      icon: Icons.error_outline_rounded,
      title: 'Something went wrong',
      subtitle: message,
      action: onRetry == null
          ? null
          : FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
    );
  }
}
