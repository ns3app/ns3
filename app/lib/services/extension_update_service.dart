import 'dart:async';

import '../backend.dart';
import 'app_log.dart';
import 'apple_music_auth.dart';
import 'extension_settings.dart';
import 'player_controller.dart';
import 'provider_guard.dart';
import 'proxy_service.dart';

/// Keeps registry-installed extensions up to date without user interaction.
///
/// A sync runs in the background at app startup and again when the app returns
/// to the foreground, throttled so frequent resumes do not hammer the registry.
class ExtensionUpdateService {
  static const Duration defaultMinInterval = Duration(minutes: 15);
  static const Duration defaultRetryInterval = Duration(minutes: 1);

  static DateTime? _lastSuccessAt;
  static DateTime? _lastAttemptAt;
  static Future<RegistrySyncSummary>? _activeSync;

  /// Refreshes derived app state after extension packages change.
  static Future<void> applyPostSync(
    BackendClient client, {
    required bool refreshAppleSession,
  }) async {
    final apple = client.extensionInfo(kAppleMusicSource);
    if (apple != null) {
      AppLog.instance.info(
        'extensions',
        'apple extension ready version=${apple.version} loaded=${apple.loaded}',
      );
    }
    if (refreshAppleSession &&
        AppleMusicAuthService.hasSharedOwnerSession &&
        apple != null) {
      await AppleMusicAuthService.applySharedOwnerSession(client);
    }
    if (apple != null && apple.loaded) {
      // Warm the Apple developer token in the extension isolate while the app
      // is idle at boot, so the first playback does not pay for web scraping.
      unawaited(AppleMusicAuthService.prewarm(client));
    }
    if (client.extensions.isNotEmpty) {
      await ExtensionSettings.instance.load(client);
      await ProxyService.instance.syncFromStore(client);
    }
  }

  /// Runs a registry sync immediately, deduplicating concurrent callers.
  static Future<RegistrySyncSummary> syncNow(
    BackendClient client, {
    void Function(String status)? onStatus,
  }) {
    final active = _activeSync;
    if (active != null) return active;
    _lastAttemptAt = DateTime.now();
    final future = _run(client, onStatus: onStatus);
    _activeSync = future;
    unawaited(
      future.then((summary) {
        if (summary.registryError == null && summary.errors.isEmpty) {
          _lastSuccessAt = DateTime.now();
        }
      }).whenComplete(() {
        if (identical(_activeSync, future)) _activeSync = null;
      }),
    );
    return future;
  }

  /// Syncs when due, retrying failed checks sooner than successful ones.
  static Future<RegistrySyncSummary> syncIfDue(
    BackendClient client, {
    Duration minInterval = defaultMinInterval,
    Duration retryInterval = defaultRetryInterval,
    void Function(String status)? onStatus,
  }) {
    final active = _activeSync;
    if (active != null) return active;
    final now = DateTime.now();
    final lastSuccess = _lastSuccessAt;
    if (lastSuccess != null && now.difference(lastSuccess) < minInterval) {
      return Future.value(
        RegistrySyncSummary(url: kDefaultExtensionRegistryUrl),
      );
    }
    final lastAttempt = _lastAttemptAt;
    if (lastAttempt != null && now.difference(lastAttempt) < retryInterval) {
      return Future.value(
        RegistrySyncSummary(url: kDefaultExtensionRegistryUrl),
      );
    }
    return syncNow(client, onStatus: onStatus);
  }

  static Future<RegistrySyncSummary> _run(
    BackendClient client, {
    void Function(String status)? onStatus,
  }) async {
    RegistrySyncSummary summary;
    try {
      summary = await client.syncDefaultRegistry(onStatus: onStatus);
    } catch (error, stack) {
      AppLog.instance.warn(
        'extensions',
        'extension auto-update failed',
        error: error,
        stack: stack,
      );
      return RegistrySyncSummary(
        url: kDefaultExtensionRegistryUrl,
        registryError: '$error',
      );
    }
    final registryError = summary.registryError;
    if (registryError != null && registryError.isNotEmpty) {
      AppLog.instance.warn(
        'extensions',
        'extension registry check failed: $registryError',
      );
    }
    if (summary.changed) {
      try {
        final appleChanged = summary.installed.contains(kAppleMusicSource) ||
            summary.updated.contains(kAppleMusicSource);
        if (appleChanged) {
          // Drop any resolved stream credentials from the previous package
          // version before the refreshed extension is used for playback.
          PlayerController.instance.onAppleMusicExtensionUpdated();
        }
        await applyPostSync(client, refreshAppleSession: appleChanged);
        AppLog.instance.info(
          'extensions',
          'extension auto-update applied '
              '(installed=${summary.installed.length}, '
              'updated=${summary.updated.length}'
              '${appleChanged ? ', appleVersion=${client.extensionInfo(kAppleMusicSource)?.version ?? '?'}' : ''})',
        );
      } catch (error, stack) {
        AppLog.instance.warn(
          'extensions',
          'extension post-update refresh failed',
          error: error,
          stack: stack,
        );
      }
    }
    if (summary.errors.isNotEmpty) {
      AppLog.instance.warn(
        'extensions',
        'extension auto-update failed for: '
            '${summary.errors.keys.join(', ')}',
      );
    }
    return summary;
  }
}
