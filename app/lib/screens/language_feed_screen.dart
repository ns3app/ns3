import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../routes/page_transitions.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/playing_bars.dart';
import '../widgets/shimmer.dart';
import '../widgets/track_menu.dart';
import 'collection_screen.dart';

/// Language genre feed driven by YouTube Music's category & radio algorithm,
/// personalized with the user's local taste profile and filtered to ATV songs.
class LanguageFeedScreen extends StatefulWidget {
  final BackendClient backend;
  final String language;
  final Color accent;

  const LanguageFeedScreen({
    super.key,
    required this.backend,
    required this.language,
    required this.accent,
  });

  @override
  State<LanguageFeedScreen> createState() => _LanguageFeedScreenState();
}

class _LanguageFeedScreenState extends State<LanguageFeedScreen> {
  List<SearchResult> _songs = const [];
  List<SearchResult> _albums = const [];
  bool _loading = true;
  String? _error;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load(forceRefresh: false, showSkeleton: true);
  }

  Future<void> _load({
    required bool forceRefresh,
    required bool showSkeleton,
  }) async {
    final seq = ++_loadSeq;
    if (mounted && showSkeleton) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final raw = await widget.backend.callProvider(
        'metadata_provider',
        'getLanguageFeed',
        args: [
          widget.language,
          forceRefresh,
          LibraryStore.instance.tasteProfile(),
        ],
      );
      final songs = <SearchResult>[];
      final albums = <SearchResult>[];
      if (raw is Map) {
        final rawSongs = raw['songs'];
        if (rawSongs is List) {
          for (final entry in rawSongs) {
            if (entry is Map) {
              final item = SearchResult.fromJson(
                Map<String, dynamic>.from(entry),
              );
              if (item.id.isNotEmpty) songs.add(item);
            }
          }
        }
        final rawAlbums = raw['albums'];
        if (rawAlbums is List) {
          for (final entry in rawAlbums) {
            if (entry is Map) {
              final item = SearchResult.fromJson(
                Map<String, dynamic>.from(entry),
              );
              if (item.id.isNotEmpty) albums.add(item);
            }
          }
        }
      }
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _songs = songs;
        _albums = albums;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.language)),
      body: Stack(
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 220,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      widget.accent.withValues(alpha: 0.28),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          _loading
              ? const TrackListSkeleton(count: 10)
              : _error != null && _songs.isEmpty
                  ? ErrorState(
                      message: _error!,
                      onRetry: () =>
                          _load(forceRefresh: true, showSkeleton: true),
                    )
                  : ListenableBuilder(
                      listenable: Listenable.merge([
                        PlayerController.instance,
                        LibraryStore.instance,
                      ]),
                      builder: (context, _) {
                        final visibleSongs = _songs
                            .where(
                                (s) => !LibraryStore.instance.isDisliked(s.id))
                            .toList(growable: false);
                        final tracks = visibleSongs
                            .map((s) => s.toTrack())
                            .toList(growable: false);
                        final playingId = PlayerController.instance.current?.id;
                        final isPlaying = PlayerController.instance.playing;

                        if (visibleSongs.isEmpty && _albums.isEmpty) {
                          return EmptyState(
                            icon: Icons.music_off_rounded,
                            title: 'No ${widget.language} songs found',
                            action: FilledButton.tonal(
                              onPressed: () =>
                                  _load(forceRefresh: true, showSkeleton: true),
                              child: const Text('Retry'),
                            ),
                          );
                        }

                        return ExpressiveRefreshIndicator(
                          edgeOffset: 10,
                          onRefresh: () =>
                              _load(forceRefresh: true, showSkeleton: false),
                          child: ListView(
                            physics: const AlwaysScrollableScrollPhysics(
                              parent: BouncingScrollPhysics(),
                            ),
                            padding: EdgeInsets.fromLTRB(
                              0,
                              8,
                              0,
                              MediaQuery.paddingOf(context).bottom + 36,
                            ),
                            children: [
                              if (tracks.isNotEmpty)
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(20, 4, 20, 16),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: FilledButton.tonalIcon(
                                          onPressed: () => playTrack(
                                            context,
                                            tracks.first,
                                            queue: tracks,
                                            index: 0,
                                            contextLabel: widget.language,
                                          ),
                                          icon: const Icon(
                                            Icons.play_arrow_rounded,
                                            size: 20,
                                          ),
                                          label: const Text('Play all'),
                                          style: FilledButton.styleFrom(
                                            minimumSize:
                                                const Size.fromHeight(44),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: FilledButton.tonalIcon(
                                          onPressed: () {
                                            final c = PlayerController.instance;
                                            if (!c.shuffle) c.toggleShuffle();
                                            final pick = math.Random().nextInt(
                                              tracks.length,
                                            );
                                            playTrack(
                                              context,
                                              tracks[pick],
                                              queue: tracks,
                                              index: pick,
                                              contextLabel: widget.language,
                                            );
                                          },
                                          icon: const Icon(
                                            Icons.shuffle_rounded,
                                            size: 18,
                                          ),
                                          label: const Text('Shuffle'),
                                          style: FilledButton.styleFrom(
                                            minimumSize:
                                                const Size.fromHeight(44),
                                            backgroundColor: scheme
                                                .surfaceContainerHigh
                                                .withValues(alpha: 0.78),
                                            foregroundColor: scheme.onSurface,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              if (_albums.isNotEmpty) ...[
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(20, 4, 20, 12),
                                  child: Text(
                                    'Albums & singles',
                                    style: theme.textTheme.titleLarge?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  height: 154 +
                                      10 +
                                      (48 *
                                          MediaQuery.textScalerOf(
                                            context,
                                          ).scale(1.0).clamp(1.0, 1.5)),
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    physics: const BouncingScrollPhysics(),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 20,
                                    ),
                                    scrollCacheExtent:
                                        const ScrollCacheExtent.pixels(
                                      500,
                                    ),
                                    clipBehavior: Clip.none,
                                    itemCount: _albums.length,
                                    separatorBuilder: (_, __) =>
                                        const SizedBox(width: 14),
                                    itemBuilder: (context, index) {
                                      final item = _albums[index];
                                      final heroTag =
                                          'ns3-col-lang-${widget.language}-$index-${item.id}';
                                      return SizedBox(
                                        width: 154,
                                        child: InkWell(
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          splashFactory: NoSplash.splashFactory,
                                          onTap: () =>
                                              Navigator.of(context).push(
                                            SteadyPageRoute<void>(
                                              builder: (_) => CollectionScreen(
                                                backend: widget.backend,
                                                kind: 'album',
                                                id: item.id,
                                                title: item.name,
                                                source: item.source,
                                                initialCoverUrl: item.coverUrl,
                                                initialArtist: item.artists,
                                                initialAlbumType:
                                                    item.albumType,
                                                heroTag: heroTag,
                                                heroCardRadius: 12,
                                              ),
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              HeroCoverArt(
                                                heroTag: heroTag,
                                                heroCardRadius: 12,
                                                url: item.coverUrl,
                                                size: 154,
                                                radius: 12,
                                                fallback: Icons.album_rounded,
                                              ),
                                                const SizedBox(height: 8),
                                                Text(
                                                  item.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: theme
                                                      .textTheme.bodyMedium
                                                      ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                    fontSize: 14,
                                                  ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  item.displaySubtitle,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: theme
                                                      .textTheme.bodySmall
                                                      ?.copyWith(
                                                    color:
                                                        scheme.onSurfaceVariant,
                                                    fontSize: 12.5,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                      );
                                    },
                                  ),
                                ),
                                const SizedBox(height: 18),
                              ],
                              if (visibleSongs.isNotEmpty) ...[
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(20, 4, 20, 8),
                                  child: Text(
                                    'Top ${widget.language} songs',
                                    style: theme.textTheme.titleLarge?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                ),
                                for (var i = 0; i < visibleSongs.length; i++)
                                  ListTile(
                                    contentPadding: const EdgeInsets.only(
                                      left: 20,
                                      right: 4,
                                    ),
                                    leading: Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        CoverArt(
                                          url: tracks[i].images,
                                          size: 48,
                                          radius: 8,
                                        ),
                                        if (playingId == tracks[i].id)
                                          Container(
                                            width: 48,
                                            height: 48,
                                            decoration: BoxDecoration(
                                              color: Colors.black.withValues(
                                                alpha: 0.60,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                8,
                                              ),
                                            ),
                                            child: Center(
                                              child: PlayingBars(
                                                playing: isPlaying,
                                                size: 16,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    title: Text(
                                      tracks[i].name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: playingId == tracks[i].id
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                        color: playingId == tracks[i].id
                                            ? scheme.primary
                                            : null,
                                      ),
                                    ),
                                    subtitle: Text(
                                      visibleSongs[i].displaySubtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    trailing: TrackMenuButton(
                                      track: tracks[i],
                                      queue: tracks,
                                      index: i,
                                      contextLabel: widget.language,
                                    ),
                                    onTap: () => playTrack(
                                      context,
                                      tracks[i],
                                      queue: tracks,
                                      index: i,
                                      contextLabel: widget.language,
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
        ],
      ),
    );
  }
}
