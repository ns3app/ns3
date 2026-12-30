import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../routes/page_transitions.dart';
import '../services/app_log.dart';
import '../services/downloads_manager.dart';
import '../services/extension_settings.dart';
import '../services/library_store.dart';
import '../services/song_cache.dart';
import '../services/user_profile_store.dart';
import '../widgets/common.dart';
import '../widgets/app_page_sheet.dart';
import '../widgets/grouped_ui_widgets.dart';
import 'backup_restore_screen.dart';
import 'downloads_screen.dart';
import 'extensions_screen.dart';
import 'library_tools_screens.dart';
import 'lyrics_provider_priority_screen.dart';
import 'profile_screen.dart';
import 'settings_subpages.dart';

class _SettingSearchEntry {
  final IconData icon;
  final String title;
  final List<String> keywords;

  const _SettingSearchEntry({
    required this.icon,
    required this.title,
    this.keywords = const [],
  });

  bool matches(String query) =>
      title.toLowerCase().contains(query) ||
      keywords.any((k) => k.toLowerCase().contains(query));
}

class _SettingsDestination {
  final IconData icon;
  final String title;
  final String subtitle;
  final List<String> keywords;
  final List<_SettingSearchEntry> entries;
  final Widget Function() pageBuilder;

  const _SettingsDestination({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.keywords = const [],
    this.entries = const [],
    required this.pageBuilder,
  });

  bool matches(String query) =>
      title.toLowerCase().contains(query) ||
      subtitle.toLowerCase().contains(query) ||
      keywords.any((k) => k.toLowerCase().contains(query));
}

class _SearchMatch {
  final _SettingsDestination destination;
  final _SettingSearchEntry? entry;

  const _SearchMatch(this.destination, [this.entry]);
}

/// Connected-card Settings hub:
/// - Large collapsing `Settings` header
/// - Rounded `56dp` search pill filtering categories & sub-page settings
/// - Standalone `Set up your profile` card with circular avatar & photo editor
/// - Connected neutral rows (`20dp` outer corners, `4dp` inner corners, `2dp`
///   gap) with monochrome outlined icons, titles, and helpful subtitles.
class SettingsScreen extends StatefulWidget {
  final BackendClient backend;
  final bool asSheet;

  const SettingsScreen({
    super.key,
    required this.backend,
    this.asSheet = false,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver, CollapsingHeaderScroll {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  Map<String, dynamic>? _manifest;
  Map<String, dynamic>? _extensionSettings;
  CacheStats _cacheStats = const CacheStats(tracks: 0, bytes: 0);
  int _lastInflightCount = 0;
  Timer? _cacheRefreshTimer;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SongCacheManager.instance.progress.addListener(_onCacheProgressChanged);
    _loadManifest();
    _refreshCacheStats();
    unawaited(UserProfileStore.instance.load());
  }

  @override
  void dispose() {
    _cacheRefreshTimer?.cancel();
    SongCacheManager.instance.progress.removeListener(_onCacheProgressChanged);
    WidgetsBinding.instance.removeObserver(this);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshCacheStats();
  }

  void _onCacheProgressChanged() {
    final count = SongCacheManager.instance.progress.value.length;
    if (count < _lastInflightCount) {
      _cacheRefreshTimer?.cancel();
      _cacheRefreshTimer = Timer(
        const Duration(milliseconds: 350),
        _refreshCacheStats,
      );
    }
    _lastInflightCount = count;
  }

  Future<void> _refreshCacheStats() async {
    final stats = await SongCacheManager.instance.stats();
    if (!mounted) return;
    setState(() => _cacheStats = stats);
  }

  Future<void> _loadManifest() async {
    try {
      final manifest = await widget.backend.manifest();
      await ExtensionSettings.instance.load(widget.backend);
      final settings = await widget.backend.settings();
      if (!mounted) return;
      setState(() {
        _manifest = manifest;
        _extensionSettings = settings;
      });
    } catch (error, stack) {
      AppLog.instance.error('settings', 'manifest load failed', error, stack);
    }
  }

  List<String> get _regionOptions {
    final settings = _manifest?['settings'];
    if (settings is List) {
      for (final entry in settings) {
        if (entry is Map && entry['key'] == 'region') {
          final options = entry['options'];
          if (options is List) {
            return options.map((v) => '$v').toList();
          }
        }
      }
    }
    return const [];
  }

  Future<void> _setRegion(String region) async {
    try {
      await ExtensionSettings.instance.setRegion(widget.backend, region);
      if (!mounted) return;
      setState(() {
        _extensionSettings = {...?_extensionSettings, 'region': region};
      });
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text('Region: ${regionLabel(region)}')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text('Region change failed: $error')));
    }
  }

