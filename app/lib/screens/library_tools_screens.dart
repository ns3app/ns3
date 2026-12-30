import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../play.dart';
import '../services/audio_tagger.dart';
import '../services/downloads_manager.dart';
import '../services/library_dedup.dart';
import '../services/library_stats.dart';
import '../services/library_store.dart';
import '../services/local_library_service.dart';
import '../services/player_controller.dart';
import '../services/playlist_transfer.dart';
import '../services/song_cache.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/frosted_popup.dart';
import 'listening_rewind_screen.dart';
import 'smart_playlist_screens.dart';

String _toolError(Object error) {
  final text = error is Exception
      ? '$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')
      : '$error';
  return text.trim().isEmpty ? 'Unknown error' : text.trim();
}

/* ----------------------------- Playlist transfer -------------------------- */

Future<void> showPlaylistImportSheet(BuildContext context) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final result = await showFrostedPopup<PlaylistImportResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const _PlaylistImportSheet(),
  );
  if (result == null) return;
  messenger?.showSnackBar(
    SnackBar(content: Text('Imported "${result.name}" • ${result.summary}')),
  );
}

class _PlaylistImportSheet extends StatefulWidget {
  const _PlaylistImportSheet();

  @override
  State<_PlaylistImportSheet> createState() => _PlaylistImportSheetState();
}

