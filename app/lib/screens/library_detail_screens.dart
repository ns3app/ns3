import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../paths.dart';
import '../play.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/download_actions.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/glow_button.dart';
import '../widgets/playing_bars.dart';
import '../widgets/track_menu.dart';
import 'collection_screen.dart';
import 'playlist_screen.dart';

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
          if (tracks.any((track) => !track.id.startsWith('local:'))) ...[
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
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _query.isEmpty
                        ? null
                        : GlowIconButton(
                            size: 36,
                            glowSize: 48,
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: _filterCtrl.clear,
                          ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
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
class LibraryAlbumsScreen extends StatelessWidget {
  final BackendClient backend;

  const LibraryAlbumsScreen({super.key, required this.backend});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Albums')),
      body: ListenableBuilder(
        listenable: LibraryStore.instance,
        builder: (context, _) {
          final store = LibraryStore.instance;
          final saved = store.savedCollections
              .where((c) => c.kind == 'album')
              .toList(growable: false);
          final savedNames = saved.map((c) => c.name.toLowerCase()).toSet();
          final derived = store.libraryAlbums
              .where((a) => !savedNames.contains(a.name.toLowerCase()))
              .toList(growable: false);

          if (saved.isEmpty && derived.isEmpty) {
            return const EmptyState(
              icon: Icons.album_rounded,
              title: 'No albums yet',
              subtitle:
                  'Albums from your liked songs, playlists, or saved albums appear here',
            );
          }

          final rows = <Widget>[
            for (final item in saved)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                leading: CoverArt(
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
                  item.artists.isNotEmpty ? item.artists : 'Saved album',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => CollectionScreen(
                      backend: backend,
                      kind: 'album',
                      id: item.id,
                      title: item.name,
                      source: item.source,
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
                leading: CoverArt(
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
                  MaterialPageRoute(
                    builder: (_) => LocalTracksScreen(
                      title: alb.name,
                      subtitle: alb.artists,
                      coverUrl: alb.coverUrl,
                      tracks: alb.tracks,
                      circularArt: false,
                    ),
                  ),
                ),
              ),
          ];

          return ListView.separated(
            padding: EdgeInsets.fromLTRB(
              4,
              6,
              4,
              MediaQuery.paddingOf(context).bottom + 32,
            ),
            physics: const BouncingScrollPhysics(),
            itemCount: rows.length,
            separatorBuilder: (_, __) =>
                const Divider(height: 1, indent: 84, endIndent: 16),
            itemBuilder: (_, i) => rows[i],
          );
        },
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
class LibraryPlaylistsScreen extends StatelessWidget {
  final BackendClient backend;

  const LibraryPlaylistsScreen({super.key, required this.backend});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Playlists'),
        actions: [
          GlowIconButton(
            tooltip: 'New playlist',
            icon: const Icon(Icons.add_rounded, size: 26),
            onPressed: () => showCreatePlaylistDialog(context),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: LibraryStore.instance,
        builder: (context, _) {
          final store = LibraryStore.instance;
          final playlists = store.playlists;
          final saved = store.savedCollections
              .where((c) => c.kind == 'playlist')
              .toList(growable: false);

          if (playlists.isEmpty && saved.isEmpty) {
            return EmptyState(
              icon: Icons.queue_music_rounded,
              title: 'No playlists yet',
              subtitle: 'Create a playlist or bookmark one to see it here',
              action: FilledButton.tonalIcon(
                onPressed: () => showCreatePlaylistDialog(context),
                icon: const Icon(Icons.add_rounded),
                label: const Text('New playlist'),
              ),
            );
          }

          final rows = <Widget>[
            for (final pl in playlists)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                leading: pl.tracks.isNotEmpty
                    ? CoverArt(
                        url: pl.tracks.first.images,
                        size: 52,
                        radius: 10,
                        fallback: Icons.queue_music_rounded,
                      )
                    : Container(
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
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => PlaylistScreen(playlistId: pl.id),
                  ),
                ),
              ),
            for (final item in saved)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                leading: CoverArt(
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
                  item.artists.isNotEmpty ? item.artists : 'Saved playlist',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => CollectionScreen(
                      backend: backend,
                      kind: 'playlist',
                      id: item.id,
                      title: item.name,
                      source: item.source,
                    ),
                  ),
                ),
              ),
          ];

          return ListView.separated(
            padding: EdgeInsets.fromLTRB(
              4,
              6,
              4,
              MediaQuery.paddingOf(context).bottom + 32,
            ),
            physics: const BouncingScrollPhysics(),
            itemCount: rows.length,
            separatorBuilder: (_, __) =>
                const Divider(height: 1, indent: 84, endIndent: 16),
            itemBuilder: (_, i) => rows[i],
          );
        },
      ),
    );
  }
}

