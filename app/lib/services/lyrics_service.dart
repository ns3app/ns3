import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../paths.dart' as paths;
import 'apple_music_auth.dart';
import 'app_log.dart';
import 'lyric_models.dart';
import 'lyrics_matching.dart';
import 'lyrics_payloads.dart';
import 'player_controller.dart';
import 'provider_guard.dart';
import 'ttml_parser.dart';

/// Optional injectable built-in provider lookup hook for tests.
typedef BuiltInLyricsFetcher = Future<SyncedLyrics?> Function(
  String providerId,
  Track track,
);

/// Exception used internally to distinguish transient provider outages/rate
/// limits (`429`, `5xx`, transport failure) from true misses (`404` / no match).
class _ProviderUnavailable implements Exception {
  final String message;
  final bool rateLimited;
  const _ProviderUnavailable(this.message, {this.rateLimited = false});

  @override
  String toString() => message;
}

/// Resolves extension-provided lyrics; injectable in tests.
typedef LyricsExtensionFetcher = Future<LyricsResult> Function(
  String trackId, {
  String? source,
  bool allowLegacyFallback,
});

/// Metadata for a manually selectable lyrics provider entry.
class LyricsProviderOption {
  final String id;
  final String label;
  final String subtitle;

  const LyricsProviderOption({
    required this.id,
    required this.label,
    required this.subtitle,
  });
}

/// Result returned when checking a specific lyrics provider.
class LyricsProviderCandidate {
  final LyricsProviderOption provider;
  final SyncedLyrics? lyrics;
  final String? unavailableReason;

  const LyricsProviderCandidate({
    required this.provider,
    this.lyrics,
    this.unavailableReason,
  });

  bool get available =>
      lyrics != null && (lyrics!.hasLyrics || lyrics!.isInstrumental);
}

/// Lyrics pipeline with TTML-first format sniffing.
///
/// Every provider response is inspected and parsed at the highest fidelity it
/// offers: Apple TTML (word/syllable + background vocals + duet agents) →
/// Enhanced/standard LRC (line + word) → plain text. Results are cached with
/// in-flight de-duplication and a short negative cache so failed lookups never
/// re-run the whole provider chain on every remount.
class LyricsService {
  LyricsService._({
    String? baseDirectory,
    LyricsExtensionFetcher? extensionFetcher,
    bool Function(String source)? skipBuiltInFallback,
    BuiltInLyricsFetcher? builtInFetcher,
    Duration? priorityGrace,
  })  : _baseDirOverride = baseDirectory,
        _extensionFetcher = extensionFetcher,
        _skipBuiltInFallback = skipBuiltInFallback,
        _builtInFetcher = builtInFetcher,
        _priorityGrace = priorityGrace ?? const Duration(seconds: 5);

  static final LyricsService instance = LyricsService._();

  /// Isolated service instance for tests (disk cache under [baseDirectory] and
  /// no cross-test memory state).
  @visibleForTesting
  factory LyricsService.test({
    String? baseDirectory,
    LyricsExtensionFetcher? extensionFetcher,
    bool Function(String source)? skipBuiltInFallback,
    BuiltInLyricsFetcher? builtInFetcher,
    Duration? priorityGrace,
  }) =>
      LyricsService._(
        baseDirectory: baseDirectory,
        extensionFetcher: extensionFetcher,
        skipBuiltInFallback: skipBuiltInFallback,
        builtInFetcher: builtInFetcher,
        priorityGrace: priorityGrace,
      );

  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  static const Duration _netTimeout = Duration(seconds: 7);
  static const Duration _missTtl = Duration(minutes: 5);
  static const Duration _unavailableCooldown = Duration(seconds: 2);
  static const Duration _rateLimitCooldown = Duration(seconds: 60);
  static const int _maxNegative = 500;
  static const int _maxConcurrentProviders = 3;

  /// Default built-in lyrics provider priority fallback (`1..10`).
  static const List<String> defaultProviderIds = [
    'apple_music',
    'betterlyrics',
    'lrcred',
    'lyricsplus',
    'zarz',
    'lrclib',
    'musixmatch',
    'qqmusic',
    'netease',
    'kugou',
  ];

  /// Optional built-in providers users can enable & reorder in Settings.
  static const List<String> extraProviderIds = [
    'spotify',
    'youtube',
    'genius',
    'lyricsovh',
    'deezer',
  ];

  /// Complete metadata catalog for all configurable built-in providers.
  static const List<LyricsProviderOption> allBuiltInProviders = [
    LyricsProviderOption(
      id: 'apple_music',
      label: 'Apple Music',
      subtitle: 'Word-synced Apple Music lyrics (Paxsenix)',
    ),
    LyricsProviderOption(
      id: 'betterlyrics',
      label: 'BetterLyrics',
      subtitle: 'Cached word-by-word Apple TTML',
    ),
    LyricsProviderOption(
      id: 'lrcred',
      label: 'lrc.red',
      subtitle: 'TTML / ELRC / LRC via title & artist search',
    ),
    LyricsProviderOption(
      id: 'lyricsplus',
      label: 'LyricsPlus',
      subtitle: 'Karaoke syllable lyrics (KPOE v2)',
    ),
    LyricsProviderOption(
      id: 'zarz',
      label: 'Zarz-LRC',
      subtitle: 'Apple Music TTML / v1 JSON / ELRC / LRC',
    ),
    LyricsProviderOption(
      id: 'lrclib',
      label: 'LRCLIB',
      subtitle: 'Open-source synced / plain lyrics',
    ),
    LyricsProviderOption(
      id: 'musixmatch',
      label: 'Musixmatch',
      subtitle: 'Word-synced Musixmatch lyrics',
    ),
    LyricsProviderOption(
      id: 'qqmusic',
      label: 'QQ Music',
      subtitle: 'Direct QQ Music synced lyrics',
    ),
    LyricsProviderOption(
      id: 'netease',
      label: 'Netease',
      subtitle: 'NetEase Cloud Music lyrics',
    ),
    LyricsProviderOption(
      id: 'kugou',
      label: 'Kugou',
      subtitle: 'Direct Kugou synced lyrics',
    ),
    LyricsProviderOption(
      id: 'spotify',
      label: 'Spotify',
      subtitle: 'Spotify synced lyrics',
    ),
    LyricsProviderOption(
      id: 'youtube',
      label: 'YouTube',
      subtitle: 'YouTube lyrics via decorated matching',
    ),
    LyricsProviderOption(
      id: 'genius',
      label: 'Genius',
      subtitle: 'Direct Genius annotated lyrics',
    ),
    LyricsProviderOption(
      id: 'lyricsovh',
      label: 'lyrics.ovh',
      subtitle: 'Plain text lyrics',
    ),
    LyricsProviderOption(
      id: 'deezer',
      label: 'Deezer',
      subtitle: 'Deezer synced lyrics (Deezer IDs only)',
    ),
  ];

