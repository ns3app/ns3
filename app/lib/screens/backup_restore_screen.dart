import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/backup_service.dart';
import '../services/song_cache.dart';
import '../widgets/frosted_popup.dart';

String _backupError(Object error) {
  final text = error is Exception
      ? '$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')
      : '$error';
  return text.trim().isEmpty ? 'Unknown error' : text.trim();
}

class BackupRestoreScreen extends StatefulWidget {
  const BackupRestoreScreen({super.key});

  @override
  State<BackupRestoreScreen> createState() => _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends State<BackupRestoreScreen> {
  final BackupService _service = BackupService.instance;
  List<BackupFileInfo> _backups = const [];
  bool _loading = true;
  bool _busy = false;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final seq = ++_loadSeq;
    if (mounted) setState(() => _loading = true);
    try {
      final items = await _service.listBackups();
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _backups = items;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || seq != _loadSeq) return;
      setState(() => _loading = false);
      _toast('Could not load backups: ${_backupError(error)}');
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _createBackup() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final summary = await _service.createBackup();
      await _reload();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Backup created'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(summary.fileName),
              const SizedBox(height: 6),
              Text(summary.summaryLabel),
              if (summary.extensionSettings.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'Extension settings: ${summary.extensionSettings.join(', ')}',
                ),
              ],
              const SizedBox(height: 6),
              Text('${formatBytes(summary.bytes)} • ${summary.path}'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () async {
                try {
                  final text = await File(summary.path).readAsString();
                  await Clipboard.setData(ClipboardData(text: text));
                  if (dialogContext.mounted) {
                    Navigator.pop(dialogContext);
                  }
                  _toast('Backup JSON copied to clipboard');
                } catch (error) {
                  _toast('Could not copy backup: ${_backupError(error)}');
                }
              },
              child: const Text('Copy JSON'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (!mounted) return;
      _toast('Backup failed: ${_backupError(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyBackup(BackupFileInfo info) async {
    try {
      final text = await info.file.readAsString();
      await Clipboard.setData(ClipboardData(text: text));
      _toast('Backup JSON copied to clipboard');
    } catch (error) {
      _toast('Could not read backup: ${_backupError(error)}');
    }
  }

  Future<void> _deleteBackup(BackupFileInfo info) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete backup?'),
        content: Text('Delete "${info.name}"? This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      if (await info.file.exists()) await info.file.delete();
      await _reload();
      _toast('Backup deleted');
    } catch (error) {
      _toast('Could not delete backup: ${_backupError(error)}');
    }
  }

  Future<void> _restoreFile(BackupFileInfo info, {required bool merge}) async {
    if (_busy) return;
    try {
      final text = await info.file.readAsString();
      if (!mounted) return;
      await _confirmAndRestore(text, merge: merge, sourceName: info.name);
    } catch (error) {
      _toast('Could not read backup: ${_backupError(error)}');
    }
  }

  Future<void> _restoreFromText() async {
    if (_busy) return;
    final result = await showFrostedPopup<({String text, bool merge})>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const _RestoreTextSheet(),
    );
    if (result == null || !mounted) return;
    await _confirmAndRestore(
      result.text,
      merge: result.merge,
      sourceName: 'pasted backup',
    );
  }

