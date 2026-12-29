import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models.dart';
import '../paths.dart';
import '../routes/page_transitions.dart';
import '../services/downloads_manager.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../services/song_cache.dart';
import '../services/user_profile_store.dart';
import '../widgets/cover_art.dart';
import '../widgets/grouped_ui_widgets.dart';
import '../widgets/playing_bars.dart';

/// Circular listener avatar displaying an in-memory preview photo, persisted
/// avatar file, uppercase initial on `primaryContainer`, or a person icon.
class ProfileAvatar extends StatelessWidget {
  final String name;
  final String? photoPath;
  final Uint8List? photo;
  final double size;

  const ProfileAvatar({
    super.key,
    this.name = '',
    this.photoPath,
    this.photo,
    this.size = 40,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final diameter = constraints.biggest.shortestSide.clamp(0.0, size);
        return Align(
          widthFactor: 1,
          heightFactor: 1,
          child: _buildCircle(context, diameter),
        );
      },
    );
  }

  Widget _buildCircle(BuildContext context, double diameter) {
    final scheme = Theme.of(context).colorScheme;
    final trimmed = name.trim();
    final fallback = ColoredBox(
      color: scheme.primaryContainer,
      child: Center(
        child: trimmed.isEmpty
            ? Icon(
                Icons.person_rounded,
                size: diameter * 0.55,
                color: scheme.onPrimaryContainer,
              )
            : Text(
                trimmed.characters.first.toUpperCase(),
                style: TextStyle(
                  fontSize: diameter * 0.42,
                  fontWeight: FontWeight.w600,
                  color: scheme.onPrimaryContainer,
                ),
              ),
      ),
    );
    final decodeWidth = (diameter * MediaQuery.devicePixelRatioOf(context))
        .ceil();

    return ExcludeSemantics(
      child: ClipOval(
        child: SizedBox.square(
          dimension: diameter,
          child: photo != null
              ? Image.memory(
                  photo!,
                  fit: BoxFit.cover,
                  cacheWidth: decodeWidth,
                  errorBuilder: (_, __, ___) => fallback,
                )
              : (photoPath != null && photoPath!.isNotEmpty)
                  ? Image.file(
                      File(photoPath!),
                      fit: BoxFit.cover,
                      cacheWidth: decodeWidth,
                      errorBuilder: (_, __, ___) => fallback,
                    )
                  : fallback,
        ),
      ),
    );
  }
}

