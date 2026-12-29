import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../backend.dart';
import '../models.dart';
import '../play.dart';
import '../routes/card_zoom_route.dart';
import '../routes/page_transitions.dart';
import '../services/extension_settings.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../services/recent_access_store.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/expressive_refresh.dart';
import '../widgets/frosted_popup.dart';
import '../widgets/grouped_ui_widgets.dart';
import '../widgets/playing_bars.dart';
import '../widgets/shimmer.dart';
import '../widgets/track_menu.dart';
import 'artist_screen.dart';
import 'collection_screen.dart';

enum _SearchSortOption {
  defaultOrder,
  titleAsc,
  titleDesc,
  artistAsc,
  artistDesc,
  durationAsc,
  durationDesc,
}

/// Full-featured inline Search tab:
/// - Large collapsing `Search` header with trailing circular settings button
/// - 44dp frosted translucent search capsule with leading provider picker &
///   trailing paste / clear buttons
/// - Empty state (focused or unfocused): artwork-backed `Recent` access list
///   with `Clear all` and per-row dismiss
/// - Active search: live debounced search (`800ms`, >= 3 chars; Enter >= 2),
///   horizontal borderless filter pills, grouped `24dp` result cards
///   (`Artists -> Albums -> Playlists -> Songs`) with `56x56` covers, no
///   chevrons on collection rows, sort menu on first section, and hero zoom on
///   album/playlist cards & rows.
class SearchScreen extends StatefulWidget {
  final BackendClient backend;
  final VoidCallback? onOpenSettings;

  const SearchScreen({
    super.key,
    required this.backend,
    this.onOpenSettings,
  });

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen>
    with AutomaticKeepAliveClientMixin, CollapsingHeaderScroll {
  static const int _minLiveSearchChars = 3;
  static const int _minSubmitSearchChars = 2;
  static const Duration _liveSearchDelay = Duration(milliseconds: 800);

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  List<SearchResult> _results = const [];
  bool _searchLoading = false;
  String? _searchError;
  String? _activeSearchInput;
  String? _lastSearchKey;
  String _selectedFilter = 'all';
  String? _selectedProvider; // null == Auto
  _SearchSortOption _sortOption = _SearchSortOption.defaultOrder;
  String _region = ExtensionSettings.instance.region;
  int _searchSeq = 0;
  Timer? _liveSearchDebounce;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _region = ExtensionSettings.instance.region;
    _controller.addListener(_onQueryChanged);
    _focusNode.addListener(_onFocusChanged);
    ExtensionSettings.instance.addListener(_onSettingsChanged);
    unawaited(RecentAccessStore.instance.load());
  }

  @override
  void dispose() {
    _liveSearchDebounce?.cancel();
    ExtensionSettings.instance.removeListener(_onSettingsChanged);
    _focusNode
      ..removeListener(_onFocusChanged)
      ..dispose();
    _controller
      ..removeListener(_onQueryChanged)
      ..dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onSettingsChanged() {
    final nextRegion = ExtensionSettings.instance.region;
    if (nextRegion == _region) return;
    _region = nextRegion;
    final query = _controller.text.trim();
    if (query.length >= _minSubmitSearchChars && _activeSearchInput != null) {
      _lastSearchKey = null;
      unawaited(_performSearch(query));
    }
  }

  List<ExtensionInfo> _searchProviders() => widget.backend.extensions
      .where(
        (ext) =>
            ext.enabled &&
            ext.loaded &&
            ext.implements('metadata_provider'),
      )
      .toList(growable: false);

  void _onQueryChanged() {
    final text = _controller.text.trim();
    _liveSearchDebounce?.cancel();

    if (text.isEmpty) {
      if (_activeSearchInput != null ||
          _results.isNotEmpty ||
          _searchError != null ||
          _searchLoading) {
        _resetSearchState(clearText: false, unfocus: false);
      } else if (mounted) {
        setState(() {});
      }
      return;
    }

    if (_activeSearchInput != null && _activeSearchInput != text) {
      _activeSearchInput = null;
    }
    if (mounted) setState(() {});

    if (text.length >= _minLiveSearchChars) {
      _liveSearchDebounce = Timer(_liveSearchDelay, () {
        if (mounted && _controller.text.trim() == text) {
          unawaited(_performSearch(text));
        }
      });
    }
  }

  void _onSubmitted(String _) {
    _liveSearchDebounce?.cancel();
    final text = _controller.text.trim();
    _focusNode.unfocus();
    if (text.length >= _minSubmitSearchChars) {
      unawaited(_performSearch(text));
    }
  }

  void _resetSearchState({bool clearText = true, bool unfocus = true}) {
    _liveSearchDebounce?.cancel();
    _searchSeq++;
    _lastSearchKey = null;
    _activeSearchInput = null;
    if (clearText && _controller.text.isNotEmpty) {
      _controller.clear();
    }
    if (unfocus) _focusNode.unfocus();
    setState(() {
      _results = const [];
      _searchLoading = false;
      _searchError = null;
      _selectedFilter = 'all';
      _sortOption = _SearchSortOption.defaultOrder;
    });
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(const SnackBar(content: Text('Clipboard is empty')));
      return;
    }
    _controller.text = text;
    _controller.selection = TextSelection.collapsed(offset: text.length);
    if (text.length >= _minSubmitSearchChars) {
      _focusNode.unfocus();
      unawaited(_performSearch(text));
    } else {
      _focusNode.requestFocus();
    }
  }

