import 'package:flutter/foundation.dart';

import '../backend.dart';
import 'app_log.dart';

const Map<String, String> regionNames = {
  'IN': 'India',
  'PK': 'Pakistan',
  'US': 'United States',
  'GB': 'United Kingdom',
  'JP': 'Japan',
  'ID': 'Indonesia',
  'BR': 'Brazil',
  'DE': 'Germany',
};

String regionLabel(String code) {
  final name = regionNames[code];
  return name == null ? code : '$name ($code)';
}

/// Extension settings shared with screens that need to react to changes.
class ExtensionSettings extends ChangeNotifier {
  ExtensionSettings._();

  static final ExtensionSettings instance = ExtensionSettings._();

  String _region = 'IN';
  bool _debug = false;
  String _apiBaseUrl = 'https://amz.dezalty.com';
  String _accessToken = '';
  String _quality = 'Normal';
  bool _loaded = false;

  String get region => _region;
  bool get debug => _debug;
  String get apiBaseUrl => _apiBaseUrl;
  String get accessToken => _accessToken;
  String get quality => _quality;
  bool get loaded => _loaded;

  /// Refresh from the extension's effective settings (manifest + overrides).
  ///
  /// Each key is read from the extension that declares it in its manifest:
  /// stream settings (`region`, `debug`) from `ns3-stream`, Amazon Music API
  /// settings (`apiBaseUrl`, `accessToken`, `quality`) from
  /// `ns3-amazon-music`, etc. Secret values stay redacted.
  Future<void> load(BackendClient backend) async {
    try {
      final payloadCache = <String, Map<String, dynamic>>{};
      Future<Map<String, dynamic>> read(String key) async {
        final owner = backend.extensionNameWithSetting(key);
        if (owner == null) return const <String, dynamic>{};
        final payload =
            payloadCache[owner] ??= await backend.settingsPayloadFor(owner);
        final settings = payload['settings'];
        return settings is Map
            ? Map<String, dynamic>.from(settings)
            : const <String, dynamic>{};
      }

      final regionSettings = await read('region');
      final debugSettings = await read('debug');
      final apiBaseSettings = await read('apiBaseUrl');
      final accessTokenSettings = await read('accessToken');
      final qualitySettings = await read('quality');

      final nextRegion = '${regionSettings['region'] ?? 'IN'}';
      final nextDebug = debugSettings['debug'] == true;
      final nextApiBaseUrl =
          '${apiBaseSettings['apiBaseUrl'] ?? 'https://amz.dezalty.com'}';
      final nextAccessToken = '${accessTokenSettings['accessToken'] ?? ''}';
      final nextQuality = '${qualitySettings['quality'] ?? 'Normal'}';
      if (_loaded &&
          nextRegion == _region &&
          nextDebug == _debug &&
          nextApiBaseUrl == _apiBaseUrl &&
          nextAccessToken == _accessToken &&
          nextQuality == _quality) return;
      _region = nextRegion;
      _debug = nextDebug;
      _apiBaseUrl = nextApiBaseUrl;
      _accessToken = nextAccessToken;
      _quality = nextQuality;
      _loaded = true;
      notifyListeners();
    } catch (error, stack) {
      AppLog.instance.error(
        'settings',
        'extension settings load failed',
        error,
        stack,
      );
    }
  }

  Future<void> setRegion(BackendClient backend, String region) async {
    await backend.initialize({'region': region});
    _region = region;
    _loaded = true;
    notifyListeners();
  }

  Future<void> setDebug(BackendClient backend, bool value) async {
    await backend.initialize({'debug': value});
    _debug = value;
    _loaded = true;
    notifyListeners();
  }

  /// Set the Amazon Music API access token (premium account required).
  Future<void> setAccessToken(BackendClient backend, String token) async {
    await backend.initialize({'accessToken': token.trim()});
    _accessToken = token.trim();
    _loaded = true;
    notifyListeners();
  }

  /// Set the Amazon Music API base URL (default https://amz.dezalty.com).
  Future<void> setApiBaseUrl(BackendClient backend, String url) async {
    await backend.initialize({'apiBaseUrl': url.trim()});
    _apiBaseUrl = url.trim();
    _loaded = true;
    notifyListeners();
  }

  /// Set the preferred Amazon Music stream quality.
  Future<void> setQuality(BackendClient backend, String quality) async {
    await backend.initialize({'quality': quality});
    _quality = quality;
    _loaded = true;
    notifyListeners();
  }
}
