import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../services/downloads_manager.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/download_actions.dart';
import '../widgets/frosted_popup.dart';
import '../widgets/playing_bars.dart';
import '../widgets/track_menu.dart';
import 'downloads_screen.dart';
import 'library_detail_screens.dart';
import 'library_tools_screens.dart';
import 'listening_rewind_screen.dart';
import 'smart_playlist_screens.dart';

/// Apple Music-inspired Library tab:
/// 1. Songs (liked + playlist-added)
/// 2. Albums (saved + from liked/playlist songs)
/// 3. Artists (from liked/playlist songs)
/// 4. Playlists (local + saved)
/// 5. Device files (Android MediaStore audio)
/// Followed by a 2-column "Recently Added" grid of liked & playlist songs.
class LibraryScreen extends StatefulWidget {
  final BackendClient backend;
  final ValueNotifier<int>? tabIndex;
  final VoidCallback? onOpenSearch;

  const LibraryScreen({
    super.key,
    required this.backend,
    this.tabIndex,
    this.onOpenSearch,
  });

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> with CollapsingHeaderScroll {
  bool _onScroll(ScrollNotification notification) =>
      onHeaderScroll(notification);

  void _openQuickActions(
    BuildContext context,
    Track track,
    List<Track> queue,
    int index,
  ) {
    showFrostedPopup<void>(
      context: context,
      builder: (sheetCtx) {
        final liked = LibraryStore.instance.isLiked(track.id);
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: CoverArt(url: track.images, size: 46, radius: 10),
                  title: Text(
                    track.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    track.artists,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Divider(height: 8),
                ListTile(
                  leading: const Icon(Icons.play_arrow_rounded),
                  title: const Text('Play'),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    playTrack(
                      context,
                      track,
                      queue: queue,
                      index: index,
                      contextLabel: 'Recently Added',
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.queue_play_next_rounded),
                  title: const Text('Play next'),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    PlayerController.instance.playNext(track);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.playlist_add_rounded),
                  title: const Text('Add to playlist'),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    showAddToPlaylistSheet(context, track);
                  },
                ),
                if (!track.id.startsWith('local:'))
                  ListTile(
                    leading: Icon(
                      downloadActionIcon(
                        DownloadsManager.instance.entryForTrack(track),
                      ),
                    ),
                    title: Text(
                      downloadActionLabel(
                        DownloadsManager.instance.entryForTrack(track),
                      ),
                    ),
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      handleTrackDownloadAction(context, track);
                    },
                  ),
                ListTile(
                  leading: Icon(
                    liked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                  ),
                  title: Text(
                    liked ? 'Remove from liked' : 'Add to liked',
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    LibraryStore.instance.toggleLike(track);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([
        LibraryStore.instance,
        PlayerController.instance,
        DownloadsManager.instance,
      ]),
      builder: (context, _) {
        final store = LibraryStore.instance;
        final songs = store.libraryTracks;
        final savedAlbumsCount =
            store.savedCollections.where((c) => c.kind == 'album').length;
        final savedAlbumNames = store.savedCollections
            .where((c) => c.kind == 'album')
            .map((c) => c.name.toLowerCase())
            .toSet();
        final albumsCount = savedAlbumsCount +
            store.libraryAlbums
                .where((a) => !savedAlbumNames.contains(a.name.toLowerCase()))
                .length;
        final artistsCount = store.libraryArtists.length;
        final playlistsCount = store.playlists.length +
            store.savedCollections.where((c) => c.kind == 'playlist').length;
        final recentlyAdded = store.recentlyAddedTracks(limit: 30);
        final playingId = PlayerController.instance.current?.id;
        final isPlaying = PlayerController.instance.playing;

        final mediaPadding = MediaQuery.viewPaddingOf(context);
        final bottomClearance =
            math.max(mediaPadding.top + 56.0, mediaPadding.bottom + 56.0) +
                74 +
                28;

        return NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: Stack(
            children: [
              Positioned.fill(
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
                    // Seasonal Rewind banner (monthly or Dec yearly).
                    const ListeningRewindBanner(
                      margin: EdgeInsets.fromLTRB(20, 0, 20, 12),
                    ),
                    // Apple Music-style category list (file-list style).
                    _LibraryCategoryRow(
                      icon: Icons.music_note_rounded,
                      label: 'Songs',
                      count: songs.length,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const LibrarySongsScreen(),
                        ),
                      ),
                    ),
                    const _CategoryDivider(),
                    _LibraryCategoryRow(
                      icon: Icons.album_rounded,
                      label: 'Albums',
                      count: albumsCount,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) =>
                              LibraryAlbumsScreen(backend: widget.backend),
                        ),
                      ),
                    ),
                    const _CategoryDivider(),
                    _LibraryCategoryRow(
                      icon: Icons.person_outline_rounded,
                      label: 'Artists',
                      count: artistsCount,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const LibraryArtistsScreen(),
                        ),
                      ),
                    ),
                    const _CategoryDivider(),
                    _LibraryCategoryRow(
                      icon: Icons.queue_music_rounded,
                      label: 'Playlists',
                      count: playlistsCount,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) =>
                              LibraryPlaylistsScreen(backend: widget.backend),
                        ),
                      ),
                    ),
                    const _CategoryDivider(),
                    _LibraryCategoryRow(
                      icon: Icons.auto_awesome_rounded,
                      label: 'Smart playlists',
                      count: store.smartPlaylists.length,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const SmartPlaylistsScreen(),
                        ),
                      ),
                    ),
                    const _CategoryDivider(),
                    _LibraryCategoryRow(
                      icon: Icons.insights_rounded,
                      label: 'Listening stats',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const ListeningStatsScreen(),
                        ),
                      ),
                    ),
                    const _CategoryDivider(),
                    _LibraryCategoryRow(
                      icon: Icons.download_done_rounded,
                      label: 'Downloads',
                      count: DownloadsManager.instance.completedCount,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const DownloadsScreen(),
                        ),
                      ),
                    ),
                    const _CategoryDivider(),
                    _LibraryCategoryRow(
                      icon: Icons.folder_outlined,
                      label: 'Device files',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const DeviceFilesScreen(),
                        ),
                      ),
                    ),
                    const _CategoryDivider(),

                    // Recently Added 2-column grid.
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 26, 20, 14),
                      child: Text(
                        'Recently Added',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                          fontSize: 22,
                        ),
                      ),
                    ),
                    if (recentlyAdded.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: EmptyState(
                          icon: Icons.library_music_outlined,
                          title: 'Nothing added yet',
                          subtitle:
                              'Songs you like or add to a playlist will appear here',
                          action: widget.onOpenSearch == null
                              ? null
                              : FilledButton.tonalIcon(
                                  onPressed: widget.onOpenSearch,
                                  icon: const Icon(Icons.search_rounded),
                                  label: const Text('Search music'),
                                ),
                        ),
                      )
                    else
                      LayoutBuilder(
                        builder: (context, constraints) {
                          const spacing = 14.0;
                          final coverSize =
                              (constraints.maxWidth - 40 - spacing) / 2;
                          final textScale = MediaQuery.textScalerOf(
                            context,
                          ).scale(1.0).clamp(1.0, 1.5);
                          return GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: spacing,
                              mainAxisSpacing: 20,
                              mainAxisExtent: coverSize + 10 + (48 * textScale),
                            ),
                            itemCount: recentlyAdded.length,
                            itemBuilder: (context, index) {
                              final track = recentlyAdded[index];
                              final active = playingId == track.id;
                              return InkWell(
                                borderRadius: BorderRadius.circular(12),
                                splashFactory: NoSplash.splashFactory,
                                onTap: () => playTrack(
                                  context,
                                  track,
                                  queue: recentlyAdded,
                                  index: index,
                                  contextLabel: 'Recently Added',
                                ),
                                onLongPress: () => _openQuickActions(
                                  context,
                                  track,
                                  recentlyAdded,
                                  index,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Stack(
                                      children: [
                                        CoverArt(
                                          url: track.images,
                                          size: coverSize,
                                          radius: 12,
                                          fallback: Icons.music_note_rounded,
                                        ),
                                        if (active)
                                          Positioned(
                                            right: 8,
                                            bottom: 8,
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 4,
                                              ),
                                              decoration: BoxDecoration(
                                                color: Colors.black.withValues(
                                                  alpha: 0.62,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              child: PlayingBars(
                                                playing: isPlaying,
                                                size: 14,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      track.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.bodyMedium?.copyWith(
                                        fontWeight: active
                                            ? FontWeight.w800
                                            : FontWeight.w700,
                                        fontSize: 14,
                                        color: active ? scheme.primary : null,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      track.artists.isEmpty
                                          ? 'Unknown artist'
                                          : track.artists,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
                  ],
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: BigHeader(title: 'Library', progress: headerProgress),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _LibraryCategoryRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final int? count;
  final VoidCallback onTap;

  const _LibraryCategoryRow({
    required this.icon,
    required this.label,
    this.count,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      splashFactory: NoSplash.splashFactory,
      highlightColor: scheme.primary.withValues(alpha: 0.12),
      hoverColor: scheme.primary.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(
          children: [
            Icon(icon, size: 24, color: scheme.primary),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.2,
                ),
              ),
            ),
            if (count != null && count! > 0) ...[
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 14,
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 6),
            ],
            Icon(
              Icons.chevron_right_rounded,
              size: 22,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryDivider extends StatelessWidget {
  const _CategoryDivider();

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 0.6,
      indent: 60,
      endIndent: 20,
      color: Theme.of(context).colorScheme.outlineVariant.withValues(
            alpha: 0.4,
          ),
    );
  }
}
