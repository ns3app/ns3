import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../paths.dart' as paths;
import 'app_log.dart';
import 'library_store.dart';
import 'provider_guard.dart';

/// Cache usage snapshot displayed in Settings.
class CacheStats {
  final int tracks;
  final int bytes;
  const CacheStats({required this.tracks, required this.bytes});

  String get label {
    if (tracks == 0 && bytes == 0) return 'Empty';
    return '$tracks ${tracks == 1 ? 'track' : 'tracks'} • ${formatBytes(bytes)}';
  }
}

/// Detailed cache info for a single track (shown in Song Details).
class TrackCacheInfo {
  final bool cached;
  final bool caching;
  final double progress;
  final bool isHls;
  final int bytes;
  final int segments;

  const TrackCacheInfo({
    this.cached = false,
    this.caching = false,
    this.progress = 0,
    this.isHls = false,
    this.bytes = 0,
    this.segments = 0,
  });
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 KB';
  final mb = bytes / (1024 * 1024);
  if (mb < 1) return '${(bytes / 1024).round()} KB';
  return '${mb.toStringAsFixed(1)} MB';
}

/// High-speed on-disk audio cache for the current and upcoming queue tracks.
///
/// Downloads HLS segments in parallel (6 concurrent workers) so the currently
/// playing song is fully cached within ~1-2 seconds — making repeat and
/// previous/next track switches instantaneous with zero re-buffering.
class SongCacheManager {
  SongCacheManager._();

  static final SongCacheManager instance = SongCacheManager._();

  static const int _maxTracks = 24;
  static const int _hlsConcurrency = 6;

  /// Stable cache key that keeps tracks with the same id from different
  /// extension providers from sharing a disk cache entry.
  static String cacheKey(String trackId, {String source = ''}) =>
      source.isEmpty ? trackId : '$source|$trackId';

  final Map<String, Future<void>> _inflight = {};
  final Set<String> _cachedIds = {};
  final ValueNotifier<Map<String, double>> progress =
      ValueNotifier<Map<String, double>>(const {});
  Directory? _rootDir;
  bool _indexLoaded = false;

  Future<Directory> _root() async {
    final existing = _rootDir;
    if (existing != null) return existing;
    final base = await paths.filesDir();
    final dir = Directory('$base${Platform.pathSeparator}audio_cache');
    _rootDir = dir;
    return dir;
  }

  String _safeId(String trackId) {
    // Keep cache directory names bounded, collision-resistant, and impossible
    // to resolve to '.' or '..'.
    final sanitized = trackId
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .replaceAll(RegExp(r'^\.+'), '');
    final prefix = sanitized.isEmpty
        ? 'track'
        : (sanitized.length > 48 ? sanitized.substring(0, 48) : sanitized);
    var hash = 0x811c9dc5;
    for (final unit in utf8.encode(trackId)) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return '${prefix}_${hash.toRadixString(16).padLeft(8, '0')}';
  }

  Future<Directory> _trackDir(String trackId) async {
    final root = await _root();
    final safe = _safeId(trackId);
    final dir = Directory('${root.path}${Platform.pathSeparator}$safe');
    if (dir.parent.path != root.path) {
      throw StateError('Invalid cache path for $trackId');
    }
    return dir;
  }

  Future<File> _completeMarker(String trackId) async => File(
        '${(await _trackDir(trackId)).path}${Platform.pathSeparator}complete',
      );

  Future<File> _localPlaylist(String trackId) async => File(
        '${(await _trackDir(trackId)).path}${Platform.pathSeparator}index.m3u8',
      );

  Future<File> _localAudio(String trackId) async => File(
        '${(await _trackDir(trackId)).path}${Platform.pathSeparator}audio.bin',
      );

  Future<void> init() async {
    try {
      final root = await _root();
      await root.create(recursive: true);
      if (!_indexLoaded) {
        _indexLoaded = true;
        await for (final entity in root.list()) {
          if (entity is! Directory) continue;
          final marker = File(
            '${entity.path}${Platform.pathSeparator}complete',
          );
          if (await marker.exists()) {
            final name = entity.uri.pathSegments
                .where((s) => s.isNotEmpty)
                .fold<String>('', (p, e) => e);
            _cachedIds.add(name);
          }
        }
      }
    } catch (_) {}
  }

