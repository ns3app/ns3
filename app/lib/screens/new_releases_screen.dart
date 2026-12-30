import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../routes/page_transitions.dart';
import '../services/library_store.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/shimmer.dart';
import 'collection_screen.dart';

/// Full grid of new albums, EPs, and singles from YouTube Music.
class NewReleasesScreen extends StatefulWidget {
  final BackendClient backend;
  final String title;
  final String browseId;
  final String params;

  const NewReleasesScreen({
    super.key,
    required this.backend,
    this.title = 'New releases',
    this.browseId = 'FEmusic_new_releases_albums',
    this.params = 'ggMEgALSAg%3D%3D',
  });

  @override
  State<NewReleasesScreen> createState() => _NewReleasesScreenState();
}

class _NewReleasesScreenState extends State<NewReleasesScreen> {
  List<SearchResult> _items = const [];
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
        'getNewReleases',
        args: [
          widget.browseId,
          widget.params,
          LibraryStore.instance.tasteProfile(),
        ],
      );
      final list = <SearchResult>[];
      if (raw is Map) {
        final rawItems = raw['items'];
        if (rawItems is List) {
          for (final entry in rawItems) {
            if (entry is Map) {
              final item = SearchResult.fromJson(
                Map<String, dynamic>.from(entry),
              );
              if (item.id.isNotEmpty) list.add(item);
            }
          }
        }
      }
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: _loading
          ? const TrackListSkeleton(count: 10)
          : _error != null
              ? ErrorState(message: _error!, onRetry: _load)
              : _items.isEmpty
                  ? const EmptyState(
                      icon: Icons.album_rounded,
                      title: 'No new releases found',
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        const spacing = 14.0;
                        final coverSize =
                            (constraints.maxWidth - 40 - spacing) / 2;
                        final textScale = MediaQuery.textScalerOf(
                          context,
                        ).scale(1.0).clamp(1.0, 1.5);
                        return ExpressiveRefreshIndicator(
                          edgeOffset: 10,
                          onRefresh: () => _load(showSkeleton: false),
                          child: GridView.builder(
                            padding: EdgeInsets.fromLTRB(
                              20,
                              12,
                              20,
                              MediaQuery.paddingOf(context).bottom + 32,
                            ),
                            physics: const AlwaysScrollableScrollPhysics(
                              parent: BouncingScrollPhysics(),
                            ),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: spacing,
                              mainAxisSpacing: 20,
                              mainAxisExtent: coverSize + 10 + (48 * textScale),
                            ),
                            itemCount: _items.length,
                            itemBuilder: (context, index) {
                              final item = _items[index];
                              final heroTag =
                                  'ns3-col-newrel-$index-${item.id}';
                              return InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () => Navigator.of(context).push(
                                  SteadyPageRoute<void>(
                                    builder: (_) => CollectionScreen(
                                      backend: widget.backend,
                                      kind: item.itemType == 'playlist'
                                          ? 'playlist'
                                          : 'album',
                                      id: item.id,
                                      title: item.name,
                                      source: item.source,
                                      initialCoverUrl: item.coverUrl,
                                      initialArtist: item.artists,
                                      initialAlbumType: item.albumType,
                                      heroTag: heroTag,
                                      heroCardRadius: 12,
                                    ),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    HeroCoverArt(
                                      heroTag: heroTag,
                                      heroCardRadius: 12,
                                      url: item.coverUrl,
                                      size: coverSize,
                                      radius: 12,
                                      fallback: item.icon,
                                    ),
                                      const SizedBox(height: 8),
                                      Text(
                                        item.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 14,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        item.displaySubtitle,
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
                          ),
                        );
                      },
                    ),
    );
  }
}