  void _showProviderPicker() {
    final providers = _searchProviders();
    showFrostedPopup<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 0, 8, 12),
                child: Text(
                  'Search provider',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              ListTile(
                leading: Icon(
                  _selectedProvider == null
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: _selectedProvider == null
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                title: const Text(
                  'Auto',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: providers.isNotEmpty
                    ? Text('Default (${providers.first.displayName})')
                    : null,
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _selectProvider(null);
                },
              ),
              for (final ext in providers)
                ListTile(
                  leading: Icon(
                    _selectedProvider == ext.name
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: _selectedProvider == ext.name
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  title: Text(
                    ext.displayName,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _selectProvider(ext.name);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _selectProvider(String? name) {
    if (_selectedProvider == name) return;
    setState(() {
      _selectedProvider = name;
      _lastSearchKey = null;
    });
    final text = _controller.text.trim();
    if (text.length >= _minSubmitSearchChars) {
      unawaited(_performSearch(text));
    }
  }

  Future<void> _performSearch(
    String query, {
    String? filterOverride,
    bool force = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final filter = filterOverride ?? _selectedFilter;
    final searchKey = '${_selectedProvider ?? 'auto'}:$trimmed:$filter';
    if (!force && _lastSearchKey == searchKey) {
      _activeSearchInput = trimmed;
      if (mounted) setState(() {});
      return;
    }

    final seq = ++_searchSeq;
    _lastSearchKey = searchKey;
    _activeSearchInput = trimmed;
    _sortOption = _SearchSortOption.defaultOrder;
    LibraryStore.instance.addSearchQuery(trimmed);

    setState(() {
      _searchLoading = true;
      _searchError = null;
    });

    try {
      final options = <String, dynamic>{
        'tasteProfile': LibraryStore.instance.tasteProfile(),
        if (filter != 'all') 'filter': filter,
      };
      final raw = await widget.backend.callProvider(
        'metadata_provider',
        'customSearch',
        args: [trimmed, options],
        source: _selectedProvider,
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
        _searchLoading = false;
      });
    } catch (error) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchError = '$error';
        _searchLoading = false;
      });
    }
  }

  void _openItem(
    SearchResult item, {
    List<Track>? queue,
    int? index,
    String? ctx,
  }) {
    _focusNode.unfocus();
    unawaited(RecentAccessStore.instance.record(item));
    if (item.itemType == 'album' || item.itemType == 'playlist') {
      pushCardPage<void>(
        context,
        (_) => CollectionScreen(
          backend: widget.backend,
          kind: item.itemType,
          id: item.id,
          title: item.name,
          source: item.source.isNotEmpty ? item.source : _selectedProvider,
        ),
      );
      return;
    }
    if (item.itemType == 'artist') {
      Navigator.of(context).push(
        SteadyPageRoute<void>(
          builder: (_) => ArtistScreen(
            backend: widget.backend,
            id: item.id,
            title: item.name,
            source: item.source.isNotEmpty ? item.source : _selectedProvider,
          ),
        ),
      );
      return;
    }
    playTrack(
      context,
      item.toTrack(),
      contextLabel: ctx ?? item.name,
      startRadio: true,
    );
  }

  String _searchHint() {
    if (_selectedProvider != null) {
      final info = widget.backend.extensionInfo(_selectedProvider!);
      if (info != null) return 'Search ${info.displayName}...';
    }
    final providers = _searchProviders();
    if (providers.isNotEmpty) {
      return 'Search ${providers.first.displayName}...';
    }
    return 'Search songs, albums, artists...';
  }

  String _sortLabel(_SearchSortOption opt) => switch (opt) {
        _SearchSortOption.defaultOrder => 'Sort',
        _SearchSortOption.titleAsc => 'Title (A–Z)',
        _SearchSortOption.titleDesc => 'Title (Z–A)',
        _SearchSortOption.artistAsc => 'Artist (A–Z)',
        _SearchSortOption.artistDesc => 'Artist (Z–A)',
        _SearchSortOption.durationAsc => 'Shortest',
        _SearchSortOption.durationDesc => 'Longest',
      };

  void _showSortOptions() {
    showFrostedPopup<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 0, 8, 12),
                child: Text(
                  'Sort results',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              for (final opt in _SearchSortOption.values)
                ListTile(
                  leading: Icon(
                    opt == _sortOption
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: opt == _sortOption
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  title: Text(
                    opt == _SearchSortOption.defaultOrder
                        ? 'Default order'
                        : _sortLabel(opt),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    if (_sortOption != opt) setState(() => _sortOption = opt);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmClearRecents() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Clear all'),
        content: const Text('Remove all recently opened items from Search?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Clear all'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await RecentAccessStore.instance.clear();
    }
  }

  List<SearchResult> _sorted(List<SearchResult> items) {
    if (items.isEmpty || _sortOption == _SearchSortOption.defaultOrder) {
      return items;
    }
    final copy = [...items];
    switch (_sortOption) {
      case _SearchSortOption.defaultOrder:
        break;
      case _SearchSortOption.titleAsc:
        copy.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case _SearchSortOption.titleDesc:
        copy.sort((a, b) => b.name.toLowerCase().compareTo(a.name.toLowerCase()));
      case _SearchSortOption.artistAsc:
        copy.sort(
          (a, b) => a.artists.toLowerCase().compareTo(b.artists.toLowerCase()),
        );
      case _SearchSortOption.artistDesc:
        copy.sort(
          (a, b) => b.artists.toLowerCase().compareTo(a.artists.toLowerCase()),
        );
      case _SearchSortOption.durationAsc:
        copy.sort((a, b) => a.durationMs.compareTo(b.durationMs));
      case _SearchSortOption.durationDesc:
        copy.sort((a, b) => b.durationMs.compareTo(a.durationMs));
    }
    return copy;
  }

  List<SearchResult> _ofType(String type) =>
      _results.where((r) => r.itemType == type).toList(growable: false);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final mediaPadding = MediaQuery.viewPaddingOf(context);
    final topPad = mediaPadding.top;
    final bottomClearance =
        math.max(topPad + 56.0, mediaPadding.bottom + 56.0) + 74 + 28;

    final searchText = _controller.text.trim();
    final hasSearchInput = searchText.isNotEmpty;
    final hasActualResults = _results.isNotEmpty;
    final hasActiveSearchSurface = hasSearchInput &&
        (_activeSearchInput == searchText ||
            hasActualResults ||
            _searchLoading ||
            _searchError != null);
    final showRecentAccess = !hasActiveSearchSurface && !_searchLoading;
    final showEmptySearch =
        hasActiveSearchSurface && !_searchLoading && _searchError == null && !hasActualResults;

    final tracks = _sorted(_ofType('track'));
    final albums = _sorted(_ofType('album'));
    final playlists = _sorted(_ofType('playlist'));
    final artists = _sorted(_ofType('artist'));

    final content = ListenableBuilder(
      listenable: Listenable.merge([
        PlayerController.instance,
        RecentAccessStore.instance,
        LibraryStore.instance,
      ]),
      builder: (context, _) {
        final playingId = PlayerController.instance.current?.id;
        final isPlaying = PlayerController.instance.playing;

        return CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(16, topPad + 124, 16, 8),
              sliver: SliverToBoxAdapter(
                child: _FrostedSearchBar(
                  controller: _controller,
                  focusNode: _focusNode,
                  hintText: _searchHint(),
                  onPickProvider: _showProviderPicker,
                  onPaste: _pasteFromClipboard,
                  onClear: () => _resetSearchState(clearText: true, unfocus: true),
                  onSubmitted: _onSubmitted,
                ),
              ),
            ),
            if (hasActiveSearchSurface)
              SliverToBoxAdapter(
                child: _buildFilterBar(
                  hasTracks: tracks.isNotEmpty,
                  hasAlbums: albums.isNotEmpty,
                  hasArtists: artists.isNotEmpty,
                  hasPlaylists: playlists.isNotEmpty,
                ),
              ),
            if (_searchLoading && hasActualResults)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: LinearProgressIndicator(minHeight: 2.5),
                ),
              ),
            if (showRecentAccess)
              ..._buildRecentAccessSlivers()
            else if (hasActiveSearchSurface)
              ..._buildSearchResultSlivers(
                tracks: tracks,
                albums: albums,
                playlists: playlists,
                artists: artists,
                playingId: playingId,
                isPlaying: isPlaying,
                showEmpty: showEmptySearch,
              ),
            SliverToBoxAdapter(child: SizedBox(height: bottomClearance)),
          ],
        );
      },
    );

