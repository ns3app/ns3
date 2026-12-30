import 'package:flutter/material.dart';

import '../backend.dart';
import '../services/app_log.dart';
import '../services/extension_health.dart';
import '../services/extension_settings.dart';
import '../widgets/extension_settings_form.dart';

String _cleanError(Object error) {
  final text = error is Exception
      ? '$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')
      : '$error';
  return text;
}

String _capabilityLabel(String capability) {
  switch (capability) {
    case 'metadata_provider':
      return 'Metadata';
    case 'download_provider':
      return 'Downloads';
    case 'lyrics_provider':
      return 'Lyrics';
    default:
      return capability.replaceAll('_', ' ');
  }
}

String _trustLabel(ExtensionTrustTier trust) {
  switch (trust) {
    case ExtensionTrustTier.signed:
      return 'Signed';
    case ExtensionTrustTier.checksum:
      return 'Checksum';
    case ExtensionTrustTier.unverified:
      return 'Unverified';
  }
}

String _sourceLabel(String source) {
  switch (source) {
    case 'bundled':
      return 'Bundled';
    case 'registry':
      return 'Registry';
    default:
      return 'Local';
  }
}

Future<bool?> showUninstallExtensionDialog(
  BuildContext context,
  String displayName, {
  bool isBundled = false,
}) {
  var deleteData = false;
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: Text('Uninstall $displayName?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isBundled
                  ? 'This extension will be removed. You can reinstall it '
                      'anytime from the official extension registry.'
                  : 'The installed package will be removed and will not be '
                      'auto-installed again until you install it manually from '
                      'the registry.',
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: deleteData,
              onChanged: (value) =>
                  setDialogState(() => deleteData = value ?? false),
              title: const Text('Also delete extension data'),
              subtitle: const Text(
                'Removes saved settings, secrets and extension caches.',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, deleteData),
            child: const Text('Uninstall'),
          ),
        ],
      ),
    ),
  );
}

class ExtensionsScreen extends StatefulWidget {
  final BackendClient backend;
  final VoidCallback? onChanged;

  const ExtensionsScreen({super.key, required this.backend, this.onChanged});

  @override
  State<ExtensionsScreen> createState() => _ExtensionsScreenState();
}

class _ExtensionsScreenState extends State<ExtensionsScreen> {
  final TextEditingController _registryUrlController = TextEditingController();
  RegistryFetchResult? _registry;
  String? _registryError;
  bool _registryBusy = false;
  bool _installingPackage = false;
  String? _busyExtension;
  String? _busyEntryId;
  bool _retryingHealth = false;

  @override
  void initState() {
    super.initState();
    _registryUrlController.text = kDefaultExtensionRegistryUrl;
    widget.backend.revision.addListener(_onExtensionsChanged);
    _loadCachedRegistry();
  }

  @override
  void dispose() {
    widget.backend.revision.removeListener(_onExtensionsChanged);
    _registryUrlController.dispose();
    super.dispose();
  }

  void _onExtensionsChanged() {
    if (mounted) setState(() {});
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _syncSettings() async {
    try {
      await ExtensionSettings.instance.load(widget.backend);
    } catch (_) {
      // App-level derived settings are best-effort; extension state still
      // updates in the manager.
    }
    widget.onChanged?.call();
  }

  int _registrySeq = 0;

  Future<void> _loadCachedRegistry() async {
    final seq = ++_registrySeq;
    try {
      final cached = await widget.backend.loadCachedRegistry();
      if (!mounted || seq != _registrySeq) return;
      setState(() {
        if (cached != null) {
          _registry = cached;
          if (cached.url.isNotEmpty) {
            _registryUrlController.text = cached.url;
          }
        } else if (_registryUrlController.text.trim().isEmpty) {
          _registryUrlController.text = kDefaultExtensionRegistryUrl;
        }
      });
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'could not load cached registry',
        error,
        stack,
      );
      if (!mounted || seq != _registrySeq) return;
      setState(() => _registryError = _cleanError(error));
    }
  }

