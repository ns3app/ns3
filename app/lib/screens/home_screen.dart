import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../routes/card_zoom_route.dart';
import '../services/app_log.dart';
import '../services/extension_settings.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/glow_button.dart';
import '../widgets/playing_bars.dart';
import '../widgets/shimmer.dart';
import '../widgets/track_menu.dart';
import 'artist_screen.dart';
import 'collection_screen.dart';
import 'new_releases_screen.dart';

/// YouTube Music-style Home screen powered by YT Music's Home algorithm:
/// 1. Song mixes (4-row horizontally scrollable list with "Play all")
/// 2. Albums for you (horizontal carousel of Albums / EPs / Singles)
/// 3. New releases (horizontal carousel with chevron to browse all releases)
///
/// Video songs are strictly filtered out on both shelves and playlists.
class HomeScreen extends StatefulWidget {
  final BackendClient backend;

  const HomeScreen({super.key, required this.backend});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with CollapsingHeaderScroll {
  static const List<String> _sectionOrder = [
    'song mixes',
    'albums for you',
    'new releases',
  ];

  bool _loading = false;
  String? _error;
  List<HomeShelf> _shelves = const [];
  int _feedToken = 0;
  int _feedGen = 0;
  int _refreshRound = 0;
  int _lastTasteResetCount = 0;
  String _region = ExtensionSettings.instance.region;
  final List<String> _seenTrackIds = [];
  final List<String> _seenAlbumIds = [];

  bool _onScroll(ScrollNotification notification) =>
      onHeaderScroll(notification);

  @override
  void initState() {
    super.initState();
    _region = ExtensionSettings.instance.region;
    _lastTasteResetCount = LibraryStore.instance.tasteResetCount;
    ExtensionSettings.instance.addListener(_onSettingsChanged);
    LibraryStore.instance.addListener(_onLibraryChanged);
    unawaited(_bootHome());
  }

  @override
  void dispose() {
    ExtensionSettings.instance.removeListener(_onSettingsChanged);
    LibraryStore.instance.removeListener(_onLibraryChanged);
    super.dispose();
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
    if (mounted && cached != null && cached.shelves.isNotEmpty) {
      final filtered = _normalizeShelves(cached.shelves);
      if (filtered.isNotEmpty) {
        _rememberShownShelves(filtered);
        setState(() => _shelves = filtered);
      }
    }
    await _loadFeed(forceRefresh: false);
  }

  /// Keep only Song mixes, Albums for you, and New releases in exact order,
  /// and exclude any video items or stray playlists outside New releases.
  List<HomeShelf> _normalizeShelves(Iterable<HomeShelf> source) {
    final out = <HomeShelf>[];
    for (final s in source) {
      final key = s.title.trim().toLowerCase();
      if (!_sectionOrder.contains(key)) continue;
      final isSongMixes = key == 'song mixes';
      final isNewReleases = key == 'new releases';
      final items = s.items.where((item) {
        final t = item.itemType.toLowerCase();
        if (t.contains('video')) return false;
        if (isSongMixes) {
          return t == 'track' && !LibraryStore.instance.isDisliked(item.id);
        }
        if (isNewReleases) {
          return t == 'album' ||
              (t == 'playlist' &&
                  item.name.toLowerCase().contains('new release mix'));
        }
        return t == 'album';
      }).toList(growable: false);
      if (items.isEmpty) continue;
      out.add(
        HomeShelf(
          title: s.title,
          layout: isSongMixes ? 'list' : 'carousel',
          action: isSongMixes ? 'play_all' : (isNewReleases ? 'more' : ''),
          moreBrowseId: s.moreBrowseId,
          moreParams: s.moreParams,
          items: items,
        ),
      );
    }
    out.sort(
      (a, b) => _sectionOrder
          .indexOf(a.title.trim().toLowerCase())
          .compareTo(_sectionOrder.indexOf(b.title.trim().toLowerCase())),
    );
    return out;
  }

  void _rememberShownShelves(List<HomeShelf> shelves) {
    for (final shelf in shelves) {
      final isSongMixes = shelf.title.trim().toLowerCase() == 'song mixes';
      for (final item in shelf.items) {
        if (item.id.isEmpty) continue;
        final target = isSongMixes ? _seenTrackIds : _seenAlbumIds;
        final cap = isSongMixes ? 144 : 84;
        target.remove(item.id);
        target.add(item.id);
        if (target.length > cap) {
          target.removeRange(0, target.length - cap);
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
      final profile = LibraryStore.instance.tasteProfile();
      if (forceRefresh) {
        _refreshRound++;
        profile['excludeTrackIds'] = List<String>.from(_seenTrackIds);
        profile['excludeAlbumIds'] = List<String>.from(_seenAlbumIds);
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

  void _openItem(SearchResult item) {
    if (item.itemType == 'album' || item.itemType == 'playlist') {
      pushCardPage<void>(
        context,
        (_) => CollectionScreen(
          backend: widget.backend,
          kind: item.itemType,
          id: item.id,
          title: item.name,
          source: item.source,
        ),
      );
      return;
    }
    if (item.itemType == 'artist') {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ArtistScreen(
            backend: widget.backend,
            id: item.id,
            title: item.name,
            source: item.source,
          ),
        ),
      );
      return;
    }
    playTrack(context, item.toTrack(), contextLabel: item.name);
  }

  void _openNewReleases(HomeShelf shelf) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => NewReleasesScreen(
          backend: widget.backend,
          title: shelf.title,
          browseId: shelf.moreBrowseId.isNotEmpty
              ? shelf.moreBrowseId
              : 'FEmusic_new_releases_albums',
          params: shelf.moreParams.isNotEmpty
              ? shelf.moreParams
              : 'ggMEgALSAg%3D%3D',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        PlayerController.instance,
        LibraryStore.instance,
      ]),
      builder: (context, _) {
        final player = PlayerController.instance;
        final playingId = player.current?.id;
        final isPlaying = player.playing;
        final visibleShelves = _normalizeShelves(_shelves);

        final mediaPadding = MediaQuery.viewPaddingOf(context);
        final bottomClearance =
            math.max(mediaPadding.top + 56.0, mediaPadding.bottom + 56.0) +
                74 +
                24;

        return NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: Stack(
            children: [
              Positioned.fill(
                child: ExpressiveRefreshIndicator(
                  edgeOffset: mediaPadding.top + 120,
                  onRefresh: () => _loadFeed(forceRefresh: true),
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    padding: EdgeInsets.fromLTRB(
                      0,
                      mediaPadding.top + 128,
                      0,
                      bottomClearance,
                    ),
                    children: [
                      if (_loading && visibleShelves.isEmpty)
                        _buildHomeSkeleton(context)
                      else if (visibleShelves.isEmpty && _error != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: EmptyState(
                            icon: Icons.music_note_rounded,
                            title: 'Could not load home',
                            subtitle: _error!,
                            action: FilledButton.tonal(
                              onPressed: () => _loadFeed(forceRefresh: true),
                              child: const Text('Retry'),
                            ),
                          ),
                        )
                      else
                        for (var i = 0; i < visibleShelves.length; i++) ...[
                          if (i > 0) const SizedBox(height: 28),
                          _buildShelf(
                            context,
                            visibleShelves[i],
                            playingId: playingId,
                            isPlaying: isPlaying,
                          ),
                        ],
                    ],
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

  Widget _buildShelf(
    BuildContext context,
    HomeShelf shelf, {
    required String? playingId,
    required bool isPlaying,
  }) {
    final isSongMixes = shelf.title.trim().toLowerCase() == 'song mixes';
    final isNewReleases = shelf.title.trim().toLowerCase() == 'new releases';

    final Widget? action;
    if (isSongMixes) {
      final tracks = shelf.items.map((e) => e.toTrack()).toList();
      action = _PlayAllButton(
        onPressed: tracks.isEmpty
            ? null
            : () => playTrack(
                  context,
                  tracks.first,
                  queue: tracks,
                  index: 0,
                  contextLabel: shelf.title,
                ),
      );
    } else if (isNewReleases) {
      action = GlowIconButton(
        tooltip: 'See all new releases',
        size: 38,
        glowSize: 56,
        icon: const Icon(Icons.chevron_right_rounded, size: 28),
        onPressed: () => _openNewReleases(shelf),
      );
    } else {
      action = null;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            0,
            isSongMixes ? 8 : (isNewReleases ? 15 : 20),
            12,
          ),
          child: Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: isNewReleases ? () => _openNewReleases(shelf) : null,
                  behavior: HitTestBehavior.opaque,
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
              ),
              if (action != null) action,
            ],
          ),
        ),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 240),
          layoutBuilder: (currentChild, previousChildren) => Stack(
            alignment: Alignment.topLeft,
            clipBehavior: Clip.none,
            children: [
              ...previousChildren,
              if (currentChild != null) currentChild,
            ],
          ),
          child: isSongMixes
              ? _SongMixesPager(
                  key: ValueKey('shelf-sm-$_feedGen'),
                  items: shelf.items,
                  playingId: playingId,
                  isPlaying: isPlaying,
                )
              : _ReleaseCarousel(
                  key: ValueKey('shelf-rel-${shelf.title}-$_feedGen'),
                  items: shelf.items,
                  onOpen: _openItem,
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
            const SizedBox(height: 14),
            for (var i = 0; i < 4; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              Row(
                children: [
                  block(56, 56, r: 8),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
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
            ],
            const SizedBox(height: 28),
            block(160, 22),
            const SizedBox(height: 14),
            Row(
              children: [
                block(160, 160, r: 12),
                const SizedBox(width: 14),
                Expanded(child: block(160, 160, r: 12)),
              ],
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

/// YT Music's 4-row horizontally swipeable Song mixes grid.
class _SongMixesPager extends StatelessWidget {
  final List<SearchResult> items;
  final String? playingId;
  final bool isPlaying;

  const _SongMixesPager({
    super.key,
    required this.items,
    required this.playingId,
    required this.isPlaying,
  });

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.5);
    final rowHeight = math.max(70.0, 26.0 + 46.0 * textScale);
    final colWidth = (screenW - 56).clamp(260.0, 360.0);
    const rowsPerPage = 4;
    final pageCount = (items.length / rowsPerPage).ceil();
    final tracks = items.map((e) => e.toTrack()).toList(growable: false);
    final scheme = Theme.of(context).colorScheme;

    return SizedBox(
      height: rowHeight * rowsPerPage + (rowsPerPage - 1) * 4.0,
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
                  if (i > start) const SizedBox(height: 4),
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
    return Material(
      color: active ? scheme.surfaceContainerHigh : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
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
                    CoverArt(url: track.images, size: 54, radius: 8),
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
                          fontSize: 15,
                          color: active ? scheme.primary : scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        item.displaySubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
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
    );
  }
}

/// Horizontal carousel for "Albums for you" and "New releases".
class _ReleaseCarousel extends StatelessWidget {
  final List<SearchResult> items;
  final ValueChanged<SearchResult> onOpen;

  const _ReleaseCarousel({
    super.key,
    required this.items,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const cardSize = 162.0;
    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.5);

    return SizedBox(
      height: cardSize + 12 + (46 * textScale),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
        clipBehavior: Clip.none,
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, index) {
          final item = items[index];
          final card = SizedBox(
            width: cardSize,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => onOpen(item),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CoverArt(
                    url: item.coverUrl,
                    size: cardSize,
                    radius: 12,
                    fallback: item.icon,
                  ),
                  const SizedBox(height: 9),
                  Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item.displaySubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          );
          if (item.itemType == 'album' || item.itemType == 'playlist') {
            return CardZoomSource(radius: 12, child: card);
          }
          return card;
        },
      ),
    );
  }
}
