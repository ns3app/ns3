import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../backend.dart';
import '../models.dart';
import '../paths.dart';
import 'apple_music_auth.dart';
import 'app_log.dart';
import 'library_store.dart';
import 'provider_guard.dart';

/// Optional MusicBrainz lookup hook (injectable in tests).
typedef MusicBrainzLookup = Future<Track?> Function(Track track);

/// Persisted metadata enrichment cache + multi-provider merge service.
///
/// Lookup order for a track:
/// 1. Source provider `getTrack` / `enrichTrack` (own data is authoritative).
/// 2. Other enabled `metadata_provider` extensions, matched by ISRC or
///    title + artist + duration. Each match is re-fetched with `getTrack` and
///    merged field-by-field without overwriting existing values.
/// 3. Optional MusicBrainz fallback (off by default; disabled when the source
///    manifest sets `skipBuiltInFallback`).
///
/// `skipMetadataEnrichment` on the source manifest stops cross-provider and
/// built-in enrichment; the source's own hooks still run. Results are cached
/// under a source-scoped key (`source|id`) in `<filesDir>/metadata_cache.json`.
class MetadataService {
  MetadataService._({
    String? baseDirectory,
    bool? useMusicBrainz,
    MusicBrainzLookup? musicBrainzLookup,
  })  : _baseDirOverride = baseDirectory,
        _useMusicBrainzOverride = useMusicBrainz,
        _musicBrainzLookupOverride = musicBrainzLookup;

  static final MetadataService instance = MetadataService._();

  /// Isolated instance for tests (no native/network dependencies unless
  /// explicitly exercised).
  @visibleForTesting
  factory MetadataService.test({
    String? baseDirectory,
    bool useMusicBrainz = false,
    MusicBrainzLookup? musicBrainzLookup,
  }) =>
      MetadataService._(
        baseDirectory: baseDirectory,
        useMusicBrainz: useMusicBrainz,
        musicBrainzLookup: musicBrainzLookup,
      );

  static const int _maxCacheEntries = 1200;
  static const Duration _networkTimeout = Duration(seconds: 7);
  static const String _userAgent = 'ns3/1.0 (metadata-enrichment)';

  final String? _baseDirOverride;
  final bool? _useMusicBrainzOverride;
  final MusicBrainzLookup? _musicBrainzLookupOverride;

  bool get useMusicBrainz =>
      _useMusicBrainzOverride ?? LibraryStore.instance.useMusicBrainz;

  BackendClient? _backend;
  final Map<String, _CachedTrack> _cache = {};
  final Map<String, Future<Track>> _inflight = {};
  int _cacheEpoch = 0;
  Future<void> _saveTail = Future<void>.value();
  Future<void>? _loadFuture;
  bool _dirty = false;

  static String cacheKey(String trackId, {String source = ''}) =>
      source.isEmpty ? trackId : '$source|$trackId';

  void attach(BackendClient backend) {
    _backend = backend;
  }

  @visibleForTesting
  BackendClient? get backend => _backend;

  Future<File> _cacheFile() async {
    final override = _baseDirOverride;
    final base =
        override != null && override.isNotEmpty ? override : await filesDir();
    return File('$base${Platform.pathSeparator}metadata_cache.json');
  }

  Future<void> _ensureLoaded() {
    return _loadFuture ??= _load();
  }

