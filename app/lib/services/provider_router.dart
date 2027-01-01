import 'provider_guard.dart';

/// Capability-based provider routing with source preference, fallback, and a
/// small circuit breaker.
///
/// One extension failure (for example a dead upstream API) should not block
/// the rest of the provider chain, but repeated failures should stop hammering
/// the same provider for every request until a cooldown window passes.
class ProviderCallResult {
  final dynamic value;
  final String provider;
  final List<String> attempts;

  const ProviderCallResult({
    required this.value,
    required this.provider,
    this.attempts = const [],
  });
}

/// Snapshot of one open provider circuit breaker for health diagnostics.
class ProviderCircuitInfo {
  final String capability;
  final String provider;
  final int consecutiveFailures;
  final Duration remaining;

  const ProviderCircuitInfo({
    required this.capability,
    required this.provider,
    this.consecutiveFailures = 0,
    this.remaining = Duration.zero,
  });
}

class _CircuitBreaker {
  int consecutiveFailures = 0;
  DateTime? openUntil;

  bool isOpen(DateTime now) {
    final until = openUntil;
    return until != null && now.isBefore(until);
  }

  Duration remaining(DateTime now) {
    final until = openUntil;
    if (until == null || !now.isBefore(until)) return Duration.zero;
    return until.difference(now);
  }

  void recordSuccess() {
    consecutiveFailures = 0;
    openUntil = null;
  }

  void recordFailure(
    DateTime now, {
    required int threshold,
    required Duration cooldown,
  }) {
    consecutiveFailures++;
    if (consecutiveFailures >= threshold) {
      openUntil = now.add(cooldown);
    }
  }
}

/// Recursively adds the provider extension name to result maps that look like
/// tracks or collections (non-empty `id`). Existing `source` values are kept
/// so lyrics source labels are not overwritten.
Object? attachProviderSource(Object? value, String provider) {
  if (value is Map) {
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    final hasId = id != null && '$id'.isNotEmpty;
    final existing = map['source'];
    if (hasId && (existing == null || '$existing'.isEmpty)) {
      map['source'] = provider;
    }
    for (final entry in map.entries.toList(growable: false)) {
      final child = entry.value;
      if (child is Map || child is List) {
        map[entry.key] = attachProviderSource(child, provider);
      }
    }
    return map;
  }
  if (value is List) {
    return value
        .map((entry) => attachProviderSource(entry, provider))
        .toList(growable: false);
  }
  return value;
}

bool isUnsupportedMethodError(Object error) {
  final text = '$error'.toLowerCase();
  return text.contains('function not registered') ||
      text.contains('not a function') ||
      text.contains('method not found');
}

bool isUnsuccessfulProviderResult(dynamic value) {
  if (value is! Map) return false;
  if (value['success'] == false) return true;
  final error = value['error'];
  if (error is String && error.isNotEmpty) {
    // Explicit error envelopes without a success flag are failures too.
    return !value.containsKey('success') || value['success'] != true;
  }
  return false;
}

typedef ProviderCandidateResolver = List<String> Function(
    String capability, String? source);
typedef ProviderInvoker = Future<dynamic> Function(
  String provider,
  String method,
  List<dynamic> args,
);

class ProviderRouter {
  final ProviderCandidateResolver candidatesFor;
  final ProviderInvoker invoke;
  final int failureThreshold;
  final Duration cooldown;
  final DateTime Function() _clock;

  final Map<String, _CircuitBreaker> _breakers = {};
  final Set<String> _unsupportedMethods = {};

