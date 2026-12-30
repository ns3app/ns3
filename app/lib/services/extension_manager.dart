import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'extension_log.dart';
import 'extension_session.dart';
import 'provider_router.dart';

/// Official remote extension registry for ns3.
const String kDefaultExtensionRegistryUrl =
    'https://raw.githubusercontent.com/ns3app/ns3-extensions/main/registry.json';

typedef _StatelessNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _StatelessDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

/// One bundled `.ns3ext` package copied out of Flutter assets at boot.
class BundledExtension {
  final String name;
  final String path;

  const BundledExtension({required this.name, required this.path});
}

enum ExtensionTrustTier { unverified, checksum, signed }

ExtensionTrustTier trustTierFromWire(Object? value) {
  switch ('${value ?? ''}'.toLowerCase()) {
    case 'signed':
      return ExtensionTrustTier.signed;
    case 'checksum':
    case 'checksum-only':
      return ExtensionTrustTier.checksum;
    default:
      return ExtensionTrustTier.unverified;
  }
}

/// Read-only view of one installed extension plus its live runtime state.
class ExtensionInfo {
  final Map<String, dynamic> record;
  final ExtensionSession? session;
  final String? loadError;

  const ExtensionInfo({
    required this.record,
    this.session,
    this.loadError,
  });

  String get name => '${record['name'] ?? ''}';
  String get displayName {
    final value = '${record['displayName'] ?? ''}';
    return value.isEmpty ? name : value;
  }

  String get version => '${record['version'] ?? ''}';
  String get description => '${record['description'] ?? ''}';
  bool get enabled => record['enabled'] == true;
  bool get loaded => session != null;
  bool get isBundled => source == 'bundled';
  String get source => '${record['source'] ?? 'local'}';
  String? get registryUrl => record['registryUrl'] as String?;
  String? get packageFile => record['packageFile'] as String?;
  String? get loadErrorText =>
      loadError == null || loadError!.isEmpty ? null : loadError;
  ExtensionTrustTier get trust => trustTierFromWire(record['trust']);

  Map<String, dynamic> get manifest {
    final value = record['manifest'];
    if (value is Map) return Map<String, dynamic>.from(value);
    return const {};
  }

  List<Map<String, dynamic>> get settingDefs {
    final value = manifest['settings'];
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList(growable: false);
  }

  Map<String, dynamic>? settingDef(String key) {
    for (final def in settingDefs) {
      if (def['key'] == key) return def;
    }
    return null;
  }

  List<String> get providerTypes {
    final value = manifest['type'];
    if (value is List) {
      return value.map((entry) => '$entry').toList(growable: false);
    }
    if (value is String && value.isNotEmpty) return [value];
    return const [];
  }

  bool implements(String capability) {
    final normalized = _normalizeCapability(capability);
    return providerTypes.contains(normalized);
  }

  bool get isMetadataProvider => providerTypes.contains('metadata_provider');
  bool get isDownloadProvider => providerTypes.contains('download_provider');
  bool get isLyricsProvider => providerTypes.contains('lyrics_provider');

  bool get skipMetadataEnrichment =>
      manifest['skipMetadataEnrichment'] == true ||
      manifest['skip_metadata_enrichment'] == true;

  bool get skipBuiltInFallback =>
      manifest['skipBuiltInFallback'] == true ||
      manifest['skip_builtin_fallback'] == true;

  Map<String, dynamic> get searchBehavior {
    final value = manifest['searchBehavior'] ?? manifest['search_behavior'];
    return value is Map ? Map<String, dynamic>.from(value) : const {};
  }

  bool get searchBehaviorEnabled => searchBehavior['enabled'] != false;

  bool get isPrimarySearch => searchBehavior['primary'] == true;

  String get searchPlaceholder {
    final value = searchBehavior['placeholder'];
    return value is String ? value : '';
  }

  Map<String, dynamic> get urlHandler {
    final value = manifest['urlHandler'] ?? manifest['url_handler'];
    return value is Map ? Map<String, dynamic>.from(value) : const {};
  }

  bool get urlHandlerEnabled => urlHandler['enabled'] == true;

  List<String> get urlHandlerPatterns {
    final value = urlHandler['patterns'];
    if (value is! List) return const [];
    return value
        .map((entry) => '$entry'.trim())
        .where((entry) => entry.isNotEmpty)
        .toList(growable: false);
  }

  List<Map<String, dynamic>> get qualityOptions {
    final value = manifest['qualityOptions'] ?? manifest['quality_options'];
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList(growable: false);
  }
}

class RegistryEntryInfo {
  final Map<String, dynamic> raw;

  const RegistryEntryInfo(this.raw);

  factory RegistryEntryInfo.fromJson(Map<String, dynamic> json) =>
      RegistryEntryInfo(Map<String, dynamic>.from(json));

  Map<String, dynamic> toJson() => Map<String, dynamic>.from(raw);
  String get id => '${raw['id'] ?? raw['name'] ?? ''}';
  String get displayName {
    final value = '${raw['displayName'] ?? ''}';
    return value.isEmpty ? id : value;
  }

  String get description => '${raw['description'] ?? ''}';
  String get version => '${raw['version'] ?? ''}';
  String get url => '${raw['url'] ?? ''}';
  String get sha256 => '${raw['sha256'] ?? ''}';
  String? get signature => raw['signature'] as String?;
  String? get minAppVersion => raw['minAppVersion'] as String?;
}

