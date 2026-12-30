import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../routes/page_transitions.dart';
import '../services/app_log.dart';
import '../services/downloads_manager.dart';
import '../services/extension_settings.dart';
import '../services/library_stats.dart';
import '../services/library_store.dart';
import '../services/local_library_service.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/glow_button.dart';
import '../widgets/playing_bars.dart';
import '../widgets/shimmer.dart';
import '../widgets/track_menu.dart';
import 'library_tools_screens.dart';

/// Home screen showing a 6-row horizontally swipeable Song mixes shelf above a
/// compact Listening stats card, with elastic bouncing scroll and pull-to-refresh.
class HomeScreen extends StatefulWidget {
  final BackendClient backend;

  const HomeScreen({super.key, required this.backend});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with CollapsingHeaderScroll {
  static const int _rowsPerPage = 6;

  bool _loading = false;
  String? _error;
  List<HomeShelf> _shelves = const [];
  int _feedToken = 0;
  int _feedGen = 0;
  int _refreshRound = 0;
  int _lastTasteResetCount = 0;
  String _region = ExtensionSettings.instance.region;
  bool _hadLoadedExtensions = false;
  final List<String> _seenTrackIds = [];

  @override
  void initState() {
    super.initState();
    _region = ExtensionSettings.instance.region;
    _lastTasteResetCount = LibraryStore.instance.tasteResetCount;
    _hadLoadedExtensions =
        widget.backend.extensions.any((e) => e.enabled && e.loaded);
    widget.backend.revision.addListener(_onExtensionsChanged);
    ExtensionSettings.instance.addListener(_onSettingsChanged);
    LibraryStore.instance.addListener(_onLibraryChanged);
    unawaited(_bootHome());
  }

  @override
  void dispose() {
    widget.backend.revision.removeListener(_onExtensionsChanged);
    ExtensionSettings.instance.removeListener(_onSettingsChanged);
    LibraryStore.instance.removeListener(_onLibraryChanged);
    super.dispose();
  }

  void _onExtensionsChanged() {
    final hasLoaded =
        widget.backend.extensions.any((e) => e.enabled && e.loaded);
    if (hasLoaded && !_hadLoadedExtensions) {
      _hadLoadedExtensions = true;
      unawaited(_loadFeed(forceRefresh: true));
      return;
    }
    _hadLoadedExtensions = hasLoaded;
  }

  void _onLibraryChanged() {
    final nextReset = LibraryStore.instance.tasteResetCount;
    if (nextReset == _lastTasteResetCount) return;
    _lastTasteResetCount = nextReset;
    unawaited(_loadFeed(forceRefresh: true));
  }

  void _onSettingsChanged() {
    final next = ExtensionSettings.instance.region;
    if (next == _region) return;
    _region = next;
    unawaited(_loadFeed(forceRefresh: true));
  }

  Future<void> _bootHome() async {
    final cached = await LibraryStore.instance.loadHomeCache();
    if (!mounted || _feedToken != 0) return;
    if (cached != null && cached.shelves.isNotEmpty && _shelves.isEmpty) {
      final filtered = _normalizeShelves(cached.shelves);
      if (filtered.isNotEmpty) {
        _rememberShownShelves(filtered);
        setState(() => _shelves = filtered);
      }
    }
    await _loadFeed(forceRefresh: false);
  }

  /// Keep only the Song mixes track shelf (excluding videos and disliked tracks).
  List<HomeShelf> _normalizeShelves(Iterable<HomeShelf> source) {
    final out = <HomeShelf>[];
    for (final s in source) {
      final key = s.title.trim().toLowerCase();
      if (key != 'song mixes') continue;
      final items = s.items.where((item) {
        final t = item.itemType.toLowerCase();
        if (t.contains('video')) return false;
        return t == 'track' && !LibraryStore.instance.isDisliked(item.id);
      }).toList(growable: false);
      if (items.isEmpty) continue;
      out.add(
        HomeShelf(
          title: s.title,
          layout: 'list',
          action: 'play_all',
          moreBrowseId: s.moreBrowseId,
          moreParams: s.moreParams,
          items: items,
        ),
      );
    }
    return out;
  }

  void _rememberShownShelves(List<HomeShelf> shelves) {
    for (final shelf in shelves) {
      for (final item in shelf.items) {
        if (item.id.isEmpty) continue;
        _seenTrackIds.remove(item.id);
        _seenTrackIds.add(item.id);
        if (_seenTrackIds.length > 144) {
          _seenTrackIds.removeRange(0, _seenTrackIds.length - 144);
        }
      }
    }
  }

  Future<void> _loadFeed({bool forceRefresh = false}) async {
    final token = ++_feedToken;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      if (!widget.backend.extensions.any((e) => e.enabled && e.loaded)) {
        if (forceRefresh) {
          await widget.backend.syncDefaultRegistry();
          await ExtensionSettings.instance.load(widget.backend);
        }
        if (!widget.backend.extensions.any((e) => e.enabled && e.loaded)) {
          if (!mounted || token != _feedToken) return;
          setState(() {
            _loading = false;
            _error =
                'No extensions installed yet. Connect to the internet and pull down to install them, or open Settings → Extensions.';
          });
          return;
        }
      }
      final profile = LibraryStore.instance.tasteProfile();
      if (forceRefresh) {
        _refreshRound++;
        profile['excludeTrackIds'] = List<String>.from(_seenTrackIds);
        profile['refreshRound'] = _refreshRound;
      }
      final rawHome = await widget.backend.callProvider(
        'metadata_provider',
        'getHomeFeed',
        args: [forceRefresh, profile],
      );
      List<HomeShelf> shelves = _shelves;
      if (rawHome is Map) {
        final parsed = HomeFeed.fromJson(Map<String, dynamic>.from(rawHome));
        final normalized = _normalizeShelves(parsed.shelves);
        if (normalized.isNotEmpty) {
          shelves = normalized;
          _rememberShownShelves(normalized);
          unawaited(
            LibraryStore.instance.saveHomeCache(
              HomeFeed(
                shelves: normalized,
                region: parsed.region,
                updatedAtMs: parsed.updatedAtMs,
              ),
            ),
          );
        }
      }

      if (!mounted || token != _feedToken) return;
      setState(() {
        _shelves = shelves;
        _feedGen++;
        _loading = false;
      });
    } catch (e) {
      AppLog.instance.warn('home', 'feed refresh failed: $e');
      if (!mounted || token != _feedToken) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        PlayerController.instance,
        LibraryStore.instance,
        DownloadsManager.instance,
        LocalLibraryService.instance,
      ]),
      builder: (context, _) {
        final player = PlayerController.instance;
        final store = LibraryStore.instance;
        final playingId = player.current?.id;
        final isPlaying = player.playing;
        final visibleShelves = _normalizeShelves(_shelves);
        final songMixes =
            visibleShelves.isEmpty ? null : visibleShelves.first;
        final downloaded = DownloadsManager.instance.entries
            .where((entry) => entry.isCompleted)
            .map((entry) => entry.track)
            .toList(growable: false);
        final stats = LibraryStats.compute(
          libraryTracks: store.libraryTracks,
          liked: store.liked,
          recent: store.recent,
          playStats: store.playStats,
          downloaded: downloaded,
          local: LocalLibraryService.instance.tracks,
          playlistCount: store.playlists.length,
          smartPlaylistCount: store.smartPlaylists.length,
        );

        final mediaPadding = MediaQuery.viewPaddingOf(context);
        final bottomClearance =
            math.max(mediaPadding.top + 56.0, mediaPadding.bottom + 56.0) +
                74 +
                16;

        return NotificationListener<ScrollNotification>(
          onNotification: onHeaderScroll,
          child: Stack(
            children: [
              Positioned.fill(
                child: ExpressiveRefreshIndicator(
                  edgeOffset: mediaPadding.top + 120,
                  onRefresh: () => _loadFeed(forceRefresh: true),
                  child: LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      // Keep elastic bouncing scroll (upward bounce + collapsing
                      // header) while downward overscroll drives pull-to-refresh.
                      physics: const AlwaysScrollableScrollPhysics(
                        parent: BouncingScrollPhysics(),
                      ),
                      child: SizedBox(
                        width: constraints.maxWidth,
                        height: constraints.maxHeight,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            0,
                            mediaPadding.top + 124,
                            0,
                            bottomClearance,
                          ),
                          child: Column(
                            children: [
                              Expanded(
                                child: _loading && songMixes == null
                                    ? _buildHomeSkeleton(context)
                                    : songMixes == null && _error != null
                                        ? Center(
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 20,
                                              ),
                                              child: EmptyState(
                                                icon: Icons.music_note_rounded,
                                                title: 'Could not load home',
                                                subtitle: _error!,
                                                action: FilledButton.tonal(
                                                  onPressed: () => _loadFeed(
                                                    forceRefresh: true,
                                                  ),
                                                  child: const Text('Retry'),
                                                ),
                                              ),
                                            ),
                                          )
                                        : songMixes == null
                                            ? const SizedBox.shrink()
                                            : _buildSongMixesShelf(
                                                context,
                                                songMixes,
                                                playingId: playingId,
                                                isPlaying: isPlaying,
                                              ),
                              ),
                              const SizedBox(height: 12),
                              _ListeningStatsCard(
                                stats: stats,
                                compact: constraints.maxHeight < 680,
                                onTap: () => Navigator.of(context).push(
                                  SteadyPageRoute<void>(
                                    builder: (_) =>
                                        const ListeningStatsScreen(),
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
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: BigHeader(title: _greeting(), progress: headerProgress),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSongMixesShelf(
    BuildContext context,
    HomeShelf shelf, {
    required String? playingId,
    required bool isPlaying,
  }) {
    final tracks = shelf.items.map((e) => e.toTrack()).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 8, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  shelf.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        fontSize: 22,
                      ),
                ),
              ),
              _PlayAllButton(
                onPressed: tracks.isEmpty
                    ? null
                    : () => playTrack(
                          context,
                          tracks.first,
                          queue: tracks,
                          index: 0,
                          contextLabel: shelf.title,
                        ),
              ),
            ],
          ),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 240),
            layoutBuilder: (currentChild, previousChildren) => Stack(
              alignment: Alignment.topLeft,
              clipBehavior: Clip.none,
              children: [
                ...previousChildren,
                if (currentChild != null) currentChild,
              ],
            ),
            child: _SongMixesPager(
              key: ValueKey('shelf-sm-$_feedGen'),
              items: shelf.items,
              rowsPerPage: _rowsPerPage,
              playingId: playingId,
              isPlaying: isPlaying,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHomeSkeleton(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    Widget block(double w, double h, {double r = 8}) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(r),
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Shimmer(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                block(132, 22),
                const Spacer(),
                block(72, 30, r: 999),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const gap = 4.0;
                  final rowH = math.max(
                    40.0,
                    (constraints.maxHeight - gap * (_rowsPerPage - 1)) /
                        _rowsPerPage,
                  );
                  final artSize = (rowH - 12).clamp(32.0, 54.0);
                  return Column(
                    children: [
                      for (var i = 0; i < _rowsPerPage; i++) ...[
                        if (i > 0) const SizedBox(height: gap),
                        SizedBox(
                          height: rowH,
                          child: Row(
                            children: [
                              block(artSize, artSize, r: 8),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    block(double.infinity, 14),
                                    const SizedBox(height: 6),
                                    block(160, 11),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }
}

class _ListeningStatsCard extends StatelessWidget {
  final LibraryStats stats;
  final bool compact;
  final VoidCallback onTap;

  const _ListeningStatsCard({
    required this.stats,
    required this.compact,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final topArtist =
        stats.topArtists.isNotEmpty ? stats.topArtists.first.artist : '';
    final padV = compact ? 10.0 : 12.0;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Semantics(
          button: true,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, padV, 12, padV),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.insights_rounded,
                          size: 18,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Listening stats',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                          ),
                        ),
                        if (topArtist.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '• $topArtist',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ] else
                          const Spacer(),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                    SizedBox(height: compact ? 8 : 10),
                    Row(
                      children: [
                        _StatMetric(
                          label: 'Plays',
                          value: '${stats.totalPlays}',
                          compact: compact,
                        ),
                        _StatMetric(
                          label: 'Time',
                          value: stats.listeningLabel,
                          compact: compact,
                        ),
                        _StatMetric(
                          label: 'Tracks',
                          value: '${stats.uniquePlayed}',
                          compact: compact,
                        ),
                      ],
                    ),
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

class _StatMetric extends StatelessWidget {
  final String label;
  final String value;
  final bool compact;

  const _StatMetric({
    required this.label,
    required this.value,
    required this.compact,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              fontSize: compact ? 15 : 16.5,
              letterSpacing: -0.3,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayAllButton extends StatelessWidget {
  final VoidCallback? onPressed;

  const _PlayAllButton({required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GlowTextButton(
      label: 'Play all',
      color: scheme.onSurface,
      glowColor: scheme.primary,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      onPressed: onPressed,
    );
  }
}

/// 6-row horizontally swipeable Song mixes grid sized dynamically to fit the
/// static Home viewport above the Listening stats card.
class _SongMixesPager extends StatelessWidget {
  final List<SearchResult> items;
  final int rowsPerPage;
  final String? playingId;
  final bool isPlaying;

  const _SongMixesPager({
    super.key,
    required this.items,
    required this.rowsPerPage,
    required this.playingId,
    required this.isPlaying,
  });

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final colWidth = (screenW - 56).clamp(260.0, 360.0);
    final pageCount = (items.length / rowsPerPage).ceil();
    final tracks = items.map((e) => e.toTrack()).toList(growable: false);
    final scheme = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalH = constraints.maxHeight;
        final gap = totalH < 380 ? 2.0 : 4.0;
        final fittedRowH = (totalH - gap * (rowsPerPage - 1)) / rowsPerPage;
        final rowHeight = fittedRowH.clamp(38.0, 72.0);
        final listHeight = rowHeight * rowsPerPage + gap * (rowsPerPage - 1);

        return Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            height: math.min(totalH, listHeight),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 20),
              scrollCacheExtent: const ScrollCacheExtent.pixels(600),
              clipBehavior: Clip.none,
              itemCount: pageCount,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, pageIdx) {
                final start = pageIdx * rowsPerPage;
                final end = (start + rowsPerPage).clamp(0, items.length);
                return SizedBox(
                  width: colWidth,
                  child: Column(
                    children: [
                      for (var i = start; i < end; i++) ...[
                        if (i > start) SizedBox(height: gap),
                        _SongMixRow(
                          item: items[i],
                          track: tracks[i],
                          rowHeight: rowHeight,
                          active: playingId == items[i].id,
                          playing: isPlaying,
                          scheme: scheme,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _SongMixRow extends StatelessWidget {
  final SearchResult item;
  final Track track;
  final double rowHeight;
  final bool active;
  final bool playing;
  final ColorScheme scheme;

  const _SongMixRow({
    required this.item,
    required this.track,
    required this.rowHeight,
    required this.active,
    required this.playing,
    required this.scheme,
  });

  @override
  Widget build(BuildContext context) {
    final artSize = (rowHeight - 12).clamp(32.0, 54.0);
    final compact = rowHeight < 56;
    final titleSize = compact ? 13.5 : 15.0;
    final subSize = compact ? 12.0 : 13.0;
    final textGap = compact ? 1.5 : 3.0;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: active ? scheme.surfaceContainerHigh : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Semantics(
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => playTrack(
              context,
              track,
              startRadio: true,
            ),
            child: SizedBox(
              height: rowHeight,
              child: Padding(
                padding: const EdgeInsets.only(left: 8, right: 0),
                child: Row(
                  children: [
                    Stack(
                      children: [
                        CoverArt(url: track.images, size: artSize, radius: 8),
                        if (active)
                          Positioned(
                            right: 3,
                            bottom: 3,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.62),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: PlayingBars(
                                playing: playing,
                                size: 12,
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight:
                                  active ? FontWeight.w700 : FontWeight.w600,
                              fontSize: titleSize,
                              color: active ? scheme.primary : scheme.onSurface,
                            ),
                          ),
                          SizedBox(height: textGap),
                          Text(
                            item.displaySubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: subSize,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TrackMenuButton(
                      track: track,
                      startRadio: true,
                    ),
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