  ProviderRouter({
    required this.candidatesFor,
    required this.invoke,
    this.failureThreshold = 3,
    this.cooldown = const Duration(seconds: 30),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  String _breakerKey(String capability, String provider) =>
      '$capability|$provider';

  String _methodKey(String provider, String method) => '$provider|$method';

  bool _isMethodKnownUnsupported(String provider, String method) =>
      _unsupportedMethods.contains(_methodKey(provider, method));

  void _markMethodUnsupported(String provider, String method) {
    _unsupportedMethods.add(_methodKey(provider, method));
  }

  /// Reset breaker and unsupported-method state for one provider (for
  /// example after an extension is updated/reloaded), or all providers.
  void resetProvider(String provider, {String? capability}) {
    if (capability == null) {
      _breakers.removeWhere((key, _) => key.endsWith('|$provider'));
    } else {
      _breakers.remove(_breakerKey(capability, provider));
    }
    _unsupportedMethods.removeWhere((key) => key.startsWith('$provider|'));
  }

  void resetAll() {
    _breakers.clear();
    _unsupportedMethods.clear();
  }

  bool isCircuitOpen(String capability, String provider) =>
      !isAppleMusicSource(provider) &&
      (_breakers[_breakerKey(capability, provider)]?.isOpen(_clock()) ?? false);

  /// Currently open breakers across all capabilities/providers.
  List<ProviderCircuitInfo> openCircuits() {
    final now = _clock();
    final result = <ProviderCircuitInfo>[];
    for (final entry in _breakers.entries) {
      final breaker = entry.value;
      if (!breaker.isOpen(now)) continue;
      final separator = entry.key.indexOf('|');
      if (separator <= 0) continue;
      result.add(
        ProviderCircuitInfo(
          capability: entry.key.substring(0, separator),
          provider: entry.key.substring(separator + 1),
          consecutiveFailures: breaker.consecutiveFailures,
          remaining: breaker.remaining(now),
        ),
      );
    }
    result.sort((a, b) {
      final cmp = a.provider.compareTo(b.provider);
      return cmp != 0 ? cmp : a.capability.compareTo(b.capability);
    });
    return result;
  }

  int unsupportedMethodCountFor(String provider) =>
      _unsupportedMethods.where((key) => key.startsWith('$provider|')).length;

  /// Calls [method] on the first healthy provider that resolves it.
  ///
  /// - Providers whose circuit breaker is open are skipped.
  /// - Methods known not to be registered on a provider are skipped without
  ///   counting as a provider failure.
  /// - Structured `{success: false}` / `{error: ...}` results trigger fallback.
  /// - If every provider returned a structured failure envelope, the last one
  ///   is returned so callers can surface the original provider error.
  Future<ProviderCallResult> call(
    String capability,
    String method, {
    List<dynamic> args = const [],
    String? source,
  }) async {
    final candidates = candidatesFor(capability, source);
    if (candidates.isEmpty) {
      throw Exception('No enabled extension provides $capability');
    }

    Object? lastStructuredFailure;
    String? lastStructuredProvider;
    var hadException = false;
    final failures = <String>[];
    final attempts = <String>[];

    for (final provider in candidates) {
      // Apple Music errors surface directly to the caller; the shared-owner
      // streaming provider is never gated by client-side cooldown state.
      final useCircuitBreaker = !isAppleMusicSource(provider);
      final breaker = useCircuitBreaker
          ? _breakers.putIfAbsent(
              _breakerKey(capability, provider),
              _CircuitBreaker.new,
            )
          : null;
      if (breaker != null && breaker.isOpen(_clock())) {
        final remaining = breaker.remaining(_clock()).inMilliseconds;
        failures.add(
          '$provider: circuit open for ${(remaining / 1000).ceil()}s',
        );
        continue;
      }
      if (_isMethodKnownUnsupported(provider, method)) {
        continue;
      }

      attempts.add(provider);
      try {
        final result = await invoke(provider, method, args);
        if (isUnsuccessfulProviderResult(result)) {
          breaker?.recordFailure(
            _clock(),
            threshold: failureThreshold,
            cooldown: cooldown,
          );
          lastStructuredFailure = result;
          lastStructuredProvider = provider;
          final message = result is Map
              ? (result['error'] ?? 'unsuccessful result')
              : 'unsuccessful result';
          failures.add('$provider: $message');
          continue;
        }
        breaker?.recordSuccess();
        return ProviderCallResult(
          value: attachProviderSource(result, provider),
          provider: provider,
          attempts: List.unmodifiable(attempts),
        );
      } catch (error) {
        if (isUnsupportedMethodError(error)) {
          _markMethodUnsupported(provider, method);
          continue;
        }
        hadException = true;
        breaker?.recordFailure(
          _clock(),
          threshold: failureThreshold,
          cooldown: cooldown,
        );
        failures.add('$provider: $error');
      }
    }

    if (!hadException &&
        lastStructuredFailure != null &&
        lastStructuredProvider != null) {
      return ProviderCallResult(
        value: attachProviderSource(
          lastStructuredFailure,
          lastStructuredProvider,
        ),
        provider: lastStructuredProvider,
        attempts: List.unmodifiable(attempts),
      );
    }

    if (failures.isEmpty) {
      throw Exception(
        'No $capability extension implements $method '
        '(tried: ${candidates.join(', ')})',
      );
    }
    throw Exception(
      "All $capability extensions failed for $method: ${failures.join('; ')}",
    );
  }
}
