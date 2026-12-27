// Pure-Dart tests for the capability provider router (no Flutter/FFI needed).
//
// Run from tools/ffi_smoke:
//   dart run bin/provider_router_smoke.dart
import '../../../app/lib/services/provider_router.dart';

void expect(bool condition, String message) {
  if (!condition) throw StateError('ASSERTION FAILED: $message');
}

Future<void> main() async {
  var now = DateTime.utc(2026, 1, 1);
  final order = <String>['primary', 'backup', 'last'];
  final calls = <String>[];
  var failuresLeft = <String, int>{};
  var unsupported = <String, Set<String>>{};
  var structuredFailures = <String>{};

  Future<dynamic> invoke(
    String provider,
    String method,
    List<dynamic> args,
  ) async {
    calls.add('$provider:$method');
    if (unsupported[provider]?.contains(method) == true) {
      throw Exception('Function not registered: $method');
    }
    final remaining = failuresLeft[provider] ?? 0;
    if (remaining > 0) {
      failuresLeft[provider] = remaining - 1;
      throw Exception('$provider boom');
    }
    if (structuredFailures.contains(provider)) {
      return {'success': false, 'error': '$provider failed softly'};
    }
    if (method == 'listTracks') {
      return [
        {'id': '$provider-1', 'name': 'Track', 'source': null},
        {
          'id': '$provider-2',
          'name': 'Nested',
          'tracks': [
            {'id': '$provider-3', 'name': 'Inner'},
          ],
        },
      ];
    }
    if (method == 'mapTrack') {
      return {
        'id': '$provider-1',
        'name': 'Track',
        'source': 'Lyrics Label',
      };
    }
    return {'success': true, 'provider': provider, 'args': args};
  }

  final router = ProviderRouter(
    candidatesFor: (capability, source) {
      if (capability == 'empty') return const [];
      final list = <String>[];
      if (source != null && order.contains(source)) list.add(source);
      for (final name in order) {
        if (!list.contains(name)) list.add(name);
      }
      return list;
    },
    invoke: invoke,
    failureThreshold: 2,
    cooldown: const Duration(seconds: 10),
    clock: () => now,
  );

  // Explicit source is tried first; nested results are tagged with provider.
  final tagged = await router.call(
    'metadata',
    'listTracks',
    source: 'backup',
  );
  expect(tagged.provider == 'backup', 'source provider wins');
  expect(tagged.attempts.join(',') == 'backup', 'first try only');
  final list = tagged.value as List;
  expect((list[0] as Map)['source'] == 'backup', 'top-level source tagged');
  final nested = list[1] as Map;
  expect(
    ((nested['tracks'] as List)[0] as Map)['source'] == 'backup',
    'nested track source tagged',
  );

  // Existing source labels are preserved for maps that already have them.
  final labeled = await router.call(
    'metadata',
    'mapTrack',
    source: 'primary',
  );
  expect(
    (labeled.value as Map)['source'] == 'Lyrics Label',
    'existing source not overwritten',
  );

  // Exception from the source provider falls back to the next provider.
  calls.clear();
  failuresLeft = {'primary': 1};
  final fallback = await router.call(
    'metadata',
    'ping',
    args: ['x'],
    source: 'primary',
  );
  expect(fallback.provider == 'backup', 'fallback provider chosen');
  expect(
    fallback.attempts.join(',') == 'primary,backup',
    'fallback attempt order',
  );
  expect(
    calls.join(',') == 'primary:ping,backup:ping',
    'invocation order recorded',
  );
  expect(!router.isCircuitOpen('metadata', 'primary'), 'one failure not open');

  // A structured {success:false} result also triggers fallback.
  calls.clear();
  failuresLeft = {};
  structuredFailures = {'primary'};
  final soft = await router.call(
    'metadata',
    'getStream',
    source: 'primary',
  );
  expect(soft.provider == 'backup', 'structured failure falls back');
  expect(
    (soft.value as Map)['success'] == true,
    'fallback result returned',
  );

  // If all providers return structured failures, the last failure is returned
  // instead of throwing so callers can display the original error message.
  structuredFailures = {'primary', 'backup', 'last'};
  final allSoft = await router.call(
    'metadata',
    'getStream',
    source: 'primary',
  );
  expect(allSoft.provider == 'last', 'last structured provider returned');
  expect(
    (allSoft.value as Map)['success'] == false &&
        '${(allSoft.value as Map)['error']}'.contains('last failed softly'),
    'last structured error preserved',
  );
  expect(router.isCircuitOpen('metadata', 'primary'), 'primary breaker open');

  // Unsupported methods are skipped without counting as a provider failure,
  // and every provider lacking the method yields a clear error.
  structuredFailures = {};
  failuresLeft = {};
  calls.clear();
  router.resetAll();
  unsupported = {
    'primary': {'onlyBackup'},
  };
  final skip = await router.call('metadata', 'onlyBackup');
  expect(skip.provider == 'backup', 'unsupported method skipped');
  expect(!router.isCircuitOpen('metadata', 'primary'), 'no breaker trip');
  calls.clear();
  await router.call('metadata', 'onlyBackup');
  expect(
    calls.join(',') == 'backup:onlyBackup',
    'unsupported method cached per provider',
  );
  calls.clear();
  final other = await router.call('metadata', 'otherMethod');
  expect(other.provider == 'primary', 'other methods still work');
  expect(
    calls.join(',') == 'primary:otherMethod',
    'only the missing method was skipped',
  );
  unsupported = {
    'primary': {'nobodyImplements'},
    'backup': {'nobodyImplements'},
    'last': {'nobodyImplements'},
  };
  var unsupportedError = false;
  try {
    await router.call('metadata', 'nobodyImplements');
  } catch (error) {
    unsupportedError = '$error'.contains('implements nobodyImplements');
  }
  expect(unsupportedError, 'clear unsupported-method error');
  unsupported = {};

  // Circuit opens after threshold failures, skips during cooldown, retries
  // after cooldown, and resets after a successful half-open trial.
  router.resetAll();
  calls.clear();
  failuresLeft = {'primary': 2};
  final first = await router.call('metadata', 'ping', source: 'primary');
  expect(first.provider == 'backup', 'first fallback');
  expect(!router.isCircuitOpen('metadata', 'primary'), 'one failure not open');
  final second = await router.call('metadata', 'ping', source: 'primary');
  expect(second.provider == 'backup', 'second fallback');
  expect(router.isCircuitOpen('metadata', 'primary'), 'opened at threshold 2');
  calls.clear();
  final third = await router.call('metadata', 'ping', source: 'primary');
  expect(third.provider == 'backup', 'open circuit skipped');
  expect(
    calls.join(',') == 'backup:ping',
    'primary not called while circuit open',
  );
  now = now.add(const Duration(seconds: 9));
  calls.clear();
  await router.call('metadata', 'ping', source: 'primary');
  expect(
    calls.join(',') == 'backup:ping',
    'still open before cooldown',
  );
  now = now.add(const Duration(seconds: 1));
  failuresLeft = {'primary': 1};
  calls.clear();
  await router.call('metadata', 'ping', source: 'primary');
  expect(
    calls.join(',') == 'primary:ping,backup:ping',
    'half-open probe attempted after cooldown',
  );
  expect(
    router.isCircuitOpen('metadata', 'primary'),
    'failed half-open probe reopens circuit',
  );
  now = now.add(const Duration(seconds: 10));
  failuresLeft = {};
  calls.clear();
  final recovered = await router.call(
    'metadata',
    'ping',
    source: 'primary',
  );
  expect(recovered.provider == 'primary', 'recovered primary answers');
  expect(
    !router.isCircuitOpen('metadata', 'primary'),
    'successful probe closes circuit',
  );
  expect(calls.join(',') == 'primary:ping', 'recovery call sequence');

  // All-open circuits fail fast with an explanation.
  router.resetAll();
  failuresLeft = {'primary': 5, 'backup': 5, 'last': 5};
  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      await router.call('metadata', 'ping');
      expect(false, 'all-failing should throw');
    } catch (error) {
      expect(
        '$error'.contains('All metadata extensions failed'),
        'all-fail error',
      );
    }
  }
  for (final provider in order) {
    expect(
      router.isCircuitOpen('metadata', provider),
      '$provider circuit open after repeated failures',
    );
  }
  calls.clear();
  try {
    await router.call('metadata', 'ping');
    expect(false, 'all-open should throw');
  } catch (error) {
    expect(
      '$error'.contains('All metadata extensions failed'),
      'all-open error',
    );
    expect(
      '$error'.contains('circuit open'),
      'all-open mentions circuit: $error',
    );
  }
  expect(calls.isEmpty, 'all-open call does not invoke providers');
  failuresLeft = {};

  // No candidates for capability.
  var emptyError = false;
  try {
    await router.call('empty', 'ping');
  } catch (error) {
    emptyError = '$error'.contains('No enabled extension provides empty');
  }
  expect(emptyError, 'empty capability error');

  print('provider router smoke OK');
}
