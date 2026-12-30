import 'package:flutter/material.dart';

import 'common.dart';
import 'app_page_sheet.dart';

/// Shared UI primitives for Settings and Search tabs.
/// Rounded tonal search pill.
class RoundedSearchField extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final String clearTooltip;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback onClear;
  final bool autofocus;

  const RoundedSearchField({
    super.key,
    required this.controller,
    this.focusNode,
    required this.hintText,
    this.clearTooltip = 'Clear',
    this.onChanged,
    this.onSubmitted,
    required this.onClear,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(28);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          autofocus: autofocus,
          textInputAction: TextInputAction.search,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontSize: 16),
          decoration: InputDecoration(
            hintText: hintText,
            hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontSize: 16,
                  color: scheme.onSurfaceVariant,
                ),
            isDense: false,
            filled: true,
            fillColor: scheme.surfaceContainerHigh,
            prefixIconConstraints: const BoxConstraints.tightFor(
              width: 48,
              height: 56,
            ),
            suffixIconConstraints: const BoxConstraints.tightFor(
              width: 48,
              height: 56,
            ),
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 22,
              color: scheme.onSurfaceVariant,
            ),
            suffixIcon: value.text.isEmpty
                ? null
                : IconButton(
                    tooltip: clearTooltip,
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.cancel_rounded,
                      size: 21,
                      color: scheme.onSurfaceVariant,
                    ),
                    onPressed: () {
                      controller.clear();
                      onClear();
                    },
                  ),
            border: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide.none,
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 16,
            ),
          ),
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          onTapOutside: (_) =>
              (focusNode ?? FocusManager.instance.primaryFocus)?.unfocus(),
        ),
      ),
    );
  }
}

bool _isAmoledScheme(ColorScheme scheme) =>
    scheme.brightness == Brightness.dark &&
    scheme.surface.toARGB32() == 0xFF000000;

/// Neutral tonal card fill matching the connected Settings hub design.
Color connectedSurfaceColor(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  // On AMOLED pure black, alpha-blending 8% white over #000000 yields #141414,
  // which sits inside the OLED black-smearing zone where scrolling card bars
  // and bright text appear to separate. Use a faster dark charcoal fill instead.
  if (_isAmoledScheme(scheme)) {
    return const Color(0xFF1F1F23);
  }
  final overlay = scheme.brightness == Brightness.dark
      ? Colors.white.withValues(alpha: 0.08)
      : Colors.black.withValues(alpha: 0.04);
  return Color.alphaBlend(overlay, scheme.surface);
}

/// Corner radii for one row inside a connected surface group (`20dp` outer
/// corners, `4dp` inner corners separated by `2dp` gaps).
BorderRadius connectedRowRadius({required bool first, required bool last}) {
  const outer = Radius.circular(20);
  const inner = Radius.circular(4);
  return BorderRadius.vertical(
    top: first ? outer : inner,
    bottom: last ? outer : inner,
  );
}

/// Connected surface group where every row sits on its own rounded card
/// separated by a `2dp` gap (outer radius `20dp`, inner radius `4dp`).
///
/// Uses plain [DecoratedBox] surfaces instead of clipped `Material` shapes so
/// each card background and its text/icons always paint together in one pass
/// without extra `PhysicalShape` / `ClipPath` layers during scrolling.
class ConnectedSettingsGroup extends StatelessWidget {
  final List<Widget> children;

  const ConnectedSettingsGroup({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = connectedSurfaceColor(context);
    final last = children.length - 1;
    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: 2),
          DecoratedBox(
            decoration: BoxDecoration(
              color: bg,
              borderRadius: connectedRowRadius(
                first: i == 0,
                last: i == last,
              ),
            ),
            child: children[i],
          ),
        ],
      ],
    );
    // Keep the 2dp inner gaps slightly lit on AMOLED pure black so stacked
    // cards do not trigger #000000 <-> dark-gray OLED black smearing on scroll.
    if (_isAmoledScheme(scheme) && children.length > 1) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFF0F0F12),
          borderRadius: BorderRadius.circular(20),
        ),
        child: column,
      );
    }
    return column;
  }
}

