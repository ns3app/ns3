import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models.dart';
import '../play.dart';
import '../routes/card_zoom_route.dart';
import '../services/downloads_manager.dart';
import '../services/library_store.dart';
import '../services/local_library_service.dart';
import '../services/player_controller.dart';
import '../services/smart_playlists.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/frosted_popup.dart';
import '../widgets/glow_button.dart';
import '../widgets/playing_bars.dart';
import '../widgets/track_menu.dart';

const List<String> _smartFieldOrder = [
  'title',
  'artist',
  'album',
  'album_artist',
  'genre',
  'isrc',
  'label',
  'composer',
  'comment',
  'liked',
  'downloaded',
  'local',
  'explicit',
  'playCount',
  'completedCount',
  'skipCount',
  'durationMinutes',
  'releaseYear',
  'lastPlayedDays',
];

const Map<String, String> _smartFieldLabels = {
  'title': 'Title',
  'artist': 'Artist',
  'album': 'Album',
  'album_artist': 'Album artist',
  'genre': 'Genre',
  'isrc': 'ISRC',
  'label': 'Label',
  'composer': 'Composer',
  'comment': 'Comment',
  'liked': 'Liked',
  'downloaded': 'Downloaded offline',
  'local': 'Local file',
  'explicit': 'Explicit',
  'playCount': 'Play count',
  'completedCount': 'Completed plays',
  'skipCount': 'Skips',
  'durationMinutes': 'Duration (min)',
  'releaseYear': 'Release year',
  'lastPlayedDays': 'Days since played',
};

const Map<String, String> _smartOperatorLabels = {
  'contains': 'contains',
  'not_contains': 'does not contain',
  'equals': 'equals',
  'not_equals': 'is not',
  'starts_with': 'starts with',
  'ends_with': 'ends with',
  'is_empty': 'is empty',
  'is_not_empty': 'is not empty',
  'is': 'is',
  'is_not': 'is not',
  'gte': 'at least',
  'lte': 'at most',
  'gt': 'greater than',
  'lt': 'less than',
  'eq': 'equals',
  'within': 'within last (days)',
  'older_than': 'older than (days)',
  'never': 'never played',
  'played': 'played at least once',
};

const List<String> _smartSortOptions = [
  'title',
  'artist',
  'album',
  'playCount',
  'lastPlayed',
  'skipCount',
  'duration',
  'releaseDate',
];

const Map<String, String> _smartSortLabels = {
  'title': 'Title',
  'artist': 'Artist',
  'album': 'Album',
  'playCount': 'Play count',
  'lastPlayed': 'Last played',
  'skipCount': 'Skips',
  'duration': 'Duration',
  'releaseDate': 'Release date',
};

class _SmartFieldSpec {
  final String field;
  final String kind;
  final List<String> operators;

  const _SmartFieldSpec(this.field, this.kind, this.operators);
}

