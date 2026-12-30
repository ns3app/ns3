import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared frosted-glass visual constants matched to the bottom navigation bar
/// (`app_shell.dart`: `sigma = 18`, `alpha = 0.55`).
const double kFrostedBlurSigma = 18.0;
const double kFrostedSurfaceAlpha = 0.55;

/// Displays an iOS-style floating frosted-glass popup card instead of a
/// Material bottom drawer. Uses the exact same blur sigma and translucency as
/// the bottom navigation bar.
Future<T?> showFrostedPopup<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  double borderRadius = 24.0,
  double maxWidth = 400.0,
  double maxHeightFactor = 0.82,
  bool barrierDismissible = true,
  Color? barrierColor,
  bool isScrollControlled = true,
  bool useSafeArea = true,
  ShapeBorder? shape,
}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: barrierColor ?? Colors.black.withValues(alpha: 0.36),
    transitionDuration: const Duration(milliseconds: 230),
    pageBuilder: (dialogCtx, _, __) {
      final mq = MediaQuery.of(dialogCtx);
      final scheme = Theme.of(dialogCtx).colorScheme;
      final base = backgroundColor ?? scheme.surfaceContainerHigh;
      final tint = base.withValues(alpha: kFrostedSurfaceAlpha);
      final safeV = useSafeArea ? (mq.padding.top + mq.padding.bottom) : 0.0;
      final availH = math.max(
        180.0,
        mq.size.height - mq.viewInsets.bottom - safeV - 32.0,
      );
      final maxH = math.min(availH, mq.size.height * maxHeightFactor);
      final content = builder(dialogCtx);

      return AnimatedPadding(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
        child: SafeArea(
          top: useSafeArea,
          bottom: useSafeArea,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxWidth,
                  maxHeight: maxH,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(borderRadius),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.28),
                        blurRadius: 32,
                        offset: const Offset(0, 14),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(borderRadius),
                    child: BackdropFilter(
                      filter: ui.ImageFilter.blur(
                        sigmaX: kFrostedBlurSigma,
                        sigmaY: kFrostedBlurSigma,
                      ),
                      child: Material(
                        type: MaterialType.transparency,
                        child: ColoredBox(
                          color: tint,
                          child: content,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (_, anim, __, child) {
      final t = anim.status == AnimationStatus.reverse
          ? Curves.easeInCubic.transform(anim.value)
          : const Cubic(0.22, 1.0, 0.36, 1.0).transform(anim.value);
      return Opacity(
        opacity: t,
        child: Transform.scale(
          scale: ui.lerpDouble(0.90, 1.0, t)!,
          child: child,
        ),
      );
    },
  );
}

/// Entry descriptor for [showFrostedMenuPopup].
class FrostedMenuItem<T> {
  final T value;
  final IconData icon;
  final String label;
  final bool destructive;
  final Color? iconColor;

  const FrostedMenuItem({
    required this.value,
    required this.icon,
    required this.label,
    this.destructive = false,
    this.iconColor,
  });
}

/// Displays an anchored iOS-style frosted-glass context popup menu (for `⋮`
/// buttons and overflow actions) using the same translucency as the bottom bar.
Future<T?> showFrostedMenuPopup<T>({
  required BuildContext context,
  required BuildContext anchorContext,
  required List<FrostedMenuItem<T>> items,
  Widget? header,
  double menuWidth = 248.0,
}) async {
  if (items.isEmpty) return null;
  HapticFeedback.selectionClick();

  final box = anchorContext.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  final mq = MediaQuery.of(context);
  final screenSize = mq.size;
  final safeTop = mq.padding.top + 12.0;
  final safeBottom = screenSize.height - mq.padding.bottom - 12.0;
  const sideMargin = 14.0;

  Rect anchorRect;
  if (box != null &&
      box.attached &&
      box.hasSize &&
      overlay != null &&
      overlay.attached &&
      overlay.hasSize) {
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    anchorRect = topLeft & box.size;
  } else {
    anchorRect = Rect.fromCenter(
      center: Offset(screenSize.width / 2, screenSize.height / 2),
      width: 40,
      height: 40,
    );
  }

  final estRowH = 46.0;
  final estHeaderH = header != null ? 58.0 : 0.0;
  final maxMenuH = math.min(
    safeBottom - safeTop,
    screenSize.height * 0.68,
  );
  final estH = math.min(maxMenuH, estHeaderH + items.length * estRowH + 8.0);

  final spaceBelow = safeBottom - anchorRect.bottom - 6.0;
  final spaceAbove = anchorRect.top - safeTop - 6.0;
  final openUp = spaceBelow < estH && spaceAbove > spaceBelow;

  final effectiveW = math.max(
    1.0,
    math.min(menuWidth, screenSize.width - sideMargin * 2),
  );
  final maxLeft = math.max(sideMargin, screenSize.width - sideMargin - effectiveW);
  final alignRight = anchorRect.center.dx >= screenSize.width * 0.45;
  final left = alignRight
      ? (anchorRect.right - effectiveW).clamp(sideMargin, maxLeft)
      : anchorRect.left.clamp(sideMargin, maxLeft);

  final double? top;
  final double? bottom;
  final double availVertical;
  if (openUp) {
    top = null;
    final minBottom = mq.padding.bottom + 12.0;
    final maxBottom = math.max(minBottom, screenSize.height - safeTop - 80.0);
    bottom = (screenSize.height - anchorRect.top + 6.0)
        .clamp(minBottom, maxBottom);
    availVertical = math.max(120.0, math.min(maxMenuH, spaceAbove));
  } else {
    bottom = null;
    top = (anchorRect.bottom + 6.0)
        .clamp(safeTop, math.max(safeTop, safeBottom - 80.0));
    availVertical = math.max(120.0, math.min(maxMenuH, spaceBelow));
  }

  final scaleOrigin = Alignment(
    alignRight ? 1.0 : -1.0,
    openUp ? 1.0 : -1.0,
  );

  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.24),
    transitionDuration: const Duration(milliseconds: 210),
    pageBuilder: (dialogCtx, _, __) {
      final scheme = Theme.of(dialogCtx).colorScheme;
      final dividerColor = scheme.onSurface.withValues(alpha: 0.08);
      final tint = scheme.surfaceContainerHigh.withValues(
        alpha: kFrostedSurfaceAlpha,
      );

      return Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            bottom: bottom,
            width: effectiveW,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: availVertical),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.28),
                      blurRadius: 28,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(
                      sigmaX: kFrostedBlurSigma,
                      sigmaY: kFrostedBlurSigma,
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: ColoredBox(
                        color: tint,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (header != null) ...[
                              header,
                              Divider(height: 1, color: dividerColor),
                            ],
                            Flexible(
                              child: SingleChildScrollView(
                                physics: const BouncingScrollPhysics(),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 4),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    for (var i = 0; i < items.length; i++) ...[
                                      if (i > 0)
                                        Divider(
                                          height: 1,
                                          indent: 48,
                                          color: dividerColor,
                                        ),
                                      _FrostedMenuRow<T>(
                                        item: items[i],
                                        onTap: () => Navigator.of(dialogCtx)
                                            .pop(items[i].value),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (_, anim, __, child) {
      final t = anim.status == AnimationStatus.reverse
          ? Curves.easeInCubic.transform(anim.value)
          : const Cubic(0.22, 1.0, 0.36, 1.0).transform(anim.value);
      return Opacity(
        opacity: t,
        child: Transform.scale(
          alignment: scaleOrigin,
          scale: ui.lerpDouble(0.86, 1.0, t)!,
          child: child,
        ),
      );
    },
  );
}

class _FrostedMenuRow<T> extends StatelessWidget {
  final FrostedMenuItem<T> item;
  final VoidCallback onTap;

  const _FrostedMenuRow({
    required this.item,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = item.destructive ? scheme.error : scheme.onSurface;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Icon(
              item.icon,
              size: 20,
              color: item.iconColor ?? fg.withValues(alpha: 0.88),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
