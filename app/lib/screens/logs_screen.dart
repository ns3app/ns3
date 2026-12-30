import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_log.dart';

/// In-app diagnostic log viewer (app log + per-extension logs).
class LogsScreen extends StatefulWidget {
  const LogsScreen({super.key});

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> with TickerProviderStateMixin {
  TabController? _tabs;
  List<ExtensionLogInfo> _extensionLogs = const [];
  final Map<String, String> _extensionTexts = {};
  bool _loadingLogs = true;
  bool _problemsOnly = false;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _syncTabController();
    _loadLogs();
  }

  @override
  void dispose() {
    _tabs?.dispose();
    super.dispose();
  }

  Future<void> _loadLogs() async {
    final seq = ++_loadSeq;
    if (mounted) setState(() => _loadingLogs = true);
    final logs = await AppLog.instance.listExtensionLogs();
    final texts = <String, String>{};
    for (final log in logs) {
      texts[log.extension] = await AppLog.instance.readExtensionLogFor(
        log.extension,
      );
    }
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _extensionLogs = logs;
      _extensionTexts
        ..clear()
        ..addAll(texts);
      _loadingLogs = false;
      _syncTabController();
    });
  }

  void _syncTabController() {
    final count = _extensionLogs.isEmpty ? 2 : 1 + _extensionLogs.length;
    if (_tabs?.length != count) {
      final prevIndex = _tabs?.index ?? 0;
      _tabs?.dispose();
      _tabs = TabController(
        length: count,
        initialIndex: prevIndex.clamp(0, count - 1),
        vsync: this,
      );
    }
  }

  Future<void> _copyAll() async {
    try {
      final text = await AppLog.instance.exportText();
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Logs copied to clipboard')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not copy logs: $error')),
      );
    }
  }

  Future<void> _clearLogs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear logs?'),
        content: const Text(
          'App and all extension logs will be permanently deleted.',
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
    await _loadLogs();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Logs cleared')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tabs = <Tab>[
      const Tab(height: 36, text: 'App'),
      if (_extensionLogs.isEmpty)
        const Tab(height: 36, text: 'Extension')
      else
        for (final log in _extensionLogs) Tab(height: 36, text: log.extension),
    ];
    final views = <Widget>[
      _buildAppTab(theme),
      if (_extensionLogs.isEmpty)
        _buildExtensionPlaceholder(theme)
      else
        for (final log in _extensionLogs) _buildExtensionLog(theme, log),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Logs'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loadLogs,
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
              height: 44,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(999),
              ),
              child: TabBar(
                controller: _tabs,
                isScrollable: _extensionLogs.length > 1,
                dividerHeight: 0,
                splashFactory: NoSplash.splashFactory,
                splashBorderRadius:
                    const BorderRadius.all(Radius.circular(999)),
                tabs: tabs,
              ),
            ),
          ),
        ),
      ),
      body: TabBarView(controller: _tabs, children: views),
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
        final summary = '${entries.length} entries'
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

  Widget _buildExtensionPlaceholder(ThemeData theme) {
    if (_loadingLogs) {
      return const Center(child: CircularProgressIndicator());
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          'No extension log files yet.\n\n'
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

  Widget _buildExtensionLog(ThemeData theme, ExtensionLogInfo log) {
    if (_loadingLogs) {
      return const Center(child: CircularProgressIndicator());
    }
    final text = (_extensionTexts[log.extension] ?? '').trim();
    if (text.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            '${log.extension} has no log entries yet.\n\n'
            'Turn on "Detailed extension logging" in Settings → Diagnostics, '
            'then use the extension again.',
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
            log.path,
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