class RegistryFetchResult {
  final String url;
  final String fetchedAt;
  final List<RegistryEntryInfo> entries;
  final Map<String, dynamic> raw;

  const RegistryFetchResult({
    required this.url,
    required this.fetchedAt,
    required this.entries,
    required this.raw,
  });

  factory RegistryFetchResult.fromCacheJson(Map<String, dynamic> json) {
    final indexValue = json['index'];
    final index =
        indexValue is Map ? Map<String, dynamic>.from(indexValue) : json;
    final entriesValue = index['extensions'];
    final entries = entriesValue is List
        ? entriesValue
            .whereType<Map>()
            .map(
              (entry) =>
                  RegistryEntryInfo.fromJson(Map<String, dynamic>.from(entry)),
            )
            .toList(growable: false)
        : const <RegistryEntryInfo>[];
    return RegistryFetchResult(
      url: '${json['url'] ?? ''}',
      fetchedAt: '${json['fetchedAt'] ?? ''}',
      entries: entries,
      raw: Map<String, dynamic>.from(json),
    );
  }

  RegistryEntryInfo? find(String id) {
    for (final entry in entries) {
      if (entry.id == id) return entry;
    }
    return null;
  }
}

/// Outcome of planning a sync between installed extensions and a registry index.
class RegistrySyncPlan {
  final List<RegistryEntryInfo> toInstall;
  final List<RegistryEntryInfo> toUpdate;

  const RegistrySyncPlan({
    required this.toInstall,
    required this.toUpdate,
  });

  bool get isEmpty => toInstall.isEmpty && toUpdate.isEmpty;
}

/// Summary returned after syncing installed extensions with a remote registry.
class RegistrySyncSummary {
  final String url;
  final RegistryFetchResult? registry;
  final List<String> installed;
  final List<String> updated;
  final List<String> skippedDismissed;
  final Map<String, String> errors;
  final String? registryError;

  const RegistrySyncSummary({
    required this.url,
    this.registry,
    this.installed = const [],
    this.updated = const [],
    this.skippedDismissed = const [],
    this.errors = const {},
    this.registryError,
  });

  bool get changed => installed.isNotEmpty || updated.isNotEmpty;
}

/// Compares two semver strings (`< 0`, `0`, `> 0`), ignoring leading `v` and
/// build metadata (`+...`).
int compareExtensionVersions(String left, String right) {
  ({List<int> core, List<String> pre}) parse(String text) {
    final noBuild =
        text.trim().replaceFirst(RegExp(r'^v'), '').split('+').first;
    final dash = noBuild.indexOf('-');
    final coreStr = dash >= 0 ? noBuild.substring(0, dash) : noBuild;
    final preStr = dash >= 0 ? noBuild.substring(dash + 1) : '';
    final numbers =
        coreStr.split('.').map((part) => int.tryParse(part) ?? 0).toList();
    while (numbers.length < 3) {
      numbers.add(0);
    }
    final pre = preStr.isEmpty
        ? const <String>[]
        : preStr.split('.').where((p) => p.isNotEmpty).toList();
    return (core: numbers, pre: pre);
  }

  final a = parse(left);
  final b = parse(right);
  final maxCore = a.core.length > b.core.length ? a.core.length : b.core.length;
  for (var i = 0; i < maxCore; i++) {
    final av = i < a.core.length ? a.core[i] : 0;
    final bv = i < b.core.length ? b.core[i] : 0;
    if (av != bv) return av < bv ? -1 : 1;
  }
  if (a.pre.isEmpty && b.pre.isEmpty) return 0;
  if (a.pre.isEmpty) return 1;
  if (b.pre.isEmpty) return -1;
  final minPre = a.pre.length < b.pre.length ? a.pre.length : b.pre.length;
  for (var i = 0; i < minPre; i++) {
    final ap = a.pre[i];
    final bp = b.pre[i];
    if (ap == bp) continue;
    final an = int.tryParse(ap);
    final bn = int.tryParse(bp);
    if (an != null && bn != null) return an < bn ? -1 : 1;
    if (an != null) return -1;
    if (bn != null) return 1;
    return ap.compareTo(bp);
  }
  if (a.pre.length == b.pre.length) return 0;
  return a.pre.length < b.pre.length ? -1 : 1;
}

/// Computes which registry entries should be installed or updated.
///
/// IDs in [dismissedIds] (explicitly uninstalled by the user) are skipped for
/// automatic installation until the user installs them manually again.
RegistrySyncPlan planRegistrySync({
  required List<RegistryEntryInfo> entries,
  required Map<String, String> installedVersions,
  required Set<String> dismissedIds,
  bool autoInstallMissing = true,
}) {
  final toInstall = <RegistryEntryInfo>[];
  final toUpdate = <RegistryEntryInfo>[];
  for (final entry in entries) {
    final installedVersion = installedVersions[entry.id];
    if (installedVersion == null) {
      if (autoInstallMissing && !dismissedIds.contains(entry.id)) {
        toInstall.add(entry);
      }
    } else if (compareExtensionVersions(entry.version, installedVersion) > 0) {
      toUpdate.add(entry);
    }
  }
  return RegistrySyncPlan(toInstall: toInstall, toUpdate: toUpdate);
}

String _normalizeCapability(String capability) {
  switch (capability) {
    case 'metadata':
      return 'metadata_provider';
    case 'download':
      return 'download_provider';
    case 'lyrics':
      return 'lyrics_provider';
    default:
      return capability;
  }
}