  Future<void> _load() async {
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      final entries = decoded['entries'];
      if (entries is! Map) return;
      for (final entry in entries.entries) {
        final key = '${entry.key}';
        final value = entry.value;
        if (key.isEmpty || value is! Map) continue;
        final rawTrack = value['track'];
        if (rawTrack is! Map) continue;
        final track = Track.fromJson(Map<String, dynamic>.from(rawTrack));
        if (track.id.isEmpty) continue;
        if (isOnlineOnlySource(track.source) ||
            key.startsWith('$kAppleMusicSource|')) {
          continue;
        }
        _cache[key] = _CachedTrack(
          track: track,
          updatedAtMs: (value['updatedAtMs'] as num?)?.toInt() ?? 0,
        );
      }
    } catch (error) {
      AppLog.instance.debug('metadata', 'cache load skipped: $error');
    }
  }

  /// Synchronous test/preload hook.
  @visibleForTesting
  Future<void> init() => _ensureLoaded();

  /// Await pending cache writes (useful in tests and before process exit).
  Future<void> flush() => _saveTail;

  Track? cachedTrackFor(Track track) =>
      _cache[cacheKey(track.id, source: track.source)]?.track;

  /// Enrich [track] with richer metadata from its provider and matching
  /// providers. Never throws; on failure/timeout returns the best available
  /// track (the original or a cached enriched copy).
  Future<Track> enrich(
    Track track, {
    bool forceRefresh = false,
    bool allowCache = true,
  }) async {
    if (track.id.isEmpty || track.id.startsWith('local:')) return track;
    // Apple Music is online-only; never run background metadata API calls or
    // persist enrichment for its tracks.
    if (isOnlineOnlySource(track.source)) return track;
    final backend = _backend;
    if (backend == null) return track;

    await _ensureLoaded();
    final key = cacheKey(track.id, source: track.source);

    if (allowCache && !forceRefresh) {
      final cached = _cache[key];
      if (cached != null) {
        return track.mergeMissing(cached.track);
      }
    }

    final pending = _inflight[key];
    if (pending != null && !forceRefresh) return pending;

    final epoch = _cacheEpoch;
    late final Future<Track> future;
    future =
        _enrichRemote(backend, track, key, epoch).catchError((Object error) {
      AppLog.instance.debug(
        'metadata',
        'enrichment failed for ${track.id}: $error',
      );
      return _cache[key]?.track ?? track;
    }).whenComplete(() {
      if (identical(_inflight[key], future)) {
        _inflight.remove(key);
      }
    });
    _inflight[key] = future;
    return future;
  }

  Future<Track> _enrichRemote(
    BackendClient backend,
    Track track,
    String key,
    int epoch,
  ) async {
    var result = track;
    final source = track.source;
    final sourceInfo = source.isEmpty ? null : backend.extensionInfo(source);
    final skipExternal = sourceInfo?.skipMetadataEnrichment == true;
    final skipBuiltIn = sourceInfo?.skipBuiltInFallback == true;

    // 1. The track's own provider is authoritative: refresh details first.
    if (source.isNotEmpty && sourceInfo != null && sourceInfo.loaded) {
      final fresh = await _fetchProviderTrack(backend, source, track.id);
      if (fresh != null) {
        result = result.withMetadataFrom(fresh, source);
      }
      final enriched = await _callProviderEnrich(backend, source, result);
      if (enriched != null) {
        result = result.withMetadataFrom(enriched, source);
      }
      // `getTrack` may return fields that `enrichTrack` mutated in-place; if
      // the provider's hook only returns the same object we still applied the
      // first snapshot above.
    }

    // 2. Cross-provider merge (ISRC or title + artist + duration match).
    if (!skipExternal && _needsRichFill(result)) {
      final candidates = backend
          .providerCandidatesFor('metadata_provider', source: null)
          .where((name) => name != source)
          .toList(growable: false);
      final sharedApple = AppleMusicAuthService.hasSharedOwnerSession;
      for (final provider in candidates) {
        if (!_needsRichFill(result)) break;
        if (provider == kAppleMusicSource && sharedApple) {
          continue;
        }
        final info = backend.extensionInfo(provider);
        if (info == null || !info.enabled || !info.loaded) continue;
        try {
          final merged = await _mergeFromProvider(
            backend,
            provider,
            result,
          );
          if (merged != null) result = merged;
        } catch (error) {
          AppLog.instance.debug(
            'metadata',
            'cross-provider lookup via $provider failed: $error',
          );
        }
      }
    }

    // 3. Optional MusicBrainz fallback.
    if (!skipExternal && !skipBuiltIn && useMusicBrainz) {
      try {
        final lookup = _musicBrainzLookupOverride ?? _lookupMusicBrainz;
        final mb = await lookup(result);
        if (mb != null) result = result.withMetadataFrom(mb, 'musicbrainz');
      } catch (error) {
        AppLog.instance.debug('metadata', 'MusicBrainz lookup skipped: $error');
      }
    }

    if (epoch != _cacheEpoch) return result;
    final onlineOnly = isOnlineOnlySource(track.source) ||
        isOnlineOnlySource(result.source) ||
        key.startsWith('$kAppleMusicSource|');
    if (_changed(track, result) || !_cache.containsKey(key)) {
      _cache[key] = _CachedTrack(
        track: result,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      _trimCache();
      if (!onlineOnly) {
        _dirty = true;
        unawaited(_scheduleSave());
      }
    } else {
      // Refresh timestamp so frequently used entries survive trimming.
      final existing = _cache[key];
      if (existing != null) {
        _cache[key] = _CachedTrack(
          track: existing.track,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
    }
    return result;
  }

  bool _changed(Track before, Track after) =>
      jsonEncode(before.toJson()) != jsonEncode(after.toJson());

  void _trimCache() {
    if (_cache.length <= _maxCacheEntries) return;
    final sorted = _cache.entries.toList()
      ..sort((a, b) => a.value.updatedAtMs.compareTo(b.value.updatedAtMs));
    final removeCount = _cache.length - _maxCacheEntries;
    for (final entry in sorted.take(removeCount)) {
      _cache.remove(entry.key);
    }
  }

  Future<void> _scheduleSave() {
    if (!_dirty) return _saveTail;
    _dirty = false;
    final snapshot = <String, dynamic>{
      'version': 1,
      'entries': {
        for (final entry in _cache.entries)
          if (!isOnlineOnlySource(entry.value.track.source) &&
              !entry.key.startsWith('$kAppleMusicSource|'))
            entry.key: {
              'track': entry.value.track.toJson(),
              'updatedAtMs': entry.value.updatedAtMs,
            },
      },
    };
    _saveTail = _saveTail.then<void>((_) {}, onError: (_) {}).then((_) async {
      try {
        final file = await _cacheFile();
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(snapshot), flush: true);
        await tmp.rename(file.path);
      } catch (error) {
        AppLog.instance.debug('metadata', 'cache save skipped: $error');
      }
    });
    return _saveTail;
  }

  /// Clear in-memory + on-disk metadata cache.
  Future<void> clearCache() async {
    _cacheEpoch++;
    _cache.clear();
    _dirty = true;
    await _scheduleSave();
    try {
      final file = await _cacheFile();
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<Track?> _fetchProviderTrack(
    BackendClient backend,
    String provider,
    String trackId,
  ) async {
    try {
      final raw = await backend.callExtension(provider, 'getTrack', [trackId]);
      return _parseTrack(raw, provider, trackId);
    } catch (error) {
      AppLog.instance.debug('metadata', '$provider.getTrack skipped: $error');
      return null;
    }
  }

  Future<Track?> _callProviderEnrich(
    BackendClient backend,
    String provider,
    Track track,
  ) async {
    try {
      final raw = await backend.callExtension(
        provider,
        'enrichTrack',
        [track.toJson()],
      );
      return _parseTrack(raw, provider, track.id);
    } catch (error) {
      AppLog.instance.debug(
        'metadata',
        '$provider.enrichTrack skipped: $error',
      );
      return null;
    }
  }

  Future<Track?> _mergeFromProvider(
    BackendClient backend,
    String provider,
    Track base,
  ) async {
    final query = base.isrc.isNotEmpty
        ? base.isrc
        : [base.name, base.artists].where((s) => s.isNotEmpty).join(' ');
    if (query.trim().isEmpty) return null;

    dynamic raw;
    try {
      raw = await backend.callExtension(
        provider,
        'searchTracks',
        [query, 5],
      );
    } catch (error) {
      if (_isUnsupported(error)) {
        try {
          raw = await backend.callExtension(
            provider,
            'customSearch',
            [
              query,
              {'limit': 5}
            ],
          );
        } catch (err) {
          AppLog.instance.debug(
            'metadata',
            '$provider.searchTracks skipped: $err',
          );
          return null;
        }
      } else {
        AppLog.instance.debug(
          'metadata',
          '$provider.searchTracks failed: $error',
        );
        return null;
      }
    }

    final candidates = _extractTracks(raw, provider).where(
      (candidate) => _matches(base, candidate),
    );
    if (candidates.isEmpty) return null;

    // Prefer an exact ISRC match if multiple candidates matched.
    Track best = candidates.first;
    if (base.isrc.isNotEmpty) {
      for (final candidate in candidates) {
        if (candidate.isrc.toUpperCase() == base.isrc.toUpperCase()) {
          best = candidate;
          break;
        }
      }
    }

    Track detail = best;
    try {
      final fetched = await _fetchProviderTrack(backend, provider, best.id);
      if (fetched != null) detail = detail.mergeMissing(fetched);
    } catch (_) {}

    final merged = base.withMetadataFrom(detail, provider);
    // Fill source provenance for fields that were previously populated from
    // the candidate's own search payload (withMetadataFrom handles all).
    return merged;
  }

  static bool _isUnsupported(Object error) {
    final text = '$error'.toLowerCase();
    return text.contains('function not registered') ||
        text.contains('not a function') ||
        text.contains('method not found');
  }

  Track? _parseTrack(dynamic raw, String provider, String fallbackId) {
    dynamic value = raw;
    if (value is Map) {
      final map = Map<String, dynamic>.from(value);
      if (map['success'] == false) return null;
      if (map['track'] is Map) {
        value = map['track'];
      } else if (map['data'] is Map) {
        value = map['data'];
      } else if (map['item'] is Map) {
        value = map['item'];
      } else {
        value = map;
      }
    }
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    if ('${map['id'] ?? ''}'.isEmpty) map['id'] = fallbackId;
    final track = Track.fromJson(map);
    if (track.id.isEmpty && track.name.isEmpty) return null;
    return track.source.isEmpty ? track.copyWith(source: provider) : track;
  }

  List<Track> _extractTracks(dynamic raw, String provider) {
    dynamic source = raw;
    if (source is Map) {
      final map = Map<String, dynamic>.from(source);
      if (map['success'] == false) return const [];
      if (map['tracks'] is List) {
        source = map['tracks'];
      } else if (map['results'] is List) {
        source = map['results'];
      } else if (map['items'] is List) {
        source = map['items'];
      } else if (map['data'] is List) {
        source = map['data'];
      } else if (map['data'] is Map) {
        final data = Map<String, dynamic>.from(map['data'] as Map);
        if (data['tracks'] is List) {
          source = data['tracks'];
        } else if (data['results'] is List) {
          source = data['results'];
        } else {
          final single = _parseTrack(map, provider, '');
          return single == null ? const [] : [single];
        }
      } else {
        final single = _parseTrack(map, provider, '');
        return single == null ? const [] : [single];
      }
    }
    if (source is! List) return const [];
    final out = <Track>[];
    for (final entry in source) {
      if (entry is! Map) continue;
      final map = Map<String, dynamic>.from(entry);
      if (map['item_type'] == 'album' ||
          map['item_type'] == 'artist' ||
          map['item_type'] == 'playlist') {
        continue;
      }
      final track = _parseTrack(map, provider, '');
      if (track != null) out.add(track);
    }
    return out;
  }

  static final RegExp _metaNonAlphaNumRe =
      RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  static String _normalizeTitle(String value) => value
      .toLowerCase()
      .replaceAll(
        RegExp(
            r'\s*[\(\[][^\)\]]*(?:feat|ft\.?|remaster|version|edit|live|mono|stereo|official|audio|video|lyric)[^\)\]]*[\)\]]'),
        '',
      )
      .replaceAll(_metaNonAlphaNumRe, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static Set<String> _artistTokens(String value) => value
      .toLowerCase()
      .split(RegExp(r'\s*(?:,|&|×|/|\bfeat\.?\b|\bft\.?\b|\band\b|\bx\b)\s*'))
      .map((entry) => entry.replaceAll(_metaNonAlphaNumRe, ' ').trim())
      .where((entry) => entry.isNotEmpty)
      .toSet();

  static bool _matches(Track base, Track candidate) {
    final aIsrc = base.isrc.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    final bIsrc =
        candidate.isrc.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (aIsrc.isNotEmpty && bIsrc.isNotEmpty) {
      if (aIsrc != bIsrc) return false;
      return true;
    }

    final aTitle = _normalizeTitle(base.name);
    final bTitle = _normalizeTitle(candidate.name);
    if (aTitle.isEmpty || bTitle.isEmpty) return false;
    final titleMatches = aTitle == bTitle ||
        (aTitle.length >= 3 &&
            bTitle.length >= 3 &&
            (aTitle.contains(bTitle) || bTitle.contains(aTitle)));
    if (!titleMatches) return false;

    final aArtists = _artistTokens(base.artists);
    final bArtists = _artistTokens(candidate.artists);
    if (aArtists.isEmpty || bArtists.isEmpty) return false;
    final artistMatches = aArtists.intersection(bArtists).isNotEmpty ||
        aArtists.any(
          (artist) => bArtists.any(
            (other) =>
                artist.length >= 3 &&
                other.length >= 3 &&
                (artist.contains(other) || other.contains(artist)),
          ),
        );
    if (!artistMatches) return false;

    if (base.durationMs > 0 && candidate.durationMs > 0) {
      final diff = (base.durationMs - candidate.durationMs).abs();
      if (diff > 5000) return false;
    }
    return true;
  }

  static bool _needsRichFill(Track track) {
    return track.isrc.isEmpty ||
        track.albumName.isEmpty ||
        track.images.isEmpty ||
        track.albumArtist.isEmpty ||
        track.genre.isEmpty ||
        track.releaseDate.isEmpty ||
        track.trackNumber <= 0 ||
        track.label.isEmpty ||
        track.composer.isEmpty ||
        track.copyright.isEmpty;
  }

  static String _escapeLucene(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll('"', r'\"').trim();

  Future<Track?> _lookupMusicBrainz(Track track) async {
    final isrc = track.isrc.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    final name = _escapeLucene(track.name);
    final artists = _escapeLucene(track.artists);
    final String query;
    if (isrc.isNotEmpty) {
      query = 'isrc:$isrc';
    } else if (name.isEmpty) {
      return null;
    } else if (artists.isNotEmpty) {
      query = 'recording:"$name" AND artist:"$artists"';
    } else {
      query = 'recording:"$name"';
    }
    final client = HttpClient()..connectionTimeout = _networkTimeout;
    try {
      final uri = Uri.https('musicbrainz.org', '/ws/2/recording/', {
        'query': query,
        'fmt': 'json',
        'limit': '3',
      });
      final req = await client.getUrl(uri).timeout(_networkTimeout);
      req.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(_networkTimeout);
      if (res.statusCode != 200) {
        await res
            .drain<void>()
            .timeout(const Duration(seconds: 2))
            .catchError((_) {});
        return null;
      }
      final body = await res.transform(utf8.decoder).join().timeout(
            _networkTimeout,
          );
      final decoded = jsonDecode(body);
      if (decoded is! Map || decoded['recordings'] is! List) return null;
      final recordings = (decoded['recordings'] as List).whereType<Map>();
      for (final raw in recordings) {
        final recording = Map<String, dynamic>.from(raw);
        final score = (recording['score'] as num?)?.toInt() ?? 0;
        if (score > 0 && score < 70) continue;
        final title = '${recording['title'] ?? ''}'.trim();
        if (title.isEmpty) continue;
        final credits =
            (recording['artist-credit'] as List? ?? const []).whereType<Map>();
        final artists = credits
            .map((credit) =>
                '${credit['name'] ?? credit['artist']?['name'] ?? ''}')
            .where((name) => name.isNotEmpty)
            .join(', ');
        final releases =
            (recording['releases'] as List? ?? const []).whereType<Map>();
        var albumName = '';
        var releaseDate = '${recording['first-release-date'] ?? ''}'.trim();
        var label = '';
        for (final release in releases) {
          if (albumName.isEmpty) {
            albumName = '${release['title'] ?? ''}'.trim();
          }
          if (releaseDate.isEmpty) {
            releaseDate = '${release['date'] ?? ''}'.trim();
          }
          final info = release['label-info'];
          if (label.isEmpty && info is List) {
            for (final item in info.whereType<Map>()) {
              final lbl = item['label'];
              final name = lbl is Map ? '${lbl['name'] ?? ''}' : '';
              if (name.isNotEmpty) {
                label = name;
                break;
              }
            }
          }
        }
        return Track(
          id: track.id,
          name: title,
          artists: artists,
          albumName: albumName,
          releaseDate: releaseDate,
          label: label,
          source: 'musicbrainz',
        );
      }
    } finally {
      client.close(force: true);
    }
    return null;
  }
}

class _CachedTrack {
  final Track track;
  final int updatedAtMs;

  const _CachedTrack({required this.track, required this.updatedAtMs});
}
