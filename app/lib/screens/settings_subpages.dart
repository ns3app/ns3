import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../backend.dart';
import '../paths.dart';
import '../routes/page_transitions.dart';
import '../services/extension_settings.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../services/proxy_service.dart';
import '../services/song_cache.dart';
import '../widgets/cover_art.dart';
import '../widgets/frosted_popup.dart';
import '../widgets/grouped_ui_widgets.dart';
import 'extensions_screen.dart';
import 'logs_screen.dart';

void _showToast(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)
    ?..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Appearance sub-page: theme mode, AMOLED black, dynamic & accent colors.
class AppearanceSettingsSubPage extends StatelessWidget {
  const AppearanceSettingsSubPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: LibraryStore.instance,
      builder: (context, _) {
        final store = LibraryStore.instance;
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        return SubPageScaffold(
          title: 'Appearance',
          children: [
            _ThemeModePicker(
              selected: store.themeMode,
              onSelected: store.setThemeMode,
            ),
            const SizedBox(height: 16),
            GroupedCard(
              children: [
                SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 4,
                  ),
                  title: const Text(
                    'AMOLED pure black',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                  subtitle: const Text(
                    'True #000000 surface in dark mode for OLED screens',
                  ),
                  value: store.amoledBlack,
                  onChanged: store.setAmoledBlack,
                ),
                const GroupedRowDivider(indent: 18),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Accent color',
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w500,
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
                              checkColor: scheme.brightness == Brightness.dark
                                  ? Colors.black87
                                  : Colors.black87,
                              onTap: () => store.setAccentIndex(i),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Playback sub-page: audio quality, autoplay, session restore, speed, timer,
/// output device & MusicBrainz metadata fallback.
class PlaybackSettingsSubPage extends StatelessWidget {
  const PlaybackSettingsSubPage({super.key});

  String _qualityLabel(String id) {
    for (final q in ns3AudioQualities) {
      if (q.id == id) return q.label;
    }
    return 'Best Available';
  }

  String _sleepLabel(PlayerController player) {
    if (player.sleepEndOfTrack) return 'End of current track';
    final rem = player.sleepTimerRemaining;
    if (rem == null) return 'Off';
    final mins = (rem.inSeconds / 60).ceil();
    return '$mins min remaining';
  }

  void _showQualitySheet(BuildContext context) {
    final current = LibraryStore.instance.audioQuality;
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
                    _showToast(
                      context,
                      'Audio quality: ${q.label} (applies to next track)',
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSpeedSheet(BuildContext context) {
    const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
    final current = PlayerController.instance.speed;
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
                        _showToast(
                          context,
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

  void _showSleepTimerSheet(BuildContext context) {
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
                          : opt.minutes == 0
                              ? !player.hasSleepTimer
                              : false,
                      onSelected: (_) {
                        Navigator.of(sheetCtx).pop();
                        if (opt.endOfTrack) {
                          player.setSleepEndOfTrack();
                          _showToast(context, 'Sleep timer: end of track');
                        } else if (opt.minutes == 0) {
                          player.setSleepTimer(null);
                          _showToast(context, 'Sleep timer off');
                        } else {
                          player.setSleepTimer(Duration(minutes: opt.minutes));
                          _showToast(
                            context,
                            'Sleep timer set for ${opt.label}',
                          );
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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        LibraryStore.instance,
        PlayerController.instance,
      ]),
      builder: (context, _) {
        final store = LibraryStore.instance;
        final player = PlayerController.instance;
        final speedText = player.speed == player.speed.roundToDouble()
            ? '${player.speed.toInt()}×'
            : '${player.speed}×';
        return SubPageScaffold(
          title: 'Playback',
          children: [
            GroupedCard(
              children: [
                GroupedSettingsTile(
                  icon: Icons.high_quality_rounded,
                  title: 'Audio quality',
                  subtitle: _qualityLabel(store.audioQuality),
                  onTap: () => _showQualitySheet(context),
                ),
                const GroupedRowDivider(),
                GroupedSettingsTile(
                  icon: Icons.speed_rounded,
                  title: 'Playback speed',
                  subtitle: speedText,
                  onTap: () => _showSpeedSheet(context),
                ),
                const GroupedRowDivider(),
                GroupedSettingsTile(
                  icon: Icons.bedtime_outlined,
                  title: 'Sleep timer',
                  subtitle: _sleepLabel(player),
                  onTap: () => _showSleepTimerSheet(context),
                ),
                const GroupedRowDivider(),
                const GroupedSettingsTile(
                  icon: Icons.speaker_group_outlined,
                  title: 'Audio output',
                  subtitle: 'Switch Bluetooth, speaker, or cast device',
                  onTap: openAudioOutput,
                ),
              ],
            ),
            const SizedBox(height: 16),
            GroupedCard(
              children: [
                SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 4,
                  ),
                  title: const Text(
                    'Autoplay radio',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                  subtitle: const Text(
                    'Extend queue automatically with taste-matched songs',
                  ),
                  value: store.autoplayRecommendations,
                  onChanged: (value) {
                    player.autoplayRecommendations = value;
                  },
                ),
                const GroupedRowDivider(indent: 18),
                SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 4,
                  ),
                  title: const Text(
                    'Restore last session',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                  subtitle: const Text(
                    'Bring back your last queue & position (paused)',
                  ),
                  value: store.restoreSession,
                  onChanged: store.setRestoreSession,
                ),
                const GroupedRowDivider(indent: 18),
                SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 4,
                  ),
                  title: const Text(
                    'MusicBrainz metadata fallback',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                  subtitle: const Text(
                    'Fill missing release details when extensions lack them',
                  ),
                  value: store.useMusicBrainz,
                  onChanged: store.setUseMusicBrainz,
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Personalization sub-page: content region, hidden songs & taste profile.
class PersonalizationSettingsSubPage extends StatefulWidget {
  final List<String> regionOptions;
  final String currentRegion;
  final Future<void> Function(String region) onRegionChanged;

  const PersonalizationSettingsSubPage({
    super.key,
    required this.regionOptions,
    required this.currentRegion,
    required this.onRegionChanged,
  });

  @override
  State<PersonalizationSettingsSubPage> createState() =>
      _PersonalizationSettingsSubPageState();
}

class _PersonalizationSettingsSubPageState
    extends State<PersonalizationSettingsSubPage> {
  late String _region = widget.currentRegion;

  @override
  void didUpdateWidget(PersonalizationSettingsSubPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentRegion != widget.currentRegion) {
      _region = widget.currentRegion;
    }
  }

  void _showRegionSheet(BuildContext context, String selected) {
    if (widget.regionOptions.isEmpty) return;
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
                  'Content region',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final code in widget.regionOptions)
                      ListTile(
                        leading: Icon(
                          code == selected
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                          color: code == selected
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        title: Text(
                          regionLabel(code),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        onTap: () {
                          Navigator.of(sheetCtx).pop();
                          unawaited(
                            widget.onRegionChanged(code).then((_) {
                              if (mounted) setState(() => _region = code);
                            }),
                          );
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

  void _showHiddenSongsSheet(BuildContext context) {
    showFrostedPopup<void>(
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

  Future<void> _resetTaste(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Reset taste profile?'),
        content: const Text(
          'Learned artist taste, skip history, and hidden songs will be reset. Your liked songs and playlists stay safe.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await LibraryStore.instance.resetTaste();
      if (context.mounted) _showToast(context, 'Taste profile reset');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: LibraryStore.instance,
      builder: (context, _) {
        final store = LibraryStore.instance;
        final activeRegion = _region.isNotEmpty
            ? _region
            : (widget.regionOptions.firstOrNull ?? '');
        return SubPageScaffold(
          title: 'Personalization',
          children: [
            GroupedCard(
              children: [
                if (widget.regionOptions.isNotEmpty) ...[
                  GroupedSettingsTile(
                    icon: Icons.public_rounded,
                    title: 'Content region',
                    subtitle: regionLabel(activeRegion),
                    onTap: () => _showRegionSheet(context, activeRegion),
                  ),
                  const GroupedRowDivider(),
                ],
                GroupedSettingsTile(
                  icon: Icons.thumb_down_off_alt_rounded,
                  title: 'Hidden songs',
                  subtitle: store.dislikedIds.isEmpty
                      ? 'None hidden'
                      : '${store.dislikedIds.length} songs hidden from recommendations',
                  onTap: () => _showHiddenSongsSheet(context),
                ),
                const GroupedRowDivider(),
                GroupedSettingsTile(
                  icon: Icons.auto_awesome_outlined,
                  title: 'Reset taste profile',
                  subtitle: store.tasteSummary,
                  onTap: () => _resetTaste(context),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Permissions & background playback sub-page.
class PermissionsSettingsSubPage extends StatefulWidget {
  const PermissionsSettingsSubPage({super.key});

  @override
  State<PermissionsSettingsSubPage> createState() =>
      _PermissionsSettingsSubPageState();
}

class _PermissionsSettingsSubPageState extends State<PermissionsSettingsSubPage>
    with WidgetsBindingObserver {
  bool? _notificationsReady;
  bool? _batteryUnrestricted;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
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
    await _refresh();
  }

  Future<void> _allowBackground() async {
    await requestIgnoreBatteryOptimizations();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SubPageScaffold(
      title: 'Background',
      children: [
        GroupedCard(
          children: [
            GroupedSettingsTile(
              icon: _notificationsReady == false
                  ? Icons.notifications_off_rounded
                  : Icons.notifications_active_rounded,
              iconColor: _notificationsReady == true
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
              title: 'Media controls notification',
              subtitle: _notificationsReady == true
                  ? 'Allowed — lock screen controls active'
                  : 'Off — allow for notification controls',
              showChevron: false,
              trailing: _notificationsReady == true
                  ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                  : FilledButton.tonal(
                      onPressed: _enableNotifications,
                      child: const Text('Enable'),
                    ),
            ),
            const GroupedRowDivider(),
            GroupedSettingsTile(
              icon: _batteryUnrestricted == true
                  ? Icons.battery_charging_full
                  : Icons.battery_alert_outlined,
              iconColor: _batteryUnrestricted == true
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
              title: 'Background playback',
              subtitle: _batteryUnrestricted == true
                  ? 'Unrestricted — stays alive in background'
                  : 'Restricted — set Unrestricted for long sessions',
              showChevron: false,
              trailing: _batteryUnrestricted == true
                  ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                  : FilledButton.tonal(
                      onPressed: _allowBackground,
                      child: const Text('Allow'),
                    ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Storage & cache sub-page.
class StorageSettingsSubPage extends StatefulWidget {
  final BackendClient backend;
  final VoidCallback onCacheChanged;

  const StorageSettingsSubPage({
    super.key,
    required this.backend,
    required this.onCacheChanged,
  });

  @override
  State<StorageSettingsSubPage> createState() => _StorageSettingsSubPageState();
}

class _StorageSettingsSubPageState extends State<StorageSettingsSubPage> {
  CacheStats _stats = const CacheStats(tracks: 0, bytes: 0);

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final stats = await SongCacheManager.instance.stats();
    if (!mounted) return;
    setState(() => _stats = stats);
  }

  String _limitLabel(int mb) => mb >= 1024 ? '${mb ~/ 1024} GB' : '$mb MB';

  void _showCacheLimitSheet() {
    const limits = [
      (mb: 250, label: '250 MB'),
      (mb: 500, label: '500 MB'),
      (mb: 1024, label: '1 GB'),
      (mb: 2048, label: '2 GB'),
    ];
    final current = LibraryStore.instance.cacheLimitMb;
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
                      SongCacheManager.instance.evictExcept(const {}).then((_) {
                        widget.onCacheChanged();
                        if (mounted) _refresh();
                      }),
                    );
                    if (mounted) _showToast(context, 'Cache limit: ${opt.label}');
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _clearCache() async {
    var clearedExtensions = 0;
    for (final info in widget.backend.extensions) {
      if (!info.enabled || !info.loaded) continue;
      try {
        await widget.backend.callExtension(info.name, 'clearCache');
        clearedExtensions++;
      } catch (_) {}
    }
    try {
      await SongCacheManager.instance.clear();
      await _refresh();
      widget.onCacheChanged();
      if (mounted) {
        _showToast(
          context,
          clearedExtensions > 0
              ? 'Cache cleared ($clearedExtensions extensions + audio)'
              : 'Cache cleared',
        );
      }
    } catch (error) {
      if (mounted) _showToast(context, 'Could not clear cache: $error');
    }
  }

  Future<void> _clearSearchHistory() async {
    await LibraryStore.instance.clearSearchHistory();
    if (mounted) _showToast(context, 'Search history cleared');
  }

  Future<void> _clearLibrary() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Clear library?'),
        content: const Text(
          'Liked songs, playlists, saved albums, search history, and recent plays will be removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await LibraryStore.instance.clear();
      if (mounted) _showToast(context, 'Library cleared');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: LibraryStore.instance,
      builder: (context, _) {
        final store = LibraryStore.instance;
        final limitBytes = store.cacheLimitMb * 1024 * 1024;
        final ratio =
            limitBytes > 0 ? (_stats.bytes / limitBytes).clamp(0.0, 1.0) : 0.0;
        return SubPageScaffold(
          title: 'Storage & cache',
          children: [
            GroupedCard(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Audio cache usage',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          Text(
                            '${formatBytes(_stats.bytes)} / ${_limitLabel(store.cacheLimitMb)}',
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
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: ratio,
                          minHeight: 7,
                          backgroundColor: scheme.surfaceContainerHighest,
                        ),
                      ),
                    ],
                  ),
                ),
                const GroupedRowDivider(indent: 18),
                GroupedSettingsTile(
                  icon: Icons.data_usage_rounded,
                  title: 'Cache size limit',
                  subtitle: _limitLabel(store.cacheLimitMb),
                  onTap: _showCacheLimitSheet,
                ),
                const GroupedRowDivider(),
                GroupedSettingsTile(
                  icon: Icons.cleaning_services_outlined,
                  title: 'Clear cache',
                  subtitle: _stats.label,
                  onTap: _clearCache,
                ),
              ],
            ),
            const SizedBox(height: 16),
            GroupedCard(
              children: [
                GroupedSettingsTile(
                  icon: Icons.history_rounded,
                  title: 'Clear search history',
                  subtitle: '${store.searchHistory.length} recent searches',
                  onTap:
                      store.searchHistory.isEmpty ? null : _clearSearchHistory,
                ),
                const GroupedRowDivider(),
                GroupedSettingsTile(
                  icon: Icons.delete_outline_rounded,
                  iconColor: scheme.error,
                  title: 'Clear library',
                  titleColor: scheme.error,
                  subtitle:
                      'Remove liked songs, playlists, saved albums & recents',
                  onTap: _clearLibrary,
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Extension proxy sub-page (Off / Free Auto / Custom).
class ProxySettingsSubPage extends StatefulWidget {
  final BackendClient backend;

  const ProxySettingsSubPage({super.key, required this.backend});

  @override
  State<ProxySettingsSubPage> createState() => _ProxySettingsSubPageState();
}

class _ProxySettingsSubPageState extends State<ProxySettingsSubPage> {
  static const _modes = [
    (id: 'off', label: 'Off', icon: Icons.block_rounded),
    (id: 'free', label: 'Free Auto', icon: Icons.shuffle_rounded),
    (id: 'custom', label: 'Custom', icon: Icons.tune_rounded),
  ];

  static const _countries = [
    (code: '', label: 'Any'),
    (code: 'US', label: 'US'),
    (code: 'GB', label: 'GB'),
    (code: 'DE', label: 'DE'),
    (code: 'SG', label: 'SG'),
    (code: 'IN', label: 'IN'),
    (code: 'JP', label: 'JP'),
    (code: 'NL', label: 'NL'),
    (code: 'CA', label: 'CA'),
  ];

  late final TextEditingController _urlCtrl;
  bool _editingCustom = false;
  String? _inlineError;

  @override
  void initState() {
    super.initState();
    _urlCtrl =
        TextEditingController(text: LibraryStore.instance.proxyCustomUrl);
    unawaited(ProxyService.instance.readStatus(widget.backend));
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _selectMode(String mode) async {
    setState(() => _inlineError = null);
    if (mode == 'custom') {
      final saved = LibraryStore.instance.proxyCustomUrl.trim();
      setState(() => _editingCustom = true);
      if (_urlCtrl.text.trim().isEmpty && saved.isEmpty) return;
      try {
        await ProxyService.instance.configure(
          widget.backend,
          mode: 'custom',
          customUrl:
              _urlCtrl.text.trim().isNotEmpty ? _urlCtrl.text.trim() : saved,
        );
        if (mounted) _showToast(context, 'Custom proxy enabled for extensions');
      } catch (error) {
        if (mounted) {
          setState(
            () => _inlineError = '$error'.replaceFirst('Exception: ', ''),
          );
        }
      }
      return;
    }

    setState(() => _editingCustom = false);
    try {
      await ProxyService.instance.configure(widget.backend, mode: mode);
      if (mode == 'free') {
        if (mounted) {
          _showToast(context, 'Free Auto proxy enabled — refreshing pool…');
        }
        unawaited(_refresh());
      } else if (mounted) {
        _showToast(context, 'Extension proxy turned off');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _inlineError = '$error'.replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _selectCountry(String code) async {
    setState(() => _inlineError = null);
    try {
      await ProxyService.instance.configure(widget.backend, country: code);
      unawaited(_refresh(country: code));
    } catch (error) {
      if (mounted) {
        setState(() => _inlineError = '$error'.replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _saveCustom() async {
    setState(() => _inlineError = null);
    try {
      await ProxyService.instance.configure(
        widget.backend,
        mode: 'custom',
        customUrl: _urlCtrl.text.trim(),
      );
      if (mounted) _showToast(context, 'Custom proxy saved');
    } catch (error) {
      if (mounted) {
        setState(() => _inlineError = '$error'.replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _refresh({String? country}) async {
    setState(() => _inlineError = null);
    try {
      final st = await ProxyService.instance.refreshPool(
        widget.backend,
        country: country,
      );
      if (!mounted) return;
      if (st.poolSize > 0) {
        _showToast(context, '${st.poolSize} working proxies verified');
      } else if (st.lastError != null) {
        _showToast(context, st.lastError!);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _inlineError = '$error'.replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _test({String? url}) async {
    setState(() => _inlineError = null);
    try {
      final msg = await ProxyService.instance.testActive(
        widget.backend,
        url: url,
      );
      if (mounted) _showToast(context, msg);
    } catch (error) {
      if (mounted) {
        setState(() => _inlineError = '$error'.replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> _toggleFallback(bool value) async {
    setState(() => _inlineError = null);
    try {
      await ProxyService.instance.configure(
        widget.backend,
        directFallback: value,
      );
    } catch (error) {
      if (mounted) {
        setState(() => _inlineError = '$error'.replaceFirst('Exception: ', ''));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final store = LibraryStore.instance;

    return ListenableBuilder(
      listenable: Listenable.merge([
        ProxyService.instance.status,
        ProxyService.instance.busy,
        ProxyService.instance.lastTestMessage,
      ]),
      builder: (context, _) {
        final st = ProxyService.instance.status.value;
        final busy = ProxyService.instance.busy.value;
        final testMsg = ProxyService.instance.lastTestMessage.value;
        final activeMode = _editingCustom ? 'custom' : st.mode;
        final showCustom = activeMode == 'custom';
        final showFree = activeMode == 'free';

        return SubPageScaffold(
          title: 'Extension proxy',
          children: [
            GroupedCard(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Applies to extension fetch() only. Audio streaming stays direct and TLS stays verified.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          for (var i = 0; i < _modes.length; i++) ...[
                            if (i > 0) const SizedBox(width: 8),
                            Expanded(
                              child: _ThemeCard(
                                label: _modes[i].label,
                                icon: _modes[i].icon,
                                selected: activeMode == _modes[i].id,
                                onTap: () => _selectMode(_modes[i].id),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (!st.available) ...[
                        const SizedBox(height: 10),
                        Text(
                          'Native proxy module is not in the currently installed build. Rebuild libns3_core.so / APK to activate.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.error,
                          ),
                        ),
                      ],
                      if (showFree) ...[
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final c in _countries)
                              TonalFilterPill(
                                label: c.label,
                                selected: store.proxyCountry == c.code,
                                onTap: () {
                                  if (!busy) _selectCountry(c.code);
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                st.poolSize > 0
                                    ? '${st.availableCount}/${st.poolSize} verified proxies ready'
                                    : 'No verified proxies loaded yet',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (st.activeProxy != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Active: ${st.activeProxy!.displayLabel}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                              if (st.sources.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Scraped ${st.rawCandidateCount} • Tested ${st.testedCount} • '
                                  '${st.sources.where((s) => s.error == null).length}/${st.sources.length} sources ok',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                              if (testMsg != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  testMsg,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: testMsg.startsWith('Connected')
                                        ? scheme.primary
                                        : scheme.error,
                                  ),
                                ),
                              ],
                              if (st.lastError != null &&
                                  st.lastError!.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  st.lastError!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.error,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.tonalIcon(
                                onPressed: busy ? null : () => _refresh(),
                                icon: busy
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.refresh_rounded,
                                        size: 18,
                                      ),
                                label:
                                    Text(busy ? 'Checking…' : 'Refresh & test'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonalIcon(
                              onPressed: busy || st.poolSize == 0
                                  ? null
                                  : () => _test(),
                              icon: const Icon(Icons.speed_rounded, size: 18),
                              label: const Text('Test'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Sources adapted from CharlesPikachu/freeproxy. Public proxies can be slow or unreliable; avoid using them on private logged-in accounts.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color:
                                scheme.onSurfaceVariant.withValues(alpha: 0.8),
                            fontSize: 11.5,
                            height: 1.3,
                          ),
                        ),
                      ],
                      if (showCustom) ...[
                        const SizedBox(height: 14),
                        TextField(
                          controller: _urlCtrl,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          decoration: InputDecoration(
                            hintText: 'http://host:port or socks5://host:port',
                            filled: true,
                            fillColor: scheme.surfaceContainerHigh,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.tonalIcon(
                                onPressed: busy ? null : _saveCustom,
                                icon: const Icon(Icons.save_rounded, size: 18),
                                label: const Text('Save'),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonalIcon(
                              onPressed: busy
                                  ? null
                                  : () => _test(url: _urlCtrl.text.trim()),
                              icon: busy
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.speed_rounded, size: 18),
                              label: const Text('Test'),
                            ),
                          ],
                        ),
                        if (testMsg != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            testMsg,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: testMsg.startsWith('Connected')
                                  ? scheme.primary
                                  : scheme.error,
                            ),
                          ),
                        ],
                      ],
                      if (_inlineError != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          _inlineError!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.error,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (showFree || showCustom) ...[
                  const GroupedRowDivider(indent: 18),
                  SwitchListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 4,
                    ),
                    title: const Text(
                      'Fallback to direct',
                      style: TextStyle(fontWeight: FontWeight.w500),
                    ),
                    subtitle: const Text(
                      'Use normal internet if the proxy fails or times out',
                    ),
                    value: store.proxyDirectFallback,
                    onChanged: _toggleFallback,
                  ),
                ],
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Logs & diagnostics sub-page.
class DiagnosticsSettingsSubPage extends StatefulWidget {
  final BackendClient backend;
  final bool debugLogging;
  final bool canToggleDebug;
  final Future<void> Function(bool value) onDebugChanged;
  final VoidCallback onExtensionsChanged;

  const DiagnosticsSettingsSubPage({
    super.key,
    required this.backend,
    required this.debugLogging,
    required this.canToggleDebug,
    required this.onDebugChanged,
    required this.onExtensionsChanged,
  });

  @override
  State<DiagnosticsSettingsSubPage> createState() =>
      _DiagnosticsSettingsSubPageState();
}

class _DiagnosticsSettingsSubPageState
    extends State<DiagnosticsSettingsSubPage> {
  late bool _debugLogging = widget.debugLogging;

  @override
  void didUpdateWidget(DiagnosticsSettingsSubPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.debugLogging != widget.debugLogging) {
      _debugLogging = widget.debugLogging;
    }
  }

  @override
  Widget build(BuildContext context) {
    final backend = widget.backend;
    final startupErrors = backend.startupErrors;
    return SubPageScaffold(
      title: 'Logs & diagnostics',
      children: [
        GroupedCard(
          children: [
            GroupedSettingsTile(
              icon: Icons.article_outlined,
              title: 'App logs',
              subtitle: 'View, copy or clear app & per-extension logs',
              onTap: () => Navigator.of(context).push(
                SteadyPageRoute<void>(builder: (_) => const LogsScreen()),
              ),
            ),
            const GroupedRowDivider(),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 4,
              ),
              title: const Text(
                'Detailed extension logging',
                style: TextStyle(fontWeight: FontWeight.w500),
              ),
              subtitle: const Text(
                'Record verbose stream and search diagnostics',
              ),
              value: _debugLogging,
              onChanged: widget.canToggleDebug
                  ? (value) {
                      setState(() => _debugLogging = value);
                      unawaited(
                        widget.onDebugChanged(value).catchError((_) {
                          if (mounted) setState(() => _debugLogging = !value);
                        }),
                      );
                    }
                  : null,
            ),
          ],
        ),
        if (backend.extensions.isNotEmpty) ...[
          const SectionCaption('Installed extensions'),
          GroupedCard(
            children: [
              for (var i = 0; i < backend.extensions.length; i++) ...[
                if (i > 0) const GroupedRowDivider(),
                Builder(
                  builder: (context) {
                    final info = backend.extensions[i];
                    return GroupedSettingsTile(
                      icon: info.enabled && info.loaded
                          ? Icons.tune_rounded
                          : Icons.extension_off_rounded,
                      title: info.displayName,
                      subtitle: info.enabled && info.loaded
                          ? 'v${info.version.isEmpty ? '?' : info.version} • Active'
                          : info.enabled
                              ? 'v${info.version.isEmpty ? '?' : info.version} • Not loaded'
                              : 'Disabled • settings still editable',
                      onTap: () async {
                        await Navigator.of(context).push<void>(
                          SteadyPageRoute<void>(
                            builder: (_) => ExtensionDetailScreen(
                              backend: backend,
                              extensionName: info.name,
                              onChanged: widget.onExtensionsChanged,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ],
            ],
          ),
        ],
        if (startupErrors.isNotEmpty) ...[
          const SectionCaption('Startup errors'),
          GroupedCard(
            children: [
              for (final (i, entry) in startupErrors.entries.indexed) ...[
                if (i > 0) const GroupedRowDivider(indent: 18),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    '${entry.key}: ${entry.value}',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

/// About sub-page displaying lowercase ns3 branding, contributors, links,
/// version badge, and open-source licenses.
class AboutSettingsSubPage extends StatelessWidget {
  final String? engineVersion;

  const AboutSettingsSubPage({super.key, this.engineVersion});

  static const String _appVersion = '1.0.0';
  static const String _buildNumber = '1';
  static const String _repoPath = 'ns3app/ns3';
  static const String _repoUrl = 'https://github.com/$_repoPath';
  static const String _issuesUrl = '$_repoUrl/issues/new';
  static const String _ownerName = 'Issan Naik';
  static const String _copyright = '© 2026 Issan Naik';

  Future<void> _openUrl(BuildContext context, String url) async {
    final opened = await openExternalUrl(url);
    if (!opened && context.mounted) {
      await Clipboard.setData(ClipboardData(text: url));
      if (!context.mounted) return;
      _showToast(context, 'Unable to open link — copied to clipboard');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasEngine = engineVersion != null && engineVersion!.isNotEmpty;
    final versionLine = hasEngine
        ? 'v$_appVersion (build $_buildNumber) • core v$engineVersion'
        : 'v$_appVersion (build $_buildNumber)';
    final copyLine = hasEngine
        ? 'ns3 v$_appVersion (core v$engineVersion) — $_ownerName'
        : 'ns3 v$_appVersion — $_ownerName';

    return SubPageScaffold(
      title: 'About',
      children: [
        const SizedBox(height: 4),
        const _AboutHeaderCard(version: _appVersion),
        const SectionCaption('Contributors'),
        ConnectedSettingsGroup(
          children: [
            ConnectedSettingsTile(
              leading: _ContributorAvatar(name: _ownerName),
              title: _ownerName,
              subtitle: 'Developer & maintainer',
              onTap: () => _openUrl(context, 'https://github.com/ns3app'),
            ),
          ],
        ),
        const SectionCaption('Links'),
        ConnectedSettingsGroup(
          children: [
            ConnectedSettingsTile(
              icon: Icons.code_rounded,
              iconColor: scheme.primary,
              title: 'Source code',
              subtitle: 'github.com/$_repoPath',
              onTap: () => _openUrl(context, _repoUrl),
            ),
            ConnectedSettingsTile(
              icon: Icons.bug_report_outlined,
              iconColor: scheme.primary,
              title: 'Report an issue',
              subtitle: 'Found a bug? Let us know',
              onTap: () => _openUrl(context, _issuesUrl),
            ),
            ConnectedSettingsTile(
              icon: Icons.lightbulb_outline_rounded,
              iconColor: scheme.primary,
              title: 'Feature request',
              subtitle: 'Share ideas to improve ns3',
              onTap: () => _openUrl(context, _issuesUrl),
            ),
          ],
        ),
        const SectionCaption('App'),
        ConnectedSettingsGroup(
          children: [
            ConnectedSettingsTile(
              icon: Icons.info_outline_rounded,
              iconColor: scheme.primary,
              title: 'Version',
              subtitle: versionLine,
              trailing: Icon(
                Icons.copy_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              onTap: () {
                Clipboard.setData(ClipboardData(text: copyLine));
                _showToast(context, 'App info copied');
              },
            ),
            ConnectedSettingsTile(
              icon: Icons.policy_outlined,
              iconColor: scheme.primary,
              title: MaterialLocalizations.of(context).licensesPageTitle,
              subtitle: 'Open-source licenses',
              onTap: () => showLicensePage(
                context: context,
                applicationName: 'ns3',
                applicationVersion: _appVersion,
                applicationLegalese: _copyright,
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Center(
            child: Text(
              _copyright,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          ),
        ),
      ],
    );
  }
}

class _AboutHeaderCard extends StatelessWidget {
  final String version;

  const _AboutHeaderCard({required this.version});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final shortestSide = MediaQuery.sizeOf(context).shortestSide;
    final textScale = MediaQuery.textScalerOf(context)
        .scale(1.0)
        .clamp(1.0, 1.4);
    final logoSize = (shortestSide * 0.22).clamp(72.0, 88.0);
    final titleGap = (16 * (1 + ((textScale - 1) * 0.2))).clamp(12.0, 20.0);
    final cachePx = (logoSize * MediaQuery.devicePixelRatioOf(context))
        .ceil()
        .clamp(64, 512);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: connectedSurfaceColor(context),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          children: [
            Container(
              width: logoSize,
              height: logoSize,
              decoration: BoxDecoration(
                color: scheme.primary,
                shape: BoxShape.circle,
              ),
              padding: EdgeInsets.all(logoSize * 0.24),
              child: Image.asset(
                'assets/images/logo-transparent.png',
                cacheWidth: cachePx,
                color: scheme.onPrimary,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: Image.asset(
                    'assets/images/logo.png',
                    width: logoSize,
                    height: logoSize,
                    cacheWidth: cachePx,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
            SizedBox(height: titleGap),
            Text(
              'ns3',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'v$version',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            SizedBox(height: titleGap),
            Text(
              'A modern music streaming and library app powered by extensions and a native audio core.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContributorAvatar extends StatelessWidget {
  final String name;

  const _ContributorAvatar({required this.name});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final initial = name.trim().isNotEmpty ? name.trim()[0].toUpperCase() : '?';
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: scheme.onSurfaceVariant,
        ),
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
    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected ? scheme.primaryContainer : scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Semantics(
        button: true,
        selected: selected,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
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
        ),
      ),
    );
  }
}
