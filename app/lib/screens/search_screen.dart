import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../services/app_log.dart';
import '../services/extension_settings.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/glow_button.dart';
import '../widgets/playing_bars.dart';
import '../widgets/shimmer.dart';
import '../widgets/track_menu.dart';
import 'artist_screen.dart';
import 'collection_screen.dart';
import 'language_feed_screen.dart';

const String _kSearchBarHeroTag = 'ns3-expressive-search-bar';

class _LanguageGenre {
  final String name;
  final Color start;
  final Color end;
  final IconData icon;

  const _LanguageGenre(this.name, this.start, this.end, this.icon);
}

const List<_LanguageGenre> _languageGenres = [
  _LanguageGenre(
    'Hindi',
    Color(0xFFD84315),
    Color(0xFFFF7043),
    Icons.music_note_rounded,
  ),
  _LanguageGenre(
    'Punjabi',
    Color(0xFF6A1B9A),
    Color(0xFFAB47BC),
    Icons.bolt_rounded,
  ),
  _LanguageGenre(
    'Tamil',
    Color(0xFF00695C),
    Color(0xFF26A69A),
    Icons.graphic_eq_rounded,
  ),
  _LanguageGenre(
    'Telugu',
    Color(0xFF1565C0),
    Color(0xFF42A5F5),
    Icons.album_rounded,
  ),
  _LanguageGenre(
    'Malayalam',
    Color(0xFF1B5E20),
    Color(0xFF388E3C),
    Icons.spa_rounded,
  ),
  _LanguageGenre(
    'Kannada',
    Color(0xFFC62828),
    Color(0xFFEF5350),
    Icons.auto_awesome_rounded,
  ),
  _LanguageGenre(
    'Bengali',
    Color(0xFFAD1457),
    Color(0xFFEC407A),
    Icons.favorite_rounded,
  ),
  _LanguageGenre(
    'Marathi',
    Color(0xFFBF360C),
    Color(0xFFEF6C00),
    Icons.celebration_rounded,
  ),
  _LanguageGenre(
    'Odia',
    Color(0xFF006064),
    Color(0xFF0097A7),
    Icons.waves_rounded,
  ),
  _LanguageGenre(
    'English',
    Color(0xFF283593),
    Color(0xFF5C6BC0),
    Icons.headphones_rounded,
  ),
];

/// Material 3 Expressive Search tab:
/// - Hero pill Search Bar that expands into a dedicated searching mode screen
/// - 10 Language genre cards powered by YouTube Music's algorithm
class SearchScreen extends StatefulWidget {
  final BackendClient backend;

  const SearchScreen({super.key, required this.backend});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> with MornyeHeaderScroll {
  bool _onScroll(ScrollNotification notification) =>
      onHeaderScroll(notification);

  void _openSearchMode() {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 360),
        reverseTransitionDuration: const Duration(milliseconds: 260),
        pageBuilder: (_, animation, __) => _SearchModeScreen(
          backend: widget.backend,
          routeAnimation: animation,
        ),
        transitionsBuilder: (context, animation, secondary, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeInOutCubicEmphasized,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
            ),
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.04),
                end: Offset.zero,
              ).animate(curved),
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
                child: child,
              ),
            ),
          );
        },
      ),
    );
  }

  void _openLanguage(_LanguageGenre genre) {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 300),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (_, __, ___) => LanguageFeedScreen(
          backend: widget.backend,
          language: genre.name,
          accent: genre.start,
        ),
        transitionsBuilder: (_, animation, __, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.05),
                end: Offset.zero,
              ).animate(curved),
              child: child,
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mediaPadding = MediaQuery.viewPaddingOf(context);
    final topPad = mediaPadding.top;
    final bottomClearance =
        math.max(topPad + 56.0, mediaPadding.bottom + 56.0) + 68 + 28;
    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.5);

    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Stack(
        children: [
          Positioned.fill(
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              padding: EdgeInsets.fromLTRB(
                20,
                topPad + 128,
                20,
                bottomClearance,
              ),
              children: [
                // Material 3 Expressive Search Bar pill (morphs into search mode).
                Hero(
                  tag: _kSearchBarHeroTag,
                  flightShuttleBuilder: _searchBarShuttle,
                  child: Material(
                    color: scheme.surfaceContainerHigh,
                    shape: const StadiumBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: _openSearchMode,
                      splashFactory: NoSplash.splashFactory,
                      highlightColor: scheme.primary.withValues(alpha: 0.10),
                      child: SizedBox(
                        height: 58,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: Row(
                            children: [
                              Icon(
                                Icons.search_rounded,
                                size: 24,
                                color: scheme.onSurface,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Text(
                                  'Search songs, artists, albums...',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w500,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 26),
                Text(
                  'Languages',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    fontSize: 22,
                  ),
                ),
                const SizedBox(height: 14),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 14,
                    mainAxisExtent: 80 + (22 * textScale),
                  ),
                  itemCount: _languageGenres.length,
                  itemBuilder: (context, index) {
                    final genre = _languageGenres[index];
                    return _LanguageTile(
                      genre: genre,
                      onTap: () => _openLanguage(genre),
                    );
                  },
                ),
              ],
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: BigHeader(title: 'Search', progress: headerProgress),
          ),
        ],
      ),
    );
  }
}

