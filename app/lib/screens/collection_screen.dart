import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../services/provider_guard.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/download_actions.dart';
import '../widgets/expressive_refresh.dart';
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
  final String initialCoverUrl;
  final String initialArtist;
  final String initialAlbumType;
  final String? heroTag;
  final double heroCardRadius;

  const CollectionScreen({
    super.key,
    required this.backend,
    required this.kind,
    required this.id,
    required this.title,
    this.source,
    this.initialCoverUrl = '',
    this.initialArtist = '',
    this.initialAlbumType = '',
    this.heroTag,
    this.heroCardRadius = 12,
  });

  @override
  State<CollectionScreen> createState() => _CollectionScreenState();
}

class _CollectionScreenState extends State<CollectionScreen> {
  final ValueNotifier<double> _barProgress = ValueNotifier(0);
  Collection? _collection;
  String? _error;
  bool _loading = true;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _barProgress.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final next = ((notification.metrics.pixels - 160.0) / 72.0).clamp(0.0, 1.0);
    if ((next - _barProgress.value).abs() > 0.004) {
      _barProgress.value = next;
    }
    return false;
  }

  Future<void> _load({bool showSkeleton = true}) async {
    final seq = ++_loadSeq;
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
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _collection = collection;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || seq != _loadSeq) return;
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
    final coverUrl = (collection != null && collection.coverUrl.isNotEmpty)
        ? collection.coverUrl
        : widget.initialCoverUrl;
    final title = (collection != null && collection.name.isNotEmpty)
        ? collection.name
        : widget.title;
    final ctxLabel =
        '${widget.kind == 'playlist' ? 'Playlist' : 'Album'} • $title';
    final tracks = collection?.tracks ?? const <Track>[];

    final headerActions = <Widget>[
      if (collection != null)
        ListenableBuilder(
          listenable: LibraryStore.instance,
          builder: (context, _) {
            final saved = LibraryStore.instance.isCollectionSaved(
              collection.id,
            );
            return _FloatingBarButton(
              tooltip: saved ? 'Remove from library' : 'Save to library',
              icon: saved
                  ? Icons.bookmark_rounded
                  : Icons.bookmark_border_rounded,
              iconColor: saved ? Theme.of(context).colorScheme.primary : null,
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
          tracks.any((track) =>
              !track.id.startsWith('local:') &&
              !isOnlineOnlySource(track.source)))
        _FloatingBarButton(
          tooltip: 'Download all',
          icon: Icons.download_rounded,
          onPressed: () => downloadTracksFromUi(
            context,
            tracks,
            label: collection.name,
          ),
        ),
      if (collection != null && tracks.isNotEmpty)
        _FloatingBarButton(
          tooltip: 'Copy as local playlist',
          icon: Icons.playlist_add_rounded,
          onPressed: () async {
            final pl = await showCreatePlaylistDialog(
              context,
              initialTracks: tracks,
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

    final showErrorOnly = !_loading && _error != null && collection == null;
    final showTracks = !_loading && _error == null && collection != null;
    final itemCount = showTracks ? tracks.length + 1 : 2;

    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: Stack(
          children: [
            if (coverUrl.isNotEmpty)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: topPad + 440,
                child: ClipRect(
                  child: RepaintBoundary(
                    child: ArtworkBackdrop(url: coverUrl, blur: 52),
                  ),
                ),
              ),
            Positioned.fill(
              child: showErrorOnly
                  ? Padding(
                      padding: EdgeInsets.only(top: topPad + 72),
                      child: ErrorState(message: _error!, onRetry: _load),
                    )
                  : ExpressiveRefreshIndicator(
                      edgeOffset: topPad + 56,
                      onRefresh: () => _load(showSkeleton: false),
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(
                          parent: BouncingScrollPhysics(),
                        ),
                        padding: EdgeInsets.fromLTRB(
                          0,
                          topPad + 64,
                          0,
                          MediaQuery.paddingOf(context).bottom + 32,
                        ),
                        itemCount: itemCount,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return _buildHeader(
                              collection: collection,
                              title: title,
                              coverUrl: coverUrl,
                              ctxLabel: ctxLabel,
                            );
                          }
                          if (_loading) {
                            return const TrackListSkeleton(
                              count: 6,
                              shrinkWrap: true,
                            );
                          }
                          if (_error != null) {
                            return ErrorState(
                              message: _error!,
                              onRetry: _load,
                            );
                          }
                          if (!showTracks || tracks.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          final track = tracks[index - 1];
                          return _TrackRow(
                            index: index,
                            track: track,
                            queue: tracks,
                            contextLabel: ctxLabel,
                          );
                        },
                      ),
                    ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _CompactCollectionBar(
                topPad: topPad,
                title: title,
                progress: _barProgress,
                actions: headerActions,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Persistent header kept in the exact same tree slot across loading and
  /// loaded states so [HeroCoverArt] never unmounts mid-flight.
  Widget _buildHeader({
    required Collection? collection,
    required String title,
    required String coverUrl,
    required String ctxLabel,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final artists = (collection != null && collection.artists.isNotEmpty)
        ? collection.artists
        : widget.initialArtist;
    final albumType =
        collection != null ? collection.albumType : widget.initialAlbumType;
    final tracks = collection?.tracks ?? const <Track>[];
    final loaded = collection != null && !_loading;

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              children: [
                HeroCoverArt(
                  heroTag: widget.heroTag,
                  heroCardRadius: widget.heroCardRadius,
                  heroHeaderRadius: 28,
                  isHeader: true,
                  url: coverUrl,
                  size: 196,
                  radius: 28,
                  elevated: true,
                  fallback: widget.kind == 'playlist'
                      ? Icons.queue_music_rounded
                      : Icons.album_rounded,
                ),
                const SizedBox(height: 20),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                if (artists.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    artists,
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
                      label: _kindLabel(albumType),
                    ),
                    if (loaded)
                      _MetaChip(
                        icon: Icons.music_note_rounded,
                        label: tracks.length == 1
                            ? '1 track'
                            : '${tracks.length} tracks',
                      ),
                    if (loaded && formatTotalDuration(tracks).isNotEmpty)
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
                        onPressed: !loaded || tracks.isEmpty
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
                        onPressed: !loaded || tracks.isEmpty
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
          SizedBox(height: loaded ? 24 : 20),
          if (loaded && tracks.isEmpty)
            const EmptyState(
              icon: Icons.music_note_rounded,
              title: 'This collection has no tracks',
            )
          else if (loaded)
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

class _CompactCollectionBar extends StatelessWidget {
  final double topPad;
  final String title;
  final ValueNotifier<double> progress;
  final List<Widget> actions;

  const _CompactCollectionBar({
    required this.topPad,
    required this.title,
    required this.progress,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ValueListenableBuilder<double>(
      valueListenable: progress,
      builder: (context, t, _) {
        final sigma = 18.0 * t;
        return SizedBox(
          height: topPad + 56,
          child: Stack(
            children: [
              Positioned.fill(
                child: t <= 0.01
                    ? const SizedBox.shrink()
                    : ClipRect(
                        child: BackdropFilter(
                          filter: ui.ImageFilter.blur(
                            sigmaX: sigma,
                            sigmaY: sigma,
                          ),
                          child: ColoredBox(
                            color: scheme.surfaceContainerHigh
                                .withValues(alpha: 0.62 * t),
                          ),
                        ),
                      ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(12, topPad, 12, 0),
                child: SizedBox(
                  height: 56,
                  child: Row(
                    children: [
                      _FloatingBarButton(
                        tooltip: 'Back',
                        icon: Icons.arrow_back_rounded,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Opacity(
                          opacity: t,
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                      for (var i = 0; i < actions.length; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        actions[i],
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _FloatingBarButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final Color? iconColor;
  final VoidCallback onPressed;

  const _FloatingBarButton({
    required this.tooltip,
    required this.icon,
    this.iconColor,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.72),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Icon(
              icon,
              size: 21,
              color: iconColor ?? scheme.onSurface,
            ),
          ),
        ),
      ),
    );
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