String _cleanError(Object error) {
  final text = error is Exception
      ? '$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')
      : '$error';
  return text;
}

/// Owns all installed extensions, their isolates, settings and registries.
///
/// Packaging/trust/settings validation happens in the Rust FFI helpers; this
/// class orchestrates one `ExtensionSession` isolate per enabled extension and
/// keeps one failing extension from taking down the others.
class ExtensionManager {
  final String basePath;
  final String libraryPath;
  final ExtensionLogger log;

  ExtensionManager({
    required this.basePath,
    this.libraryPath = 'libns3_core.so',
    this.log = noopExtensionLogger,
  });

  String get extensionsDir => '$basePath/extensions';
  String get dataRoot => '$basePath/extension-data';

  final Map<String, ExtensionSession> _sessions = {};
  final Map<String, String> _sessionKeys = {};
  final Map<String, String> _loadErrors = {};
  final Map<String, String> _failedKeys = {};
  final Map<String, String> _startupErrors = {};
  final Map<String, RegistryFetchResult> _registries = {};
  final Map<String, String> _registryErrors = {};
  final Set<String> _dismissedIds = {};
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  List<Map<String, dynamic>> _installedRecords = const [];
  List<ExtensionInfo> _extensions = const [];
  String? _legacyPrimary;
  DynamicLibrary? _library;
  _FreeDart? _free;
  final Map<String, _StatelessDart> _statelessCalls = {};
  late final ProviderRouter _providerRouter = ProviderRouter(
    candidatesFor: _providerCandidates,
    invoke: (provider, method, args) => callExtension(provider, method, args),
  );
  Future<void> _reconcileTail = Future<void>.value();
  Future<RegistrySyncSummary>? _activeSync;
  bool _initialized = false;
  bool _disposed = false;

  String get _syncStatePath => '$extensionsDir/registry_sync_state.json';

  bool get isInitialized => _initialized;
  Set<String> get dismissedIds => Set.unmodifiable(_dismissedIds);
  List<ExtensionInfo> get extensions => List.unmodifiable(_extensions);
  ProviderRouter get providerRouter => _providerRouter;

  /// Errors from bundled package installation at boot, keyed by package name.
  Map<String, String> get startupErrors => Map.unmodifiable(_startupErrors);
  Map<String, RegistryFetchResult> get registries =>
      Map.unmodifiable(_registries);
  Map<String, String> get registryErrors => Map.unmodifiable(_registryErrors);
  String? get legacyPrimaryName => _legacyPrimary;

  ExtensionInfo? extensionInfo(String name) {
    for (final info in _extensions) {
      if (info.name == name) return info;
    }
    return null;
  }

  String? extensionNameWithSetting(String key) {
    final primary = extensionInfo(_legacyPrimary ?? '');
    if (primary != null && primary.enabled && primary.settingDef(key) != null) {
      return primary.name;
    }
    for (final info in _extensions) {
      if (info.enabled && info.loaded && info.settingDef(key) != null) {
        return info.name;
      }
    }
    for (final info in _extensions) {
      if (info.enabled && info.settingDef(key) != null) return info.name;
    }
    for (final info in _extensions) {
      if (info.settingDef(key) != null) return info.name;
    }
    return null;
  }

  /* ------------------------------------------------------------------ */
  /* Boot / lifecycle                                                    */
  /* ------------------------------------------------------------------ */

  Future<void> initialize({
    List<BundledExtension> bundled = const [],
  }) async {
    if (_initialized) return;
    if (_disposed) throw StateError('ExtensionManager is disposed');

    await Directory(extensionsDir).create(recursive: true);
    await Directory(dataRoot).create(recursive: true);
    await _loadSyncState();
    _log(
      'info',
      'backend',
      'initializing extension manager (${bundled.length} bundled)',
    );

    for (final item in bundled) {
      try {
        final file = File(item.path);
        if (!file.existsSync()) {
          throw StateError('bundled package not found at ${item.path}');
        }
        _callStateless('ns3_pkg_install', {
          'packagePath': item.path,
          'extensionsDir': extensionsDir,
          'source': 'bundled',
          'minTrust': 'unverified',
          'expectedName': item.name,
        });
        _startupErrors.remove(item.name);
      } catch (error, stack) {
        _startupErrors[item.name] = _cleanError(error);
        _log(
          'error',
          'backend',
          'bundled extension ${item.name} install failed: ${_cleanError(error)}',
          error,
          stack,
        );
      }
    }

    await _reloadInstalled();
    _loadErrors.clear();
    _failedKeys.clear();
    await _reconcileSessions(retryFailed: true);

    final enabledInstalled =
        _installedRecords.where((record) => record['enabled'] == true).length;
    if (enabledInstalled > 0 && _sessions.isEmpty) {
      final details = <String>[
        ..._startupErrors.entries
            .map((entry) => '${entry.key}: ${entry.value}'),
        ..._loadErrors.entries.map((entry) => '${entry.key}: ${entry.value}'),
      ].join('; ');
      _log(
        'warn',
        'backend',
        'installed extensions failed to load${details.isEmpty ? '' : ': $details'}',
      );
    }
    _initialized = true;
    _notifyRevision();

    _log(
      'info',
      'backend',
      _extensions.isEmpty
          ? 'extensions ready: none installed yet (will sync from registry)'
          : 'extensions ready: ${_extensions.map((info) => '${info.name}@${info.version}${info.loaded ? '' : '(not loaded)'}').join(', ')}',
    );
  }