  /// Fast synchronous check for UI badges (updated as tracks finish caching).
  bool isCachedSync(String trackId, {String source = ''}) =>
      !isOnlineOnlySource(source) &&
      _cachedIds.contains(_safeId(cacheKey(trackId, source: source)));

  bool isCachingSync(String trackId, {String source = ''}) =>
      !isOnlineOnlySource(source) &&
      _inflight.containsKey(cacheKey(trackId, source: source));

  double progressOf(String trackId, {String source = ''}) =>
      isOnlineOnlySource(source)
          ? 0
          : progress.value[cacheKey(trackId, source: source)] ?? 0;

  void _setProgress(String trackId, double? value) {
    final next = Map<String, double>.from(progress.value);
    if (value == null) {
      if (!next.containsKey(trackId)) return;
      next.remove(trackId);
    } else {
      next[trackId] = value.clamp(0.0, 1.0);
    }
    progress.value = next;
  }

  /// Returns a local playable source for [trackId] when fully cached.
  Future<CachedAudio?> getCached(String trackId, {String source = ''}) async {
    if (isOnlineOnlySource(source)) return null;
    final key = cacheKey(trackId, source: source);
    try {
      final marker = await _completeMarker(key);
      if (!await marker.exists()) {
        _cachedIds.remove(_safeId(key));
        return null;
      }
      final playlist = await _localPlaylist(key);
      if (await playlist.exists() && await playlist.length() > 0) {
        _cachedIds.add(_safeId(key));
        // Touch LRU timestamp in the background.
        unawaited(
          marker.writeAsString(DateTime.now().toIso8601String()).catchError(
                (_) => marker,
              ),
        );
        return CachedAudio(uri: Uri.file(playlist.path), isHls: true);
      }
      final audio = await _localAudio(key);
      if (await audio.exists() && await audio.length() > 0) {
        _cachedIds.add(_safeId(key));
        unawaited(
          marker.writeAsString(DateTime.now().toIso8601String()).catchError(
                (_) => marker,
              ),
        );
        return CachedAudio(uri: Uri.file(audio.path), isHls: false);
      }
    } catch (_) {}
    return null;
  }

  /// Detailed cache snapshot for a single track (used by Song Details sheet).
  Future<TrackCacheInfo> trackInfo(String trackId, {String source = ''}) async {
    if (isOnlineOnlySource(source)) return const TrackCacheInfo();
    final key = cacheKey(trackId, source: source);
    final caching = _inflight.containsKey(key);
    final prog = progressOf(trackId, source: source);
    try {
      final dir = await _trackDir(key);
      final marker = await _completeMarker(key);
      if (!await marker.exists()) {
        return TrackCacheInfo(cached: false, caching: caching, progress: prog);
      }
      var bytes = 0;
      var segments = 0;
      var isHls = false;
      if (await dir.exists()) {
        await for (final f in dir.list(recursive: true)) {
          if (f is! File) continue;
          bytes += await f.length();
          final name = f.uri.pathSegments.last;
          if (name == 'index.m3u8') isHls = true;
          if (name.startsWith('seg_')) segments++;
        }
      }
      return TrackCacheInfo(
        cached: true,
        caching: false,
        progress: 1.0,
        isHls: isHls,
        bytes: bytes,
        segments: segments,
      );
    } catch (_) {
      return TrackCacheInfo(cached: false, caching: caching, progress: prog);
    }
  }

  /// Returns total cached tracks and byte size.
  Future<CacheStats> stats() async {
    try {
      final root = await _root();
      if (!await root.exists()) return const CacheStats(tracks: 0, bytes: 0);
      var tracks = 0;
      var bytes = 0;
      await for (final entity in root.list()) {
        if (entity is! Directory) continue;
        final marker = File('${entity.path}${Platform.pathSeparator}complete');
        if (await marker.exists()) tracks++;
        await for (final f in entity.list(recursive: true)) {
          if (f is File) bytes += await f.length();
        }
      }
      return CacheStats(tracks: tracks, bytes: bytes);
    } catch (_) {
      return const CacheStats(tracks: 0, bytes: 0);
    }
  }

  final Map<String, int> _cacheGen = {};
  int _globalGen = 0;

