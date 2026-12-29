import 'extension_manager.dart';
import 'provider_router.dart';

enum ExtensionHealthStatus { healthy, degraded, disabled, failed }

extension ExtensionHealthStatusLabel on ExtensionHealthStatus {
  String get label {
    switch (this) {
      case ExtensionHealthStatus.healthy:
        return 'Healthy';
      case ExtensionHealthStatus.degraded:
        return 'Degraded';
      case ExtensionHealthStatus.disabled:
        return 'Disabled';
      case ExtensionHealthStatus.failed:
        return 'Failed';
    }
  }
}

class ExtensionHealthEntry {
  final String name;
  final String displayName;
  final String version;
  final bool enabled;
  final bool loaded;
  final ExtensionHealthStatus status;
  final String trust;
  final String source;
  final List<String> providerTypes;
  final String? loadError;
  final String? startupError;
  final List<String> openCapabilities;
  final int unsupportedMethodCount;
  final Duration longestCircuitRemaining;

  const ExtensionHealthEntry({
    required this.name,
    required this.displayName,
    this.version = '',
    this.enabled = false,
    this.loaded = false,
    required this.status,
    this.trust = 'unverified',
    this.source = 'local',
    this.providerTypes = const [],
    this.loadError,
    this.startupError,
    this.openCapabilities = const [],
    this.unsupportedMethodCount = 0,
    this.longestCircuitRemaining = Duration.zero,
  });

  String get errorText {
    final error = loadError ?? startupError;
    if (error == null || error.trim().isEmpty) return '';
    return error.trim();
  }

  bool get hasIssues =>
      status == ExtensionHealthStatus.failed ||
      status == ExtensionHealthStatus.degraded;

  String get statusDetail {
    switch (status) {
      case ExtensionHealthStatus.healthy:
        return 'Loaded and responding';
      case ExtensionHealthStatus.degraded:
        final capabilities = openCapabilities.isEmpty
            ? 'provider errors'
            : openCapabilities.map(_capabilityLabel).join(', ');
        final seconds = (longestCircuitRemaining.inMilliseconds / 1000).ceil();
        return 'Circuit open for $capabilities'
            '${seconds > 0 ? ' • retry in ${seconds}s' : ''}';
      case ExtensionHealthStatus.disabled:
        return 'Disabled';
      case ExtensionHealthStatus.failed:
        return errorText.isEmpty ? 'Failed to load' : errorText;
    }
  }
}

class ExtensionHealthReport {
  final List<ExtensionHealthEntry> entries;
  final Map<String, String> startupErrors;
  final int generatedAtMs;

  const ExtensionHealthReport({
    this.entries = const [],
    this.startupErrors = const {},
    this.generatedAtMs = 0,
  });

  int countOf(ExtensionHealthStatus status) =>
      entries.where((entry) => entry.status == status).length;

  int get healthyCount => countOf(ExtensionHealthStatus.healthy);
  int get degradedCount => countOf(ExtensionHealthStatus.degraded);
  int get failedCount => countOf(ExtensionHealthStatus.failed);
  int get disabledCount => countOf(ExtensionHealthStatus.disabled);
  int get openCircuitCount => entries.fold<int>(
        0,
        (sum, entry) => sum + entry.openCapabilities.length,
      );

  bool get hasIssues => degradedCount > 0 || failedCount > 0;

  List<ExtensionHealthEntry> get issueEntries =>
      entries.where((entry) => entry.hasIssues).toList(growable: false);

  String get summaryLabel {
    if (entries.isEmpty) return 'No extensions installed';
    final parts = <String>[
      if (healthyCount > 0) '$healthyCount healthy',
      if (degradedCount > 0) '$degradedCount degraded',
      if (failedCount > 0) '$failedCount failed',
      if (disabledCount > 0) '$disabledCount disabled',
    ];
    return parts.join(' • ');
  }
}

String _capabilityLabel(String capability) {
  switch (capability) {
    case 'metadata_provider':
      return 'metadata';
    case 'download_provider':
      return 'downloads';
    case 'lyrics_provider':
      return 'lyrics';
    default:
      return capability.replaceAll('_provider', '').replaceAll('_', ' ');
  }
}

ExtensionHealthReport buildExtensionHealthReport({
  required List<ExtensionInfo> extensions,
  Map<String, String> startupErrors = const {},
  List<ProviderCircuitInfo> openCircuits = const [],
  Map<String, int> unsupportedMethodCounts = const {},
  int? generatedAtMs,
}) {
  final entries = <ExtensionHealthEntry>[];
  final seenNames = <String>{};
  for (final info in extensions) {
    seenNames.add(info.name);
    final circuits =
        openCircuits.where((circuit) => circuit.provider == info.name).toList();
    final startupError = startupErrors[info.name];
    final loadError = info.loadErrorText;
    final enabled = info.enabled;
    final loaded = info.loaded;
    ExtensionHealthStatus status;
    if (!enabled) {
      status = ExtensionHealthStatus.disabled;
    } else if (!loaded || loadError != null || startupError != null) {
      status = ExtensionHealthStatus.failed;
    } else if (circuits.isNotEmpty) {
      status = ExtensionHealthStatus.degraded;
    } else {
      status = ExtensionHealthStatus.healthy;
    }
    var longest = Duration.zero;
    for (final circuit in circuits) {
      if (circuit.remaining > longest) longest = circuit.remaining;
    }
    entries.add(
      ExtensionHealthEntry(
        name: info.name,
        displayName: info.displayName,
        version: info.version,
        enabled: enabled,
        loaded: loaded,
        status: status,
        trust: info.trust.name,
        source: info.source,
        providerTypes: info.providerTypes,
        loadError: loadError,
        startupError: startupError,
        openCapabilities: circuits
            .map((circuit) => circuit.capability)
            .toList(growable: false),
        unsupportedMethodCount: unsupportedMethodCounts[info.name] ?? 0,
        longestCircuitRemaining: longest,
      ),
    );
  }
  for (final entry in startupErrors.entries) {
    if (seenNames.contains(entry.key)) continue;
    entries.add(
      ExtensionHealthEntry(
        name: entry.key,
        displayName: entry.key,
        enabled: false,
        loaded: false,
        status: ExtensionHealthStatus.failed,
        startupError: entry.value,
      ),
    );
  }
  entries.sort((a, b) => a.name.compareTo(b.name));
  return ExtensionHealthReport(
    entries: List.unmodifiable(entries),
    startupErrors: Map.unmodifiable(startupErrors),
    generatedAtMs: generatedAtMs ?? DateTime.now().millisecondsSinceEpoch,
  );
}
