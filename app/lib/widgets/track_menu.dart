import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../play.dart';
import '../services/downloads_manager.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../services/provider_guard.dart';
import 'cover_art.dart';
import 'download_actions.dart';
import 'frosted_popup.dart';
import 'lyrics_sheet.dart';
import 'song_details_sheet.dart';

class _TextPromptDialog extends StatefulWidget {
  final String title;
  final String initialText;
  final String hintText;
  final String confirmLabel;

  const _TextPromptDialog({
    required this.title,
    required this.initialText,
    required this.hintText,
    required this.confirmLabel,
  });

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(hintText: widget.hintText),
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// Prompts the user to create a new playlist and returns the created playlist.
Future<UserPlaylist?> showCreatePlaylistDialog(
  BuildContext context, {
  List<Track> initialTracks = const [],
  String? suggestedName,
}) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _TextPromptDialog(
      title: 'New playlist',
      initialText: suggestedName ?? '',
      hintText: 'Playlist name',
      confirmLabel: 'Create',
    ),
  );
  if (name == null || name.trim().isEmpty) return null;
  return LibraryStore.instance.createPlaylist(
    name,
    initialTracks: initialTracks,
  );
}

/// Prompts the user to rename an existing playlist.
Future<void> showRenamePlaylistDialog(
  BuildContext context,
  UserPlaylist playlist,
) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _TextPromptDialog(
      title: 'Rename playlist',
      initialText: playlist.name,
      hintText: 'Playlist name',
      confirmLabel: 'Save',
    ),
  );
  if (name == null || name.trim().isEmpty) return;
  await LibraryStore.instance.renamePlaylist(playlist.id, name);
}