const List<_SmartFieldSpec> _smartFieldSpecs = [
  _SmartFieldSpec('title', 'text', [
    'contains',
    'not_contains',
    'equals',
    'starts_with',
    'ends_with',
    'is_empty',
    'is_not_empty',
  ]),
  _SmartFieldSpec('artist', 'text', [
    'contains',
    'not_contains',
    'equals',
    'starts_with',
    'ends_with',
    'is_empty',
    'is_not_empty',
  ]),
  _SmartFieldSpec('album', 'text', [
    'contains',
    'not_contains',
    'equals',
    'starts_with',
    'ends_with',
  ]),
  _SmartFieldSpec('album_artist', 'text', ['contains', 'equals']),
  _SmartFieldSpec(
      'genre', 'text', ['contains', 'equals', 'is_empty', 'is_not_empty']),
  _SmartFieldSpec('isrc', 'text', ['equals', 'contains']),
  _SmartFieldSpec('label', 'text', ['contains', 'equals']),
  _SmartFieldSpec('composer', 'text', ['contains', 'equals']),
  _SmartFieldSpec('comment', 'text', ['contains', 'not_contains']),
  _SmartFieldSpec('liked', 'bool', ['is', 'is_not']),
  _SmartFieldSpec('downloaded', 'bool', ['is', 'is_not']),
  _SmartFieldSpec('local', 'bool', ['is', 'is_not']),
  _SmartFieldSpec('explicit', 'bool', ['is', 'is_not']),
  _SmartFieldSpec('playCount', 'number', ['gte', 'lte', 'gt', 'lt', 'eq']),
  _SmartFieldSpec('completedCount', 'number', ['gte', 'lte', 'gt', 'lt', 'eq']),
  _SmartFieldSpec('skipCount', 'number', ['gte', 'lte', 'gt', 'lt', 'eq']),
  _SmartFieldSpec('durationMinutes', 'number', ['lte', 'gte', 'gt', 'lt']),
  _SmartFieldSpec('releaseYear', 'number', ['gte', 'lte', 'eq']),
  _SmartFieldSpec(
      'lastPlayedDays', 'days', ['within', 'older_than', 'never', 'played']),
];

_SmartFieldSpec _specFor(String field) => _smartFieldSpecs.firstWhere(
      (spec) => spec.field == field,
      orElse: () => _smartFieldSpecs.first,
    );

String smartFieldLabel(String field) => _smartFieldLabels[field] ?? field;

String smartOperatorLabel(String operator) =>
    _smartOperatorLabels[operator] ?? operator;

String smartRuleSummary(SmartPlaylistRule rule) {
  final field = smartFieldLabel(rule.field);
  final op = smartOperatorLabel(rule.operator);
  final value = rule.value.trim();
  if (rule.operator == 'never' ||
      rule.operator == 'played' ||
      rule.operator == 'is_empty' ||
      rule.operator == 'is_not_empty') {
    return '$field $op';
  }
  if (rule.operator == 'is' || rule.operator == 'is_not') {
    final boolValue = value.toLowerCase() == 'true' ? 'yes' : 'no';
    return '$field $op $boolValue';
  }
  return '$field $op ${value.isEmpty ? '…' : value}';
}

String smartPlaylistSummary(SmartPlaylist playlist) {
  if (playlist.rules.isEmpty) return 'All songs in your library';
  final joiner = playlist.matchAll ? ' AND ' : ' OR ';
  final text = playlist.rules.map(smartRuleSummary).join(joiner);
  return text.length > 90 ? '${text.substring(0, 87)}…' : text;
}

List<Track> collectSmartPlaylistPool() {
  final pool = <String, Track>{};
  void add(Track track) {
    if (track.id.isEmpty) return;
    final key = '${track.source}|${track.id}';
    final existing = pool[key];
    pool[key] = existing == null ? track : existing.mergeMissing(track);
  }

  final store = LibraryStore.instance;
  for (final track in [...store.liked, ...store.recent]) {
    add(track);
  }
  for (final track in store.libraryTracks) {
    add(track);
  }
  for (final entry in DownloadsManager.instance.entries) {
    if (entry.isCompleted) add(entry.track);
  }
  for (final track in LocalLibraryService.instance.tracks) {
    add(track);
  }
  return pool.values.toList(growable: false);
}

SmartPlaylistContext currentSmartPlaylistContext() {
  final store = LibraryStore.instance;
  return SmartPlaylistContext(
    likedIds: store.liked.map((track) => track.id).toSet(),
    downloadedIds: DownloadsManager.instance.entries
        .where((entry) => entry.isCompleted)
        .map((entry) => entry.track.id)
        .toSet(),
    localIds:
        LocalLibraryService.instance.tracks.map((track) => track.id).toSet(),
    playStats: store.playStats,
  );
}

class SmartPlaylistsScreen extends StatefulWidget {
  const SmartPlaylistsScreen({super.key});

  @override
  State<SmartPlaylistsScreen> createState() => _SmartPlaylistsScreenState();
}

