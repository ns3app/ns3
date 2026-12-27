import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../backend.dart';
import '../paths.dart';
import '../services/app_log.dart';
import '../services/downloads_manager.dart';
import '../services/extension_settings.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../services/song_cache.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import 'downloads_screen.dart';
import 'extensions_screen.dart';
import 'logs_screen.dart';

/// Complete Material 3 Expressive Settings tab covering Appearance, Audio &
/// Playback, Personalization & Region, Background Permissions, Storage & Cache,
/// Extension & Diagnostics, and About.
class SettingsScreen extends StatefulWidget {
  final BackendClient backend;

  const SettingsScreen({super.key, required this.backend});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver, MornyeHeaderScroll {
  Map<String, dynamic>? _manifest;
  Map<String, dynamic>? _extensionSettings;
  String? _error;
  bool? _notificationsReady;
  bool? _batteryUnrestricted;
  CacheStats _cacheStats = const CacheStats(tracks: 0, bytes: 0);
  int _lastInflightCount = 0;
  Timer? _cacheRefreshTimer;

  bool _onScroll(ScrollNotification notification) =>
      onHeaderScroll(notification);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SongCacheManager.instance.progress.addListener(_onCacheProgressChanged);
    _loadManifest();
    _refreshSystemStatus();
    _refreshCacheStats();
  }

  void _onCacheProgressChanged() {
    final count = SongCacheManager.instance.progress.value.length;
    if (count < _lastInflightCount) {
      // A track finished caching; refresh disk usage stats without polling.
      _cacheRefreshTimer?.cancel();
      _cacheRefreshTimer = Timer(
        const Duration(milliseconds: 350),
        _refreshCacheStats,
      );
    }
    _lastInflightCount = count;
  }

  @override
  void dispose() {
    _cacheRefreshTimer?.cancel();
    SongCacheManager.instance.progress.removeListener(_onCacheProgressChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshSystemStatus();
      _refreshCacheStats();
    }
  }

  Future<void> _refreshCacheStats() async {
    final stats = await SongCacheManager.instance.stats();
    if (!mounted) return;
    setState(() => _cacheStats = stats);
  }

  Future<void> _refreshSystemStatus() async {
    final notification = await notificationStatus();
    final unrestricted = await isIgnoringBatteryOptimizations();
    if (!mounted) return;
    setState(() {
      _notificationsReady = notification.ready;
      _batteryUnrestricted = unrestricted;
    });
  }

  Future<void> _enableNotifications() async {
    final status = await requestNotificationPermission();
    if (!status.granted) await openNotificationSettings();
    await _refreshSystemStatus();
  }