    final settingsAction = widget.onOpenSettings == null
        ? null
        : _CircleHeaderButton(
            icon: Icons.person_outline_rounded,
            tooltip: 'Settings',
            onPressed: widget.onOpenSettings!,
          );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (_focusNode.hasFocus) _focusNode.unfocus();
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: onHeaderScroll,
        child: Stack(
          children: [
            Positioned.fill(
              child: ExpressiveRefreshIndicator(
                edgeOffset: topPad + 120,
                onRefresh: () => hasActiveSearchSurface
                    ? _performSearch(_controller.text.trim(), force: true)
                    : RecentAccessStore.instance.load(),
                child: content,
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: BigHeader(
                title: 'Search',
                progress: headerProgress,
                trailing: settingsAction,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /* ------------------------------------------------------------------------ */
  /* Recent Access (empty state)                                              */
  /* ------------------------------------------------------------------------ */

  List<Widget> _buildRecentAccessSlivers() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final items = RecentAccessStore.instance.items;

    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 6),
        sliver: SliverToBoxAdapter(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Recent',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (items.isNotEmpty)
                TextButton(
                  onPressed: _confirmClearRecents,
                  child: Text(
                    'Clear all',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      if (items.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 120),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.history_rounded,
                    size: 48,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'No recent searches',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList.builder(
            itemCount: items.length,
            itemBuilder: (context, index) => _buildRecentRow(items[index]),
          ),
        ),
    ];
  }

  Widget _buildRecentRow(RecentAccessItem item) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isArtist = item.itemType == 'artist';
    final isZoomable = item.itemType == 'album' || item.itemType == 'playlist';
    final typeLabel = switch (item.itemType) {
      'artist' => 'Artist',
      'album' => 'Album',
      'playlist' => 'Playlist',
      _ => 'Song',
    };
    final subtitle =
        item.subtitle.isNotEmpty ? '$typeLabel • ${item.subtitle}' : typeLabel;
    final fallback = switch (item.itemType) {
      'artist' => Icons.person_rounded,
      'album' => Icons.album_rounded,
      'playlist' => Icons.playlist_play_rounded,
      _ => Icons.music_note_rounded,
    };

    Widget row(BuildContext context, GlobalKey? artKey) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            splashFactory: NoSplash.splashFactory,
            onTap: () => _openItem(item.toSearchResult()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(
                children: [
                  CoverArt(
                    key: artKey,
                    url: item.imageUrl,
                    size: 48,
                    radius: isArtist ? 24 : 4,
                    fallback: fallback,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 3),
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
                  ),
                  IconButton(
                    tooltip: 'Remove',
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: scheme.onSurfaceVariant,
                    ),
                    onPressed: () => RecentAccessStore.instance.remove(item),
                  ),
                ],
              ),
            ),
          ),
        );