  Future<void> _setDebugLogging(bool value) async {
    try {
      await ExtensionSettings.instance.setDebug(widget.backend, value);
      if (!mounted) return;
      setState(() {
        _extensionSettings = {...?_extensionSettings, 'debug': value};
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text('Debug logging update failed: $error')),
        );
    }
  }

  Future<void> _open(Widget page) async {
    _searchFocus.unfocus();
    _searchFocus.canRequestFocus = false;
    FocusManager.instance.primaryFocus?.unfocus();
    await Navigator.of(context).push<void>(
      SteadyPageRoute<void>(builder: (_) => page),
    );
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _searchFocus.canRequestFocus = true;
      _searchFocus.unfocus();
    });
  }

  void _onExtensionsChanged() {
    if (!mounted) return;
    unawaited(_loadManifest());
  }

  List<List<_SettingsDestination>> _groups() {
    final region = '${_extensionSettings?['region'] ?? ''}';
    final version = _manifest?['version']?.toString();
    return [
      [
        _SettingsDestination(
          icon: Icons.palette_outlined,
          title: 'Appearance',
          subtitle: 'Theme, colors, display',
          keywords: const ['theme', 'dark', 'light', 'oled', 'color'],
          entries: const [
            _SettingSearchEntry(
              icon: Icons.brightness_auto_rounded,
              title: 'Theme mode',
              keywords: ['system', 'dark', 'light'],
            ),
            _SettingSearchEntry(
              icon: Icons.contrast_rounded,
              title: 'AMOLED pure black',
              keywords: ['oled', 'black', 'dark'],
            ),
            _SettingSearchEntry(
              icon: Icons.color_lens_outlined,
              title: 'Accent color',
              keywords: ['dynamic', 'wallpaper', 'seed', 'palette'],
            ),
          ],
          pageBuilder: () => const AppearanceSettingsSubPage(),
        ),
        _SettingsDestination(
          icon: Icons.play_circle_outline_rounded,
          title: 'Playback',
          subtitle: 'Player, quality, autoplay, and audio output',
          keywords: const ['audio', 'player', 'sound'],
          entries: const [
            _SettingSearchEntry(
              icon: Icons.high_quality_rounded,
              title: 'Audio quality',
              keywords: ['bitrate', 'flac', 'lossless', 'stream'],
            ),
            _SettingSearchEntry(
              icon: Icons.auto_awesome_rounded,
              title: 'Autoplay radio',
              keywords: ['queue', 'recommendations', 'radio'],
            ),
            _SettingSearchEntry(
              icon: Icons.restore_rounded,
              title: 'Restore last session',
              keywords: ['resume', 'queue', 'position'],
            ),
            _SettingSearchEntry(
              icon: Icons.travel_explore_rounded,
              title: 'MusicBrainz metadata fallback',
              keywords: ['metadata', 'tags', 'release'],
            ),
            _SettingSearchEntry(
              icon: Icons.speed_rounded,
              title: 'Playback speed',
              keywords: ['tempo', 'rate'],
            ),
            _SettingSearchEntry(
              icon: Icons.bedtime_outlined,
              title: 'Sleep timer',
              keywords: ['timer', 'stop', 'night'],
            ),
            _SettingSearchEntry(
              icon: Icons.speaker_group_outlined,
              title: 'Audio output',
              keywords: ['bluetooth', 'cast', 'speaker', 'device'],
            ),
          ],
          pageBuilder: () => const PlaybackSettingsSubPage(),
        ),
        _SettingsDestination(
          icon: Icons.lyrics_outlined,
          title: 'Lyrics',
          subtitle: 'Providers, priority, and format fallback',
          keywords: const [
            'ttml',
            'elrc',
            'lrc',
            'provider',
            'priority',
            'apple',
            'lrcred',
            'lrclib',
            'betterlyrics',
            'lyricsplus',
            'zarz',
            'musixmatch',
            'netease',
            'kugou',
          ],
          entries: const [
            _SettingSearchEntry(
              icon: Icons.sort_rounded,
              title: 'Lyrics provider priority',
              keywords: ['fallback', 'order', 'format', 'ttml', 'elrc'],
            ),
          ],
          pageBuilder: () => const LyricsProviderPriorityScreen(),
        ),
        _SettingsDestination(
          icon: Icons.tune_rounded,
          title: 'Personalization',
          subtitle: 'Region, hidden songs, and recommendations',
          keywords: const ['region', 'country', 'taste', 'hidden'],
          entries: const [
            _SettingSearchEntry(
              icon: Icons.public_rounded,
              title: 'Content region',
              keywords: ['country', 'locale', 'india', 'us'],
            ),
            _SettingSearchEntry(
              icon: Icons.thumb_down_off_alt_rounded,
              title: 'Hidden songs',
              keywords: ['not interested', 'dislike', 'restore'],
            ),
            _SettingSearchEntry(
              icon: Icons.auto_awesome_outlined,
              title: 'Reset taste profile',
              keywords: ['recommendations', 'history', 'skip'],
            ),
          ],
          pageBuilder: () => PersonalizationSettingsSubPage(
            regionOptions: _regionOptions,
            currentRegion: region,
            onRegionChanged: _setRegion,
          ),
        ),
      ],
      [
        _SettingsDestination(
          icon: Icons.download_outlined,
          title: 'Downloads',
          subtitle: 'Offline songs, quality, and storage',
          keywords: const ['offline', 'saved', 'flac'],
          pageBuilder: () => const DownloadsScreen(),
        ),
        _SettingsDestination(
          icon: Icons.notifications_active_outlined,
          title: 'Background',
          subtitle: 'Notifications and battery optimization',
          keywords: const ['notification', 'battery', 'permission', 'lock'],
          entries: const [
            _SettingSearchEntry(
              icon: Icons.notifications_active_rounded,
              title: 'Media controls notification',
              keywords: ['lock screen', 'permission'],
            ),
            _SettingSearchEntry(
              icon: Icons.battery_charging_full,
              title: 'Background playback',
              keywords: ['battery', 'unrestricted', 'optimization'],
            ),
          ],
          pageBuilder: () => const PermissionsSettingsSubPage(),
        ),
      ],
      [
        _SettingsDestination(
          icon: Icons.extension_outlined,
          title: 'Extensions',
          subtitle: 'Installed providers, updates, and packages',
          keywords: const ['plugin', 'provider', 'ns3ext', 'install'],
          pageBuilder: () => ExtensionsScreen(
            backend: widget.backend,
            onChanged: _onExtensionsChanged,
          ),
        ),
        _SettingsDestination(
          icon: Icons.public_rounded,
          title: 'Extension proxy',
          subtitle: 'Auto proxy pool and custom URL',
          keywords: const ['proxy', 'freeproxy', 'socks5', 'http', 'network'],
          entries: const [
            _SettingSearchEntry(
              icon: Icons.shuffle_rounded,
              title: 'Free Auto proxy',
              keywords: ['pool', 'country', 'freeproxy'],
            ),
            _SettingSearchEntry(
              icon: Icons.tune_rounded,
              title: 'Custom proxy URL',
              keywords: ['http', 'socks5', 'host'],
            ),
            _SettingSearchEntry(
              icon: Icons.alt_route_rounded,
              title: 'Fallback to direct',
              keywords: ['proxy', 'direct'],
            ),
          ],
          pageBuilder: () => ProxySettingsSubPage(backend: widget.backend),
        ),
      ],
      [
        _SettingsDestination(
          icon: Icons.storage_outlined,
          title: 'Storage & cache',
          subtitle: 'Cache limit, cleanup, and search history',
          keywords: const ['space', 'clear', 'history', 'library', 'limit'],
          entries: const [
            _SettingSearchEntry(
              icon: Icons.data_usage_rounded,
              title: 'Cache size limit',
              keywords: ['mb', 'gb', 'storage'],
            ),
            _SettingSearchEntry(
              icon: Icons.cleaning_services_outlined,
              title: 'Clear cache',
              keywords: ['audio', 'extension', 'free'],
            ),
            _SettingSearchEntry(
              icon: Icons.history_rounded,
              title: 'Clear search history',
              keywords: ['recent', 'queries'],
            ),
            _SettingSearchEntry(
              icon: Icons.delete_outline_rounded,
              title: 'Clear library',
              keywords: ['reset', 'delete', 'liked', 'playlists'],
            ),
          ],
          pageBuilder: () => StorageSettingsSubPage(
            backend: widget.backend,
            onCacheChanged: _refreshCacheStats,
          ),
        ),
        _SettingsDestination(
          icon: Icons.settings_backup_restore_rounded,
          title: 'Backup & restore',
          subtitle: 'Export or import your library JSON',
          keywords: const ['export', 'import', 'json'],
          pageBuilder: () => const BackupRestoreScreen(),
        ),
        _SettingsDestination(
          icon: Icons.content_copy_rounded,
          title: 'Duplicate cleanup',
          subtitle: 'Find and remove duplicate songs',
          keywords: const ['duplicates', 'isrc', 'cleanup'],
          pageBuilder: () => const DuplicateCleanupScreen(),
        ),
      ],
      [
        _SettingsDestination(
          icon: Icons.article_outlined,
          title: 'Logs & diagnostics',
          subtitle: 'Verbose logging and crash reports',
          keywords: const ['debug', 'error', 'report', 'verbose'],
          entries: const [
            _SettingSearchEntry(
              icon: Icons.bug_report_outlined,
              title: 'Detailed extension logging',
              keywords: ['verbose', 'debug', 'logs'],
            ),
          ],
          pageBuilder: () => DiagnosticsSettingsSubPage(
            backend: widget.backend,
            debugLogging: _extensionSettings?['debug'] == true,
            canToggleDebug: _extensionSettings != null,
            onDebugChanged: _setDebugLogging,
            onExtensionsChanged: _onExtensionsChanged,
          ),
        ),
        _SettingsDestination(
          icon: Icons.info_outline_rounded,
          title: 'About',
          subtitle: 'Version, credits, and app info',
          keywords: const ['version', 'issan', 'naik', 'ns3'],
          pageBuilder: () => AboutSettingsSubPage(engineVersion: version),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mediaPadding = MediaQuery.viewPaddingOf(context);
    final topPad = mediaPadding.top;
    final bottomClearance =
        math.max(topPad + 56.0, mediaPadding.bottom + 56.0) + 74 + 28;
    final normalizedQuery = _query.trim().toLowerCase();

    return ListenableBuilder(
      listenable: Listenable.merge([
        UserProfileStore.instance,
        LibraryStore.instance,
        DownloadsManager.instance,
      ]),
      builder: (context, _) {
        final profile = UserProfileStore.instance.profile;
        final store = LibraryStore.instance;
        final groups = _groups();
        final offlineCount = DownloadsManager.instance.completedCount;

        final searchMatches = <_SearchMatch>[
          if (normalizedQuery.isNotEmpty)
            for (final group in groups)
              for (final dest in group) ...[
                if (dest.matches(normalizedQuery)) _SearchMatch(dest),
                for (final entry in dest.entries)
                  if (entry.matches(normalizedQuery)) _SearchMatch(dest, entry),
              ],
        ];

        final inSheet =
            widget.asSheet || AppPageSheetScope.maybeOf(context) != null;
        final profileSubtitle = profile.isConfigured
            ? '${store.liked.length} liked · '
                '${store.playlists.length} playlists · '
                '${_cacheStats.tracks} cached'
                '${offlineCount > 0 ? ' · $offlineCount offline' : ''}'
            : 'Edit name and photo';

        final bodyChildren = <Widget>[
          RoundedSearchField(
            controller: _searchCtrl,
            focusNode: _searchFocus,
            hintText: 'Search settings',
            onChanged: (value) => setState(() => _query = value),
            onClear: () => setState(() => _query = ''),
          ),
          const SizedBox(height: 16),
          // Standalone profile card ("Set up your profile" or saved identity).
          ConnectedSettingsGroup(
            children: [
              ConnectedSettingsTile(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 16,
                ),
                leading: ProfileAvatar(
                  name: profile.name,
                  photoPath: profile.photoPath,
                  size: 64,
                ),
                title: profile.hasName ? profile.name : 'Set up your profile',
                titleStyle: theme.textTheme.titleLarge?.copyWith(
                  fontSize: 21,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.2,
                  color: scheme.onSurface,
                ),
                subtitle: profileSubtitle,
                onTap: () => _open(const ProfileScreen()),
              ),
            ],
          ),
          if (normalizedQuery.isEmpty) ...[
            for (final group in groups) ...[
              const SizedBox(height: 16),
              ConnectedSettingsGroup(
                children: [
                  for (final dest in group)
                    ConnectedSettingsTile(
                      icon: dest.icon,
                      title: dest.title,
                      subtitle: dest.subtitle,
                      onTap: () => _open(dest.pageBuilder()),
                    ),
                ],
              ),
            ],
          ] else if (searchMatches.isEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 40, 20, 20),
              child: Text(
                'No settings found for "${_query.trim()}"',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ] else ...[
            const SizedBox(height: 16),
            ConnectedSettingsGroup(
              children: [
                for (final match in searchMatches)
                  ConnectedSettingsTile(
                    icon: match.entry?.icon ?? match.destination.icon,
                    title: match.entry?.title ?? match.destination.title,
                    subtitle: match.entry == null
                        ? match.destination.subtitle
                        : match.destination.title,
                    onTap: () => _open(match.destination.pageBuilder()),
                  ),
              ],
            ),
          ],
        ];

        if (inSheet) {
          return Scaffold(
            body: CustomScrollView(
              primary: true,
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                const AppSheetHeader(title: 'Settings'),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    4,
                    16,
                    mediaPadding.bottom + 32,
                  ),
                  sliver: SliverList.list(
                    addRepaintBoundaries: false,
                    children: bodyChildren,
                  ),
                ),
              ],
            ),
          );
        }

        return NotificationListener<ScrollNotification>(
          onNotification: onHeaderScroll,
          child: Stack(
            children: [
              Positioned.fill(
                child: ListView(
                  addRepaintBoundaries: false,
                  physics: const AlwaysScrollableScrollPhysics(
                    parent: BouncingScrollPhysics(),
                  ),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                    16,
                    topPad + 124,
                    16,
                    bottomClearance,
                  ),
                  children: bodyChildren,
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: BigHeader(title: 'Settings', progress: headerProgress),
              ),
            ],
          ),
        );
      },
    );
  }
}