/// Listener profile page showing avatar, name, Edit profile action, active
/// track card (when playing), and local collection statistics.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  CacheStats _cacheStats = const CacheStats(tracks: 0, bytes: 0);

  @override
  void initState() {
    super.initState();
    unawaited(UserProfileStore.instance.load());
    unawaited(_loadCacheStats());
  }

  Future<void> _loadCacheStats() async {
    final stats = await SongCacheManager.instance.stats();
    if (!mounted) return;
    setState(() => _cacheStats = stats);
  }

  void _openEdit() {
    Navigator.of(context).push(
      SteadyPageRoute<void>(builder: (_) => const ProfileEditScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return ListenableBuilder(
      listenable: Listenable.merge([
        UserProfileStore.instance,
        LibraryStore.instance,
        DownloadsManager.instance,
        PlayerController.instance,
      ]),
      builder: (context, _) {
        final profile = UserProfileStore.instance.profile;
        final store = LibraryStore.instance;
        final player = PlayerController.instance;
        final currentTrack = player.current;
        final offlineCount = DownloadsManager.instance.completedCount;

        return SubPageScaffold(
          title: 'Profile',
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 20),
              child: Column(
                children: [
                  ProfileAvatar(
                    name: profile.name,
                    photoPath: profile.photoPath,
                    size: 112,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    profile.hasName ? profile.name : 'Set up your profile',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    profile.isConfigured
                        ? 'Stored locally on this device'
                        : 'Add your name and a profile photo',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.tonalIcon(
                    onPressed: _openEdit,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: Text(
                      profile.isConfigured ? 'Edit profile' : 'Set up profile',
                    ),
                  ),
                ],
              ),
            ),
            if (currentTrack != null) ...[
              const SectionCaption('Now playing'),
              ConnectedSettingsGroup(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            CoverArt(
                              url: currentTrack.images,
                              size: 54,
                              radius: 10,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    currentTrack.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyLarge?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    currentTrack.artists.isEmpty
                                        ? 'Unknown artist'
                                        : currentTrack.artists,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            PlayingBars(
                              playing: player.playing,
                              size: 16,
                              color: scheme.primary,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        ValueListenableBuilder<PlaybackProgress>(
                          valueListenable: player.progress,
                          builder: (context, prog, _) {
                            final style = theme.textTheme.labelMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            );
                            return Column(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(2),
                                  child: LinearProgressIndicator(
                                    value: prog.ratio,
                                    minHeight: 4,
                                    backgroundColor:
                                        scheme.surfaceContainerHighest,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    Text(
                                      formatDuration(prog.position),
                                      style: style,
                                    ),
                                    const Spacer(),
                                    if (prog.duration > Duration.zero)
                                      Text(
                                        formatDuration(prog.duration),
                                        style: style,
                                      ),
                                  ],
                                ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            const SectionCaption('Collection'),
            ConnectedSettingsGroup(
              children: [
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _StatCell(
                              value: '${store.liked.length}',
                              label: 'Liked songs',
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: _StatCell(
                              value: '${store.playlists.length}',
                              label: 'Playlists',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(
                            child: _StatCell(
                              value: '${_cacheStats.tracks}',
                              label: 'Cached tracks',
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: _StatCell(
                              value: '$offlineCount',
                              label: 'Offline songs',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            ConnectedSettingsGroup(
              children: [
                ConnectedSettingsTile(
                  icon: Icons.badge_outlined,
                  title: 'Name & photo',
                  subtitle: profile.hasName
                      ? profile.name
                      : 'Choose how your profile appears in ns3',
                  onTap: _openEdit,
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _StatCell extends StatelessWidget {
  final String value;
  final String label;

  const _StatCell({required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Form for editing the listener's display name and circular profile photo.
class ProfileEditScreen extends StatefulWidget {
  const ProfileEditScreen({super.key});

  @override
  State<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends State<ProfileEditScreen> {
  late final UserProfile _initial = UserProfileStore.instance.profile;
  late final TextEditingController _name = TextEditingController(
    text: _initial.name,
  );
  Uint8List? _photo;
  bool _removePhoto = false;
  bool _busy = false;
  bool _nameChanged = false;

  bool get _hasPhoto =>
      _photo != null || (!_removePhoto && _initial.hasPhoto);

  bool get _hasChanges =>
      _nameChanged || _photo != null || (_removePhoto && _initial.hasPhoto);

  @override
  void initState() {
    super.initState();
    _name.addListener(_onNameChanged);
  }

  @override
  void dispose() {
    _name
      ..removeListener(_onNameChanged)
      ..dispose();
    super.dispose();
  }

  void _onNameChanged() {
    final changed = _name.text.trim() != _initial.name.trim();
    if (changed != _nameChanged) setState(() => _nameChanged = changed);
  }

  Future<bool> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('Your profile edits have not been saved yet.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return discard == true;
  }

  Future<void> _close() async {
    if (_busy) return;
    if (_hasChanges && !await _confirmDiscard()) return;
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _pickPhoto() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final raw = await pickImageBytes();
      if (raw == null || raw.isEmpty) return;
      final prepared = await prepareProfilePhoto(raw);
      if (!mounted) return;
      setState(() {
        _photo = prepared;
        _removePhoto = false;
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(
          const SnackBar(content: Text('Could not load selected photo')),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _busy = true);
    try {
      await UserProfileStore.instance.save(
        name: _name.text,
        photo: _photo,
        removePhoto: _removePhoto,
      );
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(
          const SnackBar(content: Text('Could not save profile')),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy && !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close());
      },
      child: SubPageScaffold(
        title: 'Edit profile',
        children: [
          const SizedBox(height: 12),
          Center(
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _name,
              builder: (context, value, _) => ProfileAvatar(
                name: value.text,
                photo: _photo,
                photoPath: _removePhoto ? null : _initial.photoPath,
                size: 128,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: FilledButton.tonalIcon(
              onPressed: _busy ? null : _pickPhoto,
              icon: const Icon(Icons.photo_library_outlined, size: 18),
              label: Text(_hasPhoto ? 'Change photo' : 'Choose photo'),
            ),
          ),
          if (_hasPhoto) ...[
            const SizedBox(height: 4),
            Center(
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _photo = null;
                          _removePhoto = true;
                        }),
                child: const Text('Remove photo'),
              ),
            ),
          ],
          const SizedBox(height: 24),
          ConnectedSettingsGroup(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 16,
                ),
                child: TextField(
                  controller: _name,
                  enabled: !_busy,
                  maxLength: 50,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _busy ? null : _save(),
                  decoration: const InputDecoration(
                    labelText: 'Name',
                    hintText: 'Your display name',
                    filled: false,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    counterText: '',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _busy ? null : _save,
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check_rounded, size: 20),
            label: const Text('Save'),
          ),
        ],
      ),
    );
  }
}
