import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/library_store.dart';
import '../services/lyrics_service.dart';
import '../widgets/common.dart';

/// Settings screen to reorder, enable/disable, and reset lyrics provider
/// fallback priority (format fallback: `TTML -> ELRC -> LRC -> Plain`).
class LyricsProviderPriorityScreen extends StatefulWidget {
  const LyricsProviderPriorityScreen({super.key});

  @override
  State<LyricsProviderPriorityScreen> createState() =>
      _LyricsProviderPriorityScreenState();
}

class _LyricsProviderPriorityScreenState
    extends State<LyricsProviderPriorityScreen> with CollapsingHeaderScroll {
  late List<String> _enabled =
      List<String>.of(LibraryStore.instance.lyricsProviders);
  late bool _preferBestFormat = LibraryStore.instance.lyricsPreferBestFormat;

  List<String> get _disabled {
    final enabledSet = _enabled.toSet();
    return [
      for (final p in LyricsService.allBuiltInProviders)
        if (!enabledSet.contains(p.id)) p.id,
    ];
  }

  Future<void> _saveOrder() async {
    await LibraryStore.instance.setLyricsProviders(_enabled);
  }

  Future<void> _onReorder(int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) newIndex -= 1;
    if (oldIndex == newIndex) return;
    setState(() {
      final id = _enabled.removeAt(oldIndex);
      _enabled.insert(newIndex, id);
    });
    await _saveOrder();
  }

  Future<void> _toggleProvider(String id, bool enable) async {
    if (enable) {
      if (_enabled.contains(id)) return;
      setState(() => _enabled.add(id));
      await _saveOrder();
      return;
    }
    if (_enabled.length <= 1) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Keep at least one provider enabled.')),
      );
      return;
    }
    setState(() => _enabled.remove(id));
    await _saveOrder();
  }

  Future<void> _resetDefaults() async {
    setState(() {
      _enabled = List<String>.of(LyricsService.defaultProviderIds);
      _preferBestFormat = true;
    });
    await LibraryStore.instance.resetLyricsSettings();
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('Lyrics priority reset to default.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final padding = MediaQuery.viewPaddingOf(context);
    final bottomClearance =
        math.max(padding.top + 56.0, padding.bottom + 56.0) + 32.0;
    final disabled = _disabled;

    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: onHeaderScroll,
        child: Stack(
          children: [
            Positioned.fill(
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(16, padding.top + 124, 16, 12),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Format fallback card.
                          Card(
                            margin: EdgeInsets.zero,
                            elevation: 0,
                            color: scheme.surfaceContainerHigh,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.layers_rounded,
                                        size: 20,
                                        color: scheme.primary,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        'Format fallback',
                                        style:
                                            theme.textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      for (var i = 0; i < 4; i++) ...[
                                        if (i > 0)
                                          Icon(
                                            Icons.arrow_forward_rounded,
                                            size: 14,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 5,
                                          ),
                                          decoration: ShapeDecoration(
                                            color: i == 0
                                                ? scheme.primary
                                                : scheme.surfaceContainerHighest,
                                            shape: const StadiumBorder(),
                                          ),
                                          child: Text(
                                            const [
                                              'TTML',
                                              'ELRC',
                                              'LRC',
                                              'Plain',
                                            ][i],
                                            style: theme.textTheme.labelMedium
                                                ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                              color: i == 0
                                                  ? scheme.onPrimary
                                                  : scheme.onSurface,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Prefer highest format over earlier provider',
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                      Switch(
                                        value: _preferBestFormat,
                                        onChanged: (value) async {
                                          setState(
                                            () => _preferBestFormat = value,
                                          );
                                          await LibraryStore.instance
                                              .setLyricsPreferBestFormat(value);
                                        },
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              'Active priority (drag to reorder)',
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverReorderableList(
                      itemCount: _enabled.length,
                      onReorder: _onReorder,
                      proxyDecorator: (child, index, animation) {
                        return Material(
                          elevation: 6,
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(18),
                          child: child,
                        );
                      },
                      itemBuilder: (context, index) {
                        final id = _enabled[index];
                        final option = LyricsService.providerOptionById(id);
                        if (option == null) {
                          return SizedBox.shrink(key: ValueKey('missing-$id'));
                        }
                        return Padding(
                          key: ValueKey('enabled-$id'),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Material(
                            color: scheme.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(18),
                            clipBehavior: Clip.antiAlias,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                              child: Row(
                                children: [
                                  ReorderableDragStartListener(
                                    index: index,
                                    child: Padding(
                                      padding: const EdgeInsets.all(6),
                                      child: Icon(
                                        Icons.drag_handle_rounded,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Container(
                                    width: 28,
                                    height: 28,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: index == 0
                                          ? scheme.primary
                                          : scheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '${index + 1}',
                                      style:
                                          theme.textTheme.labelMedium?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        color: index == 0
                                            ? scheme.onPrimary
                                            : scheme.onSurface,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          option.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        Text(
                                          option.subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    value: true,
                                    onChanged: (v) => _toggleProvider(id, v),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  if (disabled.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: Text(
                                'More providers',
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            for (final id in disabled)
                              Builder(
                                builder: (context) {
                                  final option =
                                      LyricsService.providerOptionById(id);
                                  if (option == null) {
                                    return const SizedBox.shrink();
                                  }
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: Material(
                                      color: scheme.surfaceContainer,
                                      borderRadius: BorderRadius.circular(18),
                                      clipBehavior: Clip.antiAlias,
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          10,
                                          8,
                                          10,
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    option.label,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: theme
                                                        .textTheme.titleSmall
                                                        ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: scheme
                                                          .onSurfaceVariant,
                                                    ),
                                                  ),
                                                  Text(
                                                    option.subtitle,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: theme
                                                        .textTheme.bodySmall
                                                        ?.copyWith(
                                                      color: scheme
                                                          .onSurfaceVariant
                                                          .withValues(
                                                        alpha: 0.78,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Switch(
                                              value: false,
                                              onChanged: (v) =>
                                                  _toggleProvider(id, v),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(16, 16, 16, bottomClearance),
                    sliver: SliverToBoxAdapter(
                      child: FilledButton.tonalIcon(
                        onPressed: _resetDefaults,
                        icon: const Icon(Icons.restore_rounded),
                        label: const Text('Reset to default priority'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: BigHeader(
                title: 'Lyrics priority',
                progress: headerProgress,
                leading: const BigHeaderBackButton(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
