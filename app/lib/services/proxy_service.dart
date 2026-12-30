import 'package:flutter/foundation.dart';

import '../backend.dart';
import 'app_log.dart';
import 'library_store.dart';

/// Read-only snapshot of the Rust extension proxy pool (`backend/src/proxy.rs`).
class ProxyNodeInfo {
  final String url;
  final String scheme;
  final String host;
  final int port;
  final String source;
  final String country;
  final String anonymity;
  final int? latencyMs;
  final bool coolingDown;

  const ProxyNodeInfo({
    required this.url,
    required this.scheme,
    required this.host,
    required this.port,
    required this.source,
    required this.country,
    required this.anonymity,
    required this.latencyMs,
    this.coolingDown = false,
  });

  factory ProxyNodeInfo.fromJson(Map<String, dynamic> json) => ProxyNodeInfo(
        url: '${json['url'] ?? ''}',
        scheme: '${json['scheme'] ?? ''}',
        host: '${json['host'] ?? ''}',
        port: (json['port'] as num?)?.toInt() ?? 0,
        source: '${json['source'] ?? ''}',
        country: '${json['country'] ?? ''}',
        anonymity: '${json['anonymity'] ?? ''}',
        latencyMs: (json['latencyMs'] as num?)?.toInt(),
        coolingDown: json['coolingDown'] == true,
      );

  String get displayLabel {
    final parts = <String>['$host:$port'];
    if (scheme.isNotEmpty) parts.add(scheme.toUpperCase());
    if (country.isNotEmpty) parts.add(country);
    if (latencyMs != null) parts.add('${latencyMs}ms');
    return parts.join(' • ');
  }
}

class ProxySourceStat {
  final String name;
  final int fetched;
  final String? error;

  const ProxySourceStat({
    required this.name,
    required this.fetched,
    this.error,
  });

  factory ProxySourceStat.fromJson(Map<String, dynamic> json) =>
      ProxySourceStat(
        name: '${json['name'] ?? ''}',
        fetched: (json['fetched'] as num?)?.toInt() ?? 0,
        error: json['error'] as String?,
      );
}

class ProxyStatusSnapshot {
  final bool available;
  final String mode;
  final String customUrl;
  final String country;
  final bool directFallback;
  final int poolSize;
  final int availableCount;
  final int rawCandidateCount;
  final int testedCount;
  final ProxyNodeInfo? activeProxy;
  final String? lastRefreshedAt;
  final String? lastError;
  final List<ProxySourceStat> sources;
  final List<ProxyNodeInfo> proxies;

  const ProxyStatusSnapshot({
    this.available = true,
    this.mode = 'off',
    this.customUrl = '',
    this.country = '',
    this.directFallback = true,
    this.poolSize = 0,
    this.availableCount = 0,
    this.rawCandidateCount = 0,
    this.testedCount = 0,
    this.activeProxy,
    this.lastRefreshedAt,
    this.lastError,
    this.sources = const [],
    this.proxies = const [],
  });

  factory ProxyStatusSnapshot.unavailable() =>
      const ProxyStatusSnapshot(available: false);