/// Opens a bottom sheet to add [track] to an existing or newly created playlist.
Future<void> showAddToPlaylistSheet(BuildContext context, Track track) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  await showFrostedPopup<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => ListenableBuilder(
      listenable: LibraryStore.instance,
      builder: (context, _) {
        final playlists = LibraryStore.instance.playlists;
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      CoverArt(url: track.images, size: 44, radius: 10),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Add to playlist',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              track.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: scheme.primaryContainer,
                    foregroundColor: scheme.onPrimaryContainer,
                    child: const Icon(Icons.add_rounded),
                  ),
                  title: const Text(
                    'New playlist',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  onTap: () async {
                    Navigator.of(sheetContext).pop();
                    final created = await showCreatePlaylistDialog(
                      context,
                      initialTracks: [track],
                    );
                    if (created != null) {
                      messenger?.showSnackBar(
                        SnackBar(content: Text('Added to "${created.name}"')),
                      );
                    }
                  },
                ),
                if (playlists.isNotEmpty) const Divider(height: 12),
                if (playlists.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 300),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: playlists.length,
                      itemBuilder: (context, index) {
                        final pl = playlists[index];
                        final contains = pl.tracks.any((t) => t.id == track.id);
                        return ListTile(
                          leading: pl.tracks.isNotEmpty
                              ? CoverArt(
                                  url: pl.tracks.first.images,
                                  size: 44,
                                  radius: 10,
                                  fallback: Icons.queue_music_rounded,
                                )
                              : Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(
                                    Icons.queue_music_rounded,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                          title: Text(
                            pl.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '${pl.tracks.length} '
                            '${pl.tracks.length == 1 ? 'song' : 'songs'}',
                          ),
                          trailing: contains
                              ? Icon(
                                  Icons.check_circle_rounded,
                                  color: scheme.primary,
                                )
                              : const Icon(Icons.add_circle_outline_rounded),
                          onTap: () async {
                            Navigator.of(sheetContext).pop();
                            final added = await LibraryStore.instance
                                .addTrackToPlaylist(pl.id, track);
                            messenger?.showSnackBar(
                              SnackBar(
                                content: Text(
                                  added
                                      ? 'Added to "${pl.name}"'
                                      : 'Already in "${pl.name}"',
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Three-dot menu for song rows: play, play next, queue, playlist, like,
/// lyrics, song details, and copy info.
class TrackMenuButton extends StatelessWidget {
  final Track track;
  final List<Track>? queue;
  final int? index;
  final String? contextLabel;
  final bool showToasts;
  final bool startRadio;

  const TrackMenuButton({
    super.key,
    required this.track,
    this.queue,
    this.index,
    this.contextLabel,
    this.showToasts = true,
    this.startRadio = false,
  });

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (btnCtx) => IconButton(
        tooltip: 'Options',
        icon: const Icon(Icons.more_vert_rounded),
        onPressed: () async {
          final liked = LibraryStore.instance.isLiked(track.id);
          final disliked = LibraryStore.instance.isDisliked(track.id);
          final onlineOnly = isOnlineOnlySource(track.source);
          final downloadEntry =
              track.id.startsWith('local:') || onlineOnly
                  ? null
                  : DownloadsManager.instance.entryForTrack(track);
          final action = await showFrostedMenuPopup<String>(
            context: context,
            anchorContext: btnCtx,
            items: [
              const FrostedMenuItem(
                value: 'play',
                icon: Icons.play_arrow_rounded,
                label: 'Play',
              ),
              const FrostedMenuItem(
                value: 'next',
                icon: Icons.queue_play_next_rounded,
                label: 'Play next',
              ),
              const FrostedMenuItem(
                value: 'queue',
                icon: Icons.queue_music_rounded,
                label: 'Add to queue',
              ),
              const FrostedMenuItem(
                value: 'playlist',
                icon: Icons.playlist_add_rounded,
                label: 'Add to playlist',
              ),
              if (onlineOnly)
                FrostedMenuItem(
                  value: 'download',
                  icon: Icons.cloud_outlined,
                  label: 'Online streaming only',
                )
              else if (!track.id.startsWith('local:'))
                FrostedMenuItem(
                  value: 'download',
                  icon: downloadActionIcon(downloadEntry),
                  label: downloadActionLabel(downloadEntry),
                ),
              FrostedMenuItem(
                value: 'like',
                icon: liked
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                label: liked ? 'Remove from liked' : 'Add to liked',
              ),
              FrostedMenuItem(
                value: 'not_interested',
                icon: disliked
                    ? Icons.thumb_down_alt_rounded
                    : Icons.thumb_down_off_alt_rounded,
                label: disliked ? 'Undo not interested' : 'Not interested',
              ),
              const FrostedMenuItem(
                value: 'lyrics',
                icon: Icons.lyrics_outlined,
                label: 'Lyrics',
              ),
              const FrostedMenuItem(
                value: 'details',
                icon: Icons.info_outline_rounded,
                label: 'Song details',
              ),
              const FrostedMenuItem(
                value: 'copy',
                icon: Icons.copy_rounded,
                label: 'Copy song info',
              ),
            ],
          );
          if (action != null && context.mounted) {
            await _handle(context, action);
          }
        },
      ),
    );
  }

  Future<void> _handle(BuildContext context, String action) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (action == 'play') {
      unawaited(
        playTrack(
          context,
          track,
          queue: queue,
          index: index,
          contextLabel: contextLabel,
          startRadio: startRadio,
        ),
      );
    } else if (action == 'next') {
      await PlayerController.instance.playNext(track);
      if (showToasts) {
        messenger?.showSnackBar(
          const SnackBar(content: Text('Added to Play next')),
        );
      }
    } else if (action == 'queue') {
      await PlayerController.instance.enqueue(track);
      if (showToasts) {
        messenger?.showSnackBar(
          const SnackBar(content: Text('Added to queue')),
        );
      }
    } else if (action == 'playlist') {
      await showAddToPlaylistSheet(context, track);
    } else if (action == 'download') {
      await handleTrackDownloadAction(context, track);
    } else if (action == 'like') {
      await LibraryStore.instance.toggleLike(track);
      if (showToasts) {
        final nowLiked = LibraryStore.instance.isLiked(track.id);
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              nowLiked ? 'Added to Liked songs' : 'Removed from Liked songs',
            ),
          ),
        );
      }
    } else if (action == 'not_interested') {
      final hidden = await LibraryStore.instance.toggleNotInterested(track);
      var removedFromQueue = 0;
      if (hidden) {
        removedFromQueue = PlayerController.instance.removeDislikedFromUpcoming(
          track.id,
        );
      }
      if (showToasts) {
        final suffix = removedFromQueue > 0 ? ' • removed from Up next' : '';
        messenger
          ?..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(
                hidden
                    ? "Won't recommend \"${track.name}\"$suffix"
                    : 'Restored "${track.name}" to recommendations',
              ),
              action: SnackBarAction(
                label: 'Undo',
                onPressed: () {
                  unawaited(LibraryStore.instance.toggleNotInterested(track));
                },
              ),
            ),
          );
      }
    } else if (action == 'lyrics') {
      await showLyricsSheet(context, track);
    } else if (action == 'details') {
      await showSongDetailsSheet(context, track);
    } else if (action == 'copy') {
      final info = track.artists.isNotEmpty
          ? '${track.name} — ${track.artists}'
          : track.name;
      await Clipboard.setData(ClipboardData(text: info));
      if (showToasts) {
        messenger?.showSnackBar(
          const SnackBar(content: Text('Song info copied')),
        );
      }
    }
  }
}
