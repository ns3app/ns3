import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../routes/page_transitions.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/glow_button.dart';
import '../widgets/playing_bars.dart';
import '../widgets/shimmer.dart';
import '../widgets/track_menu.dart';
import 'collection_screen.dart';

/// Artist page with a discography grid.
class ArtistScreen extends StatefulWidget {
  final BackendClient backend;
  final String id;
  final String title;
  final String? source;

  const ArtistScreen({
    super.key,
    required this.backend,
    required this.id,
    required this.title,
    this.source,
  });

  @override
  State<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends State<ArtistScreen> {
  Artist? _artist;
  String? _error;
  bool _loading = true;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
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
      final raw = await widget.backend.callProvider(
        'metadata_provider',
        'getArtist',
        args: [widget.id],
        source: widget.source,
      );
      final artist = Artist.fromJson(Map<String, dynamic>.from(raw as Map));
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _artist = artist;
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
    final artist = _artist;
    return Scaffold(
      appBar: AppBar(title: const Text('Artist')),
      body: _loading
          ? const _ArtistSkeleton()
          : _error != null
              ? ErrorState(message: _error!, onRetry: _load)
              : artist == null
                  ? const SizedBox.shrink()
                  : _artistBody(artist),
    );
  }

  Widget _artistBody(Artist artist) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 300,
          child: ClipRect(
            child: RepaintBoundary(
              child: ArtworkBackdrop(url: artist.imageUrl, blur: 52),
            ),
          ),
        ),
        ExpressiveRefreshIndicator(
          edgeOffset: 10,
          onRefresh: () => _load(showSkeleton: false),
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            padding: EdgeInsets.only(
              bottom: MediaQuery.paddingOf(context).bottom + 32,
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                child: Column(
                  children: [
                    CoverArt(
                      url: artist.imageUrl,
                      size: 132,
                      radius: 66,
                      elevated: true,
                      fallback: Icons.person_rounded,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      artist.name,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color:
                            scheme.secondaryContainer.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${artist.albums.length} '
                        '${artist.albums.length == 1 ? 'release' : 'releases'}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onSecondaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              if (artist.topSongs.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Top songs',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      GlowTextButton(
                        icon: Icons.play_arrow_rounded,
                        label: 'Play',
                        onPressed: () => playTrack(
                          context,
                          artist.topSongs.first,
                          queue: artist.topSongs,
                          index: 0,
                          contextLabel: 'Top songs • ${artist.name}',
                        ),
                      ),
                      GlowIconButton(
                        tooltip: 'Shuffle top songs',
                        size: 40,
                        glowSize: 56,
                        icon: const Icon(Icons.shuffle_rounded, size: 20),
                        onPressed: () {
                          final c = PlayerController.instance;
                          if (!c.shuffle) c.toggleShuffle();
                          final idx = math.Random().nextInt(
                            artist.topSongs.length,
                          );
                          playTrack(
                            context,
                            artist.topSongs[idx],
                            queue: artist.topSongs,
                            index: idx,
                            contextLabel: 'Top songs • ${artist.name}',
                          );
                        },
                      ),
                    ],
                  ),
                ),
                ListenableBuilder(
                  listenable: PlayerController.instance,
                  builder: (context, _) {
                    final playingId = PlayerController.instance.current?.id;
                    final count =
                        artist.topSongs.length > 8 ? 8 : artist.topSongs.length;
                    return Column(
                      children: [
                        for (var i = 0; i < count; i++)
                          Material(
                            color: playingId == artist.topSongs[i].id
                                ? scheme.secondaryContainer.withValues(
                                    alpha: 0.45,
                                  )
                                : Colors.transparent,
                            child: ListTile(
                              contentPadding: const EdgeInsets.only(
                                left: 24,
                                right: 8,
                              ),
                              leading: CoverArt(
                              url: artist.topSongs[i].images,
                              size: 46,
                              radius: 10,
                            ),
                            title: Text(
                              artist.topSongs[i].name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: playingId == artist.topSongs[i].id
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: playingId == artist.topSongs[i].id
                                    ? scheme.primary
                                    : null,
                              ),
                            ),
                            subtitle: Text(
                              artist.topSongs[i].albumName.isNotEmpty
                                  ? artist.topSongs[i].albumName
                                  : artist.topSongs[i].artists,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (playingId == artist.topSongs[i].id)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 4),
                                    child: PlayingBars(
                                      playing:
                                          PlayerController.instance.playing,
                                      size: 16,
                                    ),
                                  ),
                                TrackMenuButton(
                                  track: artist.topSongs[i],
                                  queue: artist.topSongs,
                                  index: i,
                                  contextLabel: 'Top songs • ${artist.name}',
                                ),
                              ],
                            ),
                            onTap: () => playTrack(
                              context,
                              artist.topSongs[i],
                              queue: artist.topSongs,
                              index: i,
                              contextLabel: 'Top songs • ${artist.name}',
                            ),
                          ),
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 22),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: Text(
                  'Discography',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (artist.albums.isEmpty)
                const EmptyState(
                  icon: Icons.album_rounded,
                  title: 'No releases found',
                )
              else
                LayoutBuilder(
                  builder: (context, constraints) {
                    const spacing = 14.0;
                    final coverSize = (constraints.maxWidth - 48 - spacing) / 2;
                    final textScale = MediaQuery.textScalerOf(
                      context,
                    ).scale(1.0).clamp(1.0, 1.5);
                    return GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        crossAxisSpacing: spacing,
                        mainAxisSpacing: 18,
                        mainAxisExtent: coverSize + 14 + (50 * textScale),
                      ),
                      itemCount: artist.albums.length,
                      itemBuilder: (context, index) {
                        final album = artist.albums[index];
                        final heroTag =
                            'ns3-col-artist-${artist.id}-$index-${album.id}';
                        return _AlbumCard(
                          album: album,
                          heroTag: heroTag,
                          coverSize: coverSize,
                          onTap: () => Navigator.of(context).push(
                            SteadyPageRoute<void>(
                              builder: (_) => CollectionScreen(
                                backend: widget.backend,
                                kind: 'album',
                                id: album.id,
                                title: album.name,
                                source: album.source.isNotEmpty
                                    ? album.source
                                    : (artist.source.isNotEmpty
                                        ? artist.source
                                        : widget.source),
                                initialCoverUrl: album.coverUrl,
                                initialArtist: artist.name,
                                initialAlbumType: album.albumType,
                                heroTag: heroTag,
                                heroCardRadius: 18,
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AlbumCard extends StatelessWidget {
  final AlbumRef album;
  final String heroTag;
  final double coverSize;
  final VoidCallback onTap;

  const _AlbumCard({
    required this.album,
    required this.heroTag,
    required this.coverSize,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final parts = <String>[];
    if (album.albumType.isNotEmpty) {
      parts.add(
        '${album.albumType[0].toUpperCase()}${album.albumType.substring(1)}',
      );
    }
    if (album.releaseDate.isNotEmpty) parts.add(album.releaseDate);
    final subtitle = parts.isEmpty ? 'Album' : parts.join(' • ');

    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HeroCoverArt(
            heroTag: heroTag,
            heroCardRadius: 18,
            url: album.coverUrl,
            size: coverSize,
            radius: 18,
              elevated: true,
              fallback: Icons.album_rounded,
            ),
            const SizedBox(height: 10),
            Text(
              album.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
  }
}

class _ArtistSkeleton extends StatelessWidget {
  const _ArtistSkeleton();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;

    Widget block(double width, double height, {double radius = 12}) =>
        Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(radius),
          ),
        );

    return Shimmer(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
        children: [
          Center(child: block(132, 132, radius: 66)),
          const SizedBox(height: 18),
          Center(child: block(180, 22)),
          const SizedBox(height: 10),
          Center(child: block(100, 28, radius: 14)),
          const SizedBox(height: 32),
          Row(
            children: [
              Expanded(child: block(double.infinity, 150, radius: 18)),
              const SizedBox(width: 14),
              Expanded(child: block(double.infinity, 150, radius: 18)),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(child: block(double.infinity, 150, radius: 18)),
              const SizedBox(width: 14),
              Expanded(child: block(double.infinity, 150, radius: 18)),
            ],
          ),
        ],
      ),
    );
  }
}
