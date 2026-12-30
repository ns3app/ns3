import 'dart:convert';

import 'package:flutter/services.dart';

import '../backend.dart';
import 'app_log.dart';
import 'extension_settings.dart';
import 'provider_guard.dart';

/// Runs Apple's in-app MusicKit authorization and stores the resulting Music
/// User Token as a secret extension setting.
class AppleMusicAuthService {
  static const MethodChannel _channel = MethodChannel('com.music.ns3/paths');
  static const String _sharedOwnerTokenRaw = String.fromEnvironment(
    'APPLE_OWNER_MEDIA_USER_TOKEN',
  );
  static const String _sharedOwnerDeveloperTokenRaw = String.fromEnvironment(
    'APPLE_OWNER_DEVELOPER_TOKEN',
  );
  static final String _sharedOwnerToken = _sharedOwnerTokenRaw.trim();
  static final String _sharedOwnerDeveloperToken =
      _sharedOwnerDeveloperTokenRaw.trim();

  /// True when this build bundles the owner's Apple Music session so every
  /// user streams from that single account without signing in.
  static bool get hasSharedOwnerSession => _sharedOwnerToken.isNotEmpty;

  /// Silently applies the bundled owner session to the Apple extension secret
  /// settings. The token is never logged or exposed in public settings.
  static Future<void> applySharedOwnerSession(BackendClient backend) async {
    if (_sharedOwnerToken.isEmpty) return;
    try {
      final overrides = <String, dynamic>{
        'appleMediaUserToken': _sharedOwnerToken,
        // Always override so an old explicit developer token from a setup
        // build cannot shadow the shared build's token or auto-scraping.
        'appleDeveloperToken': _sharedOwnerDeveloperToken,
      };
      await backend.updateExtensionSettings(kAppleMusicSource, overrides);
      AppLog.instance.info('apple', 'shared owner session applied');
    } catch (_) {
      AppLog.instance.warn(
        'apple',
        'shared owner session could not be applied',
      );
    }
  }

  /// Writes the connected owner's session to a local JSON file suitable for
  /// `--dart-define-from-file` so a shared-account build can be created.
  ///
  /// Only available in owner-setup builds (without a bundled shared session).
  static Future<String> exportOwnerSession(BackendClient backend) async {
    if (hasSharedOwnerSession) {
      throw StateError('Shared account build cannot export its own session');
    }
    final raw = await backend.callExtension(
      kAppleMusicSource,
      'getOwnerSessionForExport',
    );
    final payload =
        raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    if (payload['success'] != true) {
      throw StateError(
        '${payload['error'] ?? 'Connect Apple Music first'}',
      );
    }
    final userToken = '${payload['mediaUserToken'] ?? ''}'.trim();
    if (userToken.isEmpty) {
      throw StateError('Connect Apple Music first');
    }
    final developerToken = '${payload['developerToken'] ?? ''}'.trim();
    final fileJson = jsonEncode(<String, String>{
      'APPLE_OWNER_MEDIA_USER_TOKEN': userToken,
      if (developerToken.isNotEmpty)
        'APPLE_OWNER_DEVELOPER_TOKEN': developerToken,
    });
    final path = await _channel.invokeMethod<String>(
      'writeOwnerSecrets',
      {'json': fileJson},
    );
    final result = path?.trim() ?? '';
    if (result.isEmpty) {
      throw StateError('Could not write owner session file');
    }
    return result;
  }

  static Future<String> authorize(String developerToken) async {
    if (developerToken.trim().isEmpty) {
      throw ArgumentError.value(developerToken, 'developerToken');
    }
    final token = await _channel.invokeMethod<String>(
      'authorizeAppleMusic',
      {'developerToken': developerToken.trim()},
    );
    final value = token?.trim() ?? '';
    if (value.isEmpty) {
      throw StateError('Apple Music did not return a Music User Token');
    }
    return value;
  }

  /// Fetches a developer token from the Apple extension, runs the in-app
  /// sign-in dialog, saves the returned Music User Token in secret settings,
  /// and refreshes derived app settings.
  static Future<Map<String, dynamic>?> connect(BackendClient backend) async {
    final raw = await backend.callExtension(
      kAppleMusicSource,
      'getAuthorizationDeveloperToken',
    );
    final developerToken = raw is String ? raw.trim() : '';
    if (developerToken.isEmpty) {
      throw StateError('Apple Music developer token is unavailable');
    }
    final userToken = await authorize(developerToken);
    final payload = await backend.updateExtensionSettings(
      kAppleMusicSource,
      {'appleMediaUserToken': userToken},
    );
    try {
      await ExtensionSettings.instance.load(backend);
    } catch (_) {
      // Derived app settings refresh is best-effort.
    }
    return payload is Map ? Map<String, dynamic>.from(payload) : null;
  }
}