/// 5. Device files (reads local audio files via Android MediaStore).
class DeviceFilesScreen extends StatefulWidget {
  const DeviceFilesScreen({super.key});

  @override
  State<DeviceFilesScreen> createState() => _DeviceFilesScreenState();
}

class _DeviceFilesScreenState extends State<DeviceFilesScreen> {
  final TextEditingController _filterCtrl = TextEditingController();
  List<Track> _tracks = const [];
  String _query = '';
  bool _loading = true;
  bool _hasPermission = false;

  @override
  void initState() {
    super.initState();
    _filterCtrl.addListener(() {
      final next = _filterCtrl.text.trim().toLowerCase();
      if (next != _query) setState(() => _query = next);
    });
    _load(askPermission: false);
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<void> _load(
      {bool askPermission = false, bool showSpinner = true}) async {
    if (mounted && showSpinner) {
      setState(() => _loading = true);
    }
    var granted = await hasAudioPermission();
    if (!granted && askPermission) {
      granted = await requestAudioPermission();
    }
    List<Track> tracks = const [];
    if (granted) {
      final raw = await listDeviceAudio();
      tracks = raw.map(Track.fromJson).toList(growable: false);
    }
    if (!mounted) return;
    setState(() {
      _hasPermission = granted;
      _tracks = tracks;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final filtered = _query.isEmpty
        ? _tracks
        : _tracks
            .where(
              (t) =>
                  t.name.toLowerCase().contains(_query) ||
                  t.artists.toLowerCase().contains(_query) ||
                  t.albumName.toLowerCase().contains(_query),
            )
            .toList(growable: false);

    return Scaffold(
      appBar: AppBar(title: const Text('Device files')),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
          : !_hasPermission
              ? EmptyState(
                  icon: Icons.folder_outlined,
                  title: 'Allow audio access',
                  subtitle:
                      'Grant audio permission to browse and play music stored on your phone',
                  action: FilledButton.tonalIcon(
                    onPressed: () => _load(askPermission: true),
                    icon: const Icon(Icons.folder_open_rounded),
                    label: const Text('Allow access'),
                  ),
                )
              : _tracks.isEmpty
                  ? EmptyState(
                      icon: Icons.audio_file_outlined,
                      title: 'No audio files found',
                      subtitle:
                          'Downloaded or local music on your phone will show here',
                      action: FilledButton.tonalIcon(
                        onPressed: () => _load(askPermission: false),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Scan again'),
                      ),
                    )
                  : ListenableBuilder(
                      listenable: PlayerController.instance,
                      builder: (context, _) {
                        final playingId = PlayerController.instance.current?.id;
                        final isPlaying = PlayerController.instance.playing;
                        return Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                              child: TextField(
                                controller: _filterCtrl,
                                decoration: InputDecoration(
                                  hintText: 'Find in Device files...',
                                  prefixIcon: const Icon(
                                    Icons.search_rounded,
                                    size: 20,
                                  ),
                                  suffixIcon: _query.isEmpty
                                      ? null
                                      : GlowIconButton(
                                          size: 36,
                                          glowSize: 48,
                                          icon: const Icon(
                                            Icons.close_rounded,
                                            size: 18,
                                          ),
                                          onPressed: _filterCtrl.clear,
                                        ),
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 10,
                                  ),
                                ),
                              ),
                            ),
                            if (filtered.length > 1)
                              _PlayShuffleBar(
                                tracks: filtered,
                                contextLabel: 'Device files',
                              ),
                            Expanded(
                              child: ExpressiveRefreshIndicator(
                                edgeOffset: 10,
                                onRefresh: () => _load(
                                    askPermission: false, showSpinner: false),
                                child: ListView.separated(
                                  physics: const AlwaysScrollableScrollPhysics(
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
                                    final track = filtered[index];
                                    final active = playingId == track.id;
                                    return ListTile(
                                      contentPadding: const EdgeInsets.only(
                                        left: 12,
                                        right: 8,
                                      ),
                                      leading: Container(
                                        width: 48,
                                        height: 48,
                                        decoration: BoxDecoration(
                                          color: scheme.surfaceContainerHigh,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: active
                                            ? Center(
                                                child: PlayingBars(
                                                  playing: isPlaying,
                                                  size: 16,
                                                  color: scheme.primary,
                                                ),
                                              )
                                            : Icon(
                                                Icons.audio_file_outlined,
                                                color: scheme.primary,
                                                size: 22,
                                              ),
                                      ),
                                      title: Text(
                                        track.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontWeight: active
                                              ? FontWeight.w800
                                              : FontWeight.w600,
                                          color: active ? scheme.primary : null,
                                        ),
                                      ),
                                      subtitle: Text(
                                        [
                                          if (track.artists.isNotEmpty)
                                            track.artists,
                                          if (track.albumName.isNotEmpty)
                                            track.albumName,
                                        ].join(' • '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      trailing: track.durationLabel.isNotEmpty
                                          ? Text(
                                              track.durationLabel,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: scheme.onSurfaceVariant,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                            )
                                          : null,
                                      onTap: () => playTrack(
                                        context,
                                        track,
                                        queue: filtered,
                                        index: index,
                                        contextLabel: 'Device files',
                                      ),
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
class LocalTracksScreen extends StatelessWidget {
  final String title;
  final String subtitle;
  final String coverUrl;
  final List<Track> tracks;
  final bool circularArt;

  const LocalTracksScreen({
    super.key,
    required this.title,
    this.subtitle = '',
    this.coverUrl = '',
    required this.tracks,
    this.circularArt = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(title, overflow: TextOverflow.ellipsis)),
      body: ListenableBuilder(
        listenable: PlayerController.instance,
        builder: (context, _) {
          final playingId = PlayerController.instance.current?.id;
          final isPlaying = PlayerController.instance.playing;
          return ListView(
            padding: EdgeInsets.only(
              bottom: MediaQuery.paddingOf(context).bottom + 32,
            ),
            physics: const BouncingScrollPhysics(),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 8),
                child: Column(
                  children: [
                    CoverArt(
                      url: coverUrl,
                      size: 164,
                      radius: circularArt ? 82 : 18,
                      elevated: true,
                      fallback: circularArt
                          ? Icons.person_rounded
                          : Icons.album_rounded,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (tracks.isNotEmpty)
                _PlayShuffleBar(tracks: tracks, contextLabel: title),
              for (var i = 0; i < tracks.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 72, endIndent: 16),
                ListTile(
                  contentPadding: const EdgeInsets.only(left: 16, right: 4),
                  leading: CoverArt(
                    url: tracks[i].images,
                    size: 46,
                    radius: 8,
                  ),
                  title: Text(
                    tracks[i].name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: playingId == tracks[i].id
                          ? FontWeight.w800
                          : FontWeight.w600,
                      color: playingId == tracks[i].id ? scheme.primary : null,
                    ),
                  ),
                  subtitle: Text(
                    tracks[i].artists,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TrackOfflineBadge(track: tracks[i]),
                      if (playingId == tracks[i].id)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: PlayingBars(playing: isPlaying, size: 16),
                        ),
                      TrackMenuButton(
                        track: tracks[i],
                        queue: tracks,
                        index: i,
                        contextLabel: title,
                      ),
                    ],
                  ),
                  onTap: () => playTrack(
                    context,
                    tracks[i],
                    queue: tracks,
                    index: i,
                    contextLabel: title,
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