  factory ProxyStatusSnapshot.fromJson(Map<String, dynamic> json) {
    final activeRaw = json['activeProxy'];
    final sourcesRaw = json['sources'];
    final proxiesRaw = json['proxies'];
    return ProxyStatusSnapshot(
      available: true,
      mode: '${json['mode'] ?? 'off'}',
      customUrl: '${json['customUrl'] ?? ''}',
      country: '${json['country'] ?? ''}',
      directFallback: json['directFallback'] != false,
      poolSize: (json['poolSize'] as num?)?.toInt() ?? 0,
      availableCount: (json['availableCount'] as num?)?.toInt() ?? 0,
      rawCandidateCount: (json['rawCandidateCount'] as num?)?.toInt() ?? 0,
      testedCount: (json['testedCount'] as num?)?.toInt() ?? 0,
      activeProxy: activeRaw is Map
          ? ProxyNodeInfo.fromJson(Map<String, dynamic>.from(activeRaw))
          : null,
      lastRefreshedAt: json['lastRefreshedAt'] as String?,
      lastError: json['lastError'] as String?,
      sources: sourcesRaw is List
          ? sourcesRaw
              .whereType<Map>()
              .map(
                (e) => ProxySourceStat.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList(growable: false)
          : const [],
      proxies: proxiesRaw is List
          ? proxiesRaw
              .whereType<Map>()
              .map(
                (e) => ProxyNodeInfo.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList(growable: false)
          : const [],
    );
  }
}

/// Coordinates Flutter Settings and [LibraryStore] with the Rust extension
/// proxy pool (`ns3_proxy_*`). Audio streaming always stays direct.
class ProxyService {
  ProxyService._();
  static final ProxyService instance = ProxyService._();

  final ValueNotifier<ProxyStatusSnapshot> status =
      ValueNotifier<ProxyStatusSnapshot>(const ProxyStatusSnapshot());
  final ValueNotifier<bool> busy = ValueNotifier<bool>(false);
  int _activeOps = 0;
  final ValueNotifier<String?> lastTestMessage = ValueNotifier<String?>(null);

  void _beginOp() {
    _activeOps++;
    if (!busy.value) busy.value = true;
  }

  void _endOp() {
    if (_activeOps > 0) _activeOps--;
    if (_activeOps == 0 && busy.value) busy.value = false;
  }

  bool _isMissingSymbol(Object error) {
    final text = '$error'.toLowerCase();
    return text.contains('failed to lookup symbol') ||
        text.contains('undefined symbol');
  }

  /// Push saved preferences from [LibraryStore] into the Rust runtime at boot.
  Future<void> syncFromStore(BackendClient backend) async {
    final store = LibraryStore.instance;
    try {
      final mode =
          store.proxyMode == 'custom' && store.proxyCustomUrl.trim().isEmpty
              ? 'off'
              : store.proxyMode;
      final raw = backend.manager.callStateless('ns3_proxy_configure', {
        'mode': mode,
        'customUrl': store.proxyCustomUrl,
        'country': store.proxyCountry,
        'directFallback': store.proxyDirectFallback,
      });
      if (raw is Map) {
        status.value =
            ProxyStatusSnapshot.fromJson(Map<String, dynamic>.from(raw));
      }
    } catch (error, stack) {
      if (_isMissingSymbol(error)) {
        status.value = ProxyStatusSnapshot.unavailable();
        AppLog.instance.warn(
          'proxy',
          'native library does not include proxy support yet; rebuild required',
        );
        return;
      }
      AppLog.instance.warn(
        'proxy',
        'failed to sync proxy settings',
        error: error,
        stack: stack,
      );
    }
  }

  Future<ProxyStatusSnapshot> readStatus(BackendClient backend) async {
    try {
      final raw = backend.manager.callStateless('ns3_proxy_status', const {});
      if (raw is Map) {
        final next =
            ProxyStatusSnapshot.fromJson(Map<String, dynamic>.from(raw));
        status.value = next;
        return next;
      }
      return status.value;
    } catch (error) {
      if (_isMissingSymbol(error)) {
        final next = ProxyStatusSnapshot.unavailable();
        status.value = next;
        return next;
      }
      rethrow;
    }
  }

  Future<ProxyStatusSnapshot> configure(
    BackendClient backend, {
    String? mode,
    String? customUrl,
    String? country,
    bool? directFallback,
  }) async {
    final args = <String, dynamic>{};
    if (mode != null) args['mode'] = mode;
    if (customUrl != null) args['customUrl'] = customUrl;
    if (country != null) args['country'] = country;
    if (directFallback != null) args['directFallback'] = directFallback;

    try {
      final raw = backend.manager.callStateless('ns3_proxy_configure', args);
      if (raw is Map) {
        final next =
            ProxyStatusSnapshot.fromJson(Map<String, dynamic>.from(raw));
        status.value = next;
      }
      await LibraryStore.instance.setProxyConfig(
        mode: mode,
        customUrl: customUrl,
        country: country,
        directFallback: directFallback,
      );
      lastTestMessage.value = null;
      return status.value;
    } catch (error) {
      if (_isMissingSymbol(error)) {
        status.value = ProxyStatusSnapshot.unavailable();
        throw Exception(
          'Native proxy support requires rebuilding libns3_core.so / APK.',
        );
      }
      rethrow;
    }
  }

  Future<ProxyStatusSnapshot> refreshPool(
    BackendClient backend, {
    String? country,
  }) async {
    _beginOp();
    lastTestMessage.value = null;
    try {
      final raw = await backend.manager.callStatelessIsolate(
        'ns3_proxy_refresh',
        {
          if (country != null) 'country': country,
          'maxCandidates': 30,
        },
      );
      if (raw is Map) {
        final next =
            ProxyStatusSnapshot.fromJson(Map<String, dynamic>.from(raw));
        status.value = next;
        return next;
      }
      return status.value;
    } catch (error) {
      if (_isMissingSymbol(error)) {
        status.value = ProxyStatusSnapshot.unavailable();
      }
      rethrow;
    } finally {
      _endOp();
    }
  }

  Future<String> testActive(
    BackendClient backend, {
    String? url,
  }) async {
    _beginOp();
    try {
      final raw = await backend.manager.callStatelessIsolate(
        'ns3_proxy_test',
        {
          if (url != null && url.trim().isNotEmpty) 'url': url.trim(),
        },
      );
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        final ok = map['ok'] == true;
        final proxy = '${map['proxy'] ?? ''}';
        final msg = ok
            ? 'Connected via $proxy (${map['latencyMs'] ?? '?'}ms)'
            : 'Failed ($proxy): ${map['error'] ?? 'unknown error'}';
        lastTestMessage.value = msg;
        return msg;
      }
      return 'No response';
    } finally {
      _endOp();
    }
  }
}