class _PlaylistImportSheetState extends State<_PlaylistImportSheet> {
  final PlaylistTransferService _service = PlaylistTransferService();
  final TextEditingController _controller = TextEditingController();
  late final Future<List<File>> _exportsFuture;
  bool _busy = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _exportsFuture = _service.listExportFiles();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (!mounted) return;
    if (text.trim().isEmpty) {
      setState(() => _error = 'Clipboard is empty');
      return;
    }
    _controller.text = text;
    setState(() => _error = '');
  }

  Future<void> _loadExport(File file) async {
    try {
      final text = await file.readAsString();
      if (!mounted) return;
      _controller.text = text;
      setState(() => _error = '');
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Could not read export: ${_toolError(error)}');
    }
  }

  Future<void> _import() async {
    if (_busy) return;
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'Paste playlist JSON or M3U content first');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final known = collectSmartPlaylistPool();
      final parsed = _service.parseImport(text, knownTracks: known);
      if (parsed.tracks.isEmpty) {
        throw const FormatException('No playable tracks found in playlist');
      }
      final playlist = await LibraryStore.instance.createPlaylist(
        parsed.name,
        initialTracks: parsed.tracks,
      );
      if (!mounted) return;
      Navigator.of(context).pop(
        PlaylistImportResult(
          name: playlist.name,
          tracks: parsed.tracks,
          resolvedTracks: parsed.resolvedTracks,
          unresolvedTracks: parsed.unresolvedTracks,
          warnings: parsed.warnings,
          format: parsed.format,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = _toolError(error);
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.88,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Import playlist',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                Text(
                  'Accepts ns3 JSON, M3U/M3U8 playlists, or files exported by ns3. '
                  'Tracks already in your library are matched automatically.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _controller,
                  minLines: 6,
                  maxLines: 12,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: const InputDecoration(
                    labelText: 'Playlist content',
                    hintText: '#EXTM3U\n#EXTINF:...\n...',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
                if (_error.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _paste,
                      icon: const Icon(Icons.paste_rounded, size: 18),
                      label: const Text('Paste'),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _import,
                        icon: _busy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.playlist_add_rounded, size: 18),
                        label: Text(_busy ? 'Importing…' : 'Import playlist'),
                      ),
                    ),
                  ],
                ),
                FutureBuilder<List<File>>(
                  future: _exportsFuture,
                  builder: (context, snapshot) {
                    final files = snapshot.data ?? const <File>[];
                    if (files.isEmpty) return const SizedBox.shrink();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 18),
                        Text(
                          'Saved exports',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        for (final file in files.take(6))
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            leading: Icon(
                              file.path.endsWith('.json')
                                  ? Icons.data_object_rounded
                                  : Icons.playlist_play_rounded,
                            ),
                            title: Text(
                              file.uri.pathSegments.last,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(file.path),
                            trailing:
                                const Icon(Icons.download_rounded, size: 18),
                            onTap: () => _loadExport(file),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> exportPlaylistFromUi(
  BuildContext context,
  UserPlaylist playlist,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final List<PlaylistExportResult> results;
  try {
    results = await PlaylistTransferService().writeExports(playlist);
  } catch (error) {
    messenger?.showSnackBar(
      SnackBar(content: Text('Export failed: $error')),
    );
    return;
  }
  if (!context.mounted) return;
  await showFrostedPopup<void>(
    context: context,
    useSafeArea: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Export "${playlist.name}"',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              Text(
                'Saved in the app-private exports folder. Copy either format to '
                'move it to another app or device.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              for (final result in results)
                Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  elevation: 0,
                  color: theme.colorScheme.surfaceContainerHigh,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                result.format.toUpperCase(),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: result.content),
                                );
                                if (sheetContext.mounted) {
                                  Navigator.pop(sheetContext);
                                }
                                messenger?.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Copied ${result.format.toUpperCase()} to clipboard',
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.copy_rounded, size: 18),
                              label: const Text('Copy'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        SelectableText(
                          result.savedPath ?? '',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${result.content.length} characters • '
                          '${playlist.tracks.length} tracks',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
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

/* ------------------------------- Listening stats -------------------------- */

class ListeningStatsScreen extends StatefulWidget {
  const ListeningStatsScreen({super.key});

  @override
  State<ListeningStatsScreen> createState() => _ListeningStatsScreenState();
}

class _ListeningStatsScreenState extends State<ListeningStatsScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(LocalLibraryService.instance.init());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Listening stats')),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          LibraryStore.instance,
          DownloadsManager.instance,
          LocalLibraryService.instance,
          PlayerController.instance,
        ]),
        builder: (context, _) {
          final store = LibraryStore.instance;
          final downloaded = DownloadsManager.instance.entries
              .where((entry) => entry.isCompleted)
              .map((entry) => entry.track)
              .toList(growable: false);
          final local = LocalLibraryService.instance.tracks;
          final stats = LibraryStats.compute(
            libraryTracks: store.libraryTracks,
            liked: store.liked,
            recent: store.recent,
            playStats: store.playStats,
            downloaded: downloaded,
            local: local,
            playlistCount: store.playlists.length,
            smartPlaylistCount: store.smartPlaylists.length,
          );
          final topTracks =
              stats.topTracks.map((entry) => entry.track).toList();
          final playingId = PlayerController.instance.current?.id;

          return ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              8,
              16,
              MediaQuery.paddingOf(context).bottom + 32,
            ),
            children: [
              const ListeningRewindEntry(),
              const SizedBox(height: 16),
              LayoutBuilder(
                builder: (context, constraints) {
                  final width = (constraints.maxWidth - 10) / 2;
                  Widget card(
                    IconData icon,
                    String label,
                    String value, {
                    String? detail,
                  }) {
                    return SizedBox(
                      width: width,
                      child: Card(
                        margin: EdgeInsets.zero,
                        elevation: 0,
                        color: scheme.surfaceContainer,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(icon, size: 20, color: scheme.primary),
                              const SizedBox(height: 8),
                              Text(
                                value,
                                style: theme.textTheme.headlineSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.4,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                label,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (detail != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  detail,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  }

                  return Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      card(
                        Icons.play_circle_outline_rounded,
                        'Total plays',
                        '${stats.totalPlays}',
                        detail: '${stats.uniquePlayed} unique tracks',
                      ),
                      card(
                        Icons.schedule_rounded,
                        'Listening time',
                        stats.listeningLabel,
                        detail: '${stats.completedPlays} completed plays',
                      ),
                      card(
                        Icons.task_alt_rounded,
                        'Completion rate',
                        '${(stats.completionRate * 100).round()}%',
                        detail: '${stats.skipCount} skips',
                      ),
                      card(
                        Icons.favorite_rounded,
                        'Liked songs',
                        '${stats.likedCount}',
                        detail: '${stats.libraryTrackCount} library songs',
                      ),
                      card(
                        Icons.queue_music_rounded,
                        'Playlists',
                        '${stats.playlistCount}',
                        detail: '${stats.smartPlaylistCount} smart',
                      ),
                      card(
                        Icons.offline_pin_rounded,
                        'Offline & local',
                        '${stats.downloadedCount} / ${stats.localCount}',
                        detail: 'downloaded / local files',
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 22),
              _StatsSection(
                title: 'Most played tracks',
                icon: Icons.leaderboard_rounded,
              ),
              if (stats.topTracks.isEmpty)
                _StatsEmpty(
                  text: 'Play some music and your top tracks will appear here.',
                )
              else
                Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  color: scheme.surfaceContainer,
                  child: Column(
                    children: [
                      for (var i = 0; i < stats.topTracks.length; i++) ...[
                        if (i > 0)
                          const Divider(height: 1, indent: 72, endIndent: 12),
                        Builder(
                          builder: (context) {
                            final entry = stats.topTracks[i];
                            final track = entry.track;
                            return ListTile(
                              contentPadding: const EdgeInsets.fromLTRB(
                                12,
                                2,
                                14,
                                2,
                              ),
                              leading: SizedBox(
                                width: 44,
                                height: 44,
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    CoverArt(
                                        url: track.images, size: 44, radius: 8),
                                    if (playingId == track.id)
                                      Container(
                                        width: 44,
                                        height: 44,
                                        decoration: BoxDecoration(
                                          color: Colors.black54,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: const Icon(
                                          Icons.graphic_eq_rounded,
                                          color: Colors.white,
                                          size: 20,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              title: Text(
                                track.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(
                                [
                                  if (track.artists.isNotEmpty) track.artists,
                                  '${entry.stat.playCount} '
                                      '${entry.stat.playCount == 1 ? 'play' : 'plays'}',
                                  if (entry.stat.completedCount > 0)
                                    '${entry.stat.completedCount} completed',
                                ].join(' • '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => playTrack(
                                context,
                                track,
                                queue: topTracks,
                                index: i,
                                contextLabel: 'Most played',
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 22),
              _StatsSection(
                title: 'Top artists',
                icon: Icons.mic_external_on_rounded,
              ),
              if (stats.topArtists.isEmpty)
                _StatsEmpty(
                    text: 'Artists you listen to most will appear here.')
              else
                Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  color: scheme.surfaceContainer,
                  child: Column(
                    children: [
                      for (var i = 0; i < stats.topArtists.length; i++) ...[
                        if (i > 0)
                          const Divider(height: 1, indent: 56, endIndent: 12),
                        ListTile(
                          dense: true,
                          contentPadding:
                              const EdgeInsets.fromLTRB(16, 0, 16, 0),
                          leading: CircleAvatar(
                            radius: 16,
                            backgroundColor: scheme.secondaryContainer,
                            foregroundColor: scheme.onSecondaryContainer,
                            child: Text(
                              '${i + 1}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          title: Text(
                            stats.topArtists[i].artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          trailing: Text(
                            '${stats.topArtists[i].playCount} plays',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 22),
              _StatsSection(title: 'Genres', icon: Icons.category_rounded),
              if (stats.genres.isEmpty)
                _StatsEmpty(
                    text: 'Add genre metadata to songs to see breakdowns.')
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final genre in stats.genres)
                      Chip(
                        label: Text(
                          '${genre.genre} • ${genre.trackCount}',
                        ),
                      ),
                  ],
                ),
              const SizedBox(height: 22),
              _StatsSection(
                title: 'Recently played',
                icon: Icons.history_rounded,
              ),
              if (stats.recent.isEmpty)
                _StatsEmpty(text: 'Your recent plays will show up here.')
              else
                Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  color: scheme.surfaceContainer,
                  child: Column(
                    children: [
                      for (var i = 0; i < stats.recent.length; i++)
                        ListTile(
                          dense: true,
                          contentPadding:
                              const EdgeInsets.fromLTRB(12, 0, 14, 0),
                          leading: CoverArt(
                            url: stats.recent[i].images,
                            size: 38,
                            radius: 8,
                          ),
                          title: Text(
                            stats.recent[i].name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            stats.recent[i].artists,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => playTrack(
                            context,
                            stats.recent[i],
                            queue: stats.recent,
                            index: i,
                            contextLabel: 'Recently played',
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _StatsSection extends StatelessWidget {
  final String title;
  final IconData icon;

  const _StatsSection({required this.title, required this.icon});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatsEmpty extends StatelessWidget {
  final String text;

  const _StatsEmpty({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/* ------------------------------ Duplicate cleanup ------------------------- */

class DuplicateCleanupScreen extends StatefulWidget {
  const DuplicateCleanupScreen({super.key});

  @override
  State<DuplicateCleanupScreen> createState() => _DuplicateCleanupScreenState();
}

class _DuplicateCleanupScreenState extends State<DuplicateCleanupScreen> {
  static const LibraryDedupService _dedup = LibraryDedupService();
  final Map<String, String> _keptByGroup = {};

  @override
  void initState() {
    super.initState();
    unawaited(LocalLibraryService.instance.init());
  }

  String _trackKey(Track track) => '${track.source}|${track.id}';

  String _groupKey(DuplicateGroup group) {
    final keys = group.tracks.map(_trackKey).toList()..sort();
    return keys.join('|');
  }

  Future<void> _removeGroup(DuplicateGroup group, String keepKey) async {
    final kept = group.tracks.firstWhere(
      (track) => _trackKey(track) == keepKey,
      orElse: () => group.tracks.first,
    );
    final ids = <String>{
      for (final track in group.tracks)
        if (_trackKey(track) != keepKey && track.id != kept.id) track.id,
    };
    if (ids.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'These entries share the same track ID across sources and cannot be removed separately.',
          ),
        ),
      );
      return;
    }
    await LibraryStore.instance.removeTracks(ids);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Removed ${ids.length} duplicate '
          '${ids.length == 1 ? 'entry' : 'entries'} from your library',
        ),
      ),
    );
  }

  Future<void> _removeAll(List<DuplicateGroup> groups) async {
    var entries = 0;
    final keptIds = <String>{};
    final candidates = <String>{};
    for (final group in groups) {
      final key = _keptByGroup[_groupKey(group)] ??
          _trackKey(
              group.tracks[LibraryDedupService.recommendedKeepIndex(group)]);
      final kept = group.tracks.firstWhere(
        (track) => _trackKey(track) == key,
        orElse: () => group.tracks.first,
      );
      keptIds.add(kept.id);
      for (final track in group.tracks) {
        if (_trackKey(track) == key || track.id == kept.id) continue;
        candidates.add(track.id);
      }
    }
    final ids = candidates.difference(keptIds);
    entries = ids.length;
    if (ids.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clean up duplicates?'),
        content: Text(
          'Remove $entries duplicate references from liked songs, recents and '
          'playlists? Audio files will stay on your device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Clean up'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await LibraryStore.instance.removeTracks(ids);
    if (!mounted) return;
    _keptByGroup.clear();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Removed $entries duplicate '
          '${entries == 1 ? 'entry' : 'entries'}. Audio files were kept.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Duplicate cleanup')),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          LibraryStore.instance,
          DownloadsManager.instance,
          LocalLibraryService.instance,
        ]),
        builder: (context, _) {
          final pool = collectSmartPlaylistPool();
          final groups = _dedup.findDuplicates(pool);
          if (groups.isEmpty) {
            return const EmptyState(
              icon: Icons.verified_rounded,
              title: 'No duplicates found',
              subtitle: 'Duplicates are matched by exact ISRC first, then by '
                  'normalized title, artist and duration (within 5 seconds)',
            );
          }
          final totalDuplicates = groups.fold<int>(
            0,
            (sum, group) => sum + group.tracks.length - 1,
          );
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${groups.length} '
                            '${groups.length == 1 ? 'duplicate group' : 'duplicate groups'} '
                            '• $totalDuplicates extra '
                            '${totalDuplicates == 1 ? 'copy' : 'copies'}',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Cleanup removes references from liked songs, '
                            'recents and playlists. Files are never deleted.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.tonalIcon(
                      onPressed: () => _removeAll(groups),
                      icon:
                          const Icon(Icons.cleaning_services_rounded, size: 18),
                      label: const Text('Clean all'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  padding: EdgeInsets.fromLTRB(
                    12,
                    10,
                    12,
                    MediaQuery.paddingOf(context).bottom + 32,
                  ),
                  itemCount: groups.length,
                  itemBuilder: (context, groupIndex) {
                    final group = groups[groupIndex];
                    final groupKey = _groupKey(group);
                    final recommended = _trackKey(
                      group.tracks[
                          LibraryDedupService.recommendedKeepIndex(group)],
                    );
                    final selected = _keptByGroup[groupKey] ?? recommended;
                    final keepKey = group.tracks.any(
                      (track) => _trackKey(track) == selected,
                    )
                        ? selected
                        : recommended;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      elevation: 0,
                      color: scheme.surfaceContainer,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              child: Row(
                                children: [
                                  Icon(
                                    group.reason == DuplicateMatchReason.isrc
                                        ? Icons.fingerprint_rounded
                                        : Icons.content_copy_rounded,
                                    size: 18,
                                    color: scheme.primary,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      group.reason == DuplicateMatchReason.isrc
                                          ? 'Matches ISRC ${group.isrc}'
                                          : 'Similar title, artist & duration',
                                      style:
                                          theme.textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    '${group.tracks.length} copies',
                                    style:
                                        theme.textTheme.labelMedium?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 6),
                            for (final track in group.tracks)
                              _DuplicateTrackTile(
                                track: track,
                                keyValue: _trackKey(track),
                                selectedKey: keepKey,
                                isRecommended: _trackKey(track) == recommended,
                                onSelect: () => setState(
                                  () =>
                                      _keptByGroup[groupKey] = _trackKey(track),
                                ),
                              ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                onPressed: group.tracks.length > 1
                                    ? () => _removeGroup(group, keepKey)
                                    : null,
                                icon: const Icon(
                                  Icons.delete_sweep_outlined,
                                  size: 18,
                                ),
                                label: Text(
                                  'Remove ${group.tracks.length - 1} '
                                  '${group.tracks.length - 1 == 1 ? 'duplicate' : 'duplicates'}',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _DuplicateTrackTile extends StatelessWidget {
  final Track track;
  final String keyValue;
  final String selectedKey;
  final bool isRecommended;
  final VoidCallback onSelect;

  const _DuplicateTrackTile({
    required this.track,
    required this.keyValue,
    required this.selectedKey,
    required this.isRecommended,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = keyValue == selectedKey;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onSelect,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
              size: 22,
            ),
            const SizedBox(width: 10),
            CoverArt(url: track.images, size: 44, radius: 8),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          track.name.isEmpty ? 'Untitled' : track.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (isRecommended)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            'Best',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onPrimaryContainer,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (track.artists.isNotEmpty) track.artists,
                      if (track.albumName.isNotEmpty) track.albumName,
                    ].join(' • '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (track.source.isNotEmpty) track.source,
                      track.id,
                      if (track.durationMs > 0) track.durationLabel,
                      if (track.isrc.trim().isNotEmpty) track.isrc.trim(),
                      if (track.filePath.trim().isNotEmpty) 'local file',
                    ].join(' • '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/* --------------------------------- Local retag ---------------------------- */

Future<LocalAudioFile?> showLocalRetagScreen(
  BuildContext context,
  LocalAudioFile file,
) {
  return Navigator.of(context).push<LocalAudioFile>(
    MaterialPageRoute(builder: (_) => LocalRetagScreen(file: file)),
  );
}

class LocalRetagScreen extends StatefulWidget {
  final LocalAudioFile file;

  const LocalRetagScreen({super.key, required this.file});

  @override
  State<LocalRetagScreen> createState() => _LocalRetagScreenState();
}

class _LocalRetagScreenState extends State<LocalRetagScreen> {
  late final TextEditingController _name;
  late final TextEditingController _artists;
  late final TextEditingController _album;
  late final TextEditingController _albumArtist;
  late final TextEditingController _genre;
  late final TextEditingController _releaseDate;
  late final TextEditingController _trackNumber;
  late final TextEditingController _totalTracks;
  late final TextEditingController _discNumber;
  late final TextEditingController _totalDiscs;
  late final TextEditingController _label;
  late final TextEditingController _composer;
  late final TextEditingController _copyright;
  late final TextEditingController _isrc;
  late final TextEditingController _upc;
  late final TextEditingController _comment;
  late final TextEditingController _lyrics;
  late bool _explicit;
  bool _loadingTags = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final track = widget.file.track;
    _name = TextEditingController(text: track.name);
    _artists = TextEditingController(text: track.artists);
    _album = TextEditingController(text: track.albumName);
    _albumArtist = TextEditingController(text: track.albumArtist);
    _genre = TextEditingController(text: track.genre);
    _releaseDate = TextEditingController(text: track.releaseDate);
    _trackNumber = TextEditingController(
      text: track.trackNumber > 0 ? '${track.trackNumber}' : '',
    );
    _totalTracks = TextEditingController(
      text: track.totalTracks > 0 ? '${track.totalTracks}' : '',
    );
    _discNumber = TextEditingController(
      text: track.discNumber > 0 ? '${track.discNumber}' : '',
    );
    _totalDiscs = TextEditingController(
      text: track.totalDiscs > 0 ? '${track.totalDiscs}' : '',
    );
    _label = TextEditingController(text: track.label);
    _composer = TextEditingController(text: track.composer);
    _copyright = TextEditingController(text: track.copyright);
    _isrc = TextEditingController(text: track.isrc);
    _upc = TextEditingController(text: track.upc);
    _comment = TextEditingController(text: track.comment);
    _lyrics = TextEditingController();
    _explicit = track.explicit;
    _loadEmbeddedExtras();
  }

  Future<void> _loadEmbeddedExtras() async {
    if (widget.file.filePath.trim().isEmpty) return;
    setState(() => _loadingTags = true);
    AudioTagData? tags;
    try {
      tags = await LocalLibraryService.instance.readFileTags(
        widget.file.filePath,
      );
    } catch (_) {
      tags = null;
    }
    if (!mounted) return;
    setState(() {
      _loadingTags = false;
      if (tags != null) {
        if (_lyrics.text.trim().isEmpty && tags.lyrics.trim().isNotEmpty) {
          _lyrics.text = tags.lyrics.trim();
        }
        if (_name.text.trim().isEmpty && tags.title.isNotEmpty) {
          _name.text = tags.title;
        }
        if (_artists.text.trim().isEmpty && tags.artist.isNotEmpty) {
          _artists.text = tags.artist;
        }
        if (_album.text.trim().isEmpty && tags.album.isNotEmpty) {
          _album.text = tags.album;
        }
      }
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _artists.dispose();
    _album.dispose();
    _albumArtist.dispose();
    _genre.dispose();
    _releaseDate.dispose();
    _trackNumber.dispose();
    _totalTracks.dispose();
    _discNumber.dispose();
    _totalDiscs.dispose();
    _label.dispose();
    _composer.dispose();
    _copyright.dispose();
    _isrc.dispose();
    _upc.dispose();
    _comment.dispose();
    _lyrics.dispose();
    super.dispose();
  }

  int _intOf(TextEditingController controller) =>
      int.tryParse(controller.text.trim()) ?? 0;

  Future<void> _save() async {
    if (_saving) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      _showError('Title cannot be empty');
      return;
    }
    setState(() => _saving = true);
    try {
      final base = widget.file.track;
      final updated = base.copyWith(
        id: base.id,
        name: name,
        artists: _artists.text.trim(),
        albumName: _album.text.trim(),
        albumArtist: _albumArtist.text.trim(),
        genre: _genre.text.trim(),
        releaseDate: _releaseDate.text.trim(),
        trackNumber: _intOf(_trackNumber),
        totalTracks: _intOf(_totalTracks),
        discNumber: _intOf(_discNumber),
        totalDiscs: _intOf(_totalDiscs),
        label: _label.text.trim(),
        composer: _composer.text.trim(),
        copyright: _copyright.text.trim(),
        isrc: _isrc.text.trim().toUpperCase(),
        upc: _upc.text.trim(),
        comment: _comment.text.trim(),
        explicit: _explicit,
        source: 'local',
        filePath: widget.file.filePath,
      );
      final lyrics = _lyrics.text.trim();
      final saved = await LocalLibraryService.instance.retagFile(
        file: widget.file,
        updatedTrack: updated,
        lyrics: lyrics.isEmpty ? null : lyrics,
      );
      await LibraryStore.instance.updateTrack(saved.track, overwrite: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Saved tags to ${saved.extensionLabel} file',
          ),
        ),
      );
      Navigator.of(context).pop(saved);
    } catch (error) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Could not write tags'),
          content: Text(
            '${_toolError(error)}\n\n'
            'Android scoped storage can prevent apps from modifying audio files '
            'outside app-private folders. Playback and metadata in ns3 stay '
            'unchanged.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    TextInputType? keyboardType,
    int maxLines = 1,
    String? helper,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: controller,
        keyboardType: keyboardType,
        maxLines: maxLines,
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _numberPair(
    String labelA,
    TextEditingController a,
    String labelB,
    TextEditingController b,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: a,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: labelA,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: b,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: labelB,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final file = widget.file;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Edit tags'),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Saving…' : 'Save'),
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          MediaQuery.paddingOf(context).bottom + 32,
        ),
        children: [
          Card(
            margin: const EdgeInsets.only(bottom: 16),
            elevation: 0,
            color: scheme.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CoverArt(
                        url: file.track.images,
                        size: 54,
                        radius: 10,
                        fallback: Icons.audio_file_outlined,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              file.track.name.isEmpty
                                  ? 'Local audio'
                                  : file.track.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                file.extensionLabel,
                                if (file.bitrateKbps > 0)
                                  '${file.bitrateKbps} kbps',
                                if (file.sampleRate > 0)
                                  '${(file.sampleRate / 1000).toStringAsFixed(1)} kHz',
                                if (file.sizeBytes > 0)
                                  formatBytes(file.sizeBytes),
                              ].join(' • '),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SelectableText(
                    file.filePath.isEmpty
                        ? 'No readable file path'
                        : file.filePath,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (file.tagError.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Last scan note: ${file.tagError}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Text(
            'Tags are written directly to the audio file with lofty. On Android '
            '11+ files on scoped storage may be read-only.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 16),
          _field('Title', _name),
          _field('Artist', _artists),
          _field('Album', _album),
          _field('Album artist', _albumArtist),
          _numberPair('Track #', _trackNumber, 'Track total', _totalTracks),
          _numberPair('Disc #', _discNumber, 'Disc total', _totalDiscs),
          _field('Genre', _genre),
          _field('Release date / year', _releaseDate),
          _field('Label', _label),
          _field('Composer', _composer),
          _field('Copyright', _copyright),
          _field('ISRC', _isrc),
          _field('UPC', _upc),
          _field('Comment', _comment, maxLines: 2),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Explicit content'),
            subtitle: const Text(
              'Written where the file format supports the advisory flag',
            ),
            value: _explicit,
            onChanged: (value) => setState(() => _explicit = value),
          ),
          const SizedBox(height: 8),
          if (_loadingTags)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          _field(
            'Lyrics',
            _lyrics,
            maxLines: 8,
            helper: 'Embedded as unsynced lyrics when the format supports it. '
                'Leave blank to keep existing lyrics.',
          ),
        ],
      ),
    );
  }
}