  Future<void> _refreshRegistry() async {
    final url = _registryUrlController.text.trim();
    if (url.isEmpty) {
      setState(() => _registryError = 'Enter a registry index URL first');
      return;
    }
    if (_registryBusy) return;
    final seq = ++_registrySeq;
    setState(() {
      _registryBusy = true;
      _registryError = null;
    });
    try {
      final result = await widget.backend.refreshRegistry(url);
      if (!mounted || seq != _registrySeq) return;
      setState(() {
        _registry = result;
        _registryUrlController.text = result.url;
        _registryError = null;
      });
      _toast('Registry refreshed (${result.entries.length} packages)');
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'registry refresh failed for $url',
        error,
        stack,
      );
      if (!mounted) return;
      setState(() => _registryError = _cleanError(error));
    } finally {
      if (mounted) setState(() => _registryBusy = false);
    }
  }

  Future<void> _installLocalPackage() async {
    if (_installingPackage) return;
    final request = await showDialog<_LocalInstallRequest>(
      context: context,
      builder: (_) => const _LocalInstallDialog(),
    );
    if (request == null || !mounted) return;
    setState(() => _installingPackage = true);
    try {
      final installed = await widget.backend.installPackage(
        request.path,
        expectedSha256: request.expectedSha256,
        signature: request.signature,
        publicKeys: request.publicKeys,
        minTrust: request.minTrust,
        source: 'local',
      );
      await _syncSettings();
      if (!mounted) return;
      setState(() {});
      _toast(
        installed == null
            ? 'Extension package installed'
            : 'Installed ${installed.displayName} v${installed.version}',
      );
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'local package install failed: ${request.path}',
        error,
        stack,
      );
      if (mounted) _toast('Install failed: ${_cleanError(error)}');
    } finally {
      if (mounted) setState(() => _installingPackage = false);
    }
  }

  Future<void> _installRegistryEntry(
    RegistryEntryInfo entry, {
    required bool isUpdate,
  }) async {
    if (_busyEntryId != null) return;
    final registryUrl = _registry?.url ?? _registryUrlController.text.trim();
    if (registryUrl.isEmpty) {
      _toast('Refresh a registry before installing packages');
      return;
    }
    final installed = widget.backend.extensionInfo(entry.id);
    final request = await showDialog<_RegistryInstallRequest>(
      context: context,
      builder: (_) => _RegistryInstallDialog(
        entry: entry,
        installedVersion: installed?.version,
        isUpdate: isUpdate,
      ),
    );
    if (request == null || !mounted) return;

    setState(() => _busyEntryId = entry.id);
    try {
      final result = await widget.backend.installFromRegistry(
        registryUrl: registryUrl,
        entry: entry,
        publicKeys: request.publicKeys,
        minTrust: request.minTrust,
      );
      await _syncSettings();
      if (!mounted) return;
      setState(() {});
      _toast(
        '${isUpdate ? 'Updated' : 'Installed'} '
        '${result?.displayName ?? entry.displayName} v${entry.version}',
      );
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'registry install failed for ${entry.id}',
        error,
        stack,
      );
      if (mounted) _toast('Install failed: ${_cleanError(error)}');
    } finally {
      if (mounted) setState(() => _busyEntryId = null);
    }
  }

  Future<void> _retryFailedExtensions() async {
    if (_retryingHealth) return;
    setState(() => _retryingHealth = true);
    try {
      await widget.backend.retryFailedExtensions();
      await _syncSettings();
      if (!mounted) return;
      setState(() {});
      _toast('Failed extensions retried');
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'retrying failed extensions failed',
        error,
        stack,
      );
      if (mounted) _toast('Retry failed: ${_cleanError(error)}');
    } finally {
      if (mounted) setState(() => _retryingHealth = false);
    }
  }

  void _resetProviderHealth() {
    widget.backend.resetProviderHealth();
    setState(() {});
    _toast('Provider circuit breakers reset');
  }

  Future<void> _toggleExtension(ExtensionInfo info, bool enabled) async {
    if (_busyExtension != null) return;
    setState(() => _busyExtension = info.name);
    try {
      await widget.backend.setExtensionEnabled(info.name, enabled);
      await _syncSettings();
      if (!mounted) return;
      setState(() {});
      _toast('${info.displayName} ${enabled ? 'enabled' : 'disabled'}');
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'could not ${enabled ? 'enable' : 'disable'} ${info.name}',
        error,
        stack,
      );
      if (!mounted) return;
      setState(() {});
      _toast(
        'Could not ${enabled ? 'enable' : 'disable'} '
        '${info.displayName}: ${_cleanError(error)}',
      );
    } finally {
      if (mounted) setState(() => _busyExtension = null);
    }
  }

  Future<void> _uninstallExtension(ExtensionInfo info) async {
    final deleteData = await showUninstallExtensionDialog(
      context,
      info.displayName,
      isBundled: info.isBundled,
    );
    if (deleteData == null || !mounted) return;
    if (_busyExtension != null) return;
    setState(() => _busyExtension = info.name);
    try {
      final removed = await widget.backend.uninstallExtension(
        info.name,
        deleteData: deleteData,
      );
      await _syncSettings();
      if (!mounted) return;
      setState(() {});
      _toast(
        removed
            ? '${info.displayName} uninstalled'
            : '${info.displayName} was already removed',
      );
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'could not uninstall ${info.name}',
        error,
        stack,
      );
      if (mounted) {
        _toast('Uninstall failed: ${_cleanError(error)}');
      }
    } finally {
      if (mounted) setState(() => _busyExtension = null);
    }
  }

  Future<void> _openExtension(ExtensionInfo info) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ExtensionDetailScreen(
          backend: widget.backend,
          extensionName: info.name,
          onChanged: widget.onChanged,
        ),
      ),
    );
    if (!mounted) return;
    try {
      await ExtensionSettings.instance.load(widget.backend);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  String _formatFetchedAt(String value) {
    final parsed = DateTime.tryParse(value.trim());
    if (parsed == null) return value.isEmpty ? 'unknown' : value;
    final local = parsed.toLocal();
    String two(int part) => part.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final extensions = widget.backend.extensions;
    final startupErrors = widget.backend.startupErrors;
    final loaded = extensions.where((info) => info.loaded).length;
    final registry = _registry;
    final updates = registry == null
        ? const <RegistryEntryInfo>[]
        : widget.backend.availableUpdates(registry.url);
    final updateIds = updates.map((entry) => entry.id).toSet();
    final health = widget.backend.healthReport;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Extensions'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: () {
              setState(() {});
              _loadCachedRegistry();
            },
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        children: [
          _ExtensionsSummary(
            installed: extensions.length,
            loaded: loaded,
            errors: startupErrors.length,
          ),
          const SizedBox(height: 12),
          _buildHealthCard(context, health),
          if (startupErrors.isNotEmpty) ...[
            const SizedBox(height: 12),
            _ErrorPanel(
              title: 'Extension startup errors',
              lines: startupErrors.entries
                  .map((entry) => '${entry.key}: ${entry.value}')
                  .toList(growable: false),
            ),
          ],
          const _SectionTitle(
            icon: Icons.extension_rounded,
            title: 'Installed extensions',
          ),
          if (extensions.isEmpty)
            _EmptyCard(
              text: startupErrors.isEmpty
                  ? 'No extensions are installed yet. Refresh the official '
                      'registry below to download and install extensions.'
                  : 'No installed extensions are available. Check the startup '
                      'errors above and reinstall a package.',
            )
          else
            for (final info in extensions) ...[
              _buildExtensionCard(context, info),
              const SizedBox(height: 10),
            ],
          const _SectionTitle(
            icon: Icons.cloud_download_outlined,
            title: 'Registry',
          ),
          _buildRegistryCard(context, registry, updateIds),
          const _SectionTitle(
            icon: Icons.inventory_2_outlined,
            title: 'Local package',
          ),
          Card(
            margin: EdgeInsets.zero,
            color: scheme.surfaceContainer,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Install a .ns3ext package from device storage. The archive '
                    'must contain only manifest.json and index.js and must pass '
                    'manifest/runtime compatibility checks before it can load.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    onPressed: _installingPackage ? null : _installLocalPackage,
                    icon: _installingPackage
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.add_rounded),
                    label: Text(
                      _installingPackage ? 'Installing…' : 'Install package',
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

  Widget _buildHealthCard(BuildContext context, ExtensionHealthReport health) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final issues = health.issueEntries;
    final hasFailure =
        health.failedCount > 0 || health.startupErrors.isNotEmpty;
    final hasCircuits = health.openCircuitCount > 0;
    final accent = health.hasIssues ? scheme.tertiary : scheme.primary;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: accent.withValues(alpha: 0.28),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                health.hasIssues
                    ? Icons.monitor_heart_outlined
                    : Icons.verified_rounded,
                size: 20,
                color: accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Extension health',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      health.summaryLabel,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (issues.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                health.entries.isEmpty
                    ? 'Install an extension to start health monitoring.'
                    : 'Enabled extensions are loaded and provider circuits are '
                        'closed.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            )
          else
            for (final entry in issues) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                decoration: BoxDecoration(
                  color: entry.status == ExtensionHealthStatus.failed
                      ? scheme.errorContainer
                      : scheme.tertiaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${entry.displayName} • ${entry.status.label}',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: entry.status == ExtensionHealthStatus.failed
                            ? scheme.onErrorContainer
                            : scheme.onTertiaryContainer,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        entry.statusDetail,
                        if (entry.unsupportedMethodCount > 0)
                          '${entry.unsupportedMethodCount} unsupported calls cached',
                      ].join(' • '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: entry.status == ExtensionHealthStatus.failed
                            ? scheme.onErrorContainer
                            : scheme.onTertiaryContainer,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          if (hasFailure || hasCircuits) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (hasFailure)
                  FilledButton.tonalIcon(
                    onPressed: _retryingHealth ? null : _retryFailedExtensions,
                    icon: _retryingHealth
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.restart_alt_rounded, size: 18),
                    label: Text(
                      _retryingHealth ? 'Retrying…' : 'Retry failed',
                    ),
                  ),
                if (hasCircuits)
                  OutlinedButton.icon(
                    onPressed: _resetProviderHealth,
                    icon: const Icon(Icons.electric_bolt_rounded, size: 18),
                    label: const Text('Reset circuits'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildExtensionCard(BuildContext context, ExtensionInfo info) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final startupError = widget.backend.startupErrors[info.name];
    final loadError = info.loadErrorText;
    final busy = _busyExtension == info.name;
    final statusLabel = !info.enabled
        ? 'Disabled'
        : info.loaded
            ? 'Active'
            : loadError != null || startupError != null
                ? 'Failed to load'
                : 'Not loaded';
    final statusColor = !info.enabled
        ? scheme.outline
        : info.loaded
            ? scheme.primary
            : scheme.error;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: info.loaded && info.enabled
                        ? scheme.primaryContainer
                        : scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    info.loaded && info.enabled
                        ? Icons.extension_rounded
                        : Icons.extension_off_rounded,
                    color: info.loaded && info.enabled
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        info.displayName,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${info.name} • v${info.version.isEmpty ? '?' : info.version}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.only(top: 10, right: 6),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else
                  Switch(
                    value: info.enabled,
                    onChanged: (value) => _toggleExtension(info, value),
                  ),
              ],
            ),
            if (info.description.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                info.description.trim(),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _MetaTag(
                  label: _sourceLabel(info.source),
                  icon: info.isBundled
                      ? Icons.inventory_2_outlined
                      : info.source == 'registry'
                          ? Icons.cloud_done_outlined
                          : Icons.folder_outlined,
                ),
                _MetaTag(
                  label: _trustLabel(info.trust),
                  icon: info.trust == ExtensionTrustTier.signed
                      ? Icons.verified_user_outlined
                      : info.trust == ExtensionTrustTier.checksum
                          ? Icons.fingerprint_rounded
                          : Icons.help_outline_rounded,
                ),
                for (final capability in info.providerTypes)
                  _MetaTag(label: _capabilityLabel(capability)),
                _MetaTag(label: statusLabel, color: statusColor),
              ],
            ),
            if (loadError != null || startupError != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  loadError ?? startupError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 4),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 4,
              children: [
                TextButton.icon(
                  onPressed: busy ? null : () => _openExtension(info),
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: const Text('Settings'),
                ),
                TextButton.icon(
                  onPressed: busy ? null : () => _uninstallExtension(info),
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.error,
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Uninstall'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRegistryCard(
    BuildContext context,
    RegistryFetchResult? registry,
    Set<String> updateIds,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = registry?.entries ?? const <RegistryEntryInfo>[];

    return Card(
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainer,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _registryUrlController,
              enabled: !_registryBusy,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _refreshRegistry(),
              decoration: InputDecoration(
                labelText: 'Registry index URL',
                hintText: kDefaultExtensionRegistryUrl,
                prefixIcon: const Icon(Icons.link_rounded),
                suffixIcon: _registryUrlController.text.trim() ==
                        kDefaultExtensionRegistryUrl
                    ? null
                    : IconButton(
                        tooltip: 'Use official registry',
                        icon: const Icon(Icons.restore_rounded),
                        onPressed: () {
                          _registryUrlController.text =
                              kDefaultExtensionRegistryUrl;
                          setState(() {});
                        },
                      ),
                helperText: 'HTTPS only (plain HTTP is allowed for localhost)',
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    registry == null
                        ? 'No registry index cached yet.'
                        : '${entries.length} packages • updated '
                            '${_formatFetchedAt(registry.fetchedAt)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _registryBusy ? null : _refreshRegistry,
                  icon: _registryBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_rounded, size: 18),
                  label: Text(_registryBusy ? 'Refreshing…' : 'Refresh'),
                ),
              ],
            ),
            if (_registryError != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _registryError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            if (registry != null) ...[
              if (registry.url.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  registry.url,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              if (updateIds.isNotEmpty) ...[
                const SizedBox(height: 8),
                _MetaTag(
                  label:
                      '${updateIds.length} update${updateIds.length == 1 ? '' : 's'} available',
                  icon: Icons.system_update_alt_rounded,
                  color: scheme.primary,
                ),
              ],
              const SizedBox(height: 10),
              if (entries.isEmpty)
                Text(
                  'This registry does not list any extensions.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                for (var i = 0; i < entries.length; i++) ...[
                  if (i > 0) Divider(height: 20, color: scheme.outlineVariant),
                  _buildRegistryEntry(
                    context,
                    entries[i],
                    updateIds.contains(entries[i].id),
                  ),
                ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRegistryEntry(
    BuildContext context,
    RegistryEntryInfo entry,
    bool isUpdate,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final installed = widget.backend.extensionInfo(entry.id);
    final busy = _busyEntryId == entry.id;
    final signed =
        entry.signature != null && entry.signature!.trim().isNotEmpty;
    final actionLabel = installed == null
        ? 'Install'
        : isUpdate
            ? 'Update'
            : 'Installed';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.displayName,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${entry.id} • v${entry.version}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (busy)
              const Padding(
                padding: EdgeInsets.all(8),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else if (installed == null || isUpdate)
              FilledButton.tonal(
                onPressed: () =>
                    _installRegistryEntry(entry, isUpdate: isUpdate),
                child: Text(actionLabel),
              )
            else
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_circle_rounded,
                    size: 18,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'v${installed.version}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
          ],
        ),
        if (entry.description.trim().isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            entry.description.trim(),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.35,
            ),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _MetaTag(
              label: signed ? 'Signed' : 'Checksum',
              icon: signed
                  ? Icons.verified_user_outlined
                  : Icons.fingerprint_rounded,
            ),
            if (installed != null)
              _MetaTag(label: 'Installed v${installed.version}'),
          ],
        ),
      ],
    );
  }
}