  Future<void> _allowBackgroundPlayback() async {
    await requestIgnoreBatteryOptimizations();
    await _refreshSystemStatus();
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
        _error = null;
      });
    } catch (error, stack) {
      AppLog.instance.error('settings', 'manifest load failed', error, stack);
      if (!mounted) return;
      setState(() => _error = '$error');
    }
  }

  List<String> get _regionOptions {
    final settings = _manifest?['settings'];
    if (settings is List) {
      for (final entry in settings) {
        if (entry is Map && entry['key'] == 'region') {
          final options = entry['options'];
          if (options is List) {
            return options.map((value) => '$value').toList();
          }
        }
      }
    }
    return const [];
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _setRegion(String region) async {
    try {
      await ExtensionSettings.instance.setRegion(widget.backend, region);
      if (!mounted) return;
      setState(() {
        _extensionSettings = {...?_extensionSettings, 'region': region};
      });
      _toast('Region: ${regionLabel(region)}');
    } catch (error) {
      _toast('Region change failed: $error');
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
      _toast('Debug logging update failed: $error');
    }
  }

  Future<void> _clearExtensionCache() async {
    var clearedExtensions = 0;
    for (final info in widget.backend.extensions) {
      if (!info.enabled || !info.loaded) continue;
      try {
        await widget.backend.callExtension(info.name, 'clearCache');
        clearedExtensions++;
      } catch (_) {
        // Not every extension has to implement clearCache.
      }
    }
    try {
      await SongCacheManager.instance.clear();
      await _refreshCacheStats();
      _toast(
        clearedExtensions > 0
            ? 'Cache cleared ($clearedExtensions extensions + audio)'
            : 'Cache cleared',
      );
    } catch (error) {
      _toast('Could not clear cache: $error');
    }
  }

  void _onExtensionsChanged() {
    if (!mounted) return;
    unawaited(_loadManifest());
  }

  Future<void> _openExtensions() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ExtensionsScreen(
          backend: widget.backend,
          onChanged: _onExtensionsChanged,
        ),
      ),
    );
    if (!mounted) return;
    await _loadManifest();
  }

  Future<void> _openExtensionDetail(ExtensionInfo info) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ExtensionDetailScreen(
          backend: widget.backend,
          extensionName: info.name,
          onChanged: _onExtensionsChanged,
        ),
      ),
    );
    if (!mounted) return;
    await _loadManifest();
  }

  Future<void> _clearSearchHistory() async {
    await LibraryStore.instance.clearSearchHistory();
    _toast('Search history cleared');
  }

  Future<void> _resetTaste() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset taste profile?'),
        content: const Text(
          'Learned artist taste, skip history, and hidden songs will be reset. Your liked songs and playlists stay safe.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await LibraryStore.instance.resetTaste();
      _toast('Taste profile reset');
    }
  }

  Future<void> _clearLibrary() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear library?'),
        content: const Text(
          'Liked songs, playlists, saved albums, search history, and recent plays will be removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await LibraryStore.instance.clear();
      _toast('Library cleared');
    }
  }

  void _showQualitySheet() {
    final current = LibraryStore.instance.audioQuality;
    showModalBottomSheet<void>(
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
                  'Audio quality',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              for (final q in ns3AudioQualities)
                ListTile(
                  leading: Icon(
                    q.id == current
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: q.id == current
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  title: Text(
                    q.label,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(q.description),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    LibraryStore.instance.setAudioQuality(q.id);
                    _toast('Audio quality: ${q.label} (applies to next track)');
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSpeedSheet() {
    const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
    final current = PlayerController.instance.speed;
    showModalBottomSheet<void>(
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
                  'Playback speed',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final s in speeds)
                    ChoiceChip(
                      label: Text('${s == s.roundToDouble() ? s.toInt() : s}×'),
                      selected: (current - s).abs() < 0.01,
                      onSelected: (_) {
                        Navigator.of(sheetCtx).pop();
                        PlayerController.instance.setSpeed(s);
                        _toast(
                          'Speed: ${s == s.roundToDouble() ? s.toInt() : s}×',
                        );
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSleepTimerSheet() {
    final player = PlayerController.instance;
    const options = [
      (label: 'Off', minutes: 0, endOfTrack: false),
      (label: 'End of track', minutes: 0, endOfTrack: true),
      (label: '15 min', minutes: 15, endOfTrack: false),
      (label: '30 min', minutes: 30, endOfTrack: false),
      (label: '45 min', minutes: 45, endOfTrack: false),
      (label: '60 min', minutes: 60, endOfTrack: false),
      (label: '90 min', minutes: 90, endOfTrack: false),
    ];
    showModalBottomSheet<void>(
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
                  'Sleep timer',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final opt in options)
                    ChoiceChip(
                      label: Text(opt.label),
                      selected: opt.endOfTrack
                          ? player.sleepEndOfTrack
                          : (opt.minutes == 0 && !player.hasSleepTimer),
                      onSelected: (_) {
                        Navigator.of(sheetCtx).pop();
                        if (opt.endOfTrack) {
                          player.setSleepEndOfTrack();
                          _toast('Sleep timer: end of track');
                        } else if (opt.minutes == 0) {
                          player.setSleepTimer(null);
                          _toast('Sleep timer off');
                        } else {
                          player.setSleepTimer(Duration(minutes: opt.minutes));
                          _toast('Sleep timer set for ${opt.label}');
                        }
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showCacheLimitSheet() {
    const limits = [
      (mb: 250, label: '250 MB'),
      (mb: 500, label: '500 MB'),
      (mb: 1024, label: '1 GB'),
      (mb: 2048, label: '2 GB'),
    ];
    final current = LibraryStore.instance.cacheLimitMb;
    showModalBottomSheet<void>(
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
                  'Cache size limit',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              for (final opt in limits)
                ListTile(
                  leading: Icon(
                    opt.mb == current
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: opt.mb == current
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  title: Text(
                    opt.label,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  onTap: () async {
                    Navigator.of(sheetCtx).pop();
                    await LibraryStore.instance.setCacheLimitMb(opt.mb);
                    unawaited(
                      SongCacheManager.instance.evictExcept(const {}).then(
                          (_) => _refreshCacheStats()),
                    );
                    _toast('Cache limit: ${opt.label}');
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showRegionSheet() {
    final options = _regionOptions;
    if (options.isEmpty) return;
    final current = '${_extensionSettings?['region'] ?? options.first}';
    showModalBottomSheet<void>(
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
                  'Content region',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final code in options)
                      ListTile(
                        leading: Icon(
                          code == current
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                          color: code == current
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        title: Text(
                          regionLabel(code),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        onTap: () {
                          Navigator.of(sheetCtx).pop();
                          _setRegion(code);
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showHiddenSongsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetCtx) => ListenableBuilder(
        listenable: LibraryStore.instance,
        builder: (context, _) {
          final ids = LibraryStore.instance.dislikedIds.toList();
          return SafeArea(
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
                      'Hidden songs',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  if (ids.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: Text('No songs marked "Not interested" yet.'),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 360),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: ids.length,
                        itemBuilder: (context, index) {
                          final id = ids[index];
                          final track = LibraryStore.instance.trackById(id);
                          return ListTile(
                            leading: track != null
                                ? CoverArt(
                                    url: track.images,
                                    size: 42,
                                    radius: 8,
                                  )
                                : const Icon(Icons.music_off_rounded),
                            title: Text(
                              track?.name ?? 'Track $id',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: track?.artists.isNotEmpty == true
                                ? Text(
                                    track!.artists,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  )
                                : null,
                            trailing: TextButton(
                              onPressed: () =>
                                  LibraryStore.instance.unhideTrackId(id),
                              child: const Text('Restore'),
                            ),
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

  String _sleepLabel(PlayerController player) {
    if (player.sleepEndOfTrack) return 'End of current track';
    final rem = player.sleepTimerRemaining;
    if (rem == null) return 'Off';
    final mins = (rem.inSeconds / 60).ceil();
    return '$mins min remaining';
  }

  String _qualityLabel(String id) {
    for (final q in ns3AudioQualities) {
      if (q.id == id) return q.label;
    }
    return 'Best Available';
  }

  String _cacheLimitLabel(int mb) => mb >= 1024 ? '${mb ~/ 1024} GB' : '$mb MB';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final manifest = _manifest;
    final mediaPadding = MediaQuery.viewPaddingOf(context);
    final topPad = mediaPadding.top;
    final bottomClearance =
        math.max(topPad + 56.0, mediaPadding.bottom + 56.0) + 68 + 28;

    return ListenableBuilder(
      listenable: Listenable.merge([
        LibraryStore.instance,
        PlayerController.instance,
        DownloadsManager.instance,
      ]),
      builder: (context, _) {
        final store = LibraryStore.instance;
        final player = PlayerController.instance;
        final extensions = widget.backend.extensions;
        final activeExtensions = extensions.where((info) => info.loaded).length;
        final startupErrors = widget.backend.startupErrors;
        final limitBytes = store.cacheLimitMb * 1024 * 1024;
        final cacheRatio = limitBytes > 0
            ? (_cacheStats.bytes / limitBytes).clamp(0.0, 1.0)
            : 0.0;
        final speedText = player.speed == player.speed.roundToDouble()
            ? '${player.speed.toInt()}×'
            : '${player.speed}×';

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
                    // Hero overview card with live library & cache counts.
                    _SettingsGroup(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Row(
                            children: [
                              const Ns3Logo(size: 52),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'ns3',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.titleLarge?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: -0.3,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${store.liked.length} liked • '
                                      '${store.playlists.length} playlists • '
                                      '${_cacheStats.tracks} cached'
                                      '${DownloadsManager.instance.completedCount > 0 ? ' • ${DownloadsManager.instance.completedCount} offline' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (manifest != null)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: scheme.primaryContainer,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    'v${manifest['version'] ?? '?'}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: scheme.onPrimaryContainer,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const _SectionHeader(
                      icon: Icons.palette_outlined,
                      title: 'Appearance',
                    ),
                    _ThemeModePicker(
                      selected: store.themeMode,
                      onSelected: store.setThemeMode,
                    ),
                    const SizedBox(height: 12),
                    _SettingsGroup(
                      children: [
                        SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          secondary: _IconBadge(
                            icon: Icons.contrast_rounded,
                            background: scheme.primaryContainer,
                            foreground: scheme.onPrimaryContainer,
                          ),
                          title: const Text(
                            'AMOLED pure black',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: const Text(
                            'True #000000 surface in dark mode for OLED screens',
                          ),
                          value: store.amoledBlack,
                          onChanged: store.setAmoledBlack,
                        ),
                        const _RowDivider(),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Accent color',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                children: [
                                  _AccentDot(
                                    selected: store.dynamicColor,
                                    gradient: const SweepGradient(
                                      colors: [
                                        Color(0xFFE53935),
                                        Color(0xFFFDD835),
                                        Color(0xFF43A047),
                                        Color(0xFF1E88E5),
                                        Color(0xFF8E24AA),
                                        Color(0xFFE53935),
                                      ],
                                    ),
                                    checkColor: Colors.white,
                                    onTap: () => store.setDynamicColor(true),
                                  ),
                                  for (var i = 0; i < ns3Accents.length; i++)
                                    _AccentDot(
                                      selected: !store.dynamicColor &&
                                          store.accentIndex == i,
                                      color: ns3Accents[i].color,
                                      checkColor: Colors.black87,
                                      onTap: () => store.setAccentIndex(i),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const _SectionHeader(
                      icon: Icons.graphic_eq_rounded,
                      title: 'Audio & playback',
                    ),
                    _SettingsGroup(
                      children: [
                        _NavRow(
                          icon: Icons.high_quality_rounded,
                          title: 'Audio quality',
                          subtitle: _qualityLabel(store.audioQuality),
                          onTap: _showQualitySheet,
                        ),
                        const _RowDivider(),
                        SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          secondary: _IconBadge(
                            icon: Icons.auto_awesome_rounded,
                            background: scheme.primaryContainer,
                            foreground: scheme.onPrimaryContainer,
                          ),
                          title: const Text(
                            'Autoplay radio',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: const Text(
                            'Extend queue automatically with taste-matched songs',
                          ),
                          value: store.autoplayRecommendations,
                          onChanged: (value) {
                            player.autoplayRecommendations = value;
                          },
                        ),
                        const _RowDivider(),
                        SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          secondary: _IconBadge(
                            icon: Icons.restore_rounded,
                            background: scheme.secondaryContainer,
                            foreground: scheme.onSecondaryContainer,
                          ),
                          title: const Text(
                            'Restore last session',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: const Text(
                            'Bring back your last queue & position (paused)',
                          ),
                          value: store.restoreSession,
                          onChanged: store.setRestoreSession,
                        ),
                        const _RowDivider(),
                        SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          secondary: _IconBadge(
                            icon: Icons.travel_explore_rounded,
                            background: scheme.tertiaryContainer,
                            foreground: scheme.onTertiaryContainer,
                          ),
                          title: const Text(
                            'MusicBrainz metadata fallback',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: const Text(
                            'Fill missing release details when extensions lack them',
                          ),
                          value: store.useMusicBrainz,
                          onChanged: store.setUseMusicBrainz,
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.speed_rounded,
                          title: 'Playback speed',
                          subtitle: speedText,
                          onTap: _showSpeedSheet,
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.bedtime_outlined,
                          title: 'Sleep timer',
                          subtitle: _sleepLabel(player),
                          onTap: _showSleepTimerSheet,
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.speaker_group_outlined,
                          title: 'Audio output',
                          subtitle: 'Switch Bluetooth, speaker, or cast device',
                          onTap: openAudioOutput,
                        ),
                      ],
                    ),

                    const _SectionHeader(
                      icon: Icons.tune_rounded,
                      title: 'Personalization',
                    ),
                    _SettingsGroup(
                      children: [
                        if (_regionOptions.isNotEmpty) ...[
                          _NavRow(
                            icon: Icons.public_rounded,
                            title: 'Content region',
                            subtitle: regionLabel(
                              '${_extensionSettings?['region'] ?? _regionOptions.first}',
                            ),
                            onTap: _showRegionSheet,
                          ),
                          const _RowDivider(),
                        ],
                        _NavRow(
                          icon: Icons.thumb_down_off_alt_rounded,
                          title: 'Hidden songs',
                          subtitle: store.dislikedIds.isEmpty
                              ? 'None hidden'
                              : '${store.dislikedIds.length} songs hidden from recommendations',
                          onTap: _showHiddenSongsSheet,
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.auto_awesome_outlined,
                          title: 'Reset taste profile',
                          subtitle: store.tasteSummary,
                          onTap: _resetTaste,
                        ),
                      ],
                    ),

                    const _SectionHeader(
                      icon: Icons.notifications_active_rounded,
                      title: 'Background & permissions',
                    ),
                    _SettingsGroup(
                      children: [
                        _StatusTile(
                          icon: _notificationsReady == false
                              ? Icons.notifications_off_rounded
                              : Icons.notifications_active_rounded,
                          ok: _notificationsReady == true,
                          title: 'Media controls notification',
                          subtitle: _notificationsReady == true
                              ? 'Allowed — lock screen controls active'
                              : 'Off — allow for notification controls',
                          actionLabel: 'Enable',
                          onAction: _enableNotifications,
                        ),
                        const _RowDivider(),
                        _StatusTile(
                          icon: _batteryUnrestricted == true
                              ? Icons.battery_charging_full
                              : Icons.battery_alert_outlined,
                          ok: _batteryUnrestricted == true,
                          title: 'Background playback',
                          subtitle: _batteryUnrestricted == true
                              ? 'Unrestricted — stays alive in background'
                              : 'Restricted — set Unrestricted for long sessions',
                          actionLabel: 'Allow',
                          onAction: _allowBackgroundPlayback,
                        ),
                      ],
                    ),

                    const _SectionHeader(
                      icon: Icons.storage_rounded,
                      title: 'Storage & data',
                    ),
                    _SettingsGroup(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      'Audio cache usage',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    '${formatBytes(_cacheStats.bytes)} / ${_cacheLimitLabel(store.cacheLimitMb)}',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontWeight: FontWeight.w600,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(999),
                                child: LinearProgressIndicator(
                                  value: cacheRatio,
                                  minHeight: 7,
                                  backgroundColor:
                                      scheme.surfaceContainerHighest,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.data_usage_rounded,
                          title: 'Cache size limit',
                          subtitle: _cacheLimitLabel(store.cacheLimitMb),
                          onTap: _showCacheLimitSheet,
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.cleaning_services_outlined,
                          title: 'Clear cache',
                          subtitle: _cacheStats.label,
                          onTap: _clearExtensionCache,
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.download_done_rounded,
                          title: 'Offline downloads',
                          subtitle: DownloadsManager.instance.summaryLabel,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const DownloadsScreen(),
                            ),
                          ),
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.history_rounded,
                          title: 'Clear search history',
                          subtitle:
                              '${store.searchHistory.length} recent searches',
                          onTap: store.searchHistory.isEmpty
                              ? null
                              : _clearSearchHistory,
                        ),
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.delete_outline_rounded,
                          title: 'Clear library',
                          subtitle:
                              'Remove liked songs, playlists, saved albums & recents',
                          iconBg: scheme.errorContainer,
                          iconFg: scheme.onErrorContainer,
                          onTap: _clearLibrary,
                        ),
                      ],
                    ),

                    const _SectionHeader(
                      icon: Icons.extension_rounded,
                      title: 'Extensions & diagnostics',
                    ),
                    _SettingsGroup(
                      children: [
                        _NavRow(
                          icon: Icons.extension_rounded,
                          title: 'Manage extensions',
                          subtitle: extensions.isEmpty
                              ? (startupErrors.isNotEmpty
                                  ? '${startupErrors.length} startup errors'
                                  : 'No extensions installed')
                              : '${extensions.length} installed • '
                                  '$activeExtensions active'
                                  '${startupErrors.isNotEmpty ? ' • ${startupErrors.length} startup errors' : ''}',
                          onTap: _openExtensions,
                        ),
                        if (_error != null) ...[
                          const _RowDivider(),
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              _error!,
                              style: TextStyle(color: scheme.error),
                            ),
                          ),
                        ],
                        for (final info in extensions) ...[
                          const _RowDivider(),
                          _NavRow(
                            icon: info.enabled && info.loaded
                                ? Icons.tune_rounded
                                : Icons.extension_off_rounded,
                            title: info.displayName,
                            subtitle: info.enabled && info.loaded
                                ? 'v${info.version.isEmpty ? '?' : info.version} • Active'
                                : info.enabled
                                    ? 'v${info.version.isEmpty ? '?' : info.version} • Not loaded'
                                    : 'Disabled • settings still editable',
                            onTap: () => _openExtensionDetail(info),
                          ),
                        ],
                        const _RowDivider(),
                        _NavRow(
                          icon: Icons.article_outlined,
                          title: 'App logs',
                          subtitle: 'View or copy playback & extension logs',
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const LogsScreen(),
                            ),
                          ),
                        ),
                        const _RowDivider(),
                        SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          secondary: _IconBadge(
                            icon: Icons.bug_report_outlined,
                            background: scheme.secondaryContainer,
                            foreground: scheme.onSecondaryContainer,
                          ),
                          title: const Text(
                            'Detailed extension logging',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: const Text(
                            'Record verbose stream and search diagnostics',
                          ),
                          value: _extensionSettings?['debug'] == true,
                          onChanged: _extensionSettings == null
                              ? null
                              : _setDebugLogging,
                        ),
                      ],
                    ),

                    const _SectionHeader(
                      icon: Icons.info_outline_rounded,
                      title: 'About',
                    ),
                    _SettingsGroup(
                      children: [
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          leading: const Ns3Logo(size: 46),
                          title: const Text(
                            'ns3',
                            style: TextStyle(fontWeight: FontWeight.w800),
                          ),
                          subtitle: const Text(
                            'v1.0.0 • Issan Naik',
                          ),
                          trailing: Icon(
                            Icons.copy_rounded,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                          onTap: () {
                            Clipboard.setData(
                              const ClipboardData(
                                text: 'ns3 v1.0.0 — Issan Naik',
                              ),
                            );
                            _toast('App info copied');
                          },
                        ),
                      ],
                    ),
                  ],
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

class _SettingsGroup extends StatelessWidget {
  final List<Widget> children;

  const _SettingsGroup({required this.children});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _RowDivider extends StatelessWidget {
  const _RowDivider();

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 0.6,
      indent: 72,
      endIndent: 16,
      color: Theme.of(
        context,
      ).colorScheme.outlineVariant.withValues(alpha: 0.35),
    );
  }
}

class _NavRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final Color? iconBg;
  final Color? iconFg;

  const _NavRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
    this.iconBg,
    this.iconFg,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1.0 : 0.48,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: _IconBadge(
          icon: icon,
          background: iconBg ?? scheme.secondaryContainer,
          foreground: iconFg ?? scheme.onSecondaryContainer,
        ),
        title: Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Icon(
          Icons.chevron_right_rounded,
          color: scheme.onSurfaceVariant,
        ),
        onTap: onTap,
      ),
    );
  }
}

class _AccentDot extends StatelessWidget {
  final bool selected;
  final Color? color;
  final Gradient? gradient;
  final Color checkColor;
  final VoidCallback onTap;

  const _AccentDot({
    required this.selected,
    this.color,
    this.gradient,
    required this.checkColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      customBorder: const CircleBorder(),
      splashFactory: NoSplash.splashFactory,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: color,
          gradient: gradient,
          shape: BoxShape.circle,
        ),
        child: selected
            ? Icon(
                Icons.check_rounded,
                size: 18,
                color: checkColor,
                shadows: gradient != null
                    ? const [Shadow(color: Colors.black54, blurRadius: 4)]
                    : null,
              )
            : null,
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final IconData icon;
  final String title;

  const _SectionHeader({required this.icon, required this.title});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 10, left: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
        ],
      ),
    );
  }
}

class _IconBadge extends StatelessWidget {
  final IconData icon;
  final Color background;
  final Color foreground;

  const _IconBadge({
    required this.icon,
    required this.background,
    required this.foreground,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(13.4),
      ),
      child: Icon(icon, size: 21, color: foreground),
    );
  }
}

class _StatusTile extends StatelessWidget {
  final IconData icon;
  final bool ok;
  final String title;
  final String subtitle;
  final String actionLabel;
  final VoidCallback onAction;

  const _StatusTile({
    required this.icon,
    required this.ok,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
      leading: _IconBadge(
        icon: icon,
        background: ok ? scheme.secondaryContainer : scheme.tertiaryContainer,
        foreground:
            ok ? scheme.onSecondaryContainer : scheme.onTertiaryContainer,
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            height: 1.3,
          ),
        ),
      ),
      trailing: ok
          ? Icon(Icons.check_circle_rounded, color: scheme.primary)
          : FilledButton.tonal(onPressed: onAction, child: Text(actionLabel)),
    );
  }
}

class _ThemeModePicker extends StatelessWidget {
  final ThemeMode selected;
  final ValueChanged<ThemeMode> onSelected;

  const _ThemeModePicker({required this.selected, required this.onSelected});

  static const _options = [
    (
      mode: ThemeMode.system,
      label: 'System',
      icon: Icons.brightness_auto_rounded,
    ),
    (mode: ThemeMode.light, label: 'Light', icon: Icons.light_mode_rounded),
    (mode: ThemeMode.dark, label: 'Dark', icon: Icons.dark_mode_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < _options.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: _ThemeCard(
              label: _options[i].label,
              icon: _options[i].icon,
              selected: selected == _options[i].mode,
              onTap: () => onSelected(_options[i].mode),
            ),
          ),
        ],
      ],
    );
  }
}

class _ThemeCard extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _ThemeCard({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected ? scheme.primaryContainer : scheme.surfaceContainer,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashFactory: NoSplash.splashFactory,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Column(
            children: [
              Icon(
                icon,
                size: 24,
                color: selected
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
