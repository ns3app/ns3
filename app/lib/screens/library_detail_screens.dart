import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../paths.dart';
import '../play.dart';
import '../routes/card_zoom_route.dart';
import '../routes/page_transitions.dart';
import '../services/library_store.dart';
import '../services/local_library_service.dart';
import '../services/player_controller.dart';
import '../services/provider_guard.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/download_actions.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/glow_button.dart';
import '../widgets/playing_bars.dart';
import '../widgets/track_menu.dart';
import 'collection_screen.dart';
import 'library_tools_screens.dart';
import 'playlist_screen.dart';
import 'smart_playlist_screens.dart';

/// Shared borderless Play all / Shuffle action bar for Library detail screens.
class _PlayShuffleBar extends StatelessWidget {
  final List<Track> tracks;
  final String contextLabel;

  const _PlayShuffleBar({required this.tracks, required this.contextLabel});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Row(
        children: [
          Expanded(
            child: FilledButton.tonalIcon(
              onPressed: () => playTrack(
                context,
                tracks.first,
                queue: tracks,
                index: 0,
                contextLabel: contextLabel,
              ),
              icon: const Icon(Icons.play_arrow_rounded, size: 20),
              label: const Text('Play'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.tonalIcon(
              onPressed: () {
                final c = PlayerController.instance;
                if (!c.shuffle) c.toggleShuffle();
                final pick = math.Random().nextInt(tracks.length);
                playTrack(
                  context,
                  tracks[pick],
                  queue: tracks,
                  index: pick,
                  contextLabel: contextLabel,
                );
              },
              icon: const Icon(Icons.shuffle_rounded, size: 18),
              label: const Text('Shuffle'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                backgroundColor: scheme.surfaceContainerHigh.withValues(
                  alpha: 0.78,
                ),
                foregroundColor: scheme.onSurface,
              ),
            ),
          ),
          if (tracks.any((track) =>
              !track.id.startsWith('local:') &&
              !isOnlineOnlySource(track.source))) ...[
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Download all',
              onPressed: () =>
                  downloadTracksFromUi(context, tracks, label: contextLabel),
              icon: const Icon(Icons.download_rounded, size: 20),
              style: IconButton.styleFrom(
                minimumSize: const Size(44, 44),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 1. Songs (all liked + playlist-added songs, Apple Music list style).
class LibrarySongsScreen extends StatefulWidget {
  const LibrarySongsScreen({super.key});

  @override
  State<LibrarySongsScreen> createState() => _LibrarySongsScreenState();
}

class _LibrarySongsScreenState extends State<LibrarySongsScreen> {
  final TextEditingController _filterCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _filterCtrl.addListener(() {
      final next = _filterCtrl.text.trim().toLowerCase();
      if (next != _query) setState(() => _query = next);
    });
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Songs')),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          LibraryStore.instance,
          PlayerController.instance,
        ]),
        builder: (context, _) {
          final all = LibraryStore.instance.libraryTracks;
          final tracks = _query.isEmpty
              ? all
              : all
                  .where(
                    (t) =>
                        t.name.toLowerCase().contains(_query) ||
                        t.artists.toLowerCase().contains(_query) ||
                        t.albumName.toLowerCase().contains(_query),
                  )
                  .toList(growable: false);
          final playingId = PlayerController.instance.current?.id;
          final isPlaying = PlayerController.instance.playing;

          if (all.isEmpty) {
            return const EmptyState(
              icon: Icons.music_note_rounded,
              title: 'No songs in Library',
              subtitle: 'Like songs or add them to a playlist to see them here',
            );
          }

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                child: TextField(
                  controller: _filterCtrl,
                  decoration: InputDecoration(
                    hintText: 'Find in Songs...',
                    prefixIcon: const Icon(Icons.search_rounded, size: 22),
                    suffixIcon: _query.isEmpty
                        ? null
                        : GlowIconButton(
                            size: 40,
                            glowSize: 48,
                            icon: const Icon(Icons.close_rounded, size: 20),
                            onPressed: _filterCtrl.clear,
                          ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 16,
                    ),
                  ),
                ),
              ),
              if (tracks.length > 1)
                _PlayShuffleBar(
                    tracks: tracks, contextLabel: 'Library • Songs'),
              Expanded(
                child: tracks.isEmpty
                    ? const EmptyState(
                        icon: Icons.search_off_rounded,
                        title: 'No matching songs',
                      )
                    : ListView.separated(
                        padding: EdgeInsets.fromLTRB(
                          8,
                          4,
                          8,
                          MediaQuery.paddingOf(context).bottom + 32,
                        ),
                        physics: const BouncingScrollPhysics(),
                        itemCount: tracks.length,
                        separatorBuilder: (_, __) => const Divider(
                          height: 1,
                          indent: 72,
                          endIndent: 16,
                        ),
                        itemBuilder: (context, index) {
                          final track = tracks[index];
                          final active = playingId == track.id;
                          return ListTile(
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
                                color: active
                                    ? Theme.of(context).colorScheme.primary
                                    : null,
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
                                TrackOfflineBadge(track: track),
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
                                  contextLabel: 'Library • Songs',
                                ),
                              ],
                            ),
                            onTap: () => playTrack(
                              context,
                              track,
                              queue: tracks,
                              index: index,
                              contextLabel: 'Library • Songs',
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

/// 2. Albums (saved albums + albums from liked/playlist songs).
class LibraryAlbumsScreen extends StatefulWidget {
  final BackendClient backend;

  const LibraryAlbumsScreen({super.key, required this.backend});

  @override
  State<LibraryAlbumsScreen> createState() => _LibraryAlbumsScreenState();
}

class _LibraryAlbumsScreenState extends State<LibraryAlbumsScreen>
    with CollapsingHeaderScroll {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final topPad = MediaQuery.viewPaddingOf(context).top;
    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: onHeaderScroll,
        child: Stack(
          children: [
            Positioned.fill(
              child: ListenableBuilder(
                listenable: LibraryStore.instance,
                builder: (context, _) {
                  final store = LibraryStore.instance;
                  final saved = store.savedCollections
                      .where((c) => c.kind == 'album')
                      .toList(growable: false);
                  final savedNames =
                      saved.map((c) => c.name.toLowerCase()).toSet();
                  final derived = store.libraryAlbums
                      .where((a) => !savedNames.contains(a.name.toLowerCase()))
                      .toList(growable: false);

                  if (saved.isEmpty && derived.isEmpty) {
                    return Padding(
                      padding: EdgeInsets.only(top: topPad + 120),
                      child: const EmptyState(
                        icon: Icons.album_rounded,
                        title: 'No albums yet',
                        subtitle:
                            'Albums from your liked songs, playlists, or saved albums appear here',
                      ),
                    );
                  }

                  final rows = <Widget>[
                    for (final item in saved)
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        leading: HeroCoverArt(
                          heroTag:
                              'ns3-col-lib-album-${item.source}-${item.id}',
                          heroCardRadius: 10,
                          url: item.coverUrl,
                          size: 52,
                          radius: 10,
                          fallback: Icons.album_rounded,
                        ),
                        title: Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          item.artists.isNotEmpty
                              ? item.artists
                              : 'Saved album',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                        onTap: () => Navigator.of(context).push(
                          SteadyPageRoute<void>(
                            builder: (_) => CollectionScreen(
                              backend: widget.backend,
                              kind: 'album',
                              id: item.id,
                              title: item.name,
                              source: item.source,
                              initialCoverUrl: item.coverUrl,
                              initialArtist: item.artists,
                              heroTag:
                                  'ns3-col-lib-album-${item.source}-${item.id}',
                              heroCardRadius: 10,
                            ),
                          ),
                        ),
                      ),
                    for (final alb in derived)
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        leading: HeroCoverArt(
                          heroTag: 'ns3-local-album-${alb.name}-${alb.artists}',
                          heroCardRadius: 10,
                          url: alb.coverUrl,
                          size: 52,
                          radius: 10,
                          fallback: Icons.album_rounded,
                        ),
                        title: Text(
                          alb.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          [
                            if (alb.artists.isNotEmpty) alb.artists,
                            '${alb.tracks.length} ${alb.tracks.length == 1 ? 'song' : 'songs'}',
                          ].join(' • '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                        onTap: () => Navigator.of(context).push(
                          SteadyPageRoute<void>(
                            builder: (_) => LocalTracksScreen(
                              title: alb.name,
                              subtitle: alb.artists,
                              coverUrl: alb.coverUrl,
                              tracks: alb.tracks,
                              circularArt: false,
                              heroTag:
                                  'ns3-local-album-${alb.name}-${alb.artists}',
                              heroCardRadius: 10,
                            ),
                          ),
                        ),
                      ),
                  ];

                  return ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                      4,
                      topPad + 128,
                      4,
                      MediaQuery.paddingOf(context).bottom + 32,
                    ),
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    itemCount: rows.length,
                    separatorBuilder: (_, __) =>
                        const Divider(height: 1, indent: 84, endIndent: 16),
                    itemBuilder: (_, i) => rows[i],
                  );
                },
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: BigHeader(
                title: 'Albums',
                progress: headerProgress,
                leading: const BigHeaderBackButton(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 3. Artists (derived from liked/playlist songs, A–Z file-list style).
class LibraryArtistsScreen extends StatelessWidget {
  const LibraryArtistsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Artists')),
      body: ListenableBuilder(
        listenable: LibraryStore.instance,
        builder: (context, _) {
          final artists = LibraryStore.instance.libraryArtists;
          if (artists.isEmpty) {
            return const EmptyState(
              icon: Icons.person_outline_rounded,
              title: 'No artists yet',
              subtitle:
                  'Artists from your liked songs and playlists will appear here',
            );
          }

          return ListView.separated(
            padding: EdgeInsets.fromLTRB(
              4,
              6,
              4,
              MediaQuery.paddingOf(context).bottom + 32,
            ),
            physics: const BouncingScrollPhysics(),
            itemCount: artists.length,
            separatorBuilder: (_, __) =>
                const Divider(height: 1, indent: 84, endIndent: 16),
            itemBuilder: (context, index) {
              final artist = artists[index];
              return ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                leading: CoverArt(
                  url: artist.coverUrl,
                  size: 52,
                  radius: 26,
                  fallback: Icons.person_rounded,
                ),
                title: Text(
                  artist.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  '${artist.tracks.length} '
                  '${artist.tracks.length == 1 ? 'song' : 'songs'}',
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => LocalTracksScreen(
                      title: artist.name,
                      subtitle:
                          '${artist.tracks.length} ${artist.tracks.length == 1 ? 'song' : 'songs'} in Library',
                      coverUrl: artist.coverUrl,
                      tracks: artist.tracks,
                      circularArt: true,
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// 4. Playlists (local playlists + saved playlists, file-list style).
class LibraryPlaylistsScreen extends StatefulWidget {
  final BackendClient backend;

  const LibraryPlaylistsScreen({super.key, required this.backend});

  @override
  State<LibraryPlaylistsScreen> createState() => _LibraryPlaylistsScreenState();
}

class _LibraryPlaylistsScreenState extends State<LibraryPlaylistsScreen>
    with CollapsingHeaderScroll {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final topPad = MediaQuery.viewPaddingOf(context).top;
    return Scaffold(
      body: NotificationListener<ScrollNotification>(
        onNotification: onHeaderScroll,
        child: Stack(
          children: [
            Positioned.fill(
              child: ListenableBuilder(
                listenable: LibraryStore.instance,
                builder: (context, _) {
                  final store = LibraryStore.instance;
                  final playlists = store.playlists;
                  final saved = store.savedCollections
                      .where((c) => c.kind == 'playlist')
                      .toList(growable: false);

                  if (playlists.isEmpty && saved.isEmpty) {
                    return Padding(
                      padding: EdgeInsets.only(top: topPad + 120),
                      child: EmptyState(
                        icon: Icons.queue_music_rounded,
                        title: 'No playlists yet',
                        subtitle:
                            'Create a playlist or bookmark one to see it here',
                        action: FilledButton.tonalIcon(
                          onPressed: () => showCreatePlaylistDialog(context),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('New playlist'),
                        ),
                      ),
                    );
                  }

                  final rows = <Widget>[
                    for (final pl in playlists)
                      CardZoomRow(
                        radius: 10,
                        builder: (context, artKey) => ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          leading: pl.tracks.isNotEmpty
                              ? CoverArt(
                                  key: artKey,
                                  url: pl.tracks.first.images,
                                  size: 52,
                                  radius: 10,
                                  fallback: Icons.queue_music_rounded,
                                )
                              : Container(
                                  key: artKey,
                                  width: 52,
                                  height: 52,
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
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            '${pl.tracks.length} '
                            '${pl.tracks.length == 1 ? 'song' : 'songs'}',
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: scheme.onSurfaceVariant,
                          ),
                          onTap: () => pushCardPage<void>(
                            context,
                            (_) => PlaylistScreen(playlistId: pl.id),
                          ),
                        ),
                      ),
                    for (final item in saved)
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        leading: HeroCoverArt(
                          heroTag: 'ns3-col-lib-pl-${item.source}-${item.id}',
                          heroCardRadius: 10,
                          url: item.coverUrl,
                          size: 52,
                          radius: 10,
                          fallback: Icons.queue_music_rounded,
                        ),
                        title: Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          item.artists.isNotEmpty
                              ? item.artists
                              : 'Saved playlist',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                        onTap: () => Navigator.of(context).push(
                          SteadyPageRoute<void>(
                            builder: (_) => CollectionScreen(
                              backend: widget.backend,
                              kind: 'playlist',
                              id: item.id,
                              title: item.name,
                              source: item.source,
                              initialCoverUrl: item.coverUrl,
                              initialArtist: item.artists,
                              heroTag:
                                  'ns3-col-lib-pl-${item.source}-${item.id}',
                              heroCardRadius: 10,
                            ),
                          ),
                        ),
                      ),
                  ];

                  return ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                      4,
                      topPad + 128,
                      4,
                      MediaQuery.paddingOf(context).bottom + 32,
                    ),
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    itemCount: rows.length,
                    separatorBuilder: (_, __) =>
                        const Divider(height: 1, indent: 84, endIndent: 16),
                    itemBuilder: (_, i) => rows[i],
                  );
                },
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: BigHeader(
                title: 'Playlists',
                progress: headerProgress,
                leading: const BigHeaderBackButton(),
                collapsedTrailingReserve: 96.0,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GlowIconButton(
                      tooltip: 'New playlist',
                      icon: const Icon(Icons.add_rounded, size: 26),
                      onPressed: () => showCreatePlaylistDialog(context),
                    ),
                    PopupMenuButton<String>(
                      tooltip: 'Playlist tools',
                      onSelected: (action) {
                        if (action == 'import') {
                          showPlaylistImportSheet(context);
                        } else if (action == 'smart') {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const SmartPlaylistsScreen(),
                            ),
                          );
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'import',
                          child: Row(
                            children: [
                              Icon(Icons.file_download_outlined, size: 20),
                              SizedBox(width: 12),
                              Text('Import playlist'),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'smart',
                          child: Row(
                            children: [
                              Icon(Icons.auto_awesome_rounded, size: 20),
                              SizedBox(width: 12),
                              Text('Smart playlists'),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 5. Device files (reads local audio files via Android MediaStore and
/// embeds loftily-read tags into the local library index).
class DeviceFilesScreen extends StatefulWidget {
  const DeviceFilesScreen({super.key});

  @override
  State<DeviceFilesScreen> createState() => _DeviceFilesScreenState();
}

class _DeviceFilesScreenState extends State<DeviceFilesScreen> {
  final LocalLibraryService _service = LocalLibraryService.instance;
  final TextEditingController _filterCtrl = TextEditingController();
  String _query = '';
  bool _hasPermission = false;
  bool _permissionChecked = false;
  bool _scanning = false;
  int _done = 0;
  int _total = 0;
  LocalScanResult? _lastResult;
  String _scanError = '';

  @override
  void initState() {
    super.initState();
    _filterCtrl.addListener(() {
      final next = _filterCtrl.text.trim().toLowerCase();
      if (next != _query) setState(() => _query = next);
    });
    _scan(askPermission: false, notify: false);
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  String _cleanError(Object error) {
    final text = error is Exception
        ? '$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')
        : '$error';
    return text.trim().isEmpty ? 'Scan failed' : text.trim();
  }

  String _scanLabel(int ms) {
    if (ms <= 0) return 'not scanned yet';
    final date = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}';
  }

  Future<void> _scan({
    bool askPermission = false,
    bool forceTags = false,
    bool notify = false,
    bool showBusy = true,
  }) async {
    if (_scanning) return;
    var granted = await hasAudioPermission();
    if (!granted && askPermission) {
      granted = await requestAudioPermission();
    }
    if (!mounted) return;
    setState(() {
      _hasPermission = granted;
      _permissionChecked = true;
      _scanError = '';
      if (!granted) {
        _scanning = false;
      } else if (showBusy) {
        _scanning = true;
        _done = 0;
        _total = 0;
      }
    });
    if (!granted) return;
    try {
      if (!showBusy) setState(() => _scanning = true);
      final result = await _service.scan(
        enrichTags: true,
        forceTags: forceTags,
        onProgress: (done, total) {
          if (!mounted) return;
          if (done == total || done == 0 || total <= 8 || done % 4 == 0) {
            setState(() {
              _done = done;
              _total = total;
            });
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _lastResult = result;
      });
      if (notify) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              forceTags
                  ? 'Re-read embedded tags • ${result.summary}'
                  : result.summary,
            ),
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _scanError = _cleanError(error);
      });
    }
  }

  Future<void> _editTags(LocalAudioFile file) async {
    final updated = await showLocalRetagScreen(context, file);
    if (updated != null && mounted) {
      setState(() {});
    }
  }

  Future<void> _refreshFile(LocalAudioFile file) async {
    try {
      final updated = await _service.refreshFile(file.track.id);
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            updated == null
                ? 'Could not read tags from ${file.extensionLabel} file'
                : 'Refreshed metadata for ${updated.track.name}',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Refresh failed: ${_cleanError(error)}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Device files'),
        actions: [
          if (_hasPermission)
            IconButton(
              tooltip: 'Rescan device audio',
              onPressed: _scanning ? null : () => _scan(notify: true),
              icon: const Icon(Icons.refresh_rounded),
            ),
          PopupMenuButton<String>(
            tooltip: 'Local library tools',
            onSelected: (action) {
              if (action == 'rescan') {
                _scan(notify: true);
              } else if (action == 'tags') {
                _scan(forceTags: true, notify: true);
              } else if (action == 'duplicates') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const DuplicateCleanupScreen(),
                  ),
                );
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'rescan',
                child: Row(
                  children: [
                    Icon(Icons.refresh_rounded, size: 20),
                    SizedBox(width: 12),
                    Text('Rescan files'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'tags',
                child: Row(
                  children: [
                    Icon(Icons.sell_outlined, size: 20),
                    SizedBox(width: 12),
                    Text('Re-read embedded tags'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'duplicates',
                child: Row(
                  children: [
                    Icon(Icons.content_copy_rounded, size: 20),
                    SizedBox(width: 12),
                    Text('Duplicate cleanup'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: !_permissionChecked
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
          : !_hasPermission
              ? EmptyState(
                  icon: Icons.folder_outlined,
                  title: 'Allow audio access',
                  subtitle:
                      'Grant audio permission to scan, tag and play music stored on your phone',
                  action: FilledButton.tonalIcon(
                    onPressed: () => _scan(askPermission: true),
                    icon: const Icon(Icons.folder_open_rounded),
                    label: const Text('Allow access'),
                  ),
                )
              : ListenableBuilder(
                  listenable: Listenable.merge([
                    _service,
                    PlayerController.instance,
                  ]),
                  builder: (context, _) {
                    final files = _service.files;
                    final filtered = _query.isEmpty
                        ? files
                        : files
                            .where(
                              (file) =>
                                  file.track.name
                                      .toLowerCase()
                                      .contains(_query) ||
                                  file.track.artists
                                      .toLowerCase()
                                      .contains(_query) ||
                                  file.track.albumName
                                      .toLowerCase()
                                      .contains(_query) ||
                                  file.format.toLowerCase().contains(_query),
                            )
                            .toList(growable: false);
                    final filteredTracks = filtered
                        .map((file) => file.track)
                        .toList(growable: false);
                    final playingId = PlayerController.instance.current?.id;
                    final isPlaying = PlayerController.instance.playing;

                    if (_scanning && files.isEmpty) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(strokeWidth: 2.5),
                              const SizedBox(height: 16),
                              Text(
                                _total > 0
                                    ? 'Scanning local audio… $_done / $_total'
                                    : 'Scanning local audio…',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Reading embedded tags and artwork with lofty',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    if (files.isEmpty) {
                      return EmptyState(
                        icon: _scanError.isNotEmpty
                            ? Icons.error_outline_rounded
                            : Icons.audio_file_outlined,
                        title: _scanError.isNotEmpty
                            ? 'Local scan failed'
                            : 'No audio files found',
                        subtitle: _scanError.isNotEmpty
                            ? _scanError
                            : 'Downloaded or local music on your phone will show here',
                        action: FilledButton.tonalIcon(
                          onPressed: () => _scan(notify: false),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Scan again'),
                        ),
                      );
                    }

                    return Column(
                      children: [
                        if (_scanning)
                          Column(
                            children: [
                              LinearProgressIndicator(
                                value: _total > 0 ? _done / _total : null,
                                minHeight: 2,
                              ),
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  'Reading tags $_done / $_total',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          )
                        else if (_scanError.isNotEmpty)
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: scheme.errorContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              _scanError,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onErrorContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 2),
                          child: Row(
                            children: [
                              Icon(
                                Icons.folder_open_rounded,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${_lastResult?.summary ?? '${files.length} local files'}'
                                  ' • ${_scanLabel(_service.scannedAtMs)}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                          child: TextField(
                            controller: _filterCtrl,
                            decoration: InputDecoration(
                              hintText: 'Find in Device files...',
                              prefixIcon: const Icon(
                                Icons.search_rounded,
                                size: 22,
                              ),
                              suffixIcon: _query.isEmpty
                                  ? null
                                  : GlowIconButton(
                                      size: 40,
                                      glowSize: 48,
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 20,
                                      ),
                                      onPressed: _filterCtrl.clear,
                                    ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 16,
                              ),
                            ),
                          ),
                        ),
                        if (filteredTracks.length > 1)
                          _PlayShuffleBar(
                            tracks: filteredTracks,
                            contextLabel: 'Device files',
                          ),
                        Expanded(
                          child: filtered.isEmpty
                              ? const EmptyState(
                                  icon: Icons.search_off_rounded,
                                  title: 'No matching files',
                                  subtitle: 'Try a different search term',
                                )
                              : ExpressiveRefreshIndicator(
                                  edgeOffset: 10,
                                  onRefresh: () => _scan(
                                    notify: false,
                                    showBusy: false,
                                  ),
                                  child: ListView.separated(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(
                                      parent: BouncingScrollPhysics(),
                                    ),
                                    padding: EdgeInsets.fromLTRB(
                                      8,
                                      4,
                                      8,
                                      MediaQuery.paddingOf(context).bottom + 32,
                                    ),
                                    itemCount: filtered.length,
                                    separatorBuilder: (_, __) => const Divider(
                                      height: 1,
                                      indent: 72,
                                      endIndent: 16,
                                    ),
                                    itemBuilder: (context, index) {
                                      final file = filtered[index];
                                      final track = file.track;
                                      final active = playingId == track.id;
                                      return ListTile(
                                        contentPadding: const EdgeInsets.only(
                                          left: 12,
                                          right: 4,
                                        ),
                                        leading: Stack(
                                          children: [
                                            CoverArt(
                                              url: track.images,
                                              size: 48,
                                              radius: 8,
                                              fallback:
                                                  Icons.audio_file_outlined,
                                            ),
                                            if (active)
                                              Positioned.fill(
                                                child: Container(
                                                  decoration: BoxDecoration(
                                                    color: Colors.black54,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            8),
                                                  ),
                                                  child: Center(
                                                    child: PlayingBars(
                                                      playing: isPlaying,
                                                      size: 14,
                                                      color: Colors.white,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                        title: Text(
                                          track.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontWeight: active
                                                ? FontWeight.w800
                                                : FontWeight.w600,
                                            color:
                                                active ? scheme.primary : null,
                                          ),
                                        ),
                                        subtitle: Text(
                                          [
                                            if (track.artists.isNotEmpty)
                                              track.artists,
                                            if (track.albumName.isNotEmpty)
                                              track.albumName,
                                            file.extensionLabel,
                                            if (file.bitrateKbps > 0)
                                              '${file.bitrateKbps} kbps',
                                            if (track.isrc.trim().isNotEmpty)
                                              track.isrc.trim(),
                                          ].join(' • '),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (track.durationLabel.isNotEmpty)
                                              Text(
                                                track.durationLabel,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color:
                                                      scheme.onSurfaceVariant,
                                                  fontFeatures: const [
                                                    FontFeature
                                                        .tabularFigures(),
                                                  ],
                                                ),
                                              ),
                                            PopupMenuButton<String>(
                                              tooltip: 'File actions',
                                              onSelected: (action) async {
                                                if (action == 'retag') {
                                                  await _editTags(file);
                                                } else if (action ==
                                                    'refresh') {
                                                  await _refreshFile(file);
                                                } else if (action == 'add') {
                                                  await showAddToPlaylistSheet(
                                                    context,
                                                    track,
                                                  );
                                                } else if (action == 'next') {
                                                  PlayerController.instance
                                                      .playNext(track);
                                                  if (context.mounted) {
                                                    ScaffoldMessenger.maybeOf(
                                                      context,
                                                    )?.showSnackBar(
                                                      SnackBar(
                                                        content: Text(
                                                          'Playing next: ${track.name}',
                                                        ),
                                                      ),
                                                    );
                                                  }
                                                }
                                              },
                                              itemBuilder: (_) => const [
                                                PopupMenuItem(
                                                  value: 'retag',
                                                  child: Row(
                                                    children: [
                                                      Icon(
                                                        Icons.edit_note_rounded,
                                                        size: 20,
                                                      ),
                                                      SizedBox(width: 12),
                                                      Text('Edit tags'),
                                                    ],
                                                  ),
                                                ),
                                                PopupMenuItem(
                                                  value: 'refresh',
                                                  child: Row(
                                                    children: [
                                                      Icon(
                                                        Icons.refresh_rounded,
                                                        size: 20,
                                                      ),
                                                      SizedBox(width: 12),
                                                      Text('Refresh tags'),
                                                    ],
                                                  ),
                                                ),
                                                PopupMenuItem(
                                                  value: 'add',
                                                  child: Row(
                                                    children: [
                                                      Icon(
                                                        Icons
                                                            .playlist_add_rounded,
                                                        size: 20,
                                                      ),
                                                      SizedBox(width: 12),
                                                      Text('Add to playlist'),
                                                    ],
                                                  ),
                                                ),
                                                PopupMenuItem(
                                                  value: 'next',
                                                  child: Row(
                                                    children: [
                                                      Icon(
                                                        Icons
                                                            .queue_play_next_rounded,
                                                        size: 20,
                                                      ),
                                                      SizedBox(width: 12),
                                                      Text('Play next'),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                        onTap: () => playTrack(
                                          context,
                                          track,
                                          queue: filteredTracks,
                                          index: index,
                                          contextLabel: 'Device files',
                                        ),
                                        onLongPress: () => _editTags(file),
                                      );
                                    },
                                  ),
                                ),
                        ),
                      ],
                    );
                  },
                ),
    );
  }
}

/// Reusable detail tracklist for a library-derived Album or Artist.
class LocalTracksScreen extends StatefulWidget {
  final String title;
  final String subtitle;
  final String coverUrl;
  final List<Track> tracks;
  final bool circularArt;
  final String? heroTag;
  final double heroCardRadius;

  const LocalTracksScreen({
    super.key,
    required this.title,
    this.subtitle = '',
    this.coverUrl = '',
    required this.tracks,
    this.circularArt = false,
    this.heroTag,
    this.heroCardRadius = 10,
  });

  @override
  State<LocalTracksScreen> createState() => _LocalTracksScreenState();
}

class _LocalTracksScreenState extends State<LocalTracksScreen>
    with CollapsingHeaderScroll {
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
                listenable: PlayerController.instance,
                builder: (context, _) {
                  final playingId = PlayerController.instance.current?.id;
                  final isPlaying = PlayerController.instance.playing;
                  return ListView(
                    padding: EdgeInsets.fromLTRB(
                      0,
                      topPad + 128,
                      0,
                      MediaQuery.paddingOf(context).bottom + 32,
                    ),
                    physics: const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 14, 24, 8),
                        child: Column(
                          children: [
                            HeroCoverArt(
                              heroTag: widget.heroTag,
                              heroCardRadius: widget.heroCardRadius,
                              heroHeaderRadius: widget.circularArt ? 82 : 18,
                              isHeader: true,
                              url: widget.coverUrl,
                              size: 164,
                              radius: widget.circularArt ? 82 : 18,
                              elevated: true,
                              fallback: widget.circularArt
                                  ? Icons.person_rounded
                                  : Icons.album_rounded,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              widget.title,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            if (widget.subtitle.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                widget.subtitle,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (widget.tracks.isNotEmpty)
                        _PlayShuffleBar(
                          tracks: widget.tracks,
                          contextLabel: widget.title,
                        ),
                      for (var i = 0; i < widget.tracks.length; i++) ...[
                        if (i > 0)
                          const Divider(height: 1, indent: 72, endIndent: 16),
                        ListTile(
                          contentPadding:
                              const EdgeInsets.only(left: 16, right: 4),
                          leading: CoverArt(
                            url: widget.tracks[i].images,
                            size: 46,
                            radius: 8,
                          ),
                          title: Text(
                            widget.tracks[i].name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: playingId == widget.tracks[i].id
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                              color: playingId == widget.tracks[i].id
                                  ? scheme.primary
                                  : null,
                            ),
                          ),
                          subtitle: Text(
                            widget.tracks[i].artists,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TrackOfflineBadge(track: widget.tracks[i]),
                              if (playingId == widget.tracks[i].id)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: PlayingBars(
                                    playing: isPlaying,
                                    size: 16,
                                  ),
                                ),
                              TrackMenuButton(
                                track: widget.tracks[i],
                                queue: widget.tracks,
                                index: i,
                                contextLabel: widget.title,
                              ),
                            ],
                          ),
                          onTap: () => playTrack(
                            context,
                            widget.tracks[i],
                            queue: widget.tracks,
                            index: i,
                            contextLabel: widget.title,
                          ),
                        ),
                      ],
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
                title: widget.title,
                progress: headerProgress,
                leading: const BigHeaderBackButton(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