class ExtensionDetailScreen extends StatefulWidget {
  final BackendClient backend;
  final String extensionName;
  final VoidCallback? onChanged;

  const ExtensionDetailScreen({
    super.key,
    required this.backend,
    required this.extensionName,
    this.onChanged,
  });

  @override
  State<ExtensionDetailScreen> createState() => _ExtensionDetailScreenState();
}

class _ExtensionDetailScreenState extends State<ExtensionDetailScreen> {
  bool _busy = false;

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _syncSettings() async {
    try {
      await ExtensionSettings.instance.load(widget.backend);
    } catch (_) {}
    widget.onChanged?.call();
  }

  Future<void> _toggle(ExtensionInfo info, bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.backend.setExtensionEnabled(info.name, enabled);
      await _syncSettings();
      if (!mounted) return;
      setState(() {});
      _toast('${info.displayName} ${enabled ? 'enabled' : 'disabled'}');
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'could not ${enabled ? 'enable' : 'disable'} ${info.name}',
        error,
        stack,
      );
      if (mounted) {
        _toast(
          'Could not ${enabled ? 'enable' : 'disable'} '
          '${info.displayName}: ${_cleanError(error)}',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uninstall(ExtensionInfo info) async {
    final deleteData = await showUninstallExtensionDialog(
      context,
      info.displayName,
      isBundled: info.isBundled,
    );
    if (deleteData == null || !mounted || _busy) return;
    setState(() => _busy = true);
    var closed = false;
    try {
      await widget.backend.uninstallExtension(
        info.name,
        deleteData: deleteData,
      );
      await _syncSettings();
      if (!mounted) return;
      _toast('${info.displayName} uninstalled');
      closed = true;
      Navigator.of(context).pop(true);
    } catch (error, stack) {
      AppLog.instance.error(
        'extensions',
        'could not uninstall ${info.name}',
        error,
        stack,
      );
      if (mounted) _toast('Uninstall failed: ${_cleanError(error)}');
    } finally {
      if (mounted && !closed) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final info = widget.backend.extensionInfo(widget.extensionName);
    if (info == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Extension')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Extension `${widget.extensionName}` is no longer installed.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    final startupError = widget.backend.startupErrors[info.name];
    final loadError = info.loadErrorText;
    final error = loadError ?? startupError;

    return Scaffold(
      appBar: AppBar(
        title: Text(info.displayName),
        actions: [
          if (_busy)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              tooltip: 'Uninstall',
              onPressed: () => _uninstall(info),
              icon: Icon(Icons.delete_outline_rounded, color: scheme.error),
            ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          MediaQuery.paddingOf(context).bottom + 28,
        ),
        children: [
          Card(
            margin: EdgeInsets.zero,
            color: scheme.surfaceContainer,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              info.displayName,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${info.name} • v${info.version.isEmpty ? '?' : info.version}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: info.enabled,
                        onChanged:
                            _busy ? null : (value) => _toggle(info, value),
                      ),
                    ],
                  ),
                  if (info.description.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      info.description.trim(),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.35,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _MetaTag(
                        label: _sourceLabel(info.source),
                        icon: info.isBundled
                            ? Icons.inventory_2_outlined
                            : info.source == 'registry'
                                ? Icons.cloud_done_outlined
                                : Icons.folder_outlined,
                      ),
                      _MetaTag(
                        label: _trustLabel(info.trust),
                        icon: info.trust == ExtensionTrustTier.signed
                            ? Icons.verified_user_outlined
                            : info.trust == ExtensionTrustTier.checksum
                                ? Icons.fingerprint_rounded
                                : Icons.help_outline_rounded,
                      ),
                      for (final capability in info.providerTypes)
                        _MetaTag(label: _capabilityLabel(capability)),
                      _MetaTag(
                        label: !info.enabled
                            ? 'Disabled'
                            : info.loaded
                                ? 'Active'
                                : 'Not loaded',
                        color: !info.enabled
                            ? scheme.outline
                            : info.loaded
                                ? scheme.primary
                                : scheme.error,
                      ),
                    ],
                  ),
                  if (!info.enabled) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Settings remain editable while disabled. Enable the '
                      'extension to start its worker isolate and route provider '
                      'calls to it.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        error,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  _DetailRow(
                      label: 'Author',
                      value: '${info.manifest['author'] ?? '—'}'),
                  _DetailRow(
                    label: 'Package ID',
                    value: info.manifest['name'] == null
                        ? info.name
                        : '${info.manifest['name']}',
                  ),
                  if (info.packageFile != null && info.packageFile!.isNotEmpty)
                    _DetailRow(label: 'Package file', value: info.packageFile!),
                  if (info.registryUrl != null && info.registryUrl!.isNotEmpty)
                    _DetailRow(label: 'Registry', value: info.registryUrl!),
                ],
              ),
            ),
          ),
          const _SectionTitle(
            icon: Icons.tune_rounded,
            title: 'Extension settings',
          ),
          Card(
            margin: EdgeInsets.zero,
            color: scheme.surfaceContainer,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: ExtensionSettingsForm(
                backend: widget.backend,
                extension: info,
                onChanged: () {
                  if (mounted) setState(() {});
                  widget.onChanged?.call();
                },
              ),
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _uninstall(info),
            style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('Uninstall extension'),
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;

  const _DetailRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaTag extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color? color;

  const _MetaTag({required this.label, this.icon, this.color});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = color ?? scheme.onSurfaceVariant;
    final tagIcon = icon;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (tagIcon != null) ...[
            Icon(tagIcon, size: 13, color: foreground),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _ExtensionsSummary extends StatelessWidget {
  final int installed;
  final int loaded;
  final int errors;

  const _ExtensionsSummary({
    required this.installed,
    required this.loaded,
    required this.errors,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        children: [
          Icon(Icons.extension_rounded, color: scheme.onPrimaryContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '$installed installed • $loaded active'
              '${errors > 0 ? ' • $errors startup errors' : ''}',
              style: theme.textTheme.titleSmall?.copyWith(
                color: scheme.onPrimaryContainer,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorPanel extends StatelessWidget {
  final String title;
  final List<String> lines;

  const _ErrorPanel({required this.title, required this.lines});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline_rounded, color: scheme.onErrorContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: scheme.onErrorContainer,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                line,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  final String text;

  const _EmptyCard({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.surfaceContainer,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Text(
          text,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.4,
          ),
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final IconData icon;
  final String title;

  const _SectionTitle({required this.icon, required this.title});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10, left: 2),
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

class _LocalInstallRequest {
  final String path;
  final String? expectedSha256;
  final String? signature;
  final List<String> publicKeys;
  final String minTrust;

  const _LocalInstallRequest({
    required this.path,
    required this.expectedSha256,
    required this.signature,
    required this.publicKeys,
    required this.minTrust,
  });
}

class _LocalInstallDialog extends StatefulWidget {
  const _LocalInstallDialog();

  @override
  State<_LocalInstallDialog> createState() => _LocalInstallDialogState();
}

class _LocalInstallDialogState extends State<_LocalInstallDialog> {
  final TextEditingController _pathController = TextEditingController();
  final TextEditingController _shaController = TextEditingController();
  final TextEditingController _signatureController = TextEditingController();
  final TextEditingController _keysController = TextEditingController();
  String _minTrust = 'unverified';
  String? _error;

  @override
  void dispose() {
    _pathController.dispose();
    _shaController.dispose();
    _signatureController.dispose();
    _keysController.dispose();
    super.dispose();
  }

  void _submit() {
    final path = _pathController.text.trim();
    if (path.isEmpty) {
      setState(() => _error = 'Package path is required');
      return;
    }
    final sha = _shaController.text.trim();
    final signature = _signatureController.text.trim();
    final keys = _keysController.text
        .split(RegExp(r'[\n,]'))
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    if (_minTrust == 'checksum' && sha.isEmpty) {
      setState(
          () => _error = 'Enter the expected SHA-256 to verify checksum trust');
      return;
    }
    if (_minTrust == 'signed' && (signature.isEmpty || keys.isEmpty)) {
      setState(
        () => _error =
            'Signed trust requires both a signature and a trusted public key',
      );
      return;
    }
    Navigator.of(context).pop(
      _LocalInstallRequest(
        path: path,
        expectedSha256: sha.isEmpty ? null : sha,
        signature: signature.isEmpty ? null : signature,
        publicKeys: keys,
        minTrust: _minTrust,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      title: const Text('Install package'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _pathController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Package path (.ns3ext) *',
                hintText: '/storage/emulated/0/Download/example.ns3ext',
                prefixIcon: Icon(Icons.folder_open_rounded),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _shaController,
              decoration: const InputDecoration(
                labelText: 'Expected SHA-256 (optional)',
                prefixIcon: Icon(Icons.fingerprint_rounded),
                helperText: '64 hex characters; required for checksum trust',
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Minimum trust tier',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(14),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: _minTrust,
                  items: const [
                    DropdownMenuItem(
                      value: 'unverified',
                      child: Text('Unverified (local development)'),
                    ),
                    DropdownMenuItem(
                      value: 'checksum',
                      child: Text('Checksum (SHA-256 must match)'),
                    ),
                    DropdownMenuItem(
                      value: 'signed',
                      child: Text('Signed (Ed25519 key required)'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _minTrust = value);
                  },
                ),
              ),
            ),
            const SizedBox(height: 8),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                title: const Text(
                  'Advanced signature details',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                children: [
                  TextField(
                    controller: _signatureController,
                    decoration: const InputDecoration(
                      labelText: 'Ed25519 signature (base64, optional)',
                      prefixIcon: Icon(Icons.verified_user_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _keysController,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: 'Trusted public keys (one per line)',
                      hintText: 'ed25519:... or base64 (32 bytes)',
                      prefixIcon: Icon(Icons.vpn_key_outlined),
                    ),
                  ),
                ],
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Install')),
      ],
    );
  }
}

class _RegistryInstallRequest {
  final List<String> publicKeys;
  final String minTrust;

  const _RegistryInstallRequest({
    required this.publicKeys,
    required this.minTrust,
  });
}

class _RegistryInstallDialog extends StatefulWidget {
  final RegistryEntryInfo entry;
  final String? installedVersion;
  final bool isUpdate;

  const _RegistryInstallDialog({
    required this.entry,
    required this.installedVersion,
    required this.isUpdate,
  });

  @override
  State<_RegistryInstallDialog> createState() => _RegistryInstallDialogState();
}

class _RegistryInstallDialogState extends State<_RegistryInstallDialog> {
  final TextEditingController _keysController = TextEditingController();
  String? _error;

  bool get _isSigned {
    final signature = widget.entry.signature;
    return signature != null && signature.trim().isNotEmpty;
  }

  @override
  void dispose() {
    _keysController.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_isSigned) {
      Navigator.of(context).pop(
        const _RegistryInstallRequest(
          publicKeys: [],
          minTrust: 'checksum',
        ),
      );
      return;
    }
    final keys = _keysController.text
        .split(RegExp(r'[\n,]'))
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    if (keys.isEmpty) {
      setState(
        () => _error =
            'Add at least one trusted public key to verify the signature',
      );
      return;
    }
    Navigator.of(context).pop(
      _RegistryInstallRequest(publicKeys: keys, minTrust: 'signed'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entry = widget.entry;
    final buttonLabel = widget.isUpdate ? 'Update' : 'Install';
    return AlertDialog(
      title: Text('$buttonLabel ${entry.displayName}?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${entry.id} • v${entry.version}'
              '${widget.installedVersion != null ? ' (installed: v${widget.installedVersion})' : ''}',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Downloads are HTTPS-only and the package SHA-256 checksum is '
              'verified before installation.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'SHA-256: ${entry.sha256}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontFamily: 'monospace',
              ),
            ),
            if (_isSigned) ...[
              const SizedBox(height: 12),
              Text(
                'This entry is signed. Paste one or more trusted Ed25519 public '
                'keys (base64, optionally prefixed with ed25519:). The signature '
                'must verify against the canonical package metadata.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _keysController,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Trusted public keys *',
                  hintText: 'ed25519:...\n...',
                  prefixIcon: Icon(Icons.vpn_key_outlined),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: Text(buttonLabel)),
      ],
    );
  }
}