  Future<void> _confirmAndRestore(
    String text, {
    required bool merge,
    required String sourceName,
  }) async {
    if (!merge) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Replace library data?'),
          content: Text(
            'Restoring $sourceName in replace mode overwrites liked songs, '
            'recents, playlists, smart playlists, play history, preferences, '
            'offline metadata and the local scan index with the backup contents.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Replace & restore'),
            ),
          ],
        ),
      );
      if (confirm != true) return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      final result = await _service.restoreBackup(text, merge: merge);
      await _reload();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(merge ? 'Backup merged' : 'Backup restored'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(result.summary),
              if (result.extensionSettings.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Extension settings restored for: '
                  '${result.extensionSettings.join(', ')}. Reopen extension '
                  'screens to pick up the restored values.',
                ),
              ],
              for (final warning in result.warnings) ...[
                const SizedBox(height: 6),
                Text(
                  warning,
                  style: TextStyle(
                    color: Theme.of(dialogContext).colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (!mounted) return;
      _toast('Restore failed: ${_backupError(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Backup & restore'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _busy ? null : _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          MediaQuery.paddingOf(context).bottom + 32,
        ),
        children: [
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: scheme.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Local JSON backups',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Includes liked songs, recents, playlists, smart playlists, '
                    'play history, preferences, offline download metadata, the '
                    'local scan index and non-secret extension settings.\n\n'
                    'Audio files, covers, extension secrets and logs are not '
                    'included.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _createBackup,
                          icon: _busy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.backup_rounded, size: 18),
                          label: Text(_busy ? 'Working…' : 'Create backup'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(44),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: _busy ? null : _restoreFromText,
                          icon: const Icon(Icons.paste_rounded, size: 18),
                          label: const Text('Paste restore'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(44),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Row(
              children: [
                Icon(Icons.inventory_2_outlined,
                    size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Saved backups',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_backups.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Card(
                margin: EdgeInsets.zero,
                elevation: 0,
                color: scheme.surfaceContainer,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    'No backups yet. Create one above; backups are stored in '
                    'the app-private backups folder and can be copied to the '
                    'clipboard for safekeeping.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            )
          else
            for (final info in _backups)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                elevation: 0,
                color: scheme.surfaceContainer,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                child: ListTile(
                  contentPadding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                  leading: Icon(Icons.backup_outlined, color: scheme.primary),
                  title: Text(
                    info.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    '${info.createdAtLabel} • ${formatBytes(info.bytes)}',
                  ),
                  trailing: PopupMenuButton<String>(
                    enabled: !_busy,
                    onSelected: (action) async {
                      if (action == 'copy') {
                        await _copyBackup(info);
                      } else if (action == 'restore_merge') {
                        await _restoreFile(info, merge: true);
                      } else if (action == 'restore_replace') {
                        await _restoreFile(info, merge: false);
                      } else if (action == 'delete') {
                        await _deleteBackup(info);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'copy',
                        child: Row(
                          children: [
                            Icon(Icons.copy_rounded, size: 20),
                            SizedBox(width: 12),
                            Text('Copy JSON'),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'restore_merge',
                        child: Row(
                          children: [
                            Icon(Icons.merge_rounded, size: 20),
                            SizedBox(width: 12),
                            Text('Restore (merge)'),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'restore_replace',
                        child: Row(
                          children: [
                            Icon(Icons.restore_rounded, size: 20),
                            SizedBox(width: 12),
                            Text('Restore (replace)'),
                          ],
                        ),
                      ),
                      PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(Icons.delete_outline_rounded, size: 20),
                            SizedBox(width: 12),
                            Text('Delete'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

class _RestoreTextSheet extends StatefulWidget {
  const _RestoreTextSheet();

  @override
  State<_RestoreTextSheet> createState() => _RestoreTextSheetState();
}

class _RestoreTextSheetState extends State<_RestoreTextSheet> {
  final TextEditingController _controller = TextEditingController();
  bool _merge = false;
  String _error = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (!mounted) return;
    if (text.trim().isEmpty) {
      setState(() => _error = 'Clipboard is empty');
      return;
    }
    _controller.text = text;
    setState(() => _error = '');
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'Paste an ns3 backup JSON first');
      return;
    }
    Navigator.of(context).pop((text: text, merge: _merge));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.88,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Restore from text',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                Text(
                  'Paste the contents of an ns3-backup JSON file.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _controller,
                  minLines: 6,
                  maxLines: 10,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: const InputDecoration(
                    labelText: 'Backup JSON',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
                if (_error.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Merge with current library'),
                  subtitle: Text(
                    _merge
                        ? 'Keep current entries and add missing ones'
                        : 'Replace current library data with the backup',
                  ),
                  value: _merge,
                  onChanged: (value) => setState(() => _merge = value),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _paste,
                      icon: const Icon(Icons.paste_rounded, size: 18),
                      label: const Text('Paste'),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _submit,
                        icon: const Icon(Icons.restore_rounded, size: 18),
                        label: const Text('Restore backup'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