    if (isZoomable) return CardZoomRow(radius: 4, builder: row);
    return row(context, null);
  }

  /* ------------------------------------------------------------------------ */
  /* Search Filters & Results                                                 */
  /* ------------------------------------------------------------------------ */

  Widget _buildFilterBar({
    required bool hasTracks,
    required bool hasAlbums,
    required bool hasArtists,
    required bool hasPlaylists,
  }) {
    final filters = <(String, String, IconData?)>[
      ('all', 'All', null),
      ('track', 'Songs', Icons.music_note_rounded),
      ('album', 'Albums', Icons.album_rounded),
      ('artist', 'Artists', Icons.person_rounded),
      ('playlist', 'Playlists', Icons.playlist_play_rounded),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: [
          for (var i = 0; i < filters.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            TonalFilterPill(
              label: filters[i].$2,
              icon: filters[i].$3,
              selected: _selectedFilter == filters[i].$1,
              onTap: () {
                final next = filters[i].$1;
                if (_selectedFilter == next) return;
                setState(() => _selectedFilter = next);
                final q = _controller.text.trim();
                if (q.length >= _minSubmitSearchChars) {
                  unawaited(_performSearch(q, filterOverride: next));
                }
              },
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildSearchResultSlivers({
    required List<SearchResult> tracks,
    required List<SearchResult> albums,
    required List<SearchResult> playlists,
    required List<SearchResult> artists,
    required String? playingId,
    required bool isPlaying,
    required bool showEmpty,
  }) {
    final scheme = Theme.of(context).colorScheme;

    if (_searchLoading && _results.isEmpty) {
      return const [SliverToBoxAdapter(child: _SearchResultsSkeleton())];
    }
    if (_searchError != null && _results.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
            child: ErrorState(
              message: _searchError!,
              onRetry: () => _performSearch(_controller.text.trim(), force: true),
            ),
          ),
        ),
      ];
    }
    if (showEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 120),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 86,
                      height: 86,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.manage_search_rounded,
                        size: 46,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'No results found',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Try different keywords or check your spelling',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                          ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ];
    }

    final showArtists = artists.isNotEmpty &&
        (_selectedFilter == 'all' || _selectedFilter == 'artist');
    final showAlbums = albums.isNotEmpty &&
        (_selectedFilter == 'all' || _selectedFilter == 'album');
    final showPlaylists = playlists.isNotEmpty &&
        (_selectedFilter == 'all' || _selectedFilter == 'playlist');
    final showTracks = tracks.isNotEmpty &&
        (_selectedFilter == 'all' || _selectedFilter == 'track');

    var sortShown = false;
    final slivers = <Widget>[];

    void addSection(
      String title,
      List<SearchResult> items,
      Widget Function(SearchResult item, int idx, bool showDivider) builder,
    ) {
      final includeSort = !sortShown;
      sortShown = true;
      final sorted = _sortOption != _SearchSortOption.defaultOrder;
      slivers.add(
        SliverPadding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 10),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                if (includeSort)
                  TextButton(
                    onPressed: _showSortOptions,
                    child: Text(
                      _sortLabel(_sortOption),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: sorted
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverToBoxAdapter(
            child: Material(
              color: scheme.surfaceContainer,
              borderRadius: BorderRadius.circular(24),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < items.length; i++)
                    builder(items[i], i, i != items.length - 1),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (showArtists) {
      addSection('Artists', artists, (item, idx, div) => _collectionRow(item, div));
    }
    if (showAlbums) {
      addSection('Albums', albums, (item, idx, div) => _collectionRow(item, div));
    }
    if (showPlaylists) {
      addSection(
        'Playlists',
        playlists,
        (item, idx, div) => _collectionRow(item, div),
      );
    }
    if (showTracks) {
      final queue = tracks.map((e) => e.toTrack()).toList(growable: false);
      addSection(
        'Songs',
        tracks,
        (item, idx, div) => _trackRow(
          item,
          showDivider: div,
          active: playingId == item.id,
          playing: isPlaying,
          queue: queue,
          index: idx,
        ),
      );
    }
    return slivers;
  }

  Widget _collectionRow(SearchResult item, bool showDivider) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isArtist = item.itemType == 'artist';
    final isZoomable = item.itemType == 'album' || item.itemType == 'playlist';
    final fallback = switch (item.itemType) {
      'artist' => Icons.person_rounded,
      'playlist' => Icons.playlist_play_rounded,
      _ => Icons.album_rounded,
    };
    final subtitle = item.artists.isNotEmpty
        ? item.artists
        : (item.itemType == 'playlist'
            ? 'Playlist'
            : (isArtist ? 'Artist' : 'Album'));

    Widget buildRow(BuildContext context, GlobalKey? artKey) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: () => _openItem(item),
              splashFactory: NoSplash.splashFactory,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    CoverArt(
                      key: artKey,
                      url: item.coverUrl,
                      size: 56,
                      radius: isArtist ? 28 : 10,
                      fallback: fallback,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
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
                    ),
                  ],
                ),
              ),
            ),
            if (showDivider)
              Divider(
                height: 1,
                thickness: 1,
                indent: 80,
                endIndent: 12,
                color: scheme.outlineVariant.withValues(alpha: 0.3),
              ),
          ],
        );

    if (isZoomable) return CardZoomRow(radius: 10, builder: buildRow);
    return buildRow(context, null);
  }

  Widget _trackRow(
    SearchResult item, {
    required bool showDivider,
    required bool active,
    required bool playing,
    required List<Track> queue,
    required int index,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final track = item.toTrack();
    final ctxLabel = 'Search • ${_controller.text.trim()}';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: () => _openItem(
            item,
            queue: queue,
            index: index,
            ctx: ctxLabel,
          ),
          splashFactory: NoSplash.splashFactory,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 6, 8),
            child: Row(
              children: [
                CoverArt(
                  url: item.coverUrl,
                  size: 56,
                  radius: 10,
                  fallback: Icons.music_note_rounded,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: active ? scheme.primary : null,
                        ),
                      ),
                      const SizedBox(height: 2),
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
                if (active)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: PlayingBars(playing: playing, size: 16),
                  ),
                TrackMenuButton(
                  track: track,
                  contextLabel: ctxLabel,
                  startRadio: true,
                ),
              ],
            ),
          ),
        ),
        if (showDivider)
          Divider(
            height: 1,
            thickness: 1,
            indent: 80,
            endIndent: 12,
            color: scheme.outlineVariant.withValues(alpha: 0.3),
          ),
      ],
    );
  }
}