  void _notifyRevision() {
    if (!_disposed) revision.value++;
  }

  Future<void> _loadSyncState() async {
    _dismissedIds.clear();
    try {
      final file = File(_syncStatePath);
      if (!file.existsSync()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map && decoded['dismissedIds'] is List) {
        for (final id in decoded['dismissedIds'] as List) {
          final text = '$id'.trim();
          if (text.isNotEmpty) _dismissedIds.add(text);
        }
      }
    } catch (error, stack) {
      _log(
        'warn',
        'registry',
        'could not read registry sync state: ${_cleanError(error)}',
        error,
        stack,
      );
    }
  }

  Future<void> _saveSyncState() async {
    try {
      final dir = Directory(extensionsDir);
      if (!dir.existsSync()) await dir.create(recursive: true);
      final sorted = _dismissedIds.toList()..sort();
      final payload = jsonEncode({'dismissedIds': sorted});
      final tmp = File('$_syncStatePath.tmp');
      await tmp.writeAsString(payload, flush: true);
      await tmp.rename(_syncStatePath);
    } catch (error, stack) {
      _log(
        'warn',
        'registry',
        'could not save registry sync state: ${_cleanError(error)}',
        error,
        stack,
      );
    }
  }

  Future<void> _reloadInstalled() async {
    final raw = _callStateless('ns3_pkg_list', {
      'extensionsDir': extensionsDir,
    });
    final list = raw is Map && raw['extensions'] is List
        ? raw['extensions'] as List
        : const [];
    _installedRecords = list
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList(growable: false);
    _rebuildInfos();
  }

  void _rebuildInfos() {
    _extensions = _installedRecords
        .map(
          (record) => ExtensionInfo(
            record: record,
            session: _sessions[record['name']],
            loadError: _loadErrors[record['name']],
          ),
        )
        .toList(growable: false);
  }

  String _recordKey(Map<String, dynamic> record) =>
      '${record['version'] ?? ''}@${record['sha256'] ?? ''}';

  /// Retry loading extensions that previously failed and reset breaker state.
  Future<void> retryFailedExtensions() async {
    _loadErrors.clear();
    _failedKeys.clear();
    _providerRouter.resetAll();
    await _reconcileSessions(retryFailed: true);
  }

  /// Reset circuit breakers and unsupported-method cache for one provider or
  /// for every provider.
  void resetProviderHealth({String? provider}) {
    if (provider == null || provider.isEmpty) {
      _providerRouter.resetAll();
    } else {
      _providerRouter.resetProvider(provider);
    }
  }