Widget _searchBarShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection flightDirection,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final scheme = Theme.of(flightContext).colorScheme;
  return Material(
    color: scheme.surfaceContainerHigh,
    shape: const StadiumBorder(),
    clipBehavior: Clip.antiAlias,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(
        children: [
          Icon(
            Icons.search_rounded,
            size: 24,
            color: scheme.onSurface.withValues(alpha: 0.78),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              'Search songs, artists, albums...',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _LanguageTile extends StatelessWidget {
  final _LanguageGenre genre;
  final VoidCallback onTap;

  const _LanguageTile({required this.genre, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      color: genre.start,
      child: InkWell(
        onTap: onTap,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.white.withValues(alpha: 0.14),
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [genre.start, genre.end],
            ),
          ),
          child: Stack(
            children: [
              Positioned(
                right: -12,
                bottom: -14,
                child: Transform.rotate(
                  angle: -0.28,
                  child: Icon(
                    genre.icon,
                    size: 76,
                    color: Colors.white.withValues(alpha: 0.22),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Text(
                    genre.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      shadows: [
                        Shadow(
                          color: Colors.black26,
                          blurRadius: 6,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dedicated full-screen Searching Mode opened via Material 3 Expressive morph.
class _SearchModeScreen extends StatefulWidget {
  final BackendClient backend;
  final Animation<double> routeAnimation;

  const _SearchModeScreen({
    required this.backend,
    required this.routeAnimation,
  });

  @override
  State<_SearchModeScreen> createState() => _SearchModeScreenState();
}

class _SearchModeScreenState extends State<_SearchModeScreen>
    with SingleTickerProviderStateMixin {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  late final TabController _tabs = TabController(length: 4, vsync: this);

  List<SearchResult> _results = const [];
  List<String> _suggestions = const [];
  bool _showSuggestions = false;
  bool _loading = false;
  bool _hasSearched = false;
  bool _hasText = false;
  String? _error;
  String _region = ExtensionSettings.instance.region;
  String _lastSearchedQuery = '';
  int _searchSeq = 0;
  int _suggestSeq = 0;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _region = ExtensionSettings.instance.region;
    _controller.addListener(_onQueryChanged);
    ExtensionSettings.instance.addListener(_onSettingsChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    ExtensionSettings.instance.removeListener(_onSettingsChanged);
    _focusNode.dispose();
    _controller
      ..removeListener(_onQueryChanged)
      ..dispose();
    _tabs.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    final text = _controller.text;
    final hasText = text.isNotEmpty;
    if (hasText != _hasText) setState(() => _hasText = hasText);
    _debounce?.cancel();
    final trimmed = text.trim();
    if (trimmed.length < 2) {
      if (_showSuggestions || _suggestions.isNotEmpty) {
        setState(() {
          _showSuggestions = false;
          _suggestions = const [];
        });
      }
      return;
    }
    if (!_hasSearched || trimmed != _lastSearchedQuery) {
      _debounce = Timer(const Duration(milliseconds: 220), () {
        _fetchSuggestions(trimmed);
      });
    }
  }

  Future<void> _fetchSuggestions(String query) async {
    final seq = ++_suggestSeq;
    try {
      final raw = await widget.backend.callProvider(
        'metadata_provider',
        'getSearchSuggestions',
        args: [query],
      );
      if (!mounted || seq != _suggestSeq) return;
      if (_controller.text.trim() != query) return;
      final list = raw is List
          ? raw.map((e) => '$e'.trim()).where((s) => s.isNotEmpty).toList()
          : <String>[];
      setState(() {
        _suggestions = list;
        _showSuggestions = list.isNotEmpty;
      });
    } catch (_) {}
  }

  void _onSettingsChanged() {
    final nextRegion = ExtensionSettings.instance.region;
    if (nextRegion == _region) return;
    final previousRegion = _region;
    if (mounted) setState(() => _region = nextRegion);
    final query = _controller.text.trim();
    if (_hasSearched && query.isNotEmpty) {
      AppLog.instance.info(
        'search',
        'region $previousRegion -> $nextRegion, refreshing "$query"',
      );
      _search();
    }
  }

  void _submit([String? override]) {
    if (override != null) {
      _controller.text = override;
      _controller.selection = TextSelection.collapsed(offset: override.length);
    }
    _debounce?.cancel();
    _focusNode.unfocus();
    setState(() => _showSuggestions = false);
    _search();
  }

  void _clear() {
    _debounce?.cancel();
    _searchSeq++;
    _suggestSeq++;
    _lastSearchedQuery = '';
    _controller.clear();
    setState(() {
      _results = const [];
      _suggestions = const [];
      _showSuggestions = false;
      _loading = false;
      _hasSearched = false;
      _error = null;
    });
    _focusNode.requestFocus();
  }

  Future<void> _search({bool showSkeleton = true}) async {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    final seq = ++_searchSeq;
    _suggestSeq++;
    _hasSearched = true;
    _lastSearchedQuery = query;
    LibraryStore.instance.addSearchQuery(query);

    setState(() {
      if (showSkeleton) _loading = true;
      _showSuggestions = false;
      _error = null;
    });

    try {
      final raw = await widget.backend.callProvider(
        'metadata_provider',
        'customSearch',
        args: [
          query,
          <String, dynamic>{
            'tasteProfile': LibraryStore.instance.tasteProfile(),
          },
        ],
      );
      if (!mounted || seq != _searchSeq) return;
      final items = <SearchResult>[];
      for (final entry in (raw as List?) ?? const []) {
        if (entry is Map) {
          items.add(SearchResult.fromJson(Map<String, dynamic>.from(entry)));
        }
      }
      setState(() {
        _results = items;
        _loading = false;
      });
      _tabs.index = 0;
    } catch (error) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _open(
    SearchResult item, {
    List<Track>? queue,
    int? index,
    String? ctx,
  }) {
    if (item.itemType == 'album' || item.itemType == 'playlist') {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => CollectionScreen(
            backend: widget.backend,
            kind: item.itemType,
            id: item.id,
            title: item.name,
            source: item.source,
          ),
        ),
      );
      return;
    }
    if (item.itemType == 'artist') {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ArtistScreen(
            backend: widget.backend,
            id: item.id,
            title: item.name,
            source: item.source,
          ),
        ),
      );
      return;
    }
    playTrack(
      context,
      item.toTrack(),
      queue: queue,
      index: index,
      contextLabel: ctx ??
          'Search • ${_lastSearchedQuery.isNotEmpty ? _lastSearchedQuery : item.name}',
    );
  }

  List<SearchResult> _resultsOf(String type) =>
      _results.where((r) => r.itemType == type).toList(growable: false);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final topPad = MediaQuery.viewPaddingOf(context).top;

    return Scaffold(
      backgroundColor: scheme.surface,
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(12, topPad + 10, 12, 8),
            child: Hero(
              tag: _kSearchBarHeroTag,
              flightShuttleBuilder: _searchBarShuttle,
              child: Material(
                color: scheme.surfaceContainerHigh,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  height: 58,
                  child: Row(
                    children: [
                      GlowIconButton(
                        tooltip: 'Back',
                        size: 46,
                        glowSize: 58,
                        icon: const Icon(Icons.arrow_back_rounded, size: 22),
                        onPressed: () {
                          _focusNode.unfocus();
                          Navigator.of(context).pop();
                        },
                      ),
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          focusNode: _focusNode,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => _submit(),
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Search songs, artists, albums...',
                            hintStyle: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w500,
                            ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 14,
                            ),
                          ),
                        ),
                      ),
                      if (_hasText)
                        GlowIconButton(
                          tooltip: 'Clear',
                          size: 42,
                          glowSize: 52,
                          icon: const Icon(Icons.close_rounded, size: 20),
                          onPressed: _clear,
                        ),
                      GlowIconButton(
                        tooltip: 'Search',
                        size: 46,
                        glowSize: 58,
                        glowColor: scheme.primary,
                        icon: Icon(
                          Icons.arrow_forward_rounded,
                          size: 22,
                          color: scheme.primary,
                        ),
                        onPressed: _submit,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.25),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOutCubic,
              child: _showSuggestions
                  ? _buildSuggestions(context)
                  : _loading
                      ? const _SearchResultsSkeleton(key: ValueKey('loading'))
                      : _buildContent(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestions(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bottomPad = MediaQuery.paddingOf(context).bottom + 32;
    return ListView.builder(
      key: const ValueKey('suggestions'),
      padding: EdgeInsets.fromLTRB(8, 8, 8, bottomPad),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: _suggestions.length,
      itemBuilder: (context, index) {
        final suggestion = _suggestions[index];
        return ListTile(
          leading: Icon(Icons.search_rounded, color: scheme.onSurfaceVariant),
          title: Text(
            suggestion,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          trailing: GlowIconButton(
            tooltip: 'Insert query',
            size: 38,
            glowSize: 50,
            icon: const Icon(Icons.north_west_rounded, size: 18),
            onPressed: () {
              _controller.text = suggestion;
              _controller.selection = TextSelection.collapsed(
                offset: suggestion.length,
              );
            },
          ),
          onTap: () => _submit(suggestion),
        );
      },
    );
  }

  Widget _buildContent(BuildContext context) {
    if (_error != null && _results.isEmpty) {
      return ErrorState(
        key: const ValueKey('error'),
        message: _error!,
        onRetry: _search,
      );
    }
    if (!_hasSearched) {
      return _SearchModeIdle(
        key: const ValueKey('idle'),
        onSuggestion: (q) => _submit(q),
      );
    }
    if (_results.isEmpty) {
      return EmptyState(
        key: const ValueKey('empty'),
        icon: Icons.search_off_rounded,
        title: 'No results found',
        subtitle: 'No results for "${_controller.text.trim()}". '
            'Try different keywords or switch region.',
      );
    }

    final tracks = _resultsOf('track');
    final albums = _resultsOf('album');
    final artists = _resultsOf('artist');

    return Column(
      key: ValueKey('results-$_lastSearchedQuery-${_results.length}'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: TabBar(
            controller: _tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            dividerHeight: 0,
            splashFactory: NoSplash.splashFactory,
            tabs: [
              const Tab(text: 'All'),
              Tab(text: 'Songs (${tracks.length})'),
              Tab(text: 'Albums (${albums.length})'),
              Tab(text: 'Artists (${artists.length})'),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _buildAllTab(context, tracks, albums, artists),
              _resultList(tracks, 'No songs found'),
              _resultList(albums, 'No albums found'),
              _resultList(artists, 'No artists found'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAllTab(
    BuildContext context,
    List<SearchResult> tracks,
    List<SearchResult> albums,
    List<SearchResult> artists,
  ) {
    final top = _results.firstWhere(
      (r) => r.isTopResult,
      orElse: () => _results.first,
    );
    final previewTracks = tracks
        .where((t) => !(top.itemType == 'track' && t.id == top.id))
        .take(4)
        .toList();

    return ListenableBuilder(
      listenable: PlayerController.instance,
      builder: (context, _) {
        final playingId = PlayerController.instance.current?.id;
        final isPlaying = PlayerController.instance.playing;

        return ExpressiveRefreshIndicator(
          edgeOffset: 10,
          onRefresh: () => _search(showSkeleton: false),
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(
              16,
              10,
              16,
              MediaQuery.paddingOf(context).bottom + 32,
            ),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              const SectionHeader('Top result'),
              _TopResultCard(
                item: top,
                active: top.itemType == 'track' && playingId == top.id,
                playing: isPlaying,
                onTap: () => _open(top),
              ),
              if (previewTracks.isNotEmpty) ...[
                const SizedBox(height: 22),
                SectionHeader(
                  'Songs',
                  action: tracks.length > 4
                      ? SectionLink(
                          label: 'See all',
                          onPressed: () => _tabs.animateTo(1),
                        )
                      : null,
                ),
                for (final t in previewTracks)
                  _buildResultTile(context, t, playingId, isPlaying),
              ],
              if (albums.isNotEmpty) ...[
                const SizedBox(height: 22),
                SectionHeader(
                  'Albums',
                  action: SectionLink(
                    label: 'See all',
                    onPressed: () => _tabs.animateTo(2),
                  ),
                ),
                _buildHorizontalShelf(albums, circular: false),
              ],
              if (artists.isNotEmpty) ...[
                const SizedBox(height: 22),
                SectionHeader(
                  'Artists',
                  action: SectionLink(
                    label: 'See all',
                    onPressed: () => _tabs.animateTo(3),
                  ),
                ),
                _buildHorizontalShelf(artists, circular: true),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildHorizontalShelf(
    List<SearchResult> items, {
    required bool circular,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.5);
    return SizedBox(
      height: 132 + 10 + (48 * textScale),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        clipBehavior: Clip.none,
        itemCount: items.length > 10 ? 10 : items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, index) {
          final item = items[index];
          return SizedBox(
            width: 132,
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              splashFactory: NoSplash.splashFactory,
              onTap: () => _open(item),
              child: Column(
                crossAxisAlignment: circular
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  CoverArt(
                    url: item.coverUrl,
                    size: 132,
                    radius: circular ? 66 : 14,
                    fallback: item.icon,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: circular ? TextAlign.center : TextAlign.start,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (item.artists.isNotEmpty && !circular)
                    Text(
                      item.displaySubtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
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

  Widget _resultList(List<SearchResult> items, String emptyTitle) {
    if (items.isEmpty) {
      return EmptyState(icon: Icons.music_off_rounded, title: emptyTitle);
    }
    return ListenableBuilder(
      listenable: PlayerController.instance,
      builder: (context, _) {
        final playingId = PlayerController.instance.current?.id;
        final isPlaying = PlayerController.instance.playing;
        final queue = items.first.itemType == 'track'
            ? items.map((e) => e.toTrack()).toList(growable: false)
            : null;
        return ListView.builder(
          padding: EdgeInsets.fromLTRB(
            8,
            8,
            8,
            MediaQuery.paddingOf(context).bottom + 32,
          ),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          itemCount: items.length,
          itemBuilder: (context, index) => _buildResultTile(
            context,
            items[index],
            playingId,
            isPlaying,
            queue: queue,
            index: queue != null ? index : null,
          ),
        );
      },
    );
  }

  Widget _buildResultTile(
    BuildContext context,
    SearchResult item,
    String? playingId,
    bool isPlaying, {
    List<Track>? queue,
    int? index,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final isTrack = item.itemType == 'track';
    final active = isTrack && playingId == item.id;
    final isArtist = item.itemType == 'artist';

    return ListTile(
      contentPadding: const EdgeInsets.only(left: 12, right: 4),
      leading: CoverArt(
        url: item.coverUrl,
        size: 50,
        radius: isArtist ? 25 : 10,
        fallback: item.icon,
      ),
      title: Text(
        item.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: active ? FontWeight.w800 : FontWeight.w600,
          color: active ? scheme.primary : null,
        ),
      ),
      subtitle: Text(
        item.displaySubtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: isTrack
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (active)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: PlayingBars(playing: isPlaying, size: 16),
                  ),
                TrackMenuButton(
                  track: item.toTrack(),
                  queue: queue,
                  index: index,
                  contextLabel: 'Search • $_lastSearchedQuery',
                ),
              ],
            )
          : const Icon(Icons.chevron_right_rounded),
      onTap: () => _open(item, queue: queue, index: index),
    );
  }
}

class _SearchResultsSkeleton extends StatelessWidget {
  const _SearchResultsSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    Widget block(double w, double h, {double r = 10}) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(r),
          ),
        );
    return Shimmer(
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          MediaQuery.paddingOf(context).bottom + 32,
        ),
        children: [
          block(120, 18),
          const SizedBox(height: 12),
          block(double.infinity, 102, r: 24),
          const SizedBox(height: 24),
          for (var i = 0; i < 6; i++) ...[
            if (i > 0) const SizedBox(height: 14),
            Row(
              children: [
                block(50, 50, r: 10),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      block(double.infinity, 14),
                      const SizedBox(height: 6),
                      block(140, 11),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _TopResultCard extends StatelessWidget {
  final SearchResult item;
  final bool active;
  final bool playing;
  final VoidCallback onTap;

  const _TopResultCard({
    required this.item,
    required this.active,
    required this.playing,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final typeLabel = switch (item.itemType) {
      'album' => 'Album',
      'artist' => 'Artist',
      'playlist' => 'Playlist',
      _ => 'Song',
    };

    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashFactory: NoSplash.splashFactory,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CoverArt(
                url: item.coverUrl,
                size: 76,
                radius: item.itemType == 'artist' ? 38 : 16,
                elevated: true,
                fallback: item.icon,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        typeLabel.toUpperCase(),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (item.artists.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        item.artists,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: onTap,
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  padding: const EdgeInsets.all(14),
                  minimumSize: const Size(48, 48),
                ),
                child: active
                    ? PlayingBars(
                        playing: playing,
                        size: 18,
                        color: scheme.onPrimary,
                      )
                    : Icon(
                        item.itemType == 'track'
                            ? Icons.play_arrow_rounded
                            : Icons.chevron_right_rounded,
                        size: 24,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchModeIdle extends StatelessWidget {
  final ValueChanged<String> onSuggestion;

  const _SearchModeIdle({super.key, required this.onSuggestion});

  static const _suggestions = [
    'Latest songs',
    'Top hits 2026',
    'Arijit Singh',
    'Lofi chill',
    'Punjabi hits',
    'Atif Aslam',
    'Shreya Ghoshal',
    'Coke Studio',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: LibraryStore.instance,
      builder: (context, _) {
        final history = LibraryStore.instance.searchHistory;
        return ListView(
          padding: EdgeInsets.fromLTRB(
            20,
            16,
            20,
            MediaQuery.paddingOf(context).bottom + 32,
          ),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            if (history.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Recent searches',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  GlowTextButton(
                    label: 'Clear all',
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    onPressed: LibraryStore.instance.clearSearchHistory,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final q in history)
                    InputChip(
                      avatar: const Icon(Icons.history_rounded, size: 16),
                      label: Text(q),
                      onPressed: () => onSuggestion(q),
                      onDeleted: () =>
                          LibraryStore.instance.removeSearchQuery(q),
                    ),
                ],
              ),
              const SizedBox(height: 24),
            ],
            Text(
              'Try these',
              style: theme.textTheme.labelLarge?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final suggestion in _suggestions)
                  ActionChip(
                    label: Text(suggestion),
                    onPressed: () => onSuggestion(suggestion),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}