class _SmartPlaylistsScreenState extends State<SmartPlaylistsScreen>
    with CollapsingHeaderScroll {
  @override
  void initState() {
    super.initState();
    unawaited(LocalLibraryService.instance.init());
  }

  Future<void> _newPlaylist(SmartPlaylistTemplate? template) async {
    final created = await Navigator.of(context).push<SmartPlaylist>(
      MaterialPageRoute(
        builder: (_) => SmartPlaylistEditorScreen(template: template),
      ),
    );
    if (created != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Created "${created.name}"')),
      );
    }
  }

  Future<void> _pickTemplate() async {
    final picked = await showFrostedPopup<Object>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.78,
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'New smart playlist',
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
                const SizedBox(height: 4),
                ListTile(
                  leading: const Icon(Icons.tune_rounded),
                  title: const Text('Start from scratch'),
                  subtitle: const Text('Choose your own fields and rules'),
                  onTap: () => Navigator.pop(sheetContext, 'custom'),
                ),
                const Divider(height: 1),
                for (final template in SmartPlaylistService.templates) ...[
                  ListTile(
                    leading: const Icon(Icons.auto_awesome_rounded),
                    title: Text(template.name),
                    subtitle: Text(template.description),
                    onTap: () => Navigator.pop(sheetContext, template),
                  ),
                  const Divider(height: 1),
                ],
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    await _newPlaylist(picked is SmartPlaylistTemplate ? picked : null);
  }

  Future<void> _delete(SmartPlaylist playlist) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete smart playlist?'),
        content: Text(
          'Delete "${playlist.name}"? Your songs and play history are not affected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await LibraryStore.instance.deleteSmartPlaylist(playlist.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Deleted "${playlist.name}"')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final topPad = MediaQuery.viewPaddingOf(context).top;
    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: onHeaderScroll,
        child: Stack(
          children: [
            Positioned.fill(
              child: ListenableBuilder(
                listenable: Listenable.merge([
                  LibraryStore.instance,
                  DownloadsManager.instance,
                  LocalLibraryService.instance,
                ]),
                builder: (context, _) {
                  final playlists = LibraryStore.instance.smartPlaylists;
                  final pool = collectSmartPlaylistPool();
                  final contextData = currentSmartPlaylistContext();
                  const evaluator = SmartPlaylistService.instance;
                  return ListView(
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    padding: EdgeInsets.fromLTRB(
                      12,
                      topPad + 128,
                      12,
                      MediaQuery.paddingOf(context).bottom + 32,
                    ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
                child: Text(
                  'Smart playlists update automatically from your liked songs, '
                  'downloads, local files and listening history.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Custom'),
                    onPressed: _pickTemplate,
                  ),
                  for (final template in SmartPlaylistService.templates)
                    ActionChip(
                      avatar: const Icon(Icons.auto_awesome_rounded, size: 16),
                      label: Text(template.name),
                      tooltip: template.description,
                      onPressed: () => _newPlaylist(template),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (playlists.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 36),
                  child: EmptyState(
                    icon: Icons.auto_awesome_rounded,
                    title: 'No smart playlists yet',
                    subtitle:
                        'Start from a template above or build custom rules from '
                        'metadata, play counts and offline status',
                    action: FilledButton.tonalIcon(
                      onPressed: _pickTemplate,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('New smart playlist'),
                    ),
                  ),
                )
              else
                for (final playlist in playlists)
                  Builder(
                    builder: (context) {
                      final matched = evaluator.evaluate(
                        playlist,
                        pool,
                        contextData,
                      );
                      final cover =
                          matched.isNotEmpty ? matched.first.images : '';
                      return CardZoomRow(
                        radius: 12,
                        builder: (context, artKey) => Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            contentPadding:
                                const EdgeInsets.fromLTRB(12, 6, 4, 6),
                            leading: CoverArt(
                              key: artKey,
                              url: cover,
                              size: 52,
                              radius: 12,
                              fallback: Icons.auto_awesome_rounded,
                            ),
                            title: Text(
                              playlist.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            subtitle: Text(
                              '${matched.length} '
                              '${matched.length == 1 ? 'song' : 'songs'} • '
                              '${smartPlaylistSummary(playlist)}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: PopupMenuButton<String>(
                              onSelected: (action) async {
                                if (action == 'edit') {
                                  await Navigator.of(context)
                                      .push<SmartPlaylist>(
                                    MaterialPageRoute(
                                      builder: (_) => SmartPlaylistEditorScreen(
                                        existing: playlist,
                                      ),
                                    ),
                                  );
                                } else if (action == 'delete') {
                                  await _delete(playlist);
                                }
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(
                                  value: 'edit',
                                  child: Row(
                                    children: [
                                      Icon(Icons.edit_rounded, size: 20),
                                      SizedBox(width: 12),
                                      Text('Edit rules'),
                                    ],
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Row(
                                    children: [
                                      Icon(Icons.delete_outline_rounded,
                                          size: 20),
                                      SizedBox(width: 12),
                                      Text('Delete'),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            onTap: () => pushCardPage<void>(
                              context,
                              (_) => SmartPlaylistDetailScreen(
                                playlistId: playlist.id,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
            ],
          );
        },
      ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: BigHeader(
                title: 'Smart playlists',
                progress: headerProgress,
                leading: const BigHeaderBackButton(),
                collapsedTrailingReserve: 52.0,
                trailing: GlowIconButton(
                  tooltip: 'New smart playlist',
                  icon: const Icon(Icons.add_rounded, size: 26),
                  onPressed: _pickTemplate,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SmartPlaylistDetailScreen extends StatefulWidget {
  final String playlistId;

  const SmartPlaylistDetailScreen({super.key, required this.playlistId});

  @override
  State<SmartPlaylistDetailScreen> createState() =>
      _SmartPlaylistDetailScreenState();
}

class _SmartPlaylistDetailScreenState extends State<SmartPlaylistDetailScreen>
    with CollapsingHeaderScroll {
  @override
  void initState() {
    super.initState();
    unawaited(LocalLibraryService.instance.init());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([
        LibraryStore.instance,
        DownloadsManager.instance,
        LocalLibraryService.instance,
        PlayerController.instance,
      ]),
      builder: (context, _) {
        final store = LibraryStore.instance;
        final playlist = store.smartPlaylistById(widget.playlistId);
        final topPad = MediaQuery.viewPaddingOf(context).top;
        if (playlist == null) {
          return Scaffold(
            body: Stack(
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.only(top: topPad + 120),
                    child: const EmptyState(
                      icon: Icons.auto_awesome_rounded,
                      title: 'Smart playlist not found',
                      subtitle: 'It may have been deleted',
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: BigHeader(
                    title: 'Smart playlist',
                    progress: headerProgress,
                    leading: const BigHeaderBackButton(),
                  ),
                ),
              ],
            ),
          );
        }
        final tracks = SmartPlaylistService.instance.evaluate(
          playlist,
          collectSmartPlaylistPool(),
          currentSmartPlaylistContext(),
        );
        final playingId = PlayerController.instance.current?.id;
        final isPlaying = PlayerController.instance.playing;

        return Scaffold(
          body: NotificationListener<ScrollNotification>(
            onNotification: onHeaderScroll,
            child: Stack(
              children: [
                Positioned.fill(
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    padding: EdgeInsets.fromLTRB(
                      0,
                      topPad + 128,
                      0,
                      MediaQuery.paddingOf(context).bottom + 32,
                    ),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.auto_awesome_rounded,
                            size: 18, color: scheme.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${tracks.length} '
                            '${tracks.length == 1 ? 'song' : 'songs'} • '
                            '${smartPlaylistSummary(playlist)}',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (tracks.length > 1) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () => playTrack(
                                context,
                                tracks.first,
                                queue: tracks,
                                index: 0,
                                contextLabel: 'Smart • ${playlist.name}',
                              ),
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: const Text('Play all'),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(44),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.tonalIcon(
                              onPressed: () {
                                final player = PlayerController.instance;
                                if (!player.shuffle) player.toggleShuffle();
                                final pick = math.Random().nextInt(
                                  tracks.length,
                                );
                                playTrack(
                                  context,
                                  tracks[pick],
                                  queue: tracks,
                                  index: pick,
                                  contextLabel: 'Smart • ${playlist.name}',
                                );
                              },
                              icon: const Icon(Icons.shuffle_rounded),
                              label: const Text('Shuffle'),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(44),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const Divider(height: 1),
              if (tracks.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 36),
                  child: EmptyState(
                    icon: Icons.search_off_rounded,
                    title: 'No matching songs',
                    subtitle:
                        'Try relaxing the rules or adding more songs to '
                        'your library',
                    action: FilledButton.tonalIcon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) =>
                              SmartPlaylistEditorScreen(existing: playlist),
                        ),
                      ),
                      icon: const Icon(Icons.edit_rounded),
                      label: const Text('Edit rules'),
                    ),
                  ),
                )
              else
                for (var index = 0; index < tracks.length; index++) ...[
                  if (index > 0)
                    const Divider(height: 1, indent: 80, endIndent: 24),
                  Builder(
                    builder: (context) {
                      final track = tracks[index];
                      final active = playingId == track.id;
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: ListTile(
                          contentPadding: const EdgeInsets.only(
                            left: 12,
                            right: 4,
                          ),
                          leading: CoverArt(
                            url: track.images,
                            size: 48,
                            radius: 8,
                          ),
                          title: Text(
                            track.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight:
                                  active ? FontWeight.w800 : FontWeight.w600,
                              color: active ? scheme.primary : null,
                            ),
                          ),
                          subtitle: Text(
                            [
                              if (track.artists.isNotEmpty) track.artists,
                              if (track.albumName.isNotEmpty) track.albumName,
                            ].join(' • '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (active)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: PlayingBars(
                                    playing: isPlaying,
                                    size: 16,
                                  ),
                                ),
                              TrackMenuButton(
                                track: track,
                                queue: tracks,
                                index: index,
                                contextLabel: 'Smart • ${playlist.name}',
                              ),
                            ],
                          ),
                          onTap: () => playTrack(
                            context,
                            track,
                            queue: tracks,
                            index: index,
                            contextLabel: 'Smart • ${playlist.name}',
                          ),
                        ),
                      );
                    },
                  ),
                ],
                    ],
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
                        if (action == 'edit') {
                          await Navigator.of(context).push<SmartPlaylist>(
                            MaterialPageRoute(
                              builder: (_) =>
                                  SmartPlaylistEditorScreen(existing: playlist),
                            ),
                          );
                        } else if (action == 'delete') {
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('Delete smart playlist?'),
                              content: Text('Delete "${playlist.name}"?'),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(dialogContext, false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () =>
                                      Navigator.pop(dialogContext, true),
                                  child: const Text('Delete'),
                                ),
                              ],
                            ),
                          );
                          if (confirm == true) {
                            await store.deleteSmartPlaylist(playlist.id);
                            if (context.mounted) Navigator.of(context).pop();
                          }
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'edit',
                          child: Row(
                            children: [
                              Icon(Icons.edit_rounded, size: 20),
                              SizedBox(width: 12),
                              Text('Edit rules'),
                            ],
                          ),
                        ),
                        PopupMenuItem(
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

class SmartPlaylistEditorScreen extends StatefulWidget {
  final SmartPlaylist? existing;
  final SmartPlaylistTemplate? template;

  const SmartPlaylistEditorScreen({super.key, this.existing, this.template});

  @override
  State<SmartPlaylistEditorScreen> createState() =>
      _SmartPlaylistEditorScreenState();
}

class _SmartPlaylistEditorScreenState extends State<SmartPlaylistEditorScreen> {
  late final TextEditingController _nameController;
  late final TextEditingController _limitController;
  late List<SmartPlaylistRule> _rules;
  late List<int> _ruleIds;
  int _nextRuleId = 0;
  late bool _matchAll;
  late String _sortBy;
  late bool _descending;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final template = widget.template;
    _nameController = TextEditingController(
      text: existing?.name ?? template?.name ?? '',
    );
    _limitController = TextEditingController(
      text: '${existing?.limit ?? template?.limit ?? 100}',
    );
    _rules = List<SmartPlaylistRule>.from(
      existing?.rules ??
          template?.rules ??
          const [SmartPlaylistRule(field: 'artist', operator: 'contains')],
    );
    _ruleIds = List<int>.generate(_rules.length, (_) => _nextRuleId++);
    _matchAll = existing?.matchAll ?? template?.matchAll ?? true;
    _sortBy = existing?.sortBy ?? template?.sortBy ?? 'title';
    _descending = existing?.descending ?? template?.descending ?? false;
    if (!_smartSortOptions.contains(_sortBy)) _sortBy = 'title';
  }

  @override
  void dispose() {
    _nameController.dispose();
    _limitController.dispose();
    super.dispose();
  }

  void _addRule() {
    setState(() {
      _rules.add(const SmartPlaylistRule(field: 'genre', operator: 'contains'));
      _ruleIds.add(_nextRuleId++);
    });
  }

  void _removeRule(int index) {
    setState(() {
      _rules.removeAt(index);
      _ruleIds.removeAt(index);
    });
  }

  void _updateRule(int index, SmartPlaylistRule rule) {
    setState(() => _rules[index] = rule);
  }

  void _changeField(int index, String field) {
    final spec = _specFor(field);
    final operator = spec.operators.first;
    final value = spec.kind == 'bool' ? 'true' : '';
    _updateRule(
      index,
      _rules[index].copyWith(field: field, operator: operator, value: value),
    );
  }

  void _changeOperator(int index, String operator) {
    final rule = _rules[index];
    final spec = _specFor(rule.field);
    final String value;
    if (spec.kind == 'bool') {
      value = rule.value.isEmpty ? 'true' : rule.value;
    } else if (operator == 'never' ||
        operator == 'played' ||
        operator == 'is_empty' ||
        operator == 'is_not_empty') {
      value = '';
    } else {
      value = rule.value;
    }
    _updateRule(index, rule.copyWith(operator: operator, value: value));
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Give this smart playlist a name')),
      );
      return;
    }
    final limit =
        (int.tryParse(_limitController.text.trim()) ?? 100).clamp(1, 1000);
    setState(() => _saving = true);
    try {
      final store = LibraryStore.instance;
      final existing = widget.existing;
      SmartPlaylist saved;
      if (existing == null) {
        saved = await store.createSmartPlaylist(
          name: name,
          rules: List<SmartPlaylistRule>.from(_rules),
          matchAll: _matchAll,
          sortBy: _sortBy,
          descending: _descending,
          limit: limit,
        );
      } else {
        saved = existing.copyWith(
          name: name,
          rules: List<SmartPlaylistRule>.from(_rules),
          matchAll: _matchAll,
          sortBy: _sortBy,
          descending: _descending,
          limit: limit,
        );
        await store.updateSmartPlaylist(saved);
      }
      if (mounted) Navigator.of(context).pop(saved);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save smart playlist: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final editing = widget.existing != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(editing ? 'Edit smart playlist' : 'New smart playlist'),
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
          TextField(
            controller: _nameController,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Playlist name',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Rules',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _rules.isEmpty
                ? 'No rules yet — matches every song available to ns3.'
                : 'Rules evaluate live against liked songs, playlists, '
                    'downloads, local files and play history.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: const Text('Match all rules'),
            subtitle: Text(
              _matchAll
                  ? 'A song must satisfy every rule (AND)'
                  : 'A song can satisfy any rule (OR)',
            ),
            value: _matchAll,
            onChanged: (value) => setState(() => _matchAll = value),
          ),
          for (var i = 0; i < _rules.length; i++)
            _buildRuleCard(context, i, _rules[i]),
          const SizedBox(height: 4),
          OutlinedButton.icon(
            onPressed: _addRule,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add rule'),
          ),
          const SizedBox(height: 24),
          Text(
            'Sorting & limit',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _SmartDropdown(
                  label: 'Sort by',
                  value: _sortBy,
                  items: _smartSortOptions,
                  labelFor: (value) => _smartSortLabels[value] ?? value,
                  onChanged: (value) => setState(() => _sortBy = value),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 110,
                child: TextField(
                  controller: _limitController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Limit',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: const Text('Descending order'),
            subtitle: const Text('Show highest / latest values first'),
            value: _descending,
            onChanged: (value) => setState(() => _descending = value),
          ),
        ],
      ),
    );
  }

  Widget _buildRuleCard(
    BuildContext context,
    int index,
    SmartPlaylistRule rule,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final spec = _specFor(rule.field);
    final op = spec.operators.contains(rule.operator)
        ? rule.operator
        : spec.operators.first;
    final isBool = spec.kind == 'bool';
    final noValue = op == 'never' ||
        op == 'played' ||
        op == 'is_empty' ||
        op == 'is_not_empty';
    final hint = switch (spec.kind) {
      'number' => 'Number',
      'days' => 'Days',
      _ => 'Value',
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      color: scheme.surfaceContainer,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 12),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: _SmartDropdown(
                    label: 'Field',
                    value: spec.field,
                    items: _smartFieldOrder,
                    labelFor: smartFieldLabel,
                    onChanged: (value) => _changeField(index, value),
                  ),
                ),
                IconButton(
                  tooltip: 'Remove rule',
                  onPressed: () => _removeRule(index),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _SmartDropdown(
                    label: 'Condition',
                    value: op,
                    items: spec.operators,
                    labelFor: smartOperatorLabel,
                    onChanged: (value) => _changeOperator(index, value),
                  ),
                ),
                if (!noValue) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: isBool
                        ? _SmartDropdown(
                            label: 'Value',
                            value: rule.value.toLowerCase() == 'false'
                                ? 'false'
                                : 'true',
                            items: const ['true', 'false'],
                            labelFor: (value) => value == 'true' ? 'Yes' : 'No',
                            onChanged: (value) => _updateRule(
                              index,
                              rule.copyWith(value: value),
                            ),
                          )
                        : TextFormField(
                            key: ValueKey('rule-${_ruleIds[index]}-${spec.field}-$op'),
                            initialValue: rule.value,
                            keyboardType:
                                spec.kind == 'number' || spec.kind == 'days'
                                    ? const TextInputType.numberWithOptions(
                                        decimal: true,
                                      )
                                    : TextInputType.text,
                            decoration: InputDecoration(
                              labelText: hint,
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (value) => _updateRule(
                              index,
                              rule.copyWith(value: value),
                            ),
                          ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SmartDropdown extends StatelessWidget {
  final String label;
  final String value;
  final List<String> items;
  final String Function(String value) labelFor;
  final ValueChanged<String> onChanged;

  const _SmartDropdown({
    required this.label,
    required this.value,
    required this.items,
    required this.labelFor,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final safeItems = items.contains(value) ? items : [value, ...items];
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
        contentPadding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          isDense: true,
          dropdownColor: scheme.surfaceContainerHigh,
          style: theme.textTheme.bodyMedium,
          items: [
            for (final item in safeItems)
              DropdownMenuItem<String>(
                value: item,
                child: Text(
                  labelFor(item),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (next) {
            if (next != null) onChanged(next);
          },
        ),
      ),
    );
  }
}