  static LyricsProviderOption? providerOptionById(String id) {
    for (final p in allBuiltInProviders) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Normalizes a saved provider ID list, preserving valid unique IDs.
  static List<String> normalizeProviderIds(Iterable<String> raw) {
    final valid = {
      ...defaultProviderIds,
      ...extraProviderIds,
    };
    final seen = <String>{};
    final out = <String>[];
    for (final item in raw) {
      final low = item.trim().toLowerCase();
      final mapped = low;
      if (valid.contains(mapped) && seen.add(mapped)) {
        out.add(mapped);
      }
    }
    return out.isEmpty ? List<String>.of(defaultProviderIds) : out;
  }

  final String? _baseDirOverride;
  final LyricsExtensionFetcher? _extensionFetcher;
  final bool Function(String source)? _skipBuiltInFallback;
  final BuiltInLyricsFetcher? _builtInFetcher;
  final Duration _priorityGrace;
  Directory? _cacheDirCache;
  Future<void> _diskTail = Future<void>.value();
  final Set<String> _diskChecked = {};
  int _epoch = 0;
  final Map<String, int> _keyEpochs = {};

  List<String> _preferredProviders = List<String>.of(defaultProviderIds);
  bool _preferBestTiming = true;
  final Map<String, DateTime> _providerCooldownUntil = {};
  String _appleToken = '';
  Future<String?>? _appleTokenInflight;

  List<String> get preferredProviders => List.unmodifiable(_preferredProviders);
  bool get preferBestTiming => _preferBestTiming;

  /// Updates the built-in provider priority order and clears stale caches &
  /// cooldowns so subsequent lookups use the new order immediately.
  void setPreferredProviders(List<String> ids) {
    final next = normalizeProviderIds(ids);
    final changed = !listEquals(next, _preferredProviders);
    _preferredProviders = next;
    _providerCooldownUntil.clear();
    if (changed) {
      _epoch++;
      _cache.clear();
      _misses.clear();
      _diskChecked.clear();
      _pronunciationCache.clear();
      _translationCache.clear();
    }
  }

  /// When true (default), format fallback strictly prefers
  /// `TTML -> ELRC -> LRC -> Plain`; priority order breaks ties.
  set preferBestTiming(bool value) {
    if (_preferBestTiming == value) return;
    _preferBestTiming = value;
    _epoch++;
    _cache.clear();
    _misses.clear();
    _diskChecked.clear();
    _pronunciationCache.clear();
    _translationCache.clear();
  }

  /// Clears in-memory caches and provider cooldowns (e.g. from Settings).
  void clearMemoryCache() {
    _epoch++;
    _cache.clear();
    _misses.clear();
    _diskChecked.clear();
    _pronunciationCache.clear();
    _translationCache.clear();
    _providerCooldownUntil.clear();
  }

  /// Source-scoped identity key so the same track id from different providers
  /// cannot poison each other's lyrics cache.
  static String cacheKey(String trackId, {String source = ''}) =>
      source.isEmpty ? trackId : '$source|$trackId';

  static final RegExp _urduArabicRegex = RegExp(
    r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
  );

  static final RegExp _nonSpacingMarksRegex = RegExp(
    r'[\u0610-\u061A\u0640\u064B-\u065F\u0670\u06D6-\u06ED\u200B-\u200F\uFEFF]',
  );

  static final RegExp _controlNoiseRegex =
      RegExp(r'[\u200E\u200F\u202A-\u202E\uFEFF]');

  static final RegExp _nonLatinRegex = RegExp(
    r'[\u0370-\u03FF\u0400-\u04FF\u0590-\u05FF\u0600-\u06FF\u0750-\u077F'
    r'\u08A0-\u08FF\u0900-\u0D7F\u0E00-\u0E7F\u3040-\u30FF\u3400-\u9FFF'
    r'\uAC00-\uD7AF\uFB50-\uFDFF\uFE70-\uFEFF]',
  );

  static final RegExp _lrcStampRegex =
      RegExp(r'\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]');

  final Map<String, SyncedLyrics> _cache = {};
  final Map<String, Future<SyncedLyrics>> _inflight = {};
  final Map<String, DateTime> _misses = {};
  final Map<String, List<String>> _pronunciationCache = {};
  final Map<String, List<String>> _translationCache = {};
  final Map<String, Future<List<String>?>> _alignedInflight = {};

  static bool hasNonLatinScript(String text) => _nonLatinRegex.hasMatch(text);

  String cleanTitle(String raw) => LyricsMatching.simplifyTrack(raw);

  String primaryArtist(String raw) => LyricsMatching.primaryArtist(raw);

  Future<SyncedLyrics> load(Track track) async {
    final key = cacheKey(track.id, source: track.source);
    final cached = _cache[key];
    if (cached != null) return cached;

    final pending = _inflight[key];
    if (pending != null) return pending;

    final missedAt = _misses[key];
    if (missedAt != null && DateTime.now().difference(missedAt) < _missTtl) {
      return const SyncedLyrics();
    }

    // Heuristic: answer obvious instrumental titles immediately.
    if (LyricsMatching.isLikelyInstrumental(track.name)) {
      const inst = SyncedLyrics(
        isInstrumental: true,
        source: 'Heuristic: Instrumental',
      );
      _cache[key] = inst;
      _misses.remove(key);
      _trimCaches();
      return inst;
    }

    final startEpoch = _epoch;
    final startKeyEpoch = _keyEpochs[key] ?? 0;
    final existing = _inflight[key];
    if (existing != null) return existing;
    late final Future<SyncedLyrics> future;
    future =
        _loadOrResolve(track, key, startEpoch, startKeyEpoch).whenComplete(() {
      if (identical(_inflight[key], future)) {
        _inflight.remove(key);
      }
    });
    _inflight[key] = future;
    return future;
  }

  Future<SyncedLyrics> _loadOrResolve(
    Track track,
    String key,
    int startEpoch,
    int startKeyEpoch,
  ) async {
    bool isStale() =>
        startEpoch != _epoch || startKeyEpoch != (_keyEpochs[key] ?? 0);

    // Offline/restart cache: reuse persisted LRC before any network call.
    // Online-only Apple Music lyrics stay in memory and are never persisted.
    if (!track.id.startsWith('local:') && !isOnlineOnlySource(track.source)) {
      final disk = await _readDisk(key);
      if (isStale()) return _cache[key] ?? const SyncedLyrics();
      if (disk != null && disk.trim().isNotEmpty) {
        final built = _build(disk, 'Cached lyrics', track);
        if (built != null && (built.hasLyrics || built.isInstrumental)) {
          _cache[key] = built;
          _misses.remove(key);
          _trimCaches();
          return built;
        }
      }
    }

    final result = await _resolve(track);
    if (isStale()) return _cache[key] ?? result;
    if (result.hasLyrics || result.isInstrumental) {
      _cache[key] = result;
      _misses.remove(key);
      _trimCaches();
      if (!track.id.startsWith('local:') && !isOnlineOnlySource(track.source)) {
        final serialized = result.toLrc();
        if (serialized.trim().isNotEmpty) {
          unawaited(_writeDisk(key, serialized));
        }
      }
    } else {
      _misses[key] = DateTime.now();
    }
    return result;
  }

  /// Synchronous cache lookup for frame-0 lyrics rendering.
  SyncedLyrics? peekCached(String trackId, {String source = ''}) =>
      _cache[cacheKey(trackId, source: source)];

  /// Clear a negative (miss) cache entry, e.g. after metadata enrichment
  /// supplied an exact Apple Music id / ISRC for a better lookup.
  void invalidateMiss(Track track) {
    _misses.remove(cacheKey(track.id, source: track.source));
  }

  /// Synchronous pronunciation cache lookup for frame-0 rendering.
  List<String>? peekPronunciation(String trackId, {String source = ''}) =>
      _pronunciationCache[cacheKey(trackId, source: source)];

  /// Preloads lyrics (and plain-ASCII pronunciation for non-Latin songs) into
  /// memory without blocking playback or duplicating in-flight HTTP calls.
  Future<void> prefetch(Track track) async {
    if (track.id.isEmpty || track.id.startsWith('local:')) return;
    // Apple Music is online-only and shared-account API calls must stay
    // minimal; load lyrics on demand when the lyrics view is actually open.
    if (isAppleMusicSource(track.source)) return;
    final data = await load(track);
    if (data.hasLyrics && hasNonLatinScript(data.plainText)) {
      await pronounce(track.id, data, source: track.source);
    }
  }

  /// Writes `<audio basename>.lrc` next to a downloaded audio file. Returns
  /// the sidecar file, or `null` when there are no lyrics to write.
  Future<File?> writeLrcSidecar({
    required String directory,
    required String audioFileName,
    required SyncedLyrics lyrics,
  }) async {
    if (!lyrics.hasLyrics && !lyrics.isInstrumental) return null;
    final text = lyrics.toLrc();
    if (text.trim().isEmpty) return null;
    final dot = audioFileName.lastIndexOf('.');
    final base = dot > 0 ? audioFileName.substring(0, dot) : audioFileName;
    final sidecar = File(
      '$directory${Platform.pathSeparator}$base.lrc',
    );
    await sidecar.writeAsString(text, flush: true);
    return sidecar;
  }

  /// Await pending disk cache writes (tests/teardown).
  @visibleForTesting
  Future<void> flushDisk() => _diskTail;

  /// Manually selectable lyrics providers ordered by the user's configured
  /// priority first, then disabled extras, then installed extension.
  List<LyricsProviderOption> providersFor(Track track) {
    final hasDeezerId = LyricsPayloads.deezerId(track.id).isNotEmpty;
    final seen = <String>{};
    final out = <LyricsProviderOption>[];
    for (final id in [
      ..._preferredProviders,
      ...defaultProviderIds,
      ...extraProviderIds
    ]) {
      if (!seen.add(id)) continue;
      if (id == 'deezer' && !hasDeezerId) continue;
      final option = providerOptionById(id);
      if (option != null) out.add(option);
    }
    out.add(
      LyricsProviderOption(
        id: 'extension',
        label: track.source.isNotEmpty ? track.source : 'Extension',
        subtitle: 'Installed lyrics extension',
      ),
    );
    return out;
  }

  /// Fetches lyrics directly from a single named provider without overwriting
  /// the active cache, negative cache, cooldown, or racing other providers.
  Future<LyricsProviderCandidate> fetchFromProvider(
    Track track,
    LyricsProviderOption provider,
  ) async {
    try {
      SyncedLyrics? result;
      if (provider.id == 'extension') {
        if (track.source.isNotEmpty) {
          result = await _fetchExtension(track, source: track.source);
        }
        result ??= await _fetchExtension(
          track,
          source: null,
          allowLegacyFallback: true,
        );
      } else {
        result = await _fetchBuiltInWithRetry(provider.id, track);
      }
      if (result != null && (result.hasLyrics || result.isInstrumental)) {
        _providerCooldownUntil.remove(provider.id);
        return LyricsProviderCandidate(provider: provider, lyrics: result);
      }
      return LyricsProviderCandidate(
        provider: provider,
        unavailableReason: 'Not found',
      );
    } catch (e) {
      AppLog.instance.debug(
        'lyrics',
        'provider ${provider.id} manual fetch failed: $e',
      );
      return LyricsProviderCandidate(
        provider: provider,
        unavailableReason: e is _ProviderUnavailable && e.rateLimited
            ? 'Rate limited'
            : 'Lookup failed',
      );
    }
  }

  /// Persists the user's manually chosen lyrics for [track], invalidating
  /// cached pronunciations/translations derived from the previous provider.
  void selectLyrics(Track track, SyncedLyrics chosen) {
    final key = cacheKey(track.id, source: track.source);
    _keyEpochs[key] = (_keyEpochs[key] ?? 0) + 1;
    _cache[key] = chosen;
    _misses.remove(key);
    _pronunciationCache.remove(key);
    _translationCache.remove(key);
    _trimCaches();
    if (!track.id.startsWith('local:') && !isOnlineOnlySource(track.source)) {
      final serialized = chosen.toLrc();
      if (serialized.trim().isNotEmpty) {
        unawaited(_writeDisk(key, serialized));
      }
    }
  }

  Future<SyncedLyrics> _resolve(Track track) async {
    SyncedLyrics? lowFidelity;

    // 1. The track's own provider is preferred when it has a lyrics hook.
    if (track.source.isNotEmpty) {
      final built = await _fetchExtension(track, source: track.source);
      if (built != null) {
        if (built.isSynced || built.isInstrumental) return built;
        lowFidelity = built;
      }
    }

    final skipBuiltIns =
        track.source.isNotEmpty && _shouldSkipBuiltIns(track.source);
    if (!skipBuiltIns) {
      final raced = await _raceBuiltIns(track);
      if (raced != null && (raced.hasLyrics || raced.isInstrumental)) {
        return raced;
      }
    }

    // 2. Legacy / cross-extension fallback (plain getLyrics chain).
    if (lowFidelity == null) {
      final built = await _fetchExtension(
        track,
        source: null,
        allowLegacyFallback: true,
      );
      if (built != null) return built;
    }

    return lowFidelity ?? const SyncedLyrics();
  }

  /// Concurrent provider race:
  /// - Runs up to 3 providers concurrently, skipping providers on cooldown.
  /// - Ranks results by [LyricTimingRank] (`word > line > plain > instrumental`)
  ///   when [preferBestTiming] is true; priority order breaks ties.
  /// - Holds up to [_priorityGrace] (5s) after a result arrives so a higher
  ///   priority or better-timed provider still in flight can win.
  Future<SyncedLyrics?> _raceBuiltIns(Track track) async {
    final now = DateTime.now();
    _providerCooldownUntil.removeWhere((_, until) => !now.isBefore(until));
    final order = _preferredProviders;
    final candidates = <({int index, String id})>[
      for (var i = 0; i < order.length; i++)
        if (!_providerCooldownUntil.containsKey(order[i]))
          (index: i, id: order[i]),
    ];
    if (candidates.isEmpty) return null;

    final completer = Completer<SyncedLyrics?>();
    final completed = List<bool>.filled(order.length, false);
    var nextCursor = 0;
    var activeWorkers = 0;
    var closed = false;

    ({LyricTimingRank? rank, int index, SyncedLyrics lyrics})? best;
    Timer? graceTimer;

    void finish(SyncedLyrics? value) {
      if (closed) return;
      closed = true;
      graceTimer?.cancel();
      if (!completer.isCompleted) completer.complete(value);
    }

    void maybeComplete() {
      if (closed) return;
      final currentBest = best;
      if (currentBest != null) {
        final laterCanWin = currentBest.rank != null &&
            currentBest.rank! < LyricTimingRank.ttml;
        final pendingCouldBeat = candidates.any(
          (c) =>
              !completed[c.index] &&
              (c.index < currentBest.index || laterCanWin),
        );
        if (!pendingCouldBeat) {
          finish(currentBest.lyrics);
          return;
        }
      }
      if (activeWorkers == 0 && nextCursor >= candidates.length) {
        finish(best?.lyrics);
      }
    }

    void spawnWorker() {
      if (closed || nextCursor >= candidates.length) return;
      final c = candidates[nextCursor++];
      activeWorkers++;
      unawaited(() async {
        try {
          final lyrics = await _fetchBuiltInWithRetry(c.id, track);
          if (lyrics != null && (lyrics.hasLyrics || lyrics.isInstrumental)) {
            _providerCooldownUntil.remove(c.id);
            if (!closed) {
              final rank =
                  _preferBestTiming ? LyricsMatching.timingRank(lyrics) : null;
              final better = best == null ||
                  ((rank?.value ?? -1) > (best!.rank?.value ?? -1)) ||
                  ((rank?.value ?? -1) == (best!.rank?.value ?? -1) &&
                      c.index < best!.index);
              if (better) {
                best = (rank: rank, index: c.index, lyrics: lyrics);
                graceTimer?.cancel();
                graceTimer = Timer(_priorityGrace, () => finish(best?.lyrics));
              }
            }
          }
        } on _ProviderUnavailable catch (err) {
          final cd =
              err.rateLimited ? _rateLimitCooldown : _unavailableCooldown;
          _providerCooldownUntil[c.id] = DateTime.now().add(cd);
          AppLog.instance.debug(
            'lyrics',
            '${c.id} unavailable (${cd.inSeconds}s cooldown): $err',
          );
        } catch (err) {
          AppLog.instance.debug('lyrics', '${c.id} lookup failed: $err');
        } finally {
          completed[c.index] = true;
          activeWorkers--;
          maybeComplete();
          if (!closed) spawnWorker();
        }
      }());
    }

    final workerCount = candidates.length < _maxConcurrentProviders
        ? candidates.length
        : _maxConcurrentProviders;
    for (var i = 0; i < workerCount; i++) {
      spawnWorker();
    }
    return completer.future;
  }

  /// Applies the retry rule per provider:
  /// - `lrclib` & `lrcred`: preserve every credited artist & version marker.
  /// - Others: try `primaryArtist`, then full artist string, then simplified
  ///   title for `netease`, `spotify`, `youtube`, `kugou`, `genius`, `lyricsplus`.
  Future<SyncedLyrics?> _fetchBuiltInWithRetry(
    String providerId,
    Track track,
  ) async {
    final injected = _builtInFetcher;
    if (injected != null) return injected(providerId, track);

    if (providerId == 'lrclib' || providerId == 'lrcred') {
      return _fetchBuiltInOnce(providerId, track);
    }

    final primary = LyricsMatching.primaryArtist(track.artists);
    final primaryDiffers = primary != track.artists.trim();
    final simplified = LyricsMatching.simplifyTrack(track.name);

    final primaryTrack =
        primaryDiffers ? track.copyWith(artists: primary) : track;
    var res = await _fetchBuiltInOnce(providerId, primaryTrack);
    if (res != null && (res.hasLyrics || res.isInstrumental)) return res;

    if (primaryDiffers) {
      res = await _fetchBuiltInOnce(providerId, track);
      if (res != null && (res.hasLyrics || res.isInstrumental)) return res;
    }

    const simplifyRetrySet = {
      'netease',
      'spotify',
      'youtube',
      'kugou',
      'genius',
      'lyricsplus',
    };
    if (simplified.isNotEmpty &&
        simplified.toLowerCase() != track.name.trim().toLowerCase() &&
        simplifyRetrySet.contains(providerId)) {
      res = await _fetchBuiltInOnce(
        providerId,
        primaryTrack.copyWith(name: simplified),
      );
      if (res != null && (res.hasLyrics || res.isInstrumental)) return res;
    }
    return null;
  }

  Future<SyncedLyrics?> _fetchBuiltInOnce(String providerId, Track track) {
    switch (providerId) {
      case 'lrcred':
        return _fetchLrcRed(track);
      case 'apple_music':
        return _fetchAppleMusicPax(track);
      case 'zarz':
        return _fetchZarz(track);
      case 'betterlyrics':
        return _fetchBetterLyrics(track);
      case 'lyricsplus':
        return _fetchLyricsPlus(track);
      case 'lrclib':
        return _fetchLrcLib(track);
      case 'netease':
        return _fetchNetease(track);
      case 'musixmatch':
        return _fetchMusixmatch(track);
      case 'qqmusic':
        return _fetchQqMusic(track);
      case 'kugou':
        return _fetchKugou(track);
      case 'spotify':
        return _fetchSpotify(track);
      case 'deezer':
        return _fetchDeezer(track);
      case 'youtube':
        return _fetchYouTube(track);
      case 'genius':
        return _fetchGenius(track);
      case 'lyricsovh':
        return _fetchLyricsOvh(track);
      default:
        return Future.value(null);
    }
  }

  Future<LyricsResult> _providerLyrics(
    String trackId, {
    String? source,
    required bool allowLegacyFallback,
  }) {
    final injected = _extensionFetcher;
    if (injected != null) {
      return injected(
        trackId,
        source: source,
        allowLegacyFallback: allowLegacyFallback,
      );
    }
    return PlayerController.instance.fetchLyrics(
      trackId,
      source: source,
      allowLegacyFallback: allowLegacyFallback,
    );
  }

  bool _shouldSkipBuiltIns(String source) {
    final injected = _skipBuiltInFallback;
    if (injected != null) return injected(source);
    return PlayerController.instance.shouldSkipBuiltInFallback(source);
  }

  Future<SyncedLyrics?> _fetchExtension(
    Track track, {
    String? source,
    bool allowLegacyFallback = false,
  }) async {
    try {
      final ext = await _providerLyrics(
        track.id,
        source: source,
        allowLegacyFallback: allowLegacyFallback,
      );
      if (ext.success && ext.lyrics.trim().isNotEmpty) {
        return _build(
          ext.lyrics,
          ext.source.isNotEmpty ? ext.source : 'Lyrics',
          track,
        );
      }
    } catch (e) {
      AppLog.instance.debug('lyrics', 'extension lyrics lookup failed: $e');
    }
    return null;
  }

  Future<Directory> _cacheDir() async {
    final existing = _cacheDirCache;
    if (existing != null) return existing;
    final base = _baseDirOverride ?? await paths.filesDir();
    final dir = Directory('$base${Platform.pathSeparator}lyrics_cache');
    _cacheDirCache = dir;
    return dir;
  }

  String _cacheFileName(String key) {
    final safe = key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final trimmed = safe.length > 80 ? safe.substring(0, 80) : safe;
    var hash = 2166136261;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 16777619) & 0xffffffff;
    }
    return '${trimmed}_${hash.toRadixString(16).padLeft(8, '0')}.lrc';
  }

  Future<String?> _readDisk(String key) async {
    if (!_diskChecked.add(key)) return null;
    try {
      final dir = await _cacheDir();
      final file =
          File('${dir.path}${Platform.pathSeparator}${_cacheFileName(key)}');
      if (!await file.exists()) return null;
      return await file.readAsString();
    } catch (error) {
      AppLog.instance.debug('lyrics', 'disk cache read skipped: $error');
      return null;
    }
  }

  Future<void> _writeDisk(String key, String text) {
    _diskTail = _diskTail.then<void>((_) {}, onError: (_) {}).then((_) async {
      try {
        final dir = await _cacheDir();
        await dir.create(recursive: true);
        final file = File(
          '${dir.path}${Platform.pathSeparator}${_cacheFileName(key)}',
        );
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(file.path);
      } catch (error) {
        AppLog.instance.debug('lyrics', 'disk cache write skipped: $error');
      }
    });
    return _diskTail;
  }

  void _trimCaches() {
    while (_cache.length > 80) {
      _cache.remove(_cache.keys.first);
    }
    while (_pronunciationCache.length > 80) {
      _pronunciationCache.remove(_pronunciationCache.keys.first);
    }
    while (_translationCache.length > 80) {
      _translationCache.remove(_translationCache.keys.first);
    }
    while (_misses.length > _maxNegative) {
      _misses.remove(_misses.keys.first);
    }
  }

  /// Sniffs the raw payload and parses at the highest fidelity available.
  SyncedLyrics? _build(String raw, String source, Track track) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    if (TtmlParser.looksLikeTtml(trimmed)) {
      final ttml = TtmlParser.parse(
        trimmed,
        totalDurationMs: track.durationMs,
        source: source,
      );
      if (ttml == null || ttml.lines.isEmpty) return null;
      return ttml.copyWith(
        lines: _withInstrumentalGaps(ttml.lines, track.durationMs),
        source: '$source • TTML',
      );
    }

    if (_lrcStampRegex.hasMatch(trimmed)) {
      final lines = parseLrc(trimmed, totalDurationMs: track.durationMs);
      if (lines.isEmpty) return null;
      final hasWordTags =
          RegExp(r'</?\d+:\d{2}(?:[.:]\d{1,3})?>').hasMatch(trimmed);
      return SyncedLyrics(
        lines: lines,
        isSynced: true,
        source: source,
        timing: hasWordTags ? LyricTiming.word : LyricTiming.line,
      );
    }

    final plain = _buildPlainLines(trimmed);
    if (plain.isEmpty) return null;
    return SyncedLyrics(
      lines: plain,
      isSynced: false,
      source: source,
      timing: LyricTiming.none,
    );
  }

  /// Apple-style breathing-dot markers for genuine instrumental breaks in
  /// TTML sources (the LRC parser inserts its own while scanning).
  List<LyricLine> _withInstrumentalGaps(List<LyricLine> lines, int totalMs) {
    final lead = lines.where((l) => l.isLead && !l.isInstrumentalGap).toList();
    if (lead.length < 2) return lines;

    final gaps = <LyricLine>[];
    for (var i = 0; i < lead.length - 1; i++) {
      final cur = lead[i];
      final next = lead[i + 1];
      final speakEnd = cur.words.isNotEmpty ? cur.words.last.endMs : cur.endMs;
      final gap = next.startMs - speakEnd;
      final minGap = cur.words.isNotEmpty ? 6000 : 7000;
      if (gap >= minGap) {
        gaps.add(
          LyricLine(
            startMs: speakEnd,
            endMs: next.startMs,
            text: '♪',
            words: const [],
            isInstrumentalGap: true,
          ),
        );
      }
    }
    if (gaps.isEmpty) return lines;

    final merged = [...lines, ...gaps]
      ..sort((a, b) => a.startMs.compareTo(b.startMs));
    return merged;
  }

  /// Fetches Apple's anonymous web catalog token (cached & coalesced across
  /// simultaneous lookups) for exact catalog ID resolution.
  Future<String?> _getAppleToken(HttpClient client,
      {bool force = false}) async {
    // Shared-owner builds must not scrape or call Apple's web catalog in the
    // background.
    if (AppleMusicAuthService.hasSharedOwnerSession) {
      return null;
    }
    if (!force && _appleToken.isNotEmpty) return _appleToken;
    if (!force && _appleTokenInflight != null) return _appleTokenInflight;
    final future = () async {
      try {
        final page = await _getResponse(
          client,
          Uri.https('beta.music.apple.com', '/'),
          timeout: const Duration(seconds: 12),
        );
        if (page.status != 200 || page.body == null) return null;
        final scriptMatch =
            RegExp(r'/assets/index~[^"' "'" r' <]+\.js').firstMatch(page.body!);
        if (scriptMatch == null) return null;
        final script = await _getResponse(
          client,
          Uri.parse('https://beta.music.apple.com${scriptMatch.group(0)}'),
          timeout: const Duration(seconds: 12),
        );
        if (script.status != 200 || script.body == null) return null;
        final tokMatch =
            RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+')
                .firstMatch(script.body!);
        if (tokMatch == null) return null;
        _appleToken = tokMatch.group(0)!;
        return _appleToken;
      } catch (_) {
        return null;
      } finally {
        _appleTokenInflight = null;
      }
    }();
    _appleTokenInflight = future;
    return future;
  }

  /// Resolves an Apple Music song ID via Apple's storefront catalog API (exact
  /// catalog logic with 401 refresh & `LyricsMatching.score`), falling back to
  /// iTunes Search when the web token is unavailable.
  Future<String?> _resolveAppleSongId(HttpClient client, Track track) async {
    final known = track.appleMusicId.trim();
    if (known.isNotEmpty) return known;

    // Shared-owner builds must not issue background Apple catalog requests
    // from the built-in lyrics providers.
    if (AppleMusicAuthService.hasSharedOwnerSession) {
      return null;
    }

    final title = cleanTitle(track.name);
    final artist = primaryArtist(track.artists);
    final query = artist.isNotEmpty ? '$title $artist' : title;
    final durSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
    if (query.trim().isEmpty) return null;

    Future<String?> searchCatalog(String token) async {
      final res = await _getResponse(
        client,
        Uri.https('amp-api.music.apple.com', '/v1/catalog/us/search', {
          'term': query.trim(),
          'types': 'songs',
          'limit': '25',
          'l': 'en-US',
          'platform': 'web',
          'format[resources]': 'map',
          'include[songs]': 'artists',
          'extend': 'artistUrl',
        }),
        headers: {
          'Authorization': 'Bearer $token',
          'Origin': 'https://music.apple.com',
          'Referer': 'https://music.apple.com/',
          'Accept': 'application/json',
          'x-apple-renewal': 'true',
        },
        timeout: const Duration(seconds: 12),
      );
      if (res.status == 401) return '__401__';
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) return null;
      final data = jsonDecode(res.body!);
      if (data is! Map) return null;
      final songIds = ((data['results'] as Map?)?['songs'] as Map?)?['data'];
      final resources = ((data['resources'] as Map?)?['songs']);
      if (songIds is! List || resources is! Map) return null;
      final candidates =
          <({String id, String title, String artist, double dur})>[];
      for (final raw in songIds) {
        if (raw is! Map || raw['id'] == null) continue;
        final id = '${raw['id']}';
        final attrs = (resources[id] as Map?)?['attributes'];
        if (attrs is! Map) continue;
        final candDur =
            ((attrs['durationInMillis'] as num?)?.toDouble() ?? 0) / 1000.0;
        candidates.add((
          id: id,
          title: '${attrs['name'] ?? ''}',
          artist: '${attrs['artistName'] ?? ''}',
          dur: candDur,
        ));
      }
      final best = LyricsMatching.selectBest(
        candidates,
        fields: (c) => (
          title: c.title,
          artist: c.artist,
          durationSec: c.dur,
          allowed: LyricsMatching.matchesTrack(
            candidateTitle: c.title,
            candidateArtist: c.artist,
            candidateDurationSec: c.dur,
            title: track.name,
            artist: track.artists,
            durationSec: durSec,
          ),
        ),
        title: track.name,
        artist: track.artists,
        durationSec: durSec,
      );
      return best?.id;
    }

    var token = await _getAppleToken(client);
    if (token != null && token.isNotEmpty) {
      var found = await searchCatalog(token);
      if (found == '__401__') {
        if (_appleToken == token) _appleToken = '';
        token = await _getAppleToken(client, force: true);
        found = token != null ? await searchCatalog(token) : null;
      }
      if (found != null && found != '__401__' && found.isNotEmpty) return found;
    }

    // Fallback: keyless iTunes Search API.
    if (AppleMusicAuthService.hasSharedOwnerSession) {
      return null;
    }
    final terms = <String>[if (artist.isNotEmpty) '$title $artist', title];
    for (final term in terms) {
      final res = await _getJson(
        client,
        Uri.https('itunes.apple.com', '/search', {
          'term': term,
          'entity': 'song',
          'limit': '10',
        }),
      );
      if (res is! Map || res['results'] is! List) continue;
      final list = (res['results'] as List).whereType<Map>().toList();
      final best = LyricsMatching.selectBest<Map>(
        list,
        fields: (m) {
          final candTitle = '${m['trackName'] ?? ''}';
          final candArtist = '${m['artistName'] ?? ''}';
          final candDur =
              ((m['trackTimeMillis'] as num?)?.toDouble() ?? 0) / 1000.0;
          return (
            title: candTitle,
            artist: candArtist,
            durationSec: candDur,
            allowed: m['trackId'] != null &&
                LyricsMatching.matchesTrack(
                  candidateTitle: candTitle,
                  candidateArtist: candArtist,
                  candidateDurationSec: candDur,
                  title: track.name,
                  artist: track.artists,
                  durationSec: durSec,
                ),
          );
        },
        title: track.name,
        artist: track.artists,
        durationSec: durSec,
      );
      if (best != null && best['trackId'] != null) return '${best['trackId']}';
    }
    return null;
  }

  Future<SyncedLyrics?> _fetchAppleMusicPax(Track track) async {
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final appleId = await _resolveAppleSongId(client, track);
      if (appleId == null || appleId.isEmpty) return null;
      final res = await _getResponse(
        client,
        Uri.https(
            'lyrics.paxsenix.org', '/apple-music/lyrics', {'id': appleId}),
        timeout: const Duration(seconds: 12),
      );
      if (res.status == 404) return null;
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) {
        throw _ProviderUnavailable('HTTP ${res.status}');
      }
      final raw = res.body!.trim();
      if (raw.isEmpty || raw.startsWith('<!')) {
        throw const _ProviderUnavailable('invalid apple music payload');
      }
      final err = LyricsPayloads.detectPayloadError(raw);
      if (err != null) {
        if (LyricsPayloads.isNotFoundMessage(err)) return null;
        throw _ProviderUnavailable(err);
      }
      final formatted = LyricsPayloads.formatApple(raw);
      if (formatted == null || formatted.isEmpty) return null;
      return _build(formatted, 'Apple Music', track);
    } finally {
      client.close(force: true);
    }
  }

  Future<SyncedLyrics?> _fetchZarz(Track track) async {
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final appleId = await _resolveAppleSongId(client, track);
      if (appleId == null || appleId.isEmpty) return null;

      // 1) TTML carries syllable timings, bg vocals, and duet agents.
      final ttmlRes = await _getResponse(
        client,
        Uri.https('api.zarz.moe', '/apple-music/lyrics', {
          'id': appleId,
          'format': 'ttml',
        }),
        timeout: const Duration(seconds: 15),
      );
      if (ttmlRes.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (ttmlRes.status == 200 &&
          ttmlRes.body != null &&
          ttmlRes.body!.isNotEmpty) {
        final built = _build(ttmlRes.body!, 'Zarz-LRC', track);
        if (built != null && (built.hasLyrics || built.isInstrumental)) {
          return built;
        }
      }

      // 2) `v=1` JSON path preserves background groups & exact
      // word boundaries better than Zarz's flattened ELRC export.
      final v1Res = await _getResponse(
        client,
        Uri.https('api.zarz.moe', '/apple-music/lyrics', {
          'id': appleId,
          'v': '1',
        }),
        timeout: const Duration(seconds: 15),
      );
      if (v1Res.status == 200 && v1Res.body != null && v1Res.body!.isNotEmpty) {
        final formatted = LyricsPayloads.formatZarzLrcApple(v1Res.body!);
        if (formatted != null && formatted.isNotEmpty) {
          final built = _build(formatted, 'Zarz-LRC', track);
          if (built != null && (built.hasLyrics || built.isInstrumental)) {
            return built;
          }
        }
      }

      // 3) Legacy ELRC / LRC / plain fallbacks.
      for (final fmt in const ['elrc', 'lrc', 'plain']) {
        final text = await _getText(
          client,
          Uri.https('api.zarz.moe', '/apple-music/lyrics', {
            'id': appleId,
            'format': fmt,
          }),
        );
        if (text == null || text.isEmpty) continue;
        final built = _build(text, 'Zarz-LRC', track);
        if (built != null && (built.hasLyrics || built.isInstrumental)) {
          return built;
        }
      }
    } finally {
      client.close(force: true);
    }
    return null;
  }

  /// Keyless cached Apple TTML service (`lyrics-api.boidu.dev`).
  Future<SyncedLyrics?> _fetchBetterLyrics(Track track) async {
    final title = track.name.trim();
    final artist = track.artists.trim();
    if (title.isEmpty || artist.isEmpty) return null;
    final durSec = track.durationMs > 0 ? (track.durationMs / 1000).round() : 0;

    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final res = await _getResponse(
        client,
        Uri.https('lyrics-api.boidu.dev', '/getLyrics', {
          's': title,
          'a': artist,
          if (durSec > 0) 'd': '$durSec',
        }),
      );
      // Without an API key, 401/404 means the song is not cached (miss).
      if (res.status == 401 || res.status == 404) return null;
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) {
        throw _ProviderUnavailable('HTTP ${res.status}');
      }
      final data = jsonDecode(res.body!);
      if (data is! Map) return null;
      final ttml = '${data['ttml'] ?? ''}'.trim();
      if (ttml.isEmpty) return null;
      return _build(ttml, 'BetterLyrics', track);
    } finally {
      client.close(force: true);
    }
  }

  /// LyricsPlus (KPOE v2) karaoke word-by-word servers.
  Future<SyncedLyrics?> _fetchLyricsPlus(Track track) async {
    final title = track.name.trim();
    final artist = track.artists.trim();
    if (title.isEmpty || artist.isEmpty) return null;
    final durSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
    final isrc = LyricsMatching.isrcPath(track.isrc) ?? '';

    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      for (final host in const [
        'lyricsplus.prjktla.my.id',
        'lyricsplus.binimum.org',
      ]) {
        for (final useIsrc in [if (isrc.isNotEmpty) true, false]) {
          final res = await _getResponse(
            client,
            Uri.https(host, '/v2/lyrics/get', {
              'title': title,
              'artist': artist,
              if (durSec > 0) 'duration': durSec.toStringAsFixed(3),
              if (useIsrc) 'isrc': isrc,
            }),
          );
          if (res.status == 404) continue;
          if (res.status == 429) {
            throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
          }
          if (res.status != 200 || res.body == null) break;
          final decoded = jsonDecode(res.body!);
          if (decoded is! Map) break;
          final formatted = LyricsPayloads.formatKpoe(
            Map<String, dynamic>.from(decoded),
          );
          if (formatted == null) break;
          final built = _build(formatted, 'LyricsPlus', track);
          if (built != null && (built.hasLyrics || built.isInstrumental)) {
            return built;
          }
        }
      }
    } finally {
      client.close(force: true);
    }
    return null;
  }

  Future<SyncedLyrics?> _fetchNetease(Track track) async {
    final query = '${track.name} ${track.artists}'.trim();
    if (query.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final res = await _getResponse(
        client,
        Uri.https('lyrics.paxsenix.org', '/netease/search', {'q': query}),
        headers: const {'Accept': 'application/json'},
      );
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) {
        throw _ProviderUnavailable('HTTP ${res.status}');
      }
      final data = jsonDecode(res.body!);
      if (data is! Map) return null;
      final code = (data['code'] as num?)?.toInt() ?? 0;
      if (code != 0 && code != 200) {
        throw _ProviderUnavailable('netease code $code');
      }
      final songs = ((data['result'] as Map?)?['songs']);
      if (songs is! List || songs.isEmpty) return null;
      final durSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
      final chosen = LyricsMatching.selectBest<Map>(
        songs.whereType<Map>(),
        fields: (m) {
          final name = '${m['name'] ?? ''}';
          final rawArtists = m['artists'];
          final artistStr = rawArtists is List
              ? rawArtists
                  .whereType<Map>()
                  .map((a) => '${a['name'] ?? ''}'.trim())
                  .where((s) => s.isNotEmpty)
                  .join(', ')
              : '';
          return (
            title: name,
            artist: artistStr,
            durationSec: 0.0,
            allowed: m['id'] != null &&
                LyricsMatching.matchesTrack(
                  candidateTitle: name,
                  candidateArtist: artistStr,
                  candidateDurationSec: 0.0,
                  title: track.name,
                  artist: track.artists,
                  durationSec: durSec,
                ),
          );
        },
        title: track.name,
        artist: track.artists,
        durationSec: durSec,
      );
      if (chosen == null) return null;
      final lyrRes = await _getResponse(
        client,
        Uri.https(
          'lyrics.paxsenix.org',
          '/netease/lyrics',
          {'id': '${chosen['id']}'},
        ),
        headers: const {'Accept': 'application/json'},
      );
      if (lyrRes.status != 200 || lyrRes.body == null) return null;
      final lyrJson = jsonDecode(lyrRes.body!);
      if (lyrJson is! Map) return null;
      final text = '${(lyrJson['lrc'] as Map?)?['lyric'] ?? ''}'.trim();
      if (text.isEmpty) return null;
      return _build(text, 'Netease', track);
    } finally {
      client.close(force: true);
    }
  }

  Future<SyncedLyrics?> _fetchMusixmatch(Track track) async {
    final title = track.name.trim();
    final artist = track.artists.trim();
    if (title.isEmpty || artist.isEmpty) return null;
    final durSec = track.durationMs > 0 ? (track.durationMs / 1000).round() : 0;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final res = await _getResponse(
        client,
        Uri.https('lyrics.paxsenix.org', '/musixmatch/lyrics', {
          't': title,
          'a': artist,
          'type': 'word',
          'format': 'lrc',
          if (durSec > 0) 'd': '$durSec',
        }),
      );
      if (res.status == 404) return null;
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) {
        throw _ProviderUnavailable('HTTP ${res.status}');
      }
      final raw = res.body!.trim();
      final err = LyricsPayloads.detectPayloadError(raw);
      if (err != null) {
        if (LyricsPayloads.isNotFoundMessage(err)) return null;
        throw _ProviderUnavailable(err);
      }
      String text = raw;
      if (raw.startsWith('"')) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is String) text = decoded;
        } catch (_) {}
      }
      if (text.trim().isEmpty || text.trim().startsWith('{')) return null;
      return _build(text.trim(), 'Musixmatch', track);
    } finally {
      client.close(force: true);
    }
  }

  Future<SyncedLyrics?> _fetchSpotify(Track track) async {
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      var id = LyricsPayloads.spotifyId(track.id);
      if (id.isEmpty) {
        final query = '${track.name} ${track.artists}'.trim();
        if (query.isEmpty) return null;
        final res = await _getResponse(
          client,
          Uri.https('lyrics.paxsenix.org', '/spotify/search', {'q': query}),
        );
        if (res.status == 429) {
          throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
        }
        if (res.status != 200 || res.body == null) return null;
        final decoded = jsonDecode(res.body!);
        if (decoded is! List) return null;
        final durSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
        final best = LyricsMatching.selectBest<Map>(
          decoded.whereType<Map>(),
          fields: (m) {
            final name = '${m['name'] ?? ''}';
            final artist = '${m['artistName'] ?? ''}';
            final d = LyricsMatching.clockDuration('${m['duration'] ?? ''}');
            return (
              title: name,
              artist: artist,
              durationSec: d,
              allowed: '${m['trackId'] ?? ''}'.trim().isNotEmpty &&
                  LyricsMatching.matchesTrack(
                    candidateTitle: name,
                    candidateArtist: artist,
                    candidateDurationSec: d,
                    title: track.name,
                    artist: track.artists,
                    durationSec: durSec,
                  ),
            );
          },
          title: track.name,
          artist: track.artists,
          durationSec: durSec,
        );
        id = '${best?['trackId'] ?? ''}'.trim();
        if (id.isEmpty) return null;
      }
      final res = await _getResponse(
        client,
        Uri.https('lyrics.paxsenix.org', '/spotify/lyrics', {'id': id}),
      );
      if (res.status == 404) return null;
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) return null;
      final parsed = LyricsPayloads.parseProxyLyrics(res.body!);
      if (parsed == null) return null;
      return _build(parsed, 'Spotify', track);
    } finally {
      client.close(force: true);
    }
  }

  Future<SyncedLyrics?> _fetchDeezer(Track track) async {
    final id = LyricsPayloads.deezerId(track.id);
    if (id.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final res = await _getResponse(
        client,
        Uri.https('lyrics.paxsenix.org', '/deezer/lyrics', {'id': id}),
      );
      if (res.status != 200 || res.body == null) return null;
      final parsed =
          LyricsPayloads.parseProxyLyrics(res.body!, multiPerson: true);
      if (parsed == null) return null;
      return _build(parsed, 'Deezer', track);
    } finally {
      client.close(force: true);
    }
  }

  Future<SyncedLyrics?> _fetchYouTube(Track track) async {
    final query = '${track.name} ${track.artists}'.trim();
    if (query.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final res = await _getResponse(
        client,
        Uri.https('lyrics.paxsenix.org', '/youtube/search', {'q': query}),
      );
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) return null;
      final decoded = jsonDecode(res.body!);
      if (decoded is! List) return null;
      final durSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
      final best = LyricsMatching.selectBest<Map>(
        decoded.whereType<Map>(),
        fields: (m) {
          final title = '${m['title'] ?? ''}';
          final author = '${m['author'] ?? ''}';
          final d = LyricsMatching.clockDuration('${m['duration'] ?? ''}');
          return (
            title: title,
            artist: author,
            durationSec: d,
            allowed: '${m['videoId'] ?? ''}'.trim().isNotEmpty &&
                LyricsMatching.matchesTrack(
                  candidateTitle: title,
                  candidateArtist: author,
                  candidateDurationSec: d,
                  title: track.name,
                  artist: track.artists,
                  durationSec: durSec,
                  decoratedTitle: true,
                  allowArtistInTitle: true,
                ),
          );
        },
        title: track.name,
        artist: track.artists,
        durationSec: durSec,
      );
      final videoId = '${best?['videoId'] ?? ''}'.trim();
      if (videoId.isEmpty) return null;
      final lyrRes = await _getResponse(
        client,
        Uri.https('lyrics.paxsenix.org', '/youtube/lyrics', {'id': videoId}),
      );
      if (lyrRes.status != 200 || lyrRes.body == null) return null;
      final parsed = LyricsPayloads.parseProxyLyrics(lyrRes.body!);
      if (parsed == null) return null;
      return _build(parsed, 'YouTube', track);
    } finally {
      client.close(force: true);
    }
  }

  /// Direct QQ Music lookup (smartbox suggestion + song detail duration gate).
  Future<SyncedLyrics?> _fetchQqMusic(Track track) async {
    final query = '${track.name} ${track.artists}'.trim();
    if (query.isEmpty) return null;
    final durSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    const qqHeaders = {'Referer': 'https://y.qq.com/'};
    try {
      final res = await _getResponse(
        client,
        Uri.https('c.y.qq.com', '/splcloud/fcgi-bin/smartbox_new.fcg', {
          'format': 'json',
          'key': query,
        }),
        headers: qqHeaders,
      );
      if (res.status != 200 || res.body == null) {
        throw _ProviderUnavailable('HTTP ${res.status}');
      }
      final data = jsonDecode(res.body!);
      if (data is! Map || (data['code'] as num?)?.toInt() != 0) return null;
      final itemlist =
          (((data['data'] as Map?)?['song'] as Map?)?['itemlist']) as List?;
      if (itemlist == null || itemlist.isEmpty) return null;
      final songs = itemlist.whereType<Map>().where((m) {
        final mid = '${m['mid'] ?? ''}'.trim();
        final name = '${m['name'] ?? ''}';
        final artist = '${m['singer'] ?? ''}'.replaceAll('/', ', ');
        return mid.isNotEmpty &&
            LyricsMatching.matchesTrack(
              candidateTitle: name,
              candidateArtist: artist,
              candidateDurationSec: 0.0,
              title: track.name,
              artist: track.artists,
              durationSec: durSec,
            );
      }).toList();
      songs.sort((a, b) {
        final sa = LyricsMatching.score(
          candidateTitle: '${a['name'] ?? ''}',
          candidateArtist: '${a['singer'] ?? ''}'.replaceAll('/', ', '),
          candidateDurationSec: 0.0,
          title: track.name,
          artist: track.artists,
          durationSec: durSec,
        );
        final sb = LyricsMatching.score(
          candidateTitle: '${b['name'] ?? ''}',
          candidateArtist: '${b['singer'] ?? ''}'.replaceAll('/', ', '),
          candidateDurationSec: 0.0,
          title: track.name,
          artist: track.artists,
          durationSec: durSec,
        );
        return sb.compareTo(sa);
      });
      Map? selected;
      for (final song in songs.take(3)) {
        final mid = '${song['mid']}';
        final detailRes = await _getResponse(
          client,
          Uri.https('c.y.qq.com', '/v8/fcg-bin/fcg_play_single_song.fcg', {
            'format': 'json',
            'songmid': mid,
          }),
          headers: qqHeaders,
        );
        if (detailRes.status == 200 && detailRes.body != null) {
          final dj = jsonDecode(detailRes.body!);
          if (dj is Map &&
              (dj['code'] as num?)?.toInt() == 0 &&
              dj['data'] is List &&
              (dj['data'] as List).isNotEmpty) {
            final interval =
                (((dj['data'] as List).first as Map)['interval'] as num?)
                        ?.toDouble() ??
                    0.0;
            if (!LyricsMatching.durationMatches(interval, durSec)) continue;
          }
        }
        selected = song;
        break;
      }
      if (selected == null) return null;
      final lyrRes = await _getResponse(
        client,
        Uri.https('c.y.qq.com', '/lyric/fcgi-bin/fcg_query_lyric_new.fcg', {
          'format': 'json',
          'inCharset': 'utf8',
          'outCharset': 'utf-8',
          'notice': '0',
          'platform': 'yqq.json',
          'needNewCode': '0',
          'songmid': '${selected['mid']}',
          'songid': '${selected['id'] ?? ''}',
        }),
        headers: qqHeaders,
      );
      if (lyrRes.status != 200 || lyrRes.body == null) return null;
      final lj = jsonDecode(lyrRes.body!);
      if (lj is! Map) return null;
      final raw = '${lj['lyric'] ?? ''}'.trim();
      if (raw.isEmpty) return null;
      final text = raw.startsWith('[')
          ? raw
          : (LyricsPayloads.decodeBase64Text(raw) ?? '');
      if (text.trim().isEmpty) return null;
      return _build(text, 'QQ Music', track);
    } finally {
      client.close(force: true);
    }
  }

  /// Direct Kugou search + base64 LRC download.
  Future<SyncedLyrics?> _fetchKugou(Track track) async {
    final query = '${track.artists} - ${track.name}'.trim();
    if (query.isEmpty) return null;
    final durSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final res = await _getResponse(
        client,
        Uri.https('lyrics.kugou.com', '/search', {
          'ver': '1',
          'man': 'yes',
          'client': 'pc',
          'keyword': query,
          'duration': '${track.durationMs > 0 ? track.durationMs : 0}',
          'hash': '',
        }),
      );
      if (res.status != 200 || res.body == null) {
        throw _ProviderUnavailable('HTTP ${res.status}');
      }
      final data = jsonDecode(res.body!);
      if (data is! Map || (data['status'] as num?)?.toInt() != 200) return null;
      final candidates = data['candidates'];
      if (candidates is! List || candidates.isEmpty) return null;
      final chosen = LyricsMatching.selectBest<Map>(
        candidates.whereType<Map>(),
        fields: (m) {
          final song = '${m['song'] ?? ''}';
          final singer = '${m['singer'] ?? ''}';
          final d = ((m['duration'] as num?)?.toDouble() ?? 0.0) / 1000.0;
          return (
            title: song,
            artist: singer,
            durationSec: d,
            allowed: '${m['id'] ?? ''}'.trim().isNotEmpty &&
                '${m['accesskey'] ?? ''}'.trim().isNotEmpty &&
                LyricsMatching.matchesTrack(
                  candidateTitle: song,
                  candidateArtist: singer,
                  candidateDurationSec: d,
                  title: track.name,
                  artist: track.artists,
                  durationSec: durSec,
                ),
          );
        },
        title: track.name,
        artist: track.artists,
        durationSec: durSec,
      );
      if (chosen == null) return null;
      final dlRes = await _getResponse(
        client,
        Uri.https('lyrics.kugou.com', '/download', {
          'ver': '1',
          'client': 'pc',
          'id': '${chosen['id']}',
          'accesskey': '${chosen['accesskey']}',
          'fmt': 'lrc',
          'charset': 'utf8',
        }),
      );
      if (dlRes.status != 200 || dlRes.body == null) return null;
      final dl = jsonDecode(dlRes.body!);
      if (dl is! Map || (dl['status'] as num?)?.toInt() != 200) return null;
      final text = LyricsPayloads.decodeBase64Text('${dl['content'] ?? ''}');
      if (text == null || text.trim().isEmpty) return null;
      return _build(text, 'Kugou', track);
    } finally {
      client.close(force: true);
    }
  }

  /// Direct Genius multi-search + HTML lyric container extraction.
  Future<SyncedLyrics?> _fetchGenius(Track track) async {
    final query = '${track.name} ${track.artists}'.trim();
    if (query.isEmpty) return null;
    final durSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final res = await _getResponse(
        client,
        Uri.https('genius.com', '/api/search/multi', {
          'q': query,
          'per_page': '5',
        }),
      );
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) return null;
      final data = jsonDecode(res.body!);
      if (data is! Map) return null;
      final sections = (data['response'] as Map?)?['sections'];
      if (sections is! List) return null;
      final songHits = <Map>[];
      for (final section in sections.whereType<Map>()) {
        final hits = section['hits'];
        if (hits is! List) continue;
        for (final hit in hits.whereType<Map>()) {
          if (hit['type'] == 'song' && hit['result'] is Map) {
            songHits.add(Map<String, dynamic>.from(hit['result'] as Map));
          }
        }
      }
      final chosen = LyricsMatching.selectBest<Map>(
        songHits,
        fields: (song) {
          final name = '${song['title'] ?? ''}';
          final primary = '${song['primary_artist_names'] ?? ''}'.trim();
          final artist =
              primary.isNotEmpty ? primary : '${song['artist_names'] ?? ''}';
          return (
            title: name,
            artist: artist,
            durationSec: 0.0,
            allowed: '${song['url'] ?? ''}'.trim().isNotEmpty &&
                LyricsMatching.matchesTrack(
                  candidateTitle: name,
                  candidateArtist: artist,
                  candidateDurationSec: 0.0,
                  title: track.name,
                  artist: track.artists,
                  durationSec: durSec,
                ),
          );
        },
        title: track.name,
        artist: track.artists,
        durationSec: durSec,
      );
      final url = '${chosen?['url'] ?? ''}'.trim();
      final uri = Uri.tryParse(url);
      if (uri == null || uri.scheme != 'https') return null;
      final host = uri.host.toLowerCase();
      if (host != 'genius.com' && !host.endsWith('.genius.com')) return null;
      final page = await _getResponse(
        client,
        uri,
        headers: const {
          'Accept': 'text/html,application/xhtml+xml',
          'Accept-Language': 'en-US,en;q=0.9',
        },
        timeout: const Duration(seconds: 10),
      );
      if (page.status != 200 || page.body == null) return null;
      final text = LyricsPayloads.extractGeniusText(page.body!);
      if (text == null || text.isEmpty) return null;
      return _build(text, 'Genius', track);
    } finally {
      client.close(force: true);
    }
  }

  /// Searches `lrc.red/search.json` by title & artist (never trusts `track.isrc`
  /// directly because many tracks lack or carry mismatched ISRCs), uses
  /// collaborator-preserving + duration matching, and fetches
  /// the matched recording's TTML (or LRC fallback).
  Future<SyncedLyrics?> _fetchLrcRed(Track track) async {
    final title = LyricsMatching.normalizeTitle(track.name);
    final rawArtist = track.artists.trim();
    final primary = primaryArtist(rawArtist);
    if (title.isEmpty) return null;

    final wantedDurSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
    final query = primary.isNotEmpty
        ? '${cleanTitle(track.name)} $primary'
        : cleanTitle(track.name);

    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final res = await _getResponse(
        client,
        Uri.https('lrc.red', '/search.json', {'q': query.trim()}),
      );
      if (res.status == 429) {
        throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
      }
      if (res.status != 200 || res.body == null) {
        throw _ProviderUnavailable('HTTP ${res.status}');
      }
      final data = jsonDecode(res.body!);
      if (data is! Map) return null;
      final rawHits = data['hits'];
      if (rawHits is! List || rawHits.isEmpty) return null;

      final wantedTitleSimp = LyricsMatching.simplifyTrack(track.name);
      final strict = <({String isrc, double diff})>[];
      final fallback = <({String isrc, double score})>[];
      for (final raw in rawHits) {
        if (raw is! Map) continue;
        final isrc = LyricsMatching.isrcPath('${raw['isrc'] ?? ''}');
        if (isrc == null) continue;
        final rawDur = (raw['duration'] as num?)?.toDouble() ?? 0.0;
        final candDurSec = rawDur > 10000 ? rawDur / 1000.0 : rawDur;
        if (!LyricsMatching.durationMatches(
          candDurSec,
          wantedDurSec,
          tolerance: 10.0,
        )) {
          continue;
        }
        final candTitleRaw = '${raw['title'] ?? ''}';
        final candArtistRaw = '${raw['artist'] ?? ''}';
        final diff = (candDurSec > 0 && wantedDurSec > 0)
            ? (candDurSec - wantedDurSec).abs()
            : double.infinity;
        if (LyricsMatching.normalizeTitle(candTitleRaw) == title &&
            LyricsMatching.artistsMatchAll(candArtistRaw, rawArtist)) {
          strict.add((isrc: isrc, diff: diff));
        } else if (LyricsMatching.titlesMatch(candTitleRaw, wantedTitleSimp) &&
            LyricsMatching.artistsMatch(candArtistRaw, rawArtist)) {
          final s = LyricsMatching.score(
            candidateTitle: candTitleRaw,
            candidateArtist: candArtistRaw,
            candidateDurationSec: candDurSec,
            title: track.name,
            artist: rawArtist,
            durationSec: wantedDurSec,
          ).toDouble();
          fallback
              .add((isrc: isrc, score: s - (diff.isFinite ? diff * 3.0 : 0.0)));
        }
      }
      strict.sort((a, b) => a.diff.compareTo(b.diff));
      fallback.sort((a, b) => b.score.compareTo(a.score));
      final isrcs = <String>[
        for (final h in strict) h.isrc,
        for (final h in fallback) h.isrc,
      ];
      if (isrcs.isEmpty) return null;

      final seen = <String>{};
      var attempts = 0;
      for (final isrc in isrcs) {
        if (!seen.add(isrc)) continue;
        attempts++;
        for (final ext in const ['ttml', 'elrc', 'lrc', 'plain']) {
          final doc = await _getResponse(
            client,
            Uri.https('lrc.red', '/s/$isrc.$ext'),
            headers: const {
              'Accept': 'application/ttml+xml, application/xml, text/plain',
            },
          );
          if (doc.status == 404) continue;
          if (doc.status == 429) {
            throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
          }
          if (doc.status != 200 || doc.body == null) continue;
          final built = _build(doc.body!, 'lrc.red', track);
          if (built != null && (built.hasLyrics || built.isInstrumental)) {
            return built;
          }
        }
        if (attempts >= 2) break;
      }
    } finally {
      client.close(force: true);
    }
    return null;
  }

  Future<SyncedLyrics?> _fetchLrcLib(Track track) async {
    final fullTitle = track.name.trim();
    final simplified = LyricsMatching.simplifyTrack(fullTitle);
    final primary = primaryArtist(track.artists);
    final durationSec = track.durationMs > 0 ? track.durationMs / 1000.0 : 0.0;
    if (fullTitle.isEmpty) return null;

    final queryHasUrdu = _urduArabicRegex.hasMatch(fullTitle) ||
        _urduArabicRegex.hasMatch(primary);

    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      // Metadata cascade: primary+full, full+full, primary+simplified.
      final metadataAttempts = <(String, String)>[
        (primary, fullTitle),
        if (primary != track.artists.trim()) (track.artists.trim(), fullTitle),
        if (simplified.isNotEmpty &&
            simplified.toLowerCase() != fullTitle.toLowerCase())
          (primary, simplified),
      ];
      for (final (a, t) in metadataAttempts) {
        final res = await _getResponse(
          client,
          Uri.https('lrclib.net', '/api/get', {
            'track_name': t,
            if (a.isNotEmpty) 'artist_name': a,
            if (durationSec > 0) 'duration': '${durationSec.round()}',
          }),
        );
        if (res.status == 429) {
          throw const _ProviderUnavailable('HTTP 429', rateLimited: true);
        }
        if (res.status != 200 || res.body == null) continue;
        final exact = _tryJsonDecode(res.body);
        if (exact is Map) {
          final candTitle = '${exact['trackName'] ?? exact['name'] ?? ''}';
          final candArtist = '${exact['artistName'] ?? ''}';
          if (LyricsMatching.titlesMatch(candTitle, t) &&
              LyricsMatching.artistsMatch(candArtist, a)) {
            final parsed = _parseLrcLibEntry(
              Map<String, dynamic>.from(exact),
              track,
            );
            if (parsed != null && (parsed.hasLyrics || parsed.isInstrumental)) {
              return parsed;
            }
          }
        }
      }

      final searchTitles = <String>[
        fullTitle,
        if (simplified.isNotEmpty &&
            simplified.toLowerCase() != fullTitle.toLowerCase())
          simplified,
      ];
      for (final t in searchTitles) {
        final q = primary.isNotEmpty ? '$primary $t' : t;
        final list = await _getJson(
          client,
          Uri.https('lrclib.net', '/api/search', {'q': q}),
        );
        if (list is List && list.isNotEmpty) {
          final chosen = LyricsMatching.selectLrcLib(
            list,
            query: q,
            track: t,
            artist: primary,
            durationSec: durationSec,
            preferUrdu: queryHasUrdu,
          );
          if (chosen != null) {
            final parsed = _parseLrcLibEntry(chosen, track);
            if (parsed != null && (parsed.hasLyrics || parsed.isInstrumental)) {
              return parsed;
            }
          }
        }
      }
    } finally {
      client.close(force: true);
    }
    return null;
  }

  SyncedLyrics? _parseLrcLibEntry(Map<String, dynamic> map, Track track) {
    if (map['instrumental'] == true) {
      return const SyncedLyrics(isInstrumental: true, source: 'LRCLIB');
    }
    final syncedRaw = '${map['syncedLyrics'] ?? ''}'.trim();
    if (syncedRaw.isNotEmpty) {
      final built = _build(syncedRaw, 'Synced lyrics • LRCLIB', track);
      if (built != null && (built.hasLyrics || built.isInstrumental)) {
        return built;
      }
    }
    final plainRaw = '${map['plainLyrics'] ?? ''}'.trim();
    if (plainRaw.isNotEmpty) {
      return _build(plainRaw, 'LRCLIB', track);
    }
    return null;
  }

  Future<SyncedLyrics?> _fetchLyricsOvh(Track track) async {
    final title = cleanTitle(track.name);
    final artist = primaryArtist(track.artists);
    if (title.isEmpty || artist.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final body = await _getText(
        client,
        Uri.parse(
          'https://api.lyrics.ovh/v1/${Uri.encodeComponent(artist)}/${Uri.encodeComponent(title)}',
        ),
        timeout: const Duration(seconds: 8),
      );
      if (body == null) return null;
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final lyrics = '${decoded['lyrics'] ?? ''}'.trim();
      if (lyrics.isEmpty) return null;
      return _build(lyrics, 'lyrics.ovh', track);
    } catch (e) {
      AppLog.instance.debug('lyrics', 'lyrics.ovh lookup skipped: $e');
    } finally {
      client.close(force: true);
    }
    return null;
  }

  /// Parses standard `[mm:ss.xx]` / Enhanced LRC `<mm:ss.xx>` formats, honours
  /// `[offset:...]`, keeps equal timestamps in source order, and inserts
  /// instrumental gap markers during genuine breaks.
  static List<LyricLine> parseLrc(String raw, {int totalDurationMs = 0}) {
    final normalized = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(_controlNoiseRegex, '');

    var offsetMs = 0;
    final offsetMatch =
        RegExp(r'\[offset\s*:\s*([+-]?\d+)\]', caseSensitive: false)
            .firstMatch(normalized);
    if (offsetMatch != null) {
      offsetMs = int.tryParse(offsetMatch.group(1)!) ?? 0;
    }

    final stampRe = RegExp(r'\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]');
    final wordTagRe = RegExp(r'</?(\d+):(\d{2})(?:[.:](\d{1,3}))?>');
    final gluedCloseTagRe = RegExp(r'(?<=\S)</\d+:\d{2}(?:[.:]\d{1,3})?>(?=\S)');
    final bgLineRe = RegExp(r'^\[bg:\s*(.*)\]$', caseSensitive: false);
    final agentRe = RegExp(r'^(v[1-9]\d*):\s*', caseSensitive: false);

    String stripWordTags(String text) => text
        .replaceAll(gluedCloseTagRe, ' ')
        .replaceAll(wordTagRe, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final entries = <({
      int startMs,
      int order,
      String rawText,
      LyricRole role,
      String? agentId,
    })>[];
    var order = 0;
    int? lastLeadStart;
    for (final line in normalized.split('\n')) {
      final trimmedLine = line.trim();
      final bgMatch = bgLineRe.firstMatch(trimmedLine);
      if (bgMatch != null) {
        final bgRaw = bgMatch.group(1)!.trim();
        if (bgRaw.isEmpty) continue;
        final firstTag = wordTagRe.firstMatch(bgRaw);
        final bgStart = firstTag != null
            ? (_matchToMs(firstTag) - offsetMs).clamp(0, 1 << 30)
            : (lastLeadStart ?? 0);
        entries.add((
          startMs: bgStart,
          order: order++,
          rawText: bgRaw,
          role: LyricRole.background,
          agentId: null,
        ));
        continue;
      }

      final matches = stampRe.allMatches(line).toList();
      if (matches.isEmpty) continue;
      var content = line.replaceAll(stampRe, '').trim();
      String? agentId;
      final agentMatch = agentRe.firstMatch(content);
      if (agentMatch != null) {
        agentId = agentMatch.group(1)!.toLowerCase();
        content = content.substring(agentMatch.end).trim();
      }
      for (final m in matches) {
        final startMs = (_matchToMs(m) - offsetMs).clamp(0, 1 << 30);
        lastLeadStart = startMs;
        entries.add((
          startMs: startMs,
          order: order++,
          rawText: content,
          role: LyricRole.lead,
          agentId: agentId,
        ));
      }
    }
    entries.sort((a, b) {
      final byTime = a.startMs.compareTo(b.startMs);
      return byTime != 0 ? byTime : a.order.compareTo(b.order);
    });

    final out = <LyricLine>[];
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final cleanText = stripWordTags(entry.rawText);

      if (cleanText.isEmpty) {
        if (out.isNotEmpty && !out.last.isInstrumentalGap) {
          final nextSpoken = _findNextSpokenStart(entries, i + 1, wordTagRe);
          if (nextSpoken != null && (nextSpoken - entry.startMs) >= 4500) {
            out.add(
              LyricLine(
                startMs: entry.startMs,
                endMs: nextSpoken,
                text: '♪',
                words: const [],
                isInstrumentalGap: true,
              ),
            );
          }
        }
        continue;
      }

      final start = entry.startMs;
      final nextAnyStart = i + 1 < entries.length
          ? entries[i + 1].startMs
          : (totalDurationMs > start ? totalDurationMs : start + 4500);
      final rawEnd = nextAnyStart > start ? nextAnyStart : start + 3500;
      final hasNextSpoken = i + 1 < entries.length &&
          stripWordTags(entries[i + 1].rawText).isNotEmpty;

      final hasWordTags = wordTagRe.hasMatch(entry.rawText);
      final int speakEnd;
      final List<LyricWord> words;
      final bool hasImplicitGap;

      if (hasWordTags) {
        words = _parseEnhancedWords(
          entry.rawText,
          start,
          rawEnd,
          offsetMs,
          wordTagRe,
        );
        speakEnd =
            words.isNotEmpty ? words.last.endMs.clamp(start, rawEnd) : rawEnd;
        hasImplicitGap = entry.role == LyricRole.lead &&
            hasNextSpoken &&
            (rawEnd - speakEnd) >= 6000;
      } else {
        final estimatedSpeakMs = _estimateSpeakDurationMs(cleanText);
        final gapThreshold = (estimatedSpeakMs + 8500) > 12500
            ? (estimatedSpeakMs + 8500)
            : 12500;
        hasImplicitGap = entry.role == LyricRole.lead &&
            hasNextSpoken &&
            (rawEnd - start) > gapThreshold;
        speakEnd = hasImplicitGap
            ? start + estimatedSpeakMs
            : ((rawEnd - start) > 12500 ? start + estimatedSpeakMs : rawEnd);
        words = _buildWordTimings(cleanText, start, speakEnd);
      }

      out.add(
        LyricLine(
          startMs: start,
          endMs: hasImplicitGap ? speakEnd : rawEnd,
          text: cleanText,
          words: words,
          role: entry.role,
          agentId: entry.agentId,
        ),
      );

      final minGapMs = hasWordTags ? 6000 : 7000;
      if (hasImplicitGap && (rawEnd - speakEnd) >= minGapMs) {
        out.add(
          LyricLine(
            startMs: speakEnd,
            endMs: rawEnd,
            text: '♪',
            words: const [],
            isInstrumentalGap: true,
          ),
        );
      }
    }
    return out;
  }

  static int _matchToMs(RegExpMatch m) {
    final mins = int.tryParse(m.group(1)!) ?? 0;
    final secs = int.tryParse(m.group(2)!) ?? 0;
    var frac = m.group(3) ?? '0';
    if (frac.length == 1) frac = '${frac}00';
    if (frac.length == 2) frac = '${frac}0';
    final ms = int.tryParse(frac) ?? 0;
    return (mins * 60 + secs) * 1000 + ms;
  }

  static int? _findNextSpokenStart(
    List<
            ({
              int startMs,
              int order,
              String rawText,
              LyricRole role,
              String? agentId,
            })>
        entries,
    int fromIndex,
    RegExp wordTagRe,
  ) {
    for (var j = fromIndex; j < entries.length; j++) {
      final t = entries[j].rawText.replaceAll(wordTagRe, '').trim();
      if (t.isNotEmpty) return entries[j].startMs;
    }
    return null;
  }

  static int _estimateSpeakDurationMs(String text) {
    final visualLen = text.replaceAll(_nonSpacingMarksRegex, '').length;
    return (1600 + visualLen * 95).clamp(2400, 6200);
  }

  static List<LyricWord> _parseEnhancedWords(
    String rawText,
    int lineStartMs,
    int lineEndMs,
    int offsetMs,
    RegExp wordTagRe,
  ) {
    final matches = wordTagRe.allMatches(rawText).toList();
    if (matches.isEmpty) {
      return _buildWordTimings(rawText, lineStartMs, lineEndMs);
    }
    final words = <LyricWord>[];
    final leading = rawText.substring(0, matches.first.start).trim();
    final firstTagMs = (_matchToMs(matches.first) - offsetMs).clamp(0, 1 << 30);
    if (leading.isNotEmpty) {
      final segEnd = firstTagMs > lineStartMs ? firstTagMs : lineStartMs + 350;
      words.addAll(_buildWordTimings(leading, lineStartMs, segEnd));
    }
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      final segStart = (_matchToMs(m) - offsetMs).clamp(0, 1 << 30);
      final textEnd =
          i + 1 < matches.length ? matches[i + 1].start : rawText.length;
      final chunk = rawText.substring(m.end, textEnd).trim();
      if (chunk.isEmpty) continue;
      final segEnd = i + 1 < matches.length
          ? (_matchToMs(matches[i + 1]) - offsetMs)
              .clamp(segStart + 60, 1 << 30)
          : (lineEndMs > segStart ? lineEndMs : segStart + 650);
      words.addAll(_buildWordTimings(chunk, segStart, segEnd));
    }
    return words;
  }

  static List<LyricWord> _buildWordTimings(
    String text,
    int startMs,
    int endMs,
  ) {
    final tokens =
        text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (tokens.isEmpty) return const [];
    final span = (endMs - startMs).clamp(60, 15000);
    final weights = tokens.map((w) {
      final baseLen = w.replaceAll(_nonSpacingMarksRegex, '').length;
      return (baseLen < 1 ? 1 : baseLen) + 1.4;
    }).toList();
    final totalW = weights.fold<double>(0, (s, w) => s + w);
    final out = <LyricWord>[];
    var cursor = startMs.toDouble();
    for (var i = 0; i < tokens.length; i++) {
      final dur = span * (weights[i] / totalW);
      out.add(
        LyricWord(
          text: tokens[i],
          startMs: cursor.round(),
          endMs: i == tokens.length - 1
              ? (startMs + span)
              : (cursor + dur).round(),
        ),
      );
      cursor += dur;
    }
    return out;
  }

  List<LyricLine> _buildPlainLines(String raw) {
    final out = <LyricLine>[];
    final wordTagRe = RegExp(r'</?\d+:\d{2}(?:[.:]\d{1,3})?>');
    final gluedCloseTagRe = RegExp(r'(?<=\S)</\d+:\d{2}(?:[.:]\d{1,3})?>(?=\S)');
    final cleaned = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(_controlNoiseRegex, '');
    for (final line in cleaned.split('\n')) {
      final text = line
          .replaceAll(gluedCloseTagRe, ' ')
          .replaceAll(wordTagRe, '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (text.isEmpty) continue;
      out.add(LyricLine(startMs: 0, endMs: 0, text: text, words: const []));
    }
    return out;
  }

  static const Map<String, String> _plainLetterMap = {
    'à': 'a',
    'á': 'a',
    'â': 'a',
    'ã': 'a',
    'ä': 'a',
    'å': 'a',
    'ā': 'a',
    'ă': 'a',
    'ą': 'a',
    'ǎ': 'a',
    'ȧ': 'a',
    'ạ': 'a',
    'ả': 'a',
    'ấ': 'a',
    'ầ': 'a',
    'ẩ': 'a',
    'ẫ': 'a',
    'ậ': 'a',
    'ắ': 'a',
    'ằ': 'a',
    'ẳ': 'a',
    'ẵ': 'a',
    'ặ': 'a',
    'ǣ': 'ae',
    'æ': 'ae',
    'ǽ': 'ae',
    'ə': 'a',
    'ɑ': 'a',
    'ʌ': 'a',
    'è': 'e',
    'é': 'e',
    'ê': 'e',
    'ë': 'e',
    'ē': 'e',
    'ĕ': 'e',
    'ė': 'e',
    'ę': 'e',
    'ě': 'e',
    'ẹ': 'e',
    'ẻ': 'e',
    'ẽ': 'e',
    'ế': 'e',
    'ề': 'e',
    'ể': 'e',
    'ễ': 'e',
    'ệ': 'e',
    'ɛ': 'e',
    'ì': 'i',
    'í': 'i',
    'î': 'i',
    'ï': 'i',
    'ī': 'i',
    'ĭ': 'i',
    'į': 'i',
    'ǐ': 'i',
    'ị': 'i',
    'ỉ': 'i',
    'ı': 'i',
    'ɪ': 'i',
    'ò': 'o',
    'ó': 'o',
    'ô': 'o',
    'õ': 'o',
    'ö': 'o',
    'ø': 'o',
    'ō': 'o',
    'ŏ': 'o',
    'ő': 'o',
    'ǒ': 'o',
    'ȯ': 'o',
    'ọ': 'o',
    'ỏ': 'o',
    'ố': 'o',
    'ồ': 'o',
    'ổ': 'o',
    'ỗ': 'o',
    'ộ': 'o',
    'ớ': 'o',
    'ờ': 'o',
    'ở': 'o',
    'ỡ': 'o',
    'ợ': 'o',
    'œ': 'oe',
    'ɔ': 'o',
    'ɒ': 'o',
    'ù': 'u',
    'ú': 'u',
    'û': 'u',
    'ü': 'u',
    'ū': 'u',
    'ŭ': 'u',
    'ů': 'u',
    'ű': 'u',
    'ų': 'u',
    'ǔ': 'u',
    'ụ': 'u',
    'ủ': 'u',
    'ứ': 'u',
    'ừ': 'u',
    'ử': 'u',
    'ữ': 'u',
    'ự': 'u',
    'ʊ': 'u',
    'ỳ': 'y',
    'ý': 'y',
    'ŷ': 'y',
    'ÿ': 'y',
    'ȳ': 'y',
    'ỵ': 'y',
    'ỷ': 'y',
    'ỹ': 'y',
    'ƴ': 'y',
    'ɓ': 'b',
    'ć': 'c',
    'ĉ': 'ch',
    'ċ': 'c',
    'č': 'ch',
    'ç': 'c',
    'ď': 'd',
    'đ': 'd',
    'ɗ': 'd',
    'ḍ': 'd',
    'ḏ': 'd',
    'ð': 'd',
    'ɖ': 'd',
    'ƒ': 'f',
    'ĝ': 'g',
    'ğ': 'gh',
    'ġ': 'gh',
    'ģ': 'g',
    'ɠ': 'g',
    'ĥ': 'h',
    'ħ': 'h',
    'ḥ': 'h',
    'ḫ': 'kh',
    'ĵ': 'j',
    'ķ': 'k',
    'ḵ': 'k',
    'ƙ': 'k',
    'ĺ': 'l',
    'ļ': 'l',
    'ľ': 'l',
    'ŀ': 'l',
    'ł': 'l',
    'ḷ': 'l',
    'ḻ': 'l',
    'ṁ': 'n',
    'ṃ': 'n',
    'ń': 'n',
    'ņ': 'n',
    'ň': 'n',
    'ñ': 'n',
    'ṅ': 'n',
    'ṇ': 'n',
    'ṉ': 'n',
    'ɳ': 'n',
    'ɲ': 'n',
    'ŋ': 'ng',
    'ƥ': 'p',
    'ŕ': 'r',
    'ŗ': 'r',
    'ř': 'r',
    'ṛ': 'r',
    'ṟ': 'r',
    'ɾ': 'r',
    'ɽ': 'r',
    'ś': 'sh',
    'ŝ': 'sh',
    'ş': 'sh',
    'š': 'sh',
    'ș': 'sh',
    'ṣ': 'sh',
    'ʃ': 'sh',
    'ß': 'ss',
    'ţ': 't',
    'ť': 't',
    'ŧ': 't',
    'ṭ': 't',
    'ṯ': 't',
    'ƭ': 't',
    'ʈ': 't',
    'þ': 'th',
    'θ': 'th',
    'ʋ': 'v',
    'ŵ': 'w',
    'ź': 'z',
    'ż': 'z',
    'ž': 'zh',
    'ẓ': 'z',
    'ẕ': 'z',
    'ʒ': 'zh',
    'À': 'A',
    'Á': 'A',
    'Â': 'A',
    'Ã': 'A',
    'Ä': 'A',
    'Å': 'A',
    'Ā': 'A',
    'Ă': 'A',
    'Ą': 'A',
    'Ǎ': 'A',
    'Ȧ': 'A',
    'Ạ': 'A',
    'Ả': 'A',
    'Ấ': 'A',
    'Ầ': 'A',
    'Ẩ': 'A',
    'Ẫ': 'A',
    'Ậ': 'A',
    'Ắ': 'A',
    'Ằ': 'A',
    'Ẳ': 'A',
    'Ẵ': 'A',
    'Ặ': 'A',
    'Æ': 'Ae',
    'Ǣ': 'Ae',
    'Ǽ': 'Ae',
    'Ə': 'A',
    'È': 'E',
    'É': 'E',
    'Ê': 'E',
    'Ë': 'E',
    'Ē': 'E',
    'Ĕ': 'E',
    'Ė': 'E',
    'Ę': 'E',
    'Ě': 'E',
    'Ẹ': 'E',
    'Ẻ': 'E',
    'Ẽ': 'E',
    'Ế': 'E',
    'Ề': 'E',
    'Ể': 'E',
    'Ễ': 'E',
    'Ệ': 'E',
    'Ì': 'I',
    'Í': 'I',
    'Î': 'I',
    'Ï': 'I',
    'Ī': 'I',
    'Ĭ': 'I',
    'Į': 'I',
    'Ǐ': 'I',
    'Ị': 'I',
    'Ỉ': 'I',
    'İ': 'I',
    'Ò': 'O',
    'Ó': 'O',
    'Ô': 'O',
    'Õ': 'O',
    'Ö': 'O',
    'Ø': 'O',
    'Ō': 'O',
    'Ŏ': 'O',
    'Ő': 'O',
    'Ǒ': 'O',
    'Ȯ': 'O',
    'Ọ': 'O',
    'Ỏ': 'O',
    'Ố': 'O',
    'Ồ': 'O',
    'Ổ': 'O',
    'Ỗ': 'O',
    'Ộ': 'O',
    'Ớ': 'O',
    'Ờ': 'O',
    'Ở': 'O',
    'Ỡ': 'O',
    'Ợ': 'O',
    'Œ': 'Oe',
    'Ù': 'U',
    'Ú': 'U',
    'Û': 'U',
    'Ü': 'U',
    'Ū': 'U',
    'Ŭ': 'U',
    'Ů': 'U',
    'Ű': 'U',
    'Ų': 'U',
    'Ǔ': 'U',
    'Ụ': 'U',
    'Ủ': 'U',
    'Ứ': 'U',
    'Ừ': 'U',
    'Ử': 'U',
    'Ữ': 'U',
    'Ự': 'U',
    'Ỳ': 'Y',
    'Ý': 'Y',
    'Ŷ': 'Y',
    'Ÿ': 'Y',
    'Ȳ': 'Y',
    'Ỵ': 'Y',
    'Ỷ': 'Y',
    'Ỹ': 'Y',
    'Ƴ': 'Y',
    'Ɓ': 'B',
    'Ć': 'C',
    'Ĉ': 'Ch',
    'Ċ': 'C',
    'Č': 'Ch',
    'Ç': 'C',
    'Ď': 'D',
    'Đ': 'D',
    'Ɗ': 'D',
    'Ḍ': 'D',
    'Ḏ': 'D',
    'Ð': 'D',
    'Ƒ': 'F',
    'Ĝ': 'G',
    'Ğ': 'Gh',
    'Ġ': 'Gh',
    'Ģ': 'G',
    'Ɠ': 'G',
    'Ĥ': 'H',
    'Ħ': 'H',
    'Ḥ': 'H',
    'Ḫ': 'Kh',
    'Ĵ': 'J',
    'Ķ': 'K',
    'Ḵ': 'K',
    'Ƙ': 'K',
    'Ĺ': 'L',
    'Ļ': 'L',
    'Ľ': 'L',
    'Ŀ': 'L',
    'Ł': 'L',
    'Ḷ': 'L',
    'Ḻ': 'L',
    'Ṁ': 'N',
    'Ṃ': 'N',
    'Ń': 'N',
    'Ņ': 'N',
    'Ň': 'N',
    'Ñ': 'N',
    'Ṅ': 'N',
    'Ṇ': 'N',
    'Ṉ': 'N',
    'Ŋ': 'Ng',
    'Ƥ': 'P',
    'Ŕ': 'R',
    'Ŗ': 'R',
    'Ř': 'R',
    'Ṛ': 'R',
    'Ṟ': 'R',
    'Ś': 'Sh',
    'Ŝ': 'Sh',
    'Ş': 'Sh',
    'Š': 'Sh',
    'Ș': 'Sh',
    'Ṣ': 'Sh',
    'Ţ': 'T',
    'Ť': 'T',
    'Ŧ': 'T',
    'Ṭ': 'T',
    'Ṯ': 'T',
    'Ƭ': 'T',
    'Þ': 'Th',
    'Ŵ': 'W',
    'Ź': 'Z',
    'Ż': 'Z',
    'Ž': 'Zh',
    'Ẓ': 'Z',
    'Ẕ': 'Z',
    '’': '',
    '‘': '',
    'ʼ': '',
    'ʻ': '',
    'ʾ': '',
    'ʿ': '',
    'ˈ': '',
    'ˌ': '',
    '“': '"',
    '”': '"',
    '–': '-',
    '—': '-',
  };

  static final RegExp _combiningMarksRegex = RegExp(
    r'[\u0300-\u036F\u1AB0-\u1AFF\u1DC0-\u1DFF\u20D0-\u20FF\uFE20-\uFE2F]',
  );

  static String toPlainEnglishLetters(String input) {
    if (input.isEmpty) return input;
    final stripped = input.replaceAll(_combiningMarksRegex, '');
    final out = StringBuffer();
    for (final rune in stripped.runes) {
      final ch = String.fromCharCode(rune);
      final mapped = _plainLetterMap[ch];
      if (mapped != null) {
        out.write(mapped);
      } else if (rune < 128) {
        out.write(ch);
      }
    }
    return out
        .toString()
        .replaceAll(
          RegExp(r"'(?!([stmld]|re|ve|ll)\b)", caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
        .trim();
  }

  Future<List<String>?> pronounce(
    String trackId,
    SyncedLyrics lyrics, {
    String source = '',
  }) =>
      _aligned(trackId, lyrics, romanize: true, source: source);

  Future<List<String>?> translate(
    String trackId,
    SyncedLyrics lyrics, {
    String source = '',
  }) =>
      _aligned(trackId, lyrics, romanize: false, source: source);

  Future<List<String>?> _aligned(
    String trackId,
    SyncedLyrics lyrics, {
    required bool romanize,
    String source = '',
  }) async {
    final identity = cacheKey(trackId, source: source);
    final cache = romanize ? _pronunciationCache : _translationCache;
    final cached = cache[identity];
    if (cached != null && cached.length == lyrics.lines.length) return cached;
    if (!lyrics.hasLyrics) return null;

    final key = '${romanize ? 'rm' : 'tr'}:$identity';
    final pending = _alignedInflight[key];
    if (pending != null) return pending;

    final startEpoch = _epoch;
    final startKeyEpoch = _keyEpochs[identity] ?? 0;
    final future = _resolveAligned(lyrics, romanize: romanize).whenComplete(() {
      _alignedInflight.remove(key);
    });
    _alignedInflight[key] = future;
    final result = await future;
    if (result != null &&
        startEpoch == _epoch &&
        startKeyEpoch == (_keyEpochs[identity] ?? 0)) {
      cache[identity] = result;
      _trimCaches();
    }
    return result;
  }

  Future<List<String>?> _resolveAligned(
    SyncedLyrics lyrics, {
    required bool romanize,
  }) async {
    final targetIndices = <int>[];
    for (var i = 0; i < lyrics.lines.length; i++) {
      final l = lyrics.lines[i];
      if (l.isInstrumentalGap || l.isBlank) continue;
      if (romanize && !hasNonLatinScript(l.text)) continue;
      targetIndices.add(i);
    }
    if (targetIndices.isEmpty) return null;

    final chunks = <List<int>>[];
    var currentChunk = <int>[];
    var currentChars = 0;
    for (final idx in targetIndices) {
      final len = lyrics.lines[idx].text.length + 1;
      if (currentChunk.isNotEmpty &&
          (currentChars + len > 420 || currentChunk.length >= 14)) {
        chunks.add(currentChunk);
        currentChunk = <int>[];
        currentChars = 0;
      }
      currentChunk.add(idx);
      currentChars += len;
    }
    if (currentChunk.isNotEmpty) chunks.add(currentChunk);

    final aligned = List<String>.filled(lyrics.lines.length, '');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      for (final chunk in chunks) {
        final joined = chunk.map((i) => lyrics.lines[i].text).join('\n');
        final lines = await _requestAligned(client, joined, romanize: romanize);
        if (lines != null && lines.length == chunk.length) {
          for (var j = 0; j < chunk.length; j++) {
            aligned[chunk[j]] = _clean(lines[j], romanize: romanize);
          }
          continue;
        }
        for (final idx in chunk) {
          final single = await _requestAligned(
            client,
            lyrics.lines[idx].text,
            romanize: romanize,
          );
          if (single != null && single.isNotEmpty) {
            aligned[idx] = _clean(single.join(' '), romanize: romanize);
          }
        }
      }
      if (!aligned.any((s) => s.isNotEmpty)) return null;
      return aligned;
    } catch (e) {
      AppLog.instance.debug('lyrics', 'aligned text failed: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  String _clean(String value, {required bool romanize}) {
    if (!romanize) return value.replaceAll(RegExp(r'[ \t]{2,}'), ' ').trim();
    final plain = toPlainEnglishLetters(value);
    if (plain.isEmpty || hasNonLatinScript(plain)) return '';
    return plain;
  }

  Future<List<String>?> _requestAligned(
    HttpClient client,
    String text, {
    required bool romanize,
  }) async {
    final uri = Uri.https(
      'translate.googleapis.com',
      '/translate_a/single',
      {
        'client': 'gtx',
        'sl': 'auto',
        'tl': 'en',
        'dt': romanize ? 'rm' : 't',
        'q': text,
      },
    );
    final decoded = await _getJson(client, uri);
    if (decoded is! List || decoded.isEmpty || decoded.first is! List) {
      return null;
    }
    final buffer = StringBuffer();
    for (final seg in decoded.first as List) {
      if (seg is! List || seg.isEmpty) continue;
      if (romanize) {
        if (seg.length > 3 && seg[3] != null) buffer.write('${seg[3]}');
      } else if (seg[0] != null) {
        buffer.write('${seg[0]}');
      }
    }
    final out = buffer.toString();
    if (out.trim().isEmpty) return null;
    return out.split('\n');
  }

  Future<({int status, String? body})> _getResponse(
    HttpClient client,
    Uri uri, {
    Map<String, String> headers = const {},
    Duration timeout = _netTimeout,
  }) async {
    final req = await client.getUrl(uri).timeout(timeout);
    req.headers.set(HttpHeaders.userAgentHeader, _ua);
    headers.forEach((key, value) => req.headers.set(key, value));
    final res = await req.close().timeout(timeout);
    const maxBytes = 4 * 1024 * 1024;
    final builder = BytesBuilder(copy: false);
    var overflow = false;
    await for (final chunk in res.timeout(timeout)) {
      if (builder.length + chunk.length > maxBytes) {
        overflow = true;
        break;
      }
      builder.add(chunk);
    }
    if (overflow) {
      return (status: res.statusCode, body: null);
    }
    final body = utf8.decode(builder.takeBytes(), allowMalformed: true).trim();
    return (status: res.statusCode, body: body.isEmpty ? null : body);
  }

  dynamic _tryJsonDecode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  Future<String?> _getText(
    HttpClient client,
    Uri uri, {
    Duration timeout = _netTimeout,
  }) async {
    final res = await _getResponse(client, uri, timeout: timeout);
    if (res.status != 200) return null;
    return res.body;
  }

  Future<dynamic> _getJson(HttpClient client, Uri uri) async {
    final body = await _getText(client, uri);
    if (body == null || body.isEmpty) return null;
    return jsonDecode(body);
  }
}
