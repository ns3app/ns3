import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/download_actions.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/glow_button.dart';
import '../widgets/playing_bars.dart';
import '../widgets/shimmer.dart';
import '../widgets/track_menu.dart';

/// Album or playlist screen with a track list.
class CollectionScreen extends StatefulWidget {
  final BackendClient backend;
  final String kind; // "album" or "playlist"
  final String id;
  final String title;
  final String? source;

  const CollectionScreen({
    super.key,
    required this.backend,
    required this.kind,
    required this.id,
    required this.title,
    this.source,
  });

  @override
  State<CollectionScreen> createState() => _CollectionScreenState();
}

class _CollectionScreenState extends State<CollectionScreen>
    with CollapsingHeaderScroll {
  Collection? _collection;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool showSkeleton = true}) async {
    if (mounted && showSkeleton && !_loading) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final method = widget.kind == 'playlist' ? 'getPlaylist' : 'getAlbum';
      final raw = await widget.backend.callProvider(
        'metadata_provider',
        method,
        args: [widget.id],
        source: widget.source,
      );
      final collection = Collection.fromJson(
        Map<String, dynamic>.from(raw as Map),
      );
      if (!mounted) return;
      setState(() {
        _collection = collection;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final collection = _collection;
    final topPad = MediaQuery.viewPaddingOf(context).top;
    final headerActions = <Widget>[
      if (collection != null)
        ListenableBuilder(
          listenable: LibraryStore.instance,
          builder: (context, _) {
            final saved = LibraryStore.instance.isCollectionSaved(
              collection.id,
            );
            return GlowIconButton(
              tooltip: saved ? 'Remove from library' : 'Save to library',
              icon: Icon(
                saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                color: saved ? Theme.of(context).colorScheme.primary : null,
              ),
              onPressed: () async {
                await LibraryStore.instance.toggleSavedCollection(
                  SavedCollection(
                    id: collection.id,
                    kind: widget.kind,
                    name: collection.name,
                    artists: collection.artists,
                    coverUrl: collection.coverUrl,
                    source: collection.source.isNotEmpty
                        ? collection.source
                        : (widget.source ?? ''),
                  ),
                );
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      saved
                          ? 'Removed from library'
                          : (widget.kind == 'album'
                              ? 'Saved to Library → Albums'
                              : 'Saved to Library → Playlists'),
                    ),
                  ),
                );
              },
            );
          },
        ),
      if (collection != null &&
          collection.tracks.any(
            (track) => !track.id.startsWith('local:'),
          ))
        GlowIconButton(
          tooltip: 'Download all',
          icon: const Icon(Icons.download_rounded),
          onPressed: () => downloadTracksFromUi(
            context,
            collection.tracks,
            label: collection.name,
          ),
        ),
      if (collection != null && collection.tracks.isNotEmpty)
        GlowIconButton(
          tooltip: 'Copy as local playlist',
          icon: const Icon(Icons.playlist_add_rounded),
          onPressed: () async {
            final pl = await showCreatePlaylistDialog(
              context,
              initialTracks: collection.tracks,
              suggestedName: collection.name,
            );
            if (pl != null && context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Created "${pl.name}" (${pl.tracks.length} songs)',
                  ),
                ),
              );
            }
          },
        ),
    ];

    final bodyContent = _loading
        ? Padding(
            padding: EdgeInsets.only(top: topPad + 120),
            child: const TrackListSkeleton(count: 10),
          )
        : _error != null
            ? Padding(
                padding: EdgeInsets.only(top: topPad + 120),
                child: ErrorState(message: _error!, onRetry: _load),
              )
            : collection == null
                ? const SizedBox.shrink()
                : _collectionBody(collection, topPad);

    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: onHeaderScroll,
        child: Stack(
          children: [
            Positioned.fill(child: bodyContent),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: BigHeader(
                title: widget.kind == 'playlist' ? 'Playlist' : 'Album',
                progress: headerProgress,
                leading: const BigHeaderBackButton(),
                trailing: headerActions.isEmpty
                    ? null
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: headerActions,
                      ),
                collapsedTrailingReserve: headerActions.isEmpty
                    ? 0.0
                    : headerActions.length * 44.0 + 8.0,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _collectionBody(Collection collection, double topPad) {
    final ctxLabel =
        '${widget.kind == 'playlist' ? 'Playlist' : 'Album'} • ${collection.name}';
    return Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: topPad + 460,
          child: ClipRect(
            child: RepaintBoundary(
              child: ArtworkBackdrop(url: collection.coverUrl, blur: 52),
            ),
          ),
        ),
        ExpressiveRefreshIndicator(
          edgeOffset: topPad + 120,
          onRefresh: () => _load(showSkeleton: false),
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(
              0,
              topPad + 128,
              0,
              MediaQuery.paddingOf(context).bottom + 32,
            ),
            itemCount: collection.tracks.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) return _header(collection, ctxLabel);
              final track = collection.tracks[index - 1];
              return _TrackRow(
                index: index,
                track: track,
                queue: collection.tracks,
                contextLabel: ctxLabel,
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _header(Collection collection, String ctxLabel) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tracks = collection.tracks;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              children: [
                CoverArt(
                  url: collection.coverUrl,
                  size: 184,
                  radius: 28,
                  elevated: true,
                  fallback: Icons.album_rounded,
                ),
                const SizedBox(height: 20),
                Text(
                  collection.name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                if (collection.artists.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    collection.artists,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _MetaChip(
                      icon: widget.kind == 'playlist'
                          ? Icons.queue_music_rounded
                          : Icons.album_rounded,
                      label: _kindLabel(collection.albumType),
                    ),
                    _MetaChip(
                      icon: Icons.music_note_rounded,
                      label: '${tracks.length} tracks',
                    ),
                    if (formatTotalDuration(tracks).isNotEmpty)
                      _MetaChip(
                        icon: Icons.schedule,
                        label: formatTotalDuration(tracks),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: tracks.isEmpty
                            ? null
                            : () => playTrack(
                                  context,
                                  tracks.first,
                                  queue: tracks,
                                  index: 0,
                                  contextLabel: ctxLabel,
                                ),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('Play all'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        onPressed: tracks.isEmpty
                            ? null
                            : () => _shufflePlay(collection),
                        icon: const Icon(Icons.shuffle_rounded),
                        label: const Text('Shuffle'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          if (tracks.isEmpty)
            const EmptyState(
              icon: Icons.music_note_rounded,
              title: 'This collection has no tracks',
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 28,
                    child: Text(
                      '#',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Tracks',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.schedule,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _shufflePlay(Collection collection) {
    final tracks = collection.tracks;
    if (tracks.isEmpty) return;
    final controller = PlayerController.instance;
    if (!controller.shuffle) controller.toggleShuffle();
    final idx = math.Random().nextInt(tracks.length);
    playTrack(
      context,
      tracks[idx],
      queue: tracks,
      index: idx,
      contextLabel:
          '${widget.kind == 'playlist' ? 'Playlist' : 'Album'} • ${collection.name}',
    );
  }

  String _kindLabel(String albumType) {
    if (widget.kind == 'playlist') return 'Playlist';
    if (albumType.isEmpty) return 'Album';
    return '${albumType[0].toUpperCase()}${albumType.substring(1)}';
  }
}

class _MetaChip extends StatelessWidget {
  final IconData icon;
  final String label;

  const _MetaChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 5),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _TrackRow extends StatelessWidget {
  final int index;
  final Track track;
  final List<Track> queue;
  final String contextLabel;

  const _TrackRow({
    required this.index,
    required this.track,
    required this.queue,
    required this.contextLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final listIndex = index - 1;
    return ListenableBuilder(
      listenable: PlayerController.instance,
      builder: (context, _) {
        final isCurrent = PlayerController.instance.current?.id == track.id;
        return Material(
          color: isCurrent
              ? scheme.secondaryContainer.withValues(alpha: 0.45)
              : Colors.transparent,
          child: ListTile(
            contentPadding: const EdgeInsets.only(left: 20, right: 4),
            horizontalTitleGap: 8,
            leading: SizedBox(
            width: 28,
            child: isCurrent
                ? Center(
                    child: PlayingBars(
                      playing: PlayerController.instance.playing,
                      size: 16,
                    ),
                  )
                : Text(
                    '$index',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
          ),
          title: Text(
            track.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
              color: isCurrent ? scheme.primary : null,
            ),
          ),
          subtitle: Text(
            track.artists,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TrackOfflineBadge(track: track),
              if (track.durationLabel.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: Text(
                    track.durationLabel,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              TrackMenuButton(
                track: track,
                queue: queue,
                index: listIndex,
                contextLabel: contextLabel,
              ),
            ],
          ),
          onTap: () => playTrack(
            context,
            track,
            queue: queue,
            index: listIndex,
            contextLabel: contextLabel,
          ),
        ),
        );
      },
    );
  }
}
