import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_log.dart';

/// In-app diagnostic log viewer (app log + extension log).
class LogsScreen extends StatefulWidget {
  const LogsScreen({super.key});

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  String _extensionLog = '';
  bool _loadingExtension = true;
  bool _problemsOnly = false;

  @override
  void initState() {
    super.initState();
    _loadExtensionLog();
  }

  Future<void> _loadExtensionLog() async {
    if (mounted) setState(() => _loadingExtension = true);
    final text = await AppLog.instance.readExtensionLog();
    if (!mounted) return;
    setState(() {
      _extensionLog = text;
      _loadingExtension = false;
    });
  }

  Future<void> _copyAll() async {
    final text = await AppLog.instance.exportText();
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Logs copied to clipboard')));
  }

  Future<void> _clearLogs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear logs?'),
        content: const Text(
          'Both app and extension logs will be permanently deleted.',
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
    if (confirmed != true) return;
    await AppLog.instance.clear();
    await _loadExtensionLog();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Logs cleared')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Logs'),
          actions: [
            IconButton(
              tooltip: 'Refresh',
              onPressed: _loadExtensionLog,
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: 'Copy all logs',
              onPressed: _copyAll,
              icon: const Icon(Icons.copy_all_outlined),
            ),
            IconButton(
              tooltip: 'Clear logs',
              onPressed: _clearLogs,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(54),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const TabBar(
                  dividerHeight: 0,
                  splashFactory: NoSplash.splashFactory,
                  splashBorderRadius: BorderRadius.all(Radius.circular(999)),
                  tabs: [
                    Tab(height: 36, text: 'App'),
                    Tab(height: 36, text: 'Extension'),
                  ],
                ),
              ),
            ),
          ),
        ),
        body: TabBarView(
          children: [_buildAppTab(theme), _buildExtensionTab(theme)],
        ),
      ),
    );
  }

  Widget _buildAppTab(ThemeData theme) {
    return AnimatedBuilder(
      animation: AppLog.instance,
      builder: (context, _) {
        final log = AppLog.instance;
        final entries = _problemsOnly
            ? log.entries
                  .where((entry) => entry.isWarn || entry.isError)
                  .toList()
            : log.entries;
        final summary =
            '${entries.length} entries'
            '${log.dropped > 0 ? ' • ${log.dropped} older dropped' : ''}';

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(summary, style: theme.textTheme.labelLarge),
                        if (log.appLogPath != null)
                          Text(
                            log.appLogPath!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Warn/Error'),
                    selected: _problemsOnly,
                    onSelected: (value) =>
                        setState(() => _problemsOnly = value),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: entries.isEmpty
                  ? Center(
                      child: Text(
                        _problemsOnly ? 'No warnings or errors' : 'No logs yet',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: EdgeInsets.fromLTRB(
                        0,
                        4,
                        0,
                        MediaQuery.paddingOf(context).bottom + 16,
                      ),
                      itemCount: entries.length,
                      separatorBuilder: (context, index) =>
                          const Divider(height: 1),
                      itemBuilder: (context, index) {
                        // Newest entries first so errors are visible instantly.
                        final entry = entries[entries.length - 1 - index];
                        return _LogLine(entry: entry);
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildExtensionTab(ThemeData theme) {
    if (_loadingExtension) {
      return const Center(child: CircularProgressIndicator());
    }
    final text = _extensionLog.trim();
    if (text.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            'The extension log is empty.\n\n'
            'Turn on "Detailed extension logging" in Settings → Diagnostics, then '
            'try playback/search again. Warnings and errors are always recorded.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            AppLog.instance.extensionLogPath ?? 'ns3-stream/ns3.log',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              12,
              16,
              MediaQuery.paddingOf(context).bottom + 24,
            ),
            child: SelectableText(
              text,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _LogLine extends StatelessWidget {
  final LogEntry entry;

  const _LogLine({required this.entry});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = entry.isError
        ? scheme.error
        : entry.isWarn
        ? scheme.tertiary
        : entry.level == 'debug'
        ? scheme.onSurfaceVariant
        : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: SelectableText(
        entry.format(),
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 11.5,
          height: 1.35,
          color: color,
        ),
      ),
    );
  }
}
