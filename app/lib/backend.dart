import 'package:flutter/foundation.dart';

import 'services/extension_health.dart';
import 'services/extension_manager.dart';
import 'services/provider_router.dart';

export 'services/extension_manager.dart';
export 'services/provider_router.dart';

/// Facade over [ExtensionManager] used by screens.
///
/// Existing single-extension calls (`manifest`, `settings`, `initialize`,
/// `call`) remain compatible: they route to the primary extension, or—for
/// settings updates—to whichever installed extension declares the key.
/// Multi-extension UI can use [extensions], [extensionInfo] and the
/// per-extension helper methods directly.
class BackendClient {
  final ExtensionManager manager;

  BackendClient.fromManager(this.manager);

  List<ExtensionInfo> get extensions => manager.extensions;
  ValueListenable<int> get revision => manager.revision;
  String? get primaryExtensionName => manager.legacyPrimaryName;
  Map<String, String> get startupErrors => manager.startupErrors;
  Map<String, RegistryFetchResult> get registries => manager.registries;
  Map<String, String> get registryErrors => manager.registryErrors;

  ExtensionInfo? extensionInfo(String name) => manager.extensionInfo(name);

  /// Name of the installed extension whose manifest declares [key], if any.
  String? extensionNameWithSetting(String key) =>
      manager.extensionNameWithSetting(key);

  Future<Map<String, dynamic>> manifest() => manager.legacyManifest();

  /// Public settings of the primary extension (secrets omitted).
  Future<Map<String, dynamic>> settings() => manager.legacySettings();

  /// Public settings payload for one extension:
  /// `{settings, secretsSet, missingRequired}`.
  Future<Map<String, dynamic>> settingsPayloadFor(String name) =>
      manager.settingsPayloadFor(name);

  /// Public settings map (secrets omitted) for one extension.
  Future<Map<String, dynamic>> settingsForExtension(String name) async {
    final payload = await manager.settingsPayloadFor(name);
    final settings = payload['settings'];
    return settings is Map
        ? Map<String, dynamic>.from(settings)
        : <String, dynamic>{};
  }

  /// Merge setting overrides, routing each key to the extension that
  /// declares it in its manifest.
  Future<dynamic> initialize(Map<String, dynamic> config) async {
    if (config.isEmpty) return null;
    final grouped = <String, Map<String, dynamic>>{};
    for (final entry in config.entries) {
      final owner = manager.extensionNameWithSetting(entry.key);
      if (owner == null) {
        throw Exception(
          'No installed extension declares setting `${entry.key}`',
        );
      }
      grouped.putIfAbsent(owner, () => <String, dynamic>{})[entry.key] =
          entry.value;
    }
    dynamic result;
    for (final entry in grouped.entries) {
      result = await manager.updateSettings(entry.key, entry.value);
    }
    return result;
  }

  /// Update settings for a specific extension and validate against its
  /// manifest. Returns `{settings, secretsSet, missingRequired}`.
  Future<dynamic> updateExtensionSettings(
    String name,
    Map<String, dynamic> overrides,
  ) {
    return manager.updateSettings(name, overrides);
  }

  /// Legacy call: tries the primary extension first and then other loaded
  /// extensions when the requested function is not registered.
  Future<dynamic> call(String method, [List<dynamic> args = const []]) =>
      manager.legacyCall(method, args);

  Future<dynamic> callExtension(
    String name,
    String method, [
    List<dynamic> args = const [],
  ]) {
    return manager.callExtension(name, method, args);
  }

  ProviderRouter get providerRouter => manager.providerRouter;

  ExtensionHealthReport get healthReport => buildExtensionHealthReport(
        extensions: manager.extensions,
        startupErrors: manager.startupErrors,
        openCircuits: manager.providerRouter.openCircuits(),
        unsupportedMethodCounts: {
          for (final info in manager.extensions)
            info.name:
                manager.providerRouter.unsupportedMethodCountFor(info.name),
        },
      );

  Future<void> retryFailedExtensions() => manager.retryFailedExtensions();

  void resetProviderHealth({String? provider}) =>
      manager.resetProviderHealth(provider: provider);

  Future<dynamic> callProvider(
    String capability,
    String method, {
    List<dynamic> args = const [],
    String? source,
  }) {
    return manager.callProvider(
      capability,
      method,
      args: args,
      source: source,
    );
  }

  Future<ProviderCallResult> callProviderDetailed(
    String capability,
    String method, {
    List<dynamic> args = const [],
    String? source,
  }) {
    return manager.callProviderDetailed(
      capability,
      method,
      args: args,
      source: source,
    );
  }

  List<String> providerCandidatesFor(
    String capability, {
    String? source,
  }) =>
      manager.providerCandidatesFor(capability, source: source);

  /* ------------------------------------------------------------------ */
  /* Package / registry management (for extension manager UI)            */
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
  }) {
    return manager.installPackage(
      packagePath,
      expectedSha256: expectedSha256,
      signature: signature,
      downloadUrl: downloadUrl,
      publicKeys: publicKeys,
      minTrust: minTrust,
      source: source,
      registryUrl: registryUrl,
      expectedName: expectedName,
      expectedVersion: expectedVersion,
      enabled: enabled,
    );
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
    return manager.updateExtension(
      name,
      packagePath,
      expectedSha256: expectedSha256,
      signature: signature,
      downloadUrl: downloadUrl,
      publicKeys: publicKeys,
      minTrust: minTrust,
      expectedVersion: expectedVersion,
    );
  }

  Future<ExtensionInfo?> setExtensionEnabled(String name, bool enabled) =>
      manager.setEnabled(name, enabled);

  Future<bool> uninstallExtension(
    String name, {
    bool deleteData = false,
    bool recordDismissal = true,
  }) =>
      manager.uninstallExtension(
        name,
        deleteData: deleteData,
        recordDismissal: recordDismissal,
      );

  Future<RegistryFetchResult> refreshRegistry(String url) =>
      manager.refreshRegistry(url);

  Future<RegistryFetchResult?> loadCachedRegistry() =>
      manager.loadCachedRegistry();

  Future<ExtensionInfo?> installFromRegistry({
    required String registryUrl,
    required RegistryEntryInfo entry,
    List<String> publicKeys = const [],
    String minTrust = 'checksum',
    bool clearDismissed = true,
  }) {
    return manager.installFromRegistry(
      registryUrl: registryUrl,
      entry: entry,
      publicKeys: publicKeys,
      minTrust: minTrust,
      clearDismissed: clearDismissed,
    );
  }

  Future<RegistrySyncSummary> syncDefaultRegistry({
    String url = kDefaultExtensionRegistryUrl,
    bool autoInstallMissing = true,
    void Function(String status)? onStatus,
  }) {
    return manager.syncDefaultRegistry(
      url: url,
      autoInstallMissing: autoInstallMissing,
      onStatus: onStatus,
    );
  }

  List<RegistryEntryInfo> availableUpdates(String url) =>
      manager.availableUpdates(url);

  void dispose() => manager.dispose();
}