  /// Caches [info] for [trackId] in the background. Safe to call repeatedly.
  void prefetch(
    String trackId,
    StreamInfo info, {
    String source = '',
    bool force = false,
    Set<String> keep = const {},
  }) {
    if (isOnlineOnlySource(source)) return;
    if (trackId.isEmpty || !info.success || !info.hasPlayableUri) return;
    final key = cacheKey(trackId, source: source);
    if (_inflight.containsKey(key)) return;
    if (!force && _cachedIds.contains(_safeId(key))) return;
    final gen = (_cacheGen[key] ?? 0) + 1;
    _cacheGen[key] = gen;
    final globalGen = _globalGen;
    _setProgress(key, 0.01);
    late final Future<void> job;
    job = _cache(
      key,
      info,
      force: force,
      gen: gen,
      globalGen: globalGen,
      keep: keep,
    ).whenComplete(() {
      if (identical(_inflight[key], job)) {
        _inflight.remove(key);
        _setProgress(key, null);
      }
    });
    _inflight[key] = job;
  }

  bool _isStale(String key, int gen, int globalGen) =>
      _globalGen != globalGen || _cacheGen[key] != gen;

  Future<void> _cache(
    String trackId,
    StreamInfo info, {
    bool force = false,
    required int gen,
    required int globalGen,
    Set<String> keep = const {},
  }) async {
    try {
      await init();
      if (_isStale(trackId, gen, globalGen)) return;
      final marker = await _completeMarker(trackId);
      if (!force && await marker.exists()) {
        _cachedIds.add(_safeId(trackId));
        await marker.writeAsString(DateTime.now().toIso8601String());
        return;
      }
      final dir = await _trackDir(trackId);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      if (_isStale(trackId, gen, globalGen)) return;
      await dir.create(recursive: true);

      if (info.isHls) {
        final playlistUrl =
            info.hlsUrl.isNotEmpty ? info.hlsUrl : info.hlsMasterUrl;
        if (playlistUrl.isEmpty) return;
        await _cacheHls(trackId, playlistUrl, info, dir);
      } else if (info.url.isNotEmpty) {
        await _cacheProgressive(trackId, info, dir);
      } else {
        return;
      }

      if (_isStale(trackId, gen, globalGen)) {
        if (await dir.exists()) await dir.delete(recursive: true);
        return;
      }
      await (await _completeMarker(trackId)).writeAsString(
        DateTime.now().toIso8601String(),
      );
      _cachedIds.add(_safeId(trackId));
      _setProgress(trackId, 1.0);
      AppLog.instance.info('cache', 'cached $trackId');
      await _evict(keep: {...keep, trackId});
    } catch (error) {
      _cachedIds.remove(_safeId(trackId));
      AppLog.instance.warn('cache', 'cache failed for $trackId: $error');
      try {
        final dir = await _trackDir(trackId);
        final marker = await _completeMarker(trackId);
        if (await dir.exists() && !await marker.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }

  Future<void> _cacheHls(
    String trackId,
    String playlistUrl,
    StreamInfo info,
    Directory dir,
  ) async {
    final baseUri = Uri.parse(playlistUrl);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = _hlsConcurrency;
    try {
      final fetched = await _getText(
        client,
        baseUri,
        info.userAgent,
        headers: info.headers,
      );
      final playlistText = fetched.body;
      final resolvedBase = fetched.finalUri;
      if (playlistText.contains('#EXT-X-STREAM-INF')) {
        throw Exception('Cannot cache HLS master playlist directly');
      }

      final lines = playlistText.split('\n');
      final uriRegex = RegExp(r'URI="([^"]+)"');
      final localLines = <String>[];
      final jobs = <({Uri uri, File file})>[];
      var segIndex = 0;
      var auxIndex = 0;

      for (final raw in lines) {
        final line = raw.trimRight();
        final trimmed = line.trim();
        if (trimmed.isEmpty) {
          localLines.add(line);
          continue;
        }
        if (trimmed.startsWith('#')) {
          if (trimmed.startsWith('#EXT-X-MAP:') ||
              trimmed.startsWith('#EXT-X-KEY:')) {
            final match = uriRegex.firstMatch(line);
            if (match != null) {
              final resolved = resolvedBase.resolve(match.group(1)!);
              final name = 'aux_${auxIndex.toString().padLeft(2, '0')}.bin';
              auxIndex++;
              final file = File('${dir.path}${Platform.pathSeparator}$name');
              jobs.add((uri: resolved, file: file));
              localLines.add(
                line.replaceRange(match.start, match.end, 'URI="$name"'),
              );
              continue;
            }
          }
          localLines.add(line);
          continue;
        }

        final resolved = resolvedBase.resolve(trimmed);
        final ext = resolved.path.toLowerCase().endsWith('.m4s') ? 'm4s' : 'ts';
        final name = 'seg_${segIndex.toString().padLeft(4, '0')}.$ext';
        segIndex++;
        final file = File('${dir.path}${Platform.pathSeparator}$name');
        jobs.add((uri: resolved, file: file));
        localLines.add(name);
      }

      if (segIndex == 0) {
        throw Exception('HLS playlist has no segments');
      }

      // Download segments in parallel batches for ~5-6x faster full-song cache.
      var completed = 0;
      var cursor = 0;
      Object? firstError;
      final workers = List.generate(
        jobs.length < _hlsConcurrency ? jobs.length : _hlsConcurrency,
        (_) async {
          while (firstError == null) {
            final idx = cursor++;
            if (idx >= jobs.length) break;
            final job = jobs[idx];
            try {
              await _downloadToFile(
                client,
                job.uri,
                job.file,
                info.userAgent,
                headers: info.headers,
              );
              completed++;
              _setProgress(trackId, completed / jobs.length);
            } catch (e) {
              firstError ??= e;
              break;
            }
          }
        },
      );
      await Future.wait(workers);
      if (firstError != null) throw firstError!;

      final playlist = File('${dir.path}${Platform.pathSeparator}index.m3u8');
      await playlist.writeAsString(localLines.join('\n'), flush: true);
      AppLog.instance.info(
        'cache',
        'cached HLS $trackId segments=$segIndex (parallel)',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _cacheProgressive(
    String trackId,
    StreamInfo info,
    Directory dir,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final file = File('${dir.path}${Platform.pathSeparator}audio.bin');
      await _downloadToFile(
        client,
        Uri.parse(info.url),
        file,
        info.userAgent,
        headers: info.headers,
        onProgress: (ratio) => _setProgress(trackId, ratio),
      );
    } finally {
      client.close(force: true);
    }
  }

  void _applyCacheHeaders(
    HttpClientRequest req,
    String userAgent,
    Map<String, String> headers, {
    required bool sameOrigin,
  }) {
    for (final entry in headers.entries) {
      final k = entry.key.toLowerCase();
      if (k.isEmpty || k == 'accept-encoding') continue;
      if (!sameOrigin && (k == 'authorization' || k == 'cookie')) continue;
      req.headers.set(entry.key, entry.value);
    }
    if (userAgent.isNotEmpty) {
      req.headers.set(HttpHeaders.userAgentHeader, userAgent);
    }
    req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
  }

  Future<({HttpClientResponse response, Uri finalUri})> _openCacheGet(
    HttpClient client,
    Uri uri,
    String userAgent,
    Map<String, String> headers,
  ) async {
    var current = uri;
    var sameOrigin = true;
    for (var hop = 0; hop <= 5; hop++) {
      sameOrigin = sameOrigin &&
          current.scheme == uri.scheme &&
          current.host == uri.host &&
          current.port == uri.port;
      final req = await client.getUrl(current).timeout(const Duration(seconds: 20));
      req.followRedirects = false;
      _applyCacheHeaders(req, userAgent, headers, sameOrigin: sameOrigin);
      final res = await req.close().timeout(const Duration(seconds: 25));
      final status = res.statusCode;
      final redirect = status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308;
      if (!redirect) return (response: res, finalUri: current);
      final loc = res.headers.value(HttpHeaders.locationHeader);
      await res.drain<void>().timeout(const Duration(seconds: 3)).catchError((_) {});
      if (loc == null || loc.isEmpty || hop == 5) {
        throw Exception('HTTP $status redirect failed');
      }
      current = current.resolve(loc);
    }
    throw Exception('Too many redirects');
  }

  Future<({String body, Uri finalUri})> _getText(
    HttpClient client,
    Uri uri,
    String userAgent, {
    Map<String, String> headers = const {},
  }) async {
    final opened = await _openCacheGet(client, uri, userAgent, headers);
    final res = opened.response;
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode} for playlist');
    }
    final body = await res
        .transform(const Utf8Decoder(allowMalformed: true))
        .join()
        .timeout(const Duration(seconds: 25));
    return (body: body, finalUri: opened.finalUri);
  }

  Future<void> _downloadToFile(
    HttpClient client,
    Uri uri,
    File file,
    String userAgent, {
    Map<String, String> headers = const {},
    void Function(double ratio)? onProgress,
  }) async {
    final opened = await _openCacheGet(client, uri, userAgent, headers);
    final res = opened.response;
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}');
    }
    final total = res.contentLength;
    var received = 0;
    final sink = file.openWrite();
    try {
      if (onProgress != null && total > 0) {
        await for (final chunk in res.timeout(const Duration(seconds: 45))) {
          sink.add(chunk);
          received += chunk.length;
          onProgress(received / total);
        }
      } else {
        await res.pipe(sink).timeout(const Duration(seconds: 60));
      }
    } finally {
      await sink.close();
    }
    if (!await file.exists() || await file.length() == 0) {
      throw Exception('Downloaded empty file');
    }
  }

  /// Keeps [keep] track IDs plus most-recently-completed caches up to limits.
  Future<void> evictExcept(Set<String> keep) async {
    await _evict(keep: keep);
  }

  Future<void> _evict({required Set<String> keep}) async {
    try {
      final root = await _root();
      if (!await root.exists()) return;
      final entries = <_CacheEntry>[];
      await for (final entity in root.list()) {
        if (entity is! Directory) continue;
        final name = entity.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .fold<String>('', (p, e) => e);
        final marker = File('${entity.path}${Platform.pathSeparator}complete');
        final complete = await marker.exists();
        DateTime mtime = DateTime.fromMillisecondsSinceEpoch(0);
        if (complete) {
          try {
            mtime = await marker.lastModified();
          } catch (_) {}
        }
        var size = 0;
        try {
          await for (final f in entity.list(recursive: true)) {
            if (f is File) size += await f.length();
          }
        } catch (_) {}
        entries.add(
          _CacheEntry(
            id: name,
            dir: entity,
            mtime: mtime,
            bytes: size,
            complete: complete,
          ),
        );
      }

      for (final e in entries.where((e) => !e.complete)) {
        if (_inflight.keys.any((k) => _safeId(k) == e.id)) continue;
        try {
          await e.dir.delete(recursive: true);
        } catch (_) {}
      }

      final complete = entries.where((e) => e.complete).toList()
        ..sort((a, b) => b.mtime.compareTo(a.mtime));
      var totalBytes = 0;
      final kept = <String>{};
      final safeKeep = keep.map(_safeId).toSet();
      final maxBytes = LibraryStore.instance.cacheLimitMb * 1024 * 1024;
      final maxTracks =
          math.max(_maxTracks, LibraryStore.instance.cacheLimitMb ~/ 15);
      for (final e in complete) {
        final isKept = safeKeep.contains(e.id);
        final overCount = !isKept && kept.length >= maxTracks;
        final overBytes = !isKept && (totalBytes + e.bytes) > maxBytes;
        if (!isKept && (overCount || overBytes)) {
          try {
            await e.dir.delete(recursive: true);
            _cachedIds.remove(e.id);
            AppLog.instance.debug('cache', 'evicted ${e.id}');
          } catch (_) {}
          continue;
        }
        kept.add(e.id);
        totalBytes += e.bytes;
      }
    } catch (_) {}
  }

  /// Removes a single cached track directory.
  Future<void> remove(String trackId, {String source = ''}) async {
    if (isOnlineOnlySource(source)) return;
    final key = cacheKey(trackId, source: source);
    _cacheGen[key] = (_cacheGen[key] ?? 0) + 1;
    _inflight.remove(key);
    _setProgress(key, null);
    _cachedIds.remove(_safeId(key));
    try {
      final dir = await _trackDir(key);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }

  /// Clear all cached audio.
  Future<void> clear() async {
    _globalGen++;
    _inflight.clear();
    progress.value = const {};
    _cachedIds.clear();
    try {
      final root = await _root();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
      await root.create(recursive: true);
    } catch (_) {}
  }
}

class CachedAudio {
  final Uri uri;
  final bool isHls;
  const CachedAudio({required this.uri, required this.isHls});
}

class _CacheEntry {
  final String id;
  final Directory dir;
  final DateTime mtime;
  final int bytes;
  final bool complete;
  const _CacheEntry({
    required this.id,
    required this.dir,
    required this.mtime,
    required this.bytes,
    required this.complete,
  });
}