  Future<void> _reconcileSessions({bool retryFailed = false}) {
    final next = _reconcileTail.then(
      (_) => _doReconcile(retryFailed: retryFailed),
    );
    _reconcileTail = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<void> _doReconcile({required bool retryFailed}) async {
    if (_disposed) return;
    final desired = <String, Map<String, dynamic>>{};
    for (final record in _installedRecords) {
      if (record['enabled'] == true) {
        final name = '${record['name'] ?? ''}';
        if (name.isNotEmpty) desired[name] = record;
      }
    }

    // Stop sessions that are no longer installed/enabled or changed version.
    final existing = _sessions.keys.toList(growable: false);
    for (final name in existing) {
      final record = desired[name];
      if (record == null || _sessionKeys[name] != _recordKey(record)) {
        _disposeSession(name);
      }
    }

    // Clear stale failure markers for removed/disabled extensions.
    _loadErrors.removeWhere((name, _) => !desired.containsKey(name));
    _failedKeys.removeWhere((name, _) => !desired.containsKey(name));

    for (final entry in desired.entries) {
      final name = entry.key;
      final record = entry.value;
      final key = _recordKey(record);
      if (_sessions.containsKey(name)) continue;
      if (!retryFailed &&
          _failedKeys[name] == key &&
          _loadErrors.containsKey(name)) {
        continue;
      }

      final packageFile = '${record['packageFile'] ?? ''}';
      final packagePath = '$extensionsDir/$packageFile';
      try {
        final session = await ExtensionSession.spawn(
          name: name,
          extensionPath: packagePath,
          dataDir: dataRoot,
          libraryPath: libraryPath,
          log: log,
        );
        final latest = _installedRecords
            .where((candidate) => candidate['name'] == name)
            .toList(growable: false);
        final stillValid = !_disposed &&
            latest.isNotEmpty &&
            latest.first['enabled'] == true &&
            _recordKey(latest.first) == key;
        if (!stillValid) {
          session.dispose();
          continue;
        }
        _sessions[name] = session;
        _sessionKeys[name] = key;
        _loadErrors.remove(name);
        _failedKeys.remove(name);
      } catch (error, stack) {
        final message = _cleanError(error);
        _loadErrors[name] = message;
        _failedKeys[name] = key;
        _log(
          'error',
          'backend',
          'extension $name failed to load: $message',
          error,
          stack,
        );
      }
    }

    _rebuildInfos();
    _legacyPrimary = _selectLegacyPrimary();
  }

  String? _selectLegacyPrimary() {
    final loaded = _extensions
        .where((info) => info.loaded && info.enabled)
        .toList(growable: false);
    if (loaded.isEmpty) return null;

    for (final info in loaded) {
      final search = info.manifest['searchBehavior'];
      if (search is Map && search['primary'] == true) return info.name;
    }
    for (final info in loaded) {
      if (info.name == 'ns3-stream') return info.name;
    }
    for (final info in loaded) {
      if (info.implements('metadata_provider') ||
          info.implements('download_provider')) {
        return info.name;
      }
    }
    return loaded.first.name;
  }

  void _disposeSession(String name) {
    final session = _sessions.remove(name);
    _sessionKeys.remove(name);
    session?.dispose();
    _providerRouter.resetProvider(name);
  }

  /* ------------------------------------------------------------------ */
  /* Extension calls                                                     */
  /* ------------------------------------------------------------------ */

  Future<dynamic> callExtension(
    String name,
    String method, [
    List<dynamic> args = const [],
  ]) async {
    final info = extensionInfo(name);
    if (info == null) {
      throw Exception('Extension `$name` is not installed');
    }
    if (!info.enabled) {
      throw Exception('Extension `$name` is disabled');
    }
    final session = _sessions[name];
    if (session == null) {
      final error = _loadErrors[name];
      throw Exception(
        error == null
            ? 'Extension `$name` is not loaded'
            : 'Extension `$name` failed to load: $error',
      );
    }
    return session.call(method, args);
  }

  /// Ordered provider candidates for [capability]: explicit [source] first,
  /// then the legacy primary (if it implements the capability), then every
  /// other enabled/loaded extension implementing it.
  List<String> _providerCandidates(String capability, String? source) {
    final normalized = _normalizeCapability(capability);
    final candidates = <String>[];
    void add(String name) {
      final info = extensionInfo(name);
      if (info == null || !info.enabled || !info.loaded) return;
      if (candidates.contains(name)) return;
      if (name != source && !info.implements(normalized)) return;
      candidates.add(name);
    }

    if (source != null && source.isNotEmpty) add(source);
    final primary = _legacyPrimary;
    if (primary != null) add(primary);
    for (final info in _extensions) {
      if (info.manifest['searchBehavior'] is Map &&
          (info.manifest['searchBehavior'] as Map)['primary'] == true) {
        add(info.name);
      }
    }
    for (final info in _extensions) {
      add(info.name);
    }
    return candidates;
  }

  /// Select providers by manifest capability, trying [source] first and then
  /// falling back across other enabled providers when one fails. Returns the
  /// raw provider result for compatibility.
  Future<dynamic> callProvider(
    String capability,
    String method, {
    List<dynamic> args = const [],
    String? source,
  }) async {
    final result = await callProviderDetailed(
      capability,
      method,
      args: args,
      source: source,
    );
    return result.value;
  }

  /// Like [callProvider] but also exposes which extension answered and which
  /// providers were attempted (useful for diagnostics/tests).
  Future<ProviderCallResult> callProviderDetailed(
    String capability,
    String method, {
    List<dynamic> args = const [],
    String? source,
  }) {
    final normalized = _normalizeCapability(capability);
    return _providerRouter.call(
      normalized,
      method,
      args: args,
      source: source,
    );
  }

  /// Ordered provider candidates for [capability] using the same routing
  /// priority as [callProvider] (explicit source, legacy primary, primary
  /// search providers, then remaining providers).
  List<String> providerCandidatesFor(
    String capability, {
    String? source,
  }) =>
      _providerCandidates(capability, source);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final session in _sessions.values) {
      session.dispose();
    }
    _sessions.clear();
    _sessionKeys.clear();
    revision.dispose();
  }

  /* ------------------------------------------------------------------ */
  /* Install / enable / remove                                           */
  /* ------------------------------------------------------------------ */

  Future<ExtensionInfo?> installPackage(
    String packagePath, {
    String? expectedSha256,
    String? signature,
    String? downloadUrl,
    List<String> publicKeys = const [],
    String minTrust = 'unverified',
    String source = 'local',
    String? registryUrl,
    String? expectedName,
    String? expectedVersion,
    bool? enabled,
  }) async {
    final outcome = _callStateless('ns3_pkg_install', {
      'packagePath': packagePath,
      'extensionsDir': extensionsDir,
      if (expectedSha256 != null) 'expectedSha256': expectedSha256,
      if (signature != null) 'signature': signature,
      if (downloadUrl != null) 'downloadUrl': downloadUrl,
      'publicKeys': publicKeys,
      'minTrust': minTrust,
      'source': source,
      if (registryUrl != null) 'registryUrl': registryUrl,
      if (expectedName != null) 'expectedName': expectedName,
      if (expectedVersion != null) 'expectedVersion': expectedVersion,
      if (enabled != null) 'enabled': enabled,
    });
    final name = _installedNameFromOutcome(outcome);
    if (name != null) {
      if (_dismissedIds.remove(name)) {
        await _saveSyncState();
      }
      _startupErrors.remove(name);
      _loadErrors.remove(name);
      _failedKeys.remove(name);
      _disposeSession(name);
    }
    await _reloadInstalled();
    await _reconcileSessions(retryFailed: true);
    _notifyRevision();
    return name == null ? null : extensionInfo(name);
  }

  Future<ExtensionInfo?> updateExtension(
    String name,
    String packagePath, {
    String? expectedSha256,
    String? signature,
    String? downloadUrl,
    List<String> publicKeys = const [],
    String minTrust = 'unverified',
    String? expectedVersion,
  }) {
    return installPackage(
      packagePath,
      expectedSha256: expectedSha256,
      signature: signature,
      downloadUrl: downloadUrl,
      publicKeys: publicKeys,
      minTrust: minTrust,
      source: 'local',
      expectedName: name,
      expectedVersion: expectedVersion,
    );
  }

  String? _installedNameFromOutcome(dynamic outcome) {
    if (outcome is! Map) return null;
    final extension = outcome['extension'];
    if (extension is Map) {
      final name = extension['name'];
      if (name != null && '$name'.isNotEmpty) return '$name';
    }
    return null;
  }

  Future<ExtensionInfo?> setEnabled(String name, bool enabled) async {
    _callStateless('ns3_pkg_set_enabled', {
      'extensionsDir': extensionsDir,
      'name': name,
      'enabled': enabled,
    });
    if (!enabled) {
      _disposeSession(name);
    } else {
      _loadErrors.remove(name);
      _failedKeys.remove(name);
    }
    await _reloadInstalled();
    await _reconcileSessions(retryFailed: enabled);
    _notifyRevision();
    return extensionInfo(name);
  }

  Future<bool> uninstallExtension(
    String name, {
    bool deleteData = false,
    bool recordDismissal = true,
  }) async {
    _disposeSession(name);
    final raw = _callStateless('ns3_pkg_uninstall', {
      'extensionsDir': extensionsDir,
      'name': name,
    });
    final removed = raw is Map && raw['removed'] == true;
    _loadErrors.remove(name);
    _failedKeys.remove(name);
    _startupErrors.remove(name);
    if (removed && recordDismissal && _dismissedIds.add(name)) {
      await _saveSyncState();
    }
    await _reloadInstalled();
    await _reconcileSessions();
    if (removed) _notifyRevision();
    if (removed && deleteData) {
      final safeName = name.trim();
      final isSafeName = safeName.isNotEmpty &&
          safeName != '.' &&
          !safeName.contains('/') &&
          !safeName.contains('\\') &&
          !safeName.contains('..');
      if (isSafeName) {
        final dir = Directory('$dataRoot/$safeName');
        try {
          if (dir.existsSync()) await dir.delete(recursive: true);
        } catch (error, stack) {
          _log(
            'warn',
            'backend',
            'could not delete data for $name: ${_cleanError(error)}',
            error,
            stack,
          );
        }
      }
    }
    return removed;
  }

  /* ------------------------------------------------------------------ */
  /* Settings                                                            */
  /* ------------------------------------------------------------------ */

  Future<Map<String, dynamic>> settingsPayloadFor(String name) async {
    final info = extensionInfo(name);
    if (info == null) {
      throw Exception('Extension `$name` is not installed');
    }
    final raw = _callStateless('ns3_settings_read', {
      'extensionsDir': extensionsDir,
      'name': name,
      'dataRoot': dataRoot,
    });
    return _normalizeSettingsPayload(raw);
  }

  Future<Map<String, dynamic>> updateSettings(
    String name,
    Map<String, dynamic> overrides,
  ) async {
    final info = extensionInfo(name);
    if (info == null) {
      throw Exception('Extension `$name` is not installed');
    }
    final session = _sessions[name];
    if (session != null && info.enabled) {
      await session.initialize(overrides);
      return settingsPayloadFor(name);
    }
    final raw = _callStateless('ns3_settings_write', {
      'extensionsDir': extensionsDir,
      'name': name,
      'dataRoot': dataRoot,
      'overrides': overrides,
    });
    final payload = _normalizeSettingsPayload(raw);
    if (info.enabled) {
      // A previously enabled extension may have failed to load because a
      // required setting was missing or invalid. Retry now that the new
      // settings are persisted.
      await _reconcileSessions(retryFailed: true);
    }
    return payload;
  }

  Map<String, dynamic> _normalizeSettingsPayload(dynamic raw) {
    final map =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final settingsValue = map['settings'];
    final settings = settingsValue is Map
        ? Map<String, dynamic>.from(settingsValue)
        : <String, dynamic>{};
    List<String> strings(Object? value) => value is List
        ? value.map((entry) => '$entry').toList(growable: false)
        : const [];
    return {
      'settings': settings,
      'secretsSet': strings(map['secretsSet']),
      'missingRequired': strings(map['missingRequired']),
    };
  }

  /* ------------------------------------------------------------------ */
  /* Registry                                                            */
  /* ------------------------------------------------------------------ */

  Future<RegistryFetchResult> refreshRegistry(String url) async {
    final raw = await _callStatelessIsolate('ns3_registry_fetch', {
      'url': url,
      'extensionsDir': extensionsDir,
    });
    final result = RegistryFetchResult.fromCacheJson(
      Map<String, dynamic>.from(raw as Map),
    );
    _registries[url] = result;
    if (result.url.isNotEmpty) _registries[result.url] = result;
    _registryErrors.remove(url);
    return result;
  }

  Future<Map<String, RegistryFetchResult>> refreshRegistries(
    Iterable<String> urls,
  ) async {
    final results = <String, RegistryFetchResult>{};
    for (final url in urls) {
      try {
        results[url] = await refreshRegistry(url);
      } catch (error, stack) {
        _registryErrors[url] = _cleanError(error);
        _log(
          'error',
          'registry',
          'refresh failed for $url: ${_cleanError(error)}',
          error,
          stack,
        );
      }
    }
    return results;
  }

  Future<RegistryFetchResult?> loadCachedRegistry() async {
    final raw = _callStateless('ns3_registry_cached', {
      'extensionsDir': extensionsDir,
    });
    final cache = raw is Map ? raw['cache'] : null;
    if (cache is! Map) return null;
    final result = RegistryFetchResult.fromCacheJson(
      Map<String, dynamic>.from(cache),
    );
    _registries[result.url] = result;
    return result;
  }

  Future<ExtensionInfo?> installFromRegistry({
    required String registryUrl,
    required RegistryEntryInfo entry,
    List<String> publicKeys = const [],
    String minTrust = 'checksum',
    bool clearDismissed = true,
  }) async {
    final raw = await _callStatelessIsolate('ns3_registry_install', {
      'extensionsDir': extensionsDir,
      'registryUrl': registryUrl,
      'entry': entry.toJson(),
      'publicKeys': publicKeys,
      'minTrust': minTrust,
    });
    final outcome = Map<String, dynamic>.from(raw as Map);
    final name = _installedNameFromOutcome(outcome) ?? entry.id;
    if (clearDismissed && _dismissedIds.remove(name)) {
      await _saveSyncState();
    }
    _startupErrors.remove(name);
    _loadErrors.remove(name);
    _failedKeys.remove(name);
    _disposeSession(name);
    await _reloadInstalled();
    await _reconcileSessions(retryFailed: true);
    _notifyRevision();
    return extensionInfo(name);
  }

  /// Fetches [url], installs missing non-dismissed extensions, and updates any
  /// installed extension with a newer semver published in the registry.
  ///
  /// Safe to run on first boot and in the background on subsequent launches:
  /// network errors or a single broken package never throw or block others.
  Future<RegistrySyncSummary> syncDefaultRegistry({
    String url = kDefaultExtensionRegistryUrl,
    bool autoInstallMissing = true,
    void Function(String status)? onStatus,
  }) {
    final inflight = _activeSync;
    if (inflight != null) return inflight;
    final future = _doSyncDefaultRegistry(
      url: url,
      autoInstallMissing: autoInstallMissing,
      onStatus: onStatus,
    );
    _activeSync = future;
    future.whenComplete(() {
      if (identical(_activeSync, future)) _activeSync = null;
    });
    return future;
  }

  Future<RegistrySyncSummary> _doSyncDefaultRegistry({
    required String url,
    required bool autoInstallMissing,
    void Function(String status)? onStatus,
  }) async {
    if (_disposed) return RegistrySyncSummary(url: url);
    onStatus?.call('Checking extension registry…');
    RegistryFetchResult fetched;
    try {
      fetched = await refreshRegistry(url);
    } catch (error, stack) {
      final msg = _cleanError(error);
      _registryErrors[url] = msg;
      _log('warn', 'registry', 'default registry sync failed: $msg', error, stack);
      return RegistrySyncSummary(url: url, registryError: msg);
    }

    if (_disposed) return RegistrySyncSummary(url: url, registry: fetched);
    final installedVersions = <String, String>{
      for (final info in _extensions) info.name: info.version,
    };
    final plan = planRegistrySync(
      entries: fetched.entries,
      installedVersions: installedVersions,
      dismissedIds: _dismissedIds,
      autoInstallMissing: autoInstallMissing,
    );
    final skippedDismissed = <String>[
      for (final entry in fetched.entries)
        if (!installedVersions.containsKey(entry.id) &&
            _dismissedIds.contains(entry.id))
          entry.id,
    ];

    final installed = <String>[];
    final updated = <String>[];
    final errors = <String, String>{};

    for (final entry in plan.toInstall) {
      if (_disposed) break;
      onStatus?.call('Installing ${entry.displayName}…');
      try {
        await installFromRegistry(
          registryUrl: url,
          entry: entry,
          minTrust: 'checksum',
          clearDismissed: false,
        );
        installed.add(entry.id);
      } catch (error, stack) {
        final msg = _cleanError(error);
        errors[entry.id] = msg;
        _log('error', 'registry', 'auto-install ${entry.id} failed: $msg', error, stack);
      }
    }

    for (final entry in plan.toUpdate) {
      if (_disposed) break;
      onStatus?.call('Updating ${entry.displayName}…');
      try {
        await installFromRegistry(
          registryUrl: url,
          entry: entry,
          minTrust: 'checksum',
          clearDismissed: false,
        );
        updated.add(entry.id);
      } catch (error, stack) {
        final msg = _cleanError(error);
        errors[entry.id] = msg;
        _log('error', 'registry', 'auto-update ${entry.id} failed: $msg', error, stack);
      }
    }

    if (installed.isNotEmpty || updated.isNotEmpty || errors.isNotEmpty) {
      _log(
        'info',
        'registry',
        'sync done (installed=${installed.length}, updated=${updated.length}, '
            'skipped=${skippedDismissed.length}, errors=${errors.length})',
      );
    }
    return RegistrySyncSummary(
      url: url,
      registry: fetched,
      installed: installed,
      updated: updated,
      skippedDismissed: skippedDismissed,
      errors: errors,
    );
  }

  /// Registry entries for extensions that are installed and have a newer
  /// version available in [url]'s cached/fetched index.
  List<RegistryEntryInfo> availableUpdates(String url) {
    var result = _registries[url];
    if (result == null) {
      for (final candidate in _registries.values) {
        if (candidate.url == url) {
          result = candidate;
          break;
        }
      }
    }
    if (result == null) return const [];
    final updates = <RegistryEntryInfo>[];
    for (final entry in result.entries) {
      final installed = extensionInfo(entry.id);
      if (installed == null) continue;
      if (_compareVersions(entry.version, installed.version) > 0) {
        updates.add(entry);
      }
    }
    return updates;
  }

  int _compareVersions(String left, String right) =>
      compareExtensionVersions(left, right);

  /* ------------------------------------------------------------------ */
  /* Legacy single-extension surface                                     */
  /* ------------------------------------------------------------------ */

  Future<Map<String, dynamic>> legacyManifest() async {
    final primary = extensionInfo(_legacyPrimary ?? '');
    if (primary != null) return Map<String, dynamic>.from(primary.manifest);
    if (_extensions.isNotEmpty) {
      return Map<String, dynamic>.from(_extensions.first.manifest);
    }
    return const {};
  }

  Future<Map<String, dynamic>> legacySettings() async {
    final primary = _legacyPrimary;
    if (primary == null) return <String, dynamic>{};
    final payload = await settingsPayloadFor(primary);
    return Map<String, dynamic>.from(payload['settings'] as Map);
  }

  Future<dynamic> legacyInitialize(Map<String, dynamic> config) async {
    final primary = _legacyPrimary;
    if (primary == null) {
      throw Exception('No extension is loaded');
    }
    return updateSettings(primary, config);
  }

  Future<dynamic> legacyCall(
    String method, [
    List<dynamic> args = const [],
  ]) async {
    final candidates = <String>[];
    final primary = _legacyPrimary;
    if (primary != null && _sessions.containsKey(primary)) {
      candidates.add(primary);
    }
    for (final info in _extensions) {
      if (info.enabled && info.loaded && !candidates.contains(info.name)) {
        candidates.add(info.name);
      }
    }
    if (candidates.isEmpty) {
      throw Exception('No extension is loaded');
    }

    Object? firstError;
    StackTrace? firstStack;
    for (final name in candidates) {
      try {
        final result = await callExtension(name, method, args);
        return attachProviderSource(result, name);
      } catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
        if (!isUnsupportedMethodError(error)) {
          rethrow;
        }
        _log(
          'warn',
          'backend',
          '$name does not implement $method, trying next extension',
        );
      }
    }
    Error.throwWithStackTrace(firstError!, firstStack!);
  }

  /* ------------------------------------------------------------------ */
  /* Stateless Rust FFI                                                  */
  /* ------------------------------------------------------------------ */

  DynamicLibrary _openLibrary() {
    final library = _library ??= DynamicLibrary.open(libraryPath);
    _free ??= library.lookupFunction<_FreeNative, _FreeDart>(
      'ns3_free_string',
    );
    return library;
  }

  dynamic callStateless(String symbol, Map<String, dynamic> args) =>
      _callStateless(symbol, args);

  Future<dynamic> callStatelessIsolate(
    String symbol,
    Map<String, dynamic> args,
  ) =>
      _callStatelessIsolate(symbol, args);

  dynamic _callStateless(String symbol, Map<String, dynamic> args) {
    final library = _openLibrary();
    final call = _statelessCalls[symbol] ??=
        library.lookupFunction<_StatelessNative, _StatelessDart>(symbol);
    final free = _free!;
    final text = using<String>((Arena arena) {
      final argsPtr = jsonEncode(args).toNativeUtf8(allocator: arena);
      final resultPtr = call(argsPtr);
      if (resultPtr == nullptr) {
        return '{"ok":false,"error":"native call $symbol returned null"}';
      }
      try {
        return resultPtr.toDartString();
      } finally {
        free(resultPtr);
      }
    });
    final envelope = jsonDecode(text) as Map<String, dynamic>;
    if (envelope['ok'] != true) {
      throw Exception(
        '${envelope['error'] ?? 'native call $symbol failed'}',
      );
    }
    return envelope['data'];
  }

  Future<dynamic> _callStatelessIsolate(
    String symbol,
    Map<String, dynamic> args,
  ) async {
    // Capture only sendable values; referencing an instance field directly
    // from the Isolate.run closure would capture `this` (unsendable because
    // the manager holds futures and sessions).
    final path = libraryPath;
    final encodedArgs = jsonEncode(args);
    final text = await Isolate.run(
      () => _statelessEnvelopeInIsolate(path, symbol, encodedArgs),
    );
    final envelope = jsonDecode(text) as Map<String, dynamic>;
    if (envelope['ok'] != true) {
      throw Exception(
        '${envelope['error'] ?? 'native call $symbol failed'}',
      );
    }
    return envelope['data'];
  }

  void _log(
    String level,
    String tag,
    String message, [
    Object? error,
    StackTrace? stack,
  ]) {
    log(level, tag, message, error, stack);
  }
}

/// Runs one stateless FFI call in a short-lived isolate so blocking network
/// operations (registry/package downloads) never block the UI isolate.
String _statelessEnvelopeInIsolate(
  String libraryPath,
  String symbol,
  String argsJson,
) {
  final library = DynamicLibrary.open(libraryPath);
  final call = library.lookupFunction<_StatelessNative, _StatelessDart>(
    symbol,
  );
  final free = library.lookupFunction<_FreeNative, _FreeDart>(
    'ns3_free_string',
  );
  return using<String>((Arena arena) {
    final argsPtr = argsJson.toNativeUtf8(allocator: arena);
    final resultPtr = call(argsPtr);
    if (resultPtr == nullptr) {
      return '{"ok":false,"error":"native call $symbol returned null"}';
    }
    try {
      return resultPtr.toDartString();
    } finally {
      free(resultPtr);
    }
  });
}