/// Clean row matching the connected Settings hub style: `24dp` monochrome icon,
/// crisp title + optional 1–2 line subtitle, and trailing chevron.
class ConnectedSettingsTile extends StatelessWidget {
  final IconData? icon;
  final Color? iconColor;
  final Widget? leading;
  final String title;
  final TextStyle? titleStyle;
  final String? subtitle;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  const ConnectedSettingsTile({
    super.key,
    this.icon,
    this.iconColor,
    this.leading,
    required this.title,
    this.titleStyle,
    this.subtitle,
    this.trailing,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final endWidget = trailing ??
        (onTap != null
            ? Icon(
                Icons.chevron_right_rounded,
                size: 22,
                color: scheme.onSurfaceVariant,
              )
            : null);

    return Semantics(
      button: onTap != null,
      enabled: onTap != null,
      child: MouseRegion(
        cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            padding: padding,
            child: Row(
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: 16),
                ] else if (icon != null) ...[
                  Icon(
                    icon,
                    size: 24,
                    color: iconColor ?? scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 16),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle ??
                            theme.textTheme.bodyLarge?.copyWith(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w500,
                              color: scheme.onSurface,
                            ),
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 13.5,
                            color: scheme.onSurfaceVariant,
                            height: 1.28,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (endWidget != null) ...[
                  const SizedBox(width: 12),
                  endWidget,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 28dp rounded neutral grouped card.
class GroupedCard extends StatelessWidget {
  final List<Widget> children;

  const GroupedCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      borderRadius: BorderRadius.circular(28),
      clipBehavior: Clip.none,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

/// Hairline divider inside a [GroupedCard].
class GroupedRowDivider extends StatelessWidget {
  final double indent;

  const GroupedRowDivider({super.key, this.indent = 56});

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 0.6,
      indent: indent,
      endIndent: 16,
      color: Theme.of(context)
          .colorScheme
          .outlineVariant
          .withValues(alpha: 0.35),
    );
  }
}

/// Clean phone-style row: plain colored icon, crisp title, optional
/// subtitle, trailing chevron (or custom widget).
class GroupedSettingsTile extends StatelessWidget {
  final IconData? icon;
  final Color? iconColor;
  final String title;
  final Color? titleColor;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool showChevron;

  const GroupedSettingsTile({
    super.key,
    this.icon,
    this.iconColor,
    required this.title,
    this.titleColor,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.showChevron = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final enabled = onTap != null;
    final endWidget = trailing ??
        (showChevron && enabled
            ? Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
              )
            : null);

    return Opacity(
      opacity: enabled || trailing != null ? 1.0 : 0.48,
      child: Semantics(
        button: enabled,
        enabled: enabled,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 54),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    if (icon != null) ...[
                      Icon(
                        icon,
                        size: 23,
                        color: iconColor ?? scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 14),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: titleColor ?? scheme.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (subtitle != null && subtitle!.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              subtitle!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                height: 1.25,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (endWidget != null) ...[
                      const SizedBox(width: 10),
                      endWidget,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Borderless tinted capsule filter chip.
class TonalFilterPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  const TonalFilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final unselectedFill = scheme.onSurface.withValues(
      alpha: dark ? 0.08 : 0.055,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected
            ? scheme.primary.withValues(alpha: dark ? 0.18 : 0.14)
            : unselectedFill,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Semantics(
        button: true,
        selected: selected,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(
                      icon,
                      size: 16,
                      color: selected ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    label,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: selected ? scheme.primary : scheme.onSurface,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                          fontSize: 13.5,
                        ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Settings sub-page scaffold using [BigHeader] +
/// [BigHeaderBackButton] and 20dp content padding.
class SubPageScaffold extends StatefulWidget {
  final String title;
  final List<Widget> children;
  final Widget? trailing;

  const SubPageScaffold({
    super.key,
    required this.title,
    required this.children,
    this.trailing,
  });

  @override
  State<SubPageScaffold> createState() => _SubPageScaffoldState();
}

class _SubPageScaffoldState extends State<SubPageScaffold>
    with CollapsingHeaderScroll {
  @override
  Widget build(BuildContext context) {
    final inSheet = AppPageSheetScope.maybeOf(context) != null;
    if (inSheet) {
      return Scaffold(
        body: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          slivers: [
            AppSheetHeader(
              title: widget.title,
              isSubPage: true,
              trailing: widget.trailing,
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                6,
                16,
                MediaQuery.paddingOf(context).bottom + 36,
              ),
              sliver: SliverList.list(
                addRepaintBoundaries: false,
                children: widget.children,
              ),
            ),
          ],
        ),
      );
    }
    final topPad = MediaQuery.viewPaddingOf(context).top;
    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: onHeaderScroll,
        child: Stack(
          children: [
            Positioned.fill(
              child: ListView(
                addRepaintBoundaries: false,
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                padding: EdgeInsets.fromLTRB(
                  16,
                  topPad + 128,
                  16,
                  MediaQuery.paddingOf(context).bottom + 36,
                ),
                children: widget.children,
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: BigHeader(
                title: widget.title,
                progress: headerProgress,
                leading: const BigHeaderBackButton(),
                trailing: widget.trailing,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact section caption for Settings sub-pages.
class SectionCaption extends StatelessWidget {
  final String title;

  const SectionCaption(this.title, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 18, 14, 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
      ),
    );
  }
}