/* ========================================================================== */
/* Frosted Search Capsule & Header Button                                     */
/* ========================================================================== */

class _FrostedSearchBar extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final VoidCallback onPickProvider;
  final VoidCallback onPaste;
  final VoidCallback onClear;
  final ValueChanged<String> onSubmitted;

  const _FrostedSearchBar({
    required this.controller,
    required this.focusNode,
    required this.hintText,
    required this.onPickProvider,
    required this.onPaste,
    required this.onClear,
    required this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final bg = dark
        ? Colors.white.withValues(alpha: 0.09)
        : Colors.black.withValues(alpha: 0.055);
    final radius = BorderRadius.circular(28);

    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          alignment: Alignment.center,
          color: bg,
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) => TextField(
              controller: controller,
              focusNode: focusNode,
              textInputAction: TextInputAction.search,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    fontSize: 16,
                  ),
              decoration: InputDecoration(
                isDense: false,
                hintText: hintText,
                hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontSize: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 56,
                  minHeight: 56,
                ),
                prefixIcon: InkWell(
                  borderRadius: radius,
                  splashFactory: NoSplash.splashFactory,
                  onTap: onPickProvider,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.search_rounded,
                          size: 22,
                          color: scheme.onSurfaceVariant,
                        ),
                        Icon(
                          Icons.arrow_drop_down_rounded,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
                suffixIconConstraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 56,
                ),
                suffixIcon: value.text.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear',
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          Icons.cancel_rounded,
                          size: 21,
                          color: scheme.onSurfaceVariant,
                        ),
                        onPressed: onClear,
                      )
                    : IconButton(
                        tooltip: 'Paste',
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          Icons.content_paste_rounded,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                        onPressed: onPaste,
                      ),
                border: OutlineInputBorder(
                  borderRadius: radius,
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: radius,
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: radius,
                  borderSide: BorderSide.none,
                ),
                filled: false,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 16,
                ),
              ),
              onSubmitted: onSubmitted,
              onTapOutside: (_) => focusNode.unfocus(),
            ),
          ),
        ),
      ),
    );
  }
}

class _CircleHeaderButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  const _CircleHeaderButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return SizedBox.square(
      dimension: 40,
      child: Material(
        color: dark
            ? Colors.white.withValues(alpha: 0.12)
            : Colors.black.withValues(alpha: 0.06),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          onPressed: onPressed,
          icon: Icon(icon, size: 22, color: scheme.onSurface),
        ),
      ),
    );
  }
}

/* ========================================================================== */
/* Skeleton Loaders                                                           */
/* ========================================================================== */

class _SearchResultsSkeleton extends StatelessWidget {
  const _SearchResultsSkeleton();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = scheme.surfaceContainerHighest;
    Widget box(double w, double h, double r) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(r),
          ),
        );
    return Shimmer(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        child: Material(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < 6; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    thickness: 1,
                    indent: 80,
                    endIndent: 12,
                    color: scheme.outlineVariant.withValues(alpha: 0.3),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      box(56, 56, 10),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            box(double.infinity, 14, 4),
                            const SizedBox(height: 6),
                            box(120, 11, 4),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
