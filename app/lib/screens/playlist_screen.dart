import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models.dart';
import '../play.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../services/provider_guard.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/download_actions.dart';
import '../widgets/playing_bars.dart';
import '../widgets/track_menu.dart';
import 'library_tools_screens.dart';

/// Detail screen for a user-created local playlist.
class PlaylistScreen extends StatefulWidget {
  final String playlistId;

  const PlaylistScreen({super.key, required this.playlistId});

  @override
  State<PlaylistScreen> createState() => _PlaylistScreenState();
}

class _PlaylistScreenState extends State<PlaylistScreen>
    with CollapsingHeaderScroll {
  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.viewPaddingOf(context).top;
    return ListenableBuilder(
      listenable: Listenable.merge([
        LibraryStore.instance,
        PlayerController.instance,
      ]),
      builder: (context, _) {
        final playlist = LibraryStore.instance.playlistById(widget.playlistId);
        if (playlist == null) {
          return Scaffold(
            body: Stack(
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.only(top: topPad + 120),
                    child: const EmptyState(
                      icon: Icons.queue_music_rounded,
                      title: 'Playlist not found',
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: BigHeader(
                    title: 'Playlist',
                    progress: headerProgress,
                    leading: const BigHeaderBackButton(),
                  ),
                ),
              ],
            ),
          );
        }

        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final tracks = playlist.tracks;
        final cover = tracks.isNotEmpty ? tracks.first.images : '';
        final totalLabel = formatTotalDuration(tracks);
        final playingId = PlayerController.instance.current?.id;
        final messenger = ScaffoldMessenger.maybeOf(context);

        return Scaffold(
          body: NotificationListener<ScrollNotification>(
            onNotification: onHeaderScroll,
            child: Stack(
              children: [
                if (cover.isNotEmpty)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: topPad + 400,
                    child: ClipRect(
                      child: RepaintBoundary(
                        child: ArtworkBackdrop(url: cover, blur: 52),
                      ),
                    ),
                  ),
                Positioned.fill(
                  child: tracks.isEmpty
                      ? Padding(
                          padding: EdgeInsets.only(top: topPad + 120),
                          child: const EmptyState(
                            icon: Icons.music_note_rounded,
                            title: 'No songs in this playlist',
                            subtitle:
                                'Use any song\'s 3-dot menu and choose "Add to playlist"',
                          ),
                        )
                      : ReorderableListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(
                            parent: BouncingScrollPhysics(),
                          ),
                          padding: EdgeInsets.fromLTRB(
                            0,
                            topPad + 128,
                            0,
                            MediaQuery.paddingOf(context).bottom + 32,
                          ),
                  onReorder: (oldIndex, newIndex) => LibraryStore.instance
                      .reorderPlaylistTrack(playlist.id, oldIndex, newIndex),
                  buildDefaultDragHandles: false,
                  header: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
                    child: Column(
                      children: [
                        CoverArt(
                          url: cover,
                          size: 164,
                          radius: 26,
                          elevated: true,
                          fallback: Icons.queue_music_rounded,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          playlist.name,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${tracks.length} '
                          '${tracks.length == 1 ? 'song' : 'songs'}'
                          '${totalLabel.isNotEmpty ? ' • $totalLabel' : ''}',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: () => playTrack(
                                  context,
                                  tracks.first,
                                  queue: tracks,
                                  index: 0,
                                  contextLabel: 'Playlist • ${playlist.name}',
                                ),
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: const Text('Play all'),
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size.fromHeight(48),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton.tonalIcon(
                                onPressed: () {
                                  final c = PlayerController.instance;
                                  if (!c.shuffle) c.toggleShuffle();
                                  final idx = math.Random().nextInt(
                                    tracks.length,
                                  );
                                  playTrack(
                                    context,
                                    tracks[idx],
                                    queue: tracks,
                                    index: idx,
                                    contextLabel: 'Playlist • ${playlist.name}',
                                  );
                                },
                                icon: const Icon(Icons.shuffle_rounded),
                                label: const Text('Shuffle'),
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size.fromHeight(48),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  itemCount: tracks.length,
                  itemBuilder: (context, index) {
                    final track = tracks[index];
                    var occ = 0;
                    for (var i = 0; i < index; i++) {
                      if (tracks[i].id == track.id &&
                          tracks[i].source == track.source) {
                        occ++;
                      }
                    }
                    final isCurrent = playingId == track.id;
                    return Dismissible(
                      key: ValueKey(
                        'pl-${playlist.id}-${track.source}|${track.id}#$occ',
                      ),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        color: scheme.errorContainer,
                        child: Icon(
                          Icons.delete_outline_rounded,
                          color: scheme.onErrorContainer,
                        ),
                      ),
                      onDismissed: (_) {
                        LibraryStore.instance.removeTrackFromPlaylist(
                          playlist.id,
                          index,
                        );
                        messenger
                          ?..clearSnackBars()
                          ..showSnackBar(
                            SnackBar(
                              content: Text('Removed "${track.name}"'),
                              action: SnackBarAction(
                                label: 'Undo',
                                onPressed: () {
                                  LibraryStore.instance.insertTrackIntoPlaylist(
                                    playlist.id,
                                    index,
                                    track,
                                  );
                                },
                              ),
                            ),
                          );
                      },
                      child: Material(
                        color: isCurrent
                            ? scheme.secondaryContainer.withValues(alpha: 0.45)
                            : Colors.transparent,
                        child: ListTile(
                          contentPadding: const EdgeInsets.only(
                            left: 16,
                            right: 4,
                          ),
                          leading: CoverArt(
                          url: track.images,
                          size: 48,
                          radius: 12,
                        ),
                        title: Text(
                          track.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight:
                                isCurrent ? FontWeight.w800 : FontWeight.w600,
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
                            if (isCurrent)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: PlayingBars(
                                  playing: PlayerController.instance.playing,
                                  size: 16,
                                ),
                              ),
                            ReorderableDragStartListener(
                              index: index,
                              child: const Padding(
                                padding: EdgeInsets.all(8),
                                child: Icon(
                                  Icons.drag_handle_rounded,
                                  size: 20,
                                ),
                              ),
                            ),
                            TrackMenuButton(
                              track: track,
                              queue: tracks,
                              index: index,
                              contextLabel: 'Playlist • ${playlist.name}',
                            ),
                          ],
                        ),
                        onTap: () => playTrack(
                          context,
                          track,
                          queue: tracks,
                          index: index,
                          contextLabel: 'Playlist • ${playlist.name}',
                        ),
                      ),
                      ),
                    );
                  },
                ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: BigHeader(
                    title: playlist.name,
                    progress: headerProgress,
                    leading: const BigHeaderBackButton(),
                    collapsedTrailingReserve: 52.0,
                    trailing: PopupMenuButton<String>(
                      onSelected: (action) async {
                        if (action == 'download_all') {
                          await downloadTracksFromUi(
                            context,
                            tracks,
                            label: playlist.name,
                          );
                        } else if (action == 'export') {
                          await exportPlaylistFromUi(context, playlist);
                        } else if (action == 'rename') {
                          await showRenamePlaylistDialog(context, playlist);
                        } else if (action == 'delete') {
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (dialogCtx) => AlertDialog(
                              title: const Text('Delete playlist?'),
                              content: Text(
                                'Delete "${playlist.name}" from your library?',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(dialogCtx, false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () =>
                                      Navigator.pop(dialogCtx, true),
                                  child: const Text('Delete'),
                                ),
                              ],
                            ),
                          );
                          if (confirm == true) {
                            await LibraryStore.instance
                                .deletePlaylist(playlist.id);
                            if (context.mounted) Navigator.of(context).pop();
                          }
                        }
                      },
                      itemBuilder: (_) => [
                        if (tracks.any(
                          (track) =>
                              !track.id.startsWith('local:') &&
                              !isOnlineOnlySource(track.source),
                        ))
                          const PopupMenuItem(
                            value: 'download_all',
                            child: Row(
                              children: [
                                Icon(Icons.download_rounded, size: 20),
                                SizedBox(width: 12),
                                Text('Download all'),
                              ],
                            ),
                          ),
                        const PopupMenuItem(
                          value: 'export',
                          child: Row(
                            children: [
                              Icon(Icons.ios_share_rounded, size: 20),
                              SizedBox(width: 12),
                              Text('Export playlist'),
                            ],
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'rename',
                          child: Row(
                            children: [
                              Icon(Icons.edit_rounded, size: 20),
                              SizedBox(width: 12),
                              Text('Rename'),
                            ],
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'delete',
                          child: Row(
                            children: [
                              Icon(Icons.delete_outline_rounded, size: 20),
                              SizedBox(width: 12),
                              Text('Delete'),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
