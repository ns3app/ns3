import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../paths.dart' as paths;
import 'app_log.dart';
import 'lyric_models.dart';
import 'player_controller.dart';
import 'ttml_parser.dart';

/// Lyrics pipeline with TTML-first format sniffing.
///
/// Every provider response is inspected and parsed at the highest fidelity it
/// offers: Apple TTML (word/syllable + background vocals + duet agents) →
/// Enhanced/standard LRC (line + word) → plain text. Results are cached with
/// in-flight de-duplication and a short negative cache so failed lookups never
/// re-run the whole provider chain on every remount.
class LyricsService {
  LyricsService._({String? baseDirectory}) : _baseDirOverride = baseDirectory;

  static final LyricsService instance = LyricsService._();

  /// Isolated service instance for tests (disk cache under [baseDirectory] and
  /// no cross-test memory state).
  @visibleForTesting
  factory LyricsService.test({String? baseDirectory}) =>
      LyricsService._(baseDirectory: baseDirectory);

  static const String _ua = 'ns3/1.0';
  static const Duration _netTimeout = Duration(seconds: 6);
  static const Duration _missTtl = Duration(seconds: 90);

  final String? _baseDirOverride;
  Directory? _cacheDirCache;
  Future<void> _diskTail = Future<void>.value();
  final Set<String> _diskChecked = {};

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

  String cleanTitle(String raw) {
    var s = raw.replaceAll(_controlNoiseRegex, '');
    s = s.replaceAll(
      RegExp(
        r'\s*[\(\[][^\)\]]*(?:from|official|lyric|lyrical|audio|video|ft\.?|feat\.?|remaster|version|slowed|reverb|4k|hd|full\s*song|ost|coke\s*studio)[^\)\]]*[\)\]]',
        caseSensitive: false,
      ),
      '',
    );
    s = s.replaceAll(RegExp(r'\s*\|.*$'), '');
    s = s.replaceAll(
      RegExp(
        r'\s*[-–—]\s*(?:from|single|official|lyrical|full\s*song|audio|video|ost|coke\s*studio).*$',
        caseSensitive: false,
      ),
      '',
    );
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String primaryArtist(String raw) {
    final cleaned = raw.replaceAll(_controlNoiseRegex, '');
    final parts = cleaned.split(
      RegExp(r'\s*(?:,|&|×|\bx\b|\bfeat\.?\b|\bft\.?\b|،)\s*',
          caseSensitive: false),
    );
    return parts.isNotEmpty ? parts.first.trim() : cleaned.trim();
  }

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

    // Offline/restart cache: reuse persisted LRC before any network call.
    if (!track.id.startsWith('local:')) {
      final disk = await _readDisk(key);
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

    final future = _resolve(track).whenComplete(() => _inflight.remove(key));
    _inflight[key] = future;
    final result = await future;
    if (result.hasLyrics || result.isInstrumental) {
      _cache[key] = result;
      _misses.remove(key);
      _trimCaches();
      if (!track.id.startsWith('local:')) {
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

    final skipBuiltIns = track.source.isNotEmpty &&
        PlayerController.instance.shouldSkipBuiltInFallback(track.source);
    if (!skipBuiltIns) {
      final candidates = <Future<SyncedLyrics?> Function()>[
        () => _fetchZarz(track),
        () => _fetchLrcRed(track),
        () => _fetchLrcLib(track),
        () => _fetchLyricsOvh(track),
      ];
      for (final lookup in candidates) {
        final result = await lookup();
        if (result == null || !(result.hasLyrics || result.isInstrumental)) {
          continue;
        }
        if (result.isSynced || result.isInstrumental || lowFidelity == null) {
          return result;
        }
        // Extension provided plain lyrics; keep the first built-in match too
        // unless it is clearly higher fidelity (synced handled above).
        return result;
      }
    }

    // 2. Legacy / cross-extension fallback (plain getLyrics chain).
    if (lowFidelity == null) {
      final built = await _fetchExtension(track, source: null);
      if (built != null) return built;
    }

    return lowFidelity ?? const SyncedLyrics();
  }

  Future<SyncedLyrics?> _fetchExtension(
    Track track, {
    String? source,
  }) async {
    try {
      final ext = await PlayerController.instance.fetchLyrics(
        track.id,
        source: source,
        allowLegacyFallback: false,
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
    while (_misses.length > 120) {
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
          RegExp(r'<\d+:\d{2}(?:[.:]\d{1,3})?>').hasMatch(trimmed);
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

  static int _min(int a, int b) => a < b ? a : b;

  /// Title-similarity gate so an unrelated catalogue entry can never win.
  static bool _titlePlausible(String candidate, String wanted) {
    if (candidate.isEmpty || wanted.isEmpty) return false;
    if (candidate == wanted) return true;
    if (candidate.contains(wanted) || wanted.contains(candidate)) return true;
    final a = candidate.split(RegExp(r'\s+')).toSet();
    final b = wanted.split(RegExp(r'\s+')).toSet();
    if (a.isEmpty || b.isEmpty) return false;
    final shared = a.intersection(b).length;
    return shared / _min(a.length, b.length) >= 0.6;
  }

  Future<SyncedLyrics?> _fetchZarz(Track track) async {
    final title = cleanTitle(track.name);
    final artist = primaryArtist(track.artists);
    if (title.isEmpty && track.appleMusicId.trim().isEmpty) return null;

    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      // Exact Apple Music id from enriched metadata — avoids fuzzy iTunes
      // search mismatches and unlocks TTML/word-synced lyrics.
      const formats = <String, String>{
        'ttml': 'Zarz • TTML',
        'elrc': 'Zarz-LRC • Word synced',
        'lrc': 'Zarz-LRC • Synced',
        'plain': 'Zarz-LRC',
      };
      final knownAppleId = track.appleMusicId.trim();
      if (knownAppleId.isNotEmpty) {
        for (final entry in formats.entries) {
          final text = await _getText(
            client,
            Uri.https('api.zarz.moe', '/apple-music/lyrics', {
              'id': knownAppleId,
              'format': entry.key,
            }),
          );
          if (text == null || text.isEmpty) continue;
          final built = _build(text, entry.value, track);
          if (built != null && (built.hasLyrics || built.isInstrumental)) {
            return built;
          }
        }
      }

      final terms = <String>[
        if (artist.isNotEmpty) '$title $artist',
        title,
      ];
      List<dynamic> results = const [];
      for (final term in terms) {
        final search = await _getJson(
          client,
          Uri.https('itunes.apple.com', '/search', {
            'term': term,
            'entity': 'song',
            'limit': '10',
          }),
        );
        if (search is Map && search['results'] is List) {
          results = search['results'] as List<dynamic>;
          if (results.isNotEmpty) break;
        }
      }
      if (results.isEmpty) return null;

      final normTitle = title.toLowerCase();
      final normArtist = artist.toLowerCase();
      Map<String, dynamic>? best;
      var bestScore = -1e9;
      for (final raw in results) {
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw);
        if (m['trackId'] == null) continue;
        final candTitle = '${m['trackName'] ?? ''}'.toLowerCase();
        final candArtist = '${m['artistName'] ?? ''}'.toLowerCase();
        if (!_titlePlausible(candTitle, normTitle)) continue;
        var score = candTitle == normTitle ? 100.0 : 45.0;
        if (normArtist.isNotEmpty &&
            (candArtist.contains(normArtist) ||
                normArtist.contains(candArtist))) {
          score += 60;
        }
        final candDur = (m['trackTimeMillis'] as num?)?.toDouble() ?? 0;
        if (track.durationMs > 0 && candDur > 0) {
          score -= ((candDur - track.durationMs).abs() / 1000) * 3;
        }
        if (score > bestScore) {
          bestScore = score;
          best = m;
        }
      }
      if (best == null || bestScore < 40) return null;
      final appleId = '${best['trackId']}';

      // TTML first: it carries syllable timings, bg vocals and duet agents.
      for (final entry in formats.entries) {
        final text = await _getText(
          client,
          Uri.https('api.zarz.moe', '/apple-music/lyrics', {
            'id': appleId,
            'format': entry.key,
          }),
        );
        if (text == null || text.isEmpty) continue;
        final built = _build(text, entry.value, track);
        if (built != null && (built.hasLyrics || built.isInstrumental)) {
          return built;
        }
      }
    } catch (e) {
      AppLog.instance.debug('lyrics', 'Zarz lookup skipped: $e');
    } finally {
      client.close(force: true);
    }
    return null;
  }

  Future<SyncedLyrics?> _fetchLrcRed(Track track) async {
    final isrc = track.isrc;
    if (isrc.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      for (final ext in const ['ttml', 'lrc']) {
        final text =
            await _getText(client, Uri.https('lrc.red', '/s/$isrc.$ext'));
        if (text == null || text.trim().isEmpty) continue;
        final built = _build(text, 'lrc.red', track);
        if (built != null && (built.hasLyrics || built.isInstrumental)) {
          return built;
        }
      }
    } catch (e) {
      AppLog.instance.debug('lyrics', 'lrc.red lookup skipped: $e');
    } finally {
      client.close(force: true);
    }
    return null;
  }

  Future<SyncedLyrics?> _fetchLrcLib(Track track) async {
    final title = cleanTitle(track.name);
    final artist = primaryArtist(track.artists);
    final durationSec =
        track.durationMs > 0 ? (track.durationMs / 1000).round() : 0;
    if (title.isEmpty) return null;

    final queryHasUrdu =
        _urduArabicRegex.hasMatch(title) || _urduArabicRegex.hasMatch(artist);

    final client = HttpClient()..connectionTimeout = _netTimeout;
    try {
      final exact = await _getJson(
        client,
        Uri.https('lrclib.net', '/api/get', {
          'track_name': title,
          if (artist.isNotEmpty) 'artist_name': artist,
          if (durationSec > 0) 'duration': '$durationSec',
        }),
      );
      if (exact is Map) {
        final parsed = _parseLrcLibEntry(
          Map<String, dynamic>.from(exact),
          track,
        );
        if (parsed != null && (parsed.hasLyrics || parsed.isInstrumental)) {
          return parsed;
        }
      }

      final q = artist.isNotEmpty ? '$title $artist' : title;
      final list = await _getJson(
        client,
        Uri.https('lrclib.net', '/api/search', {'q': q}),
      );
      if (list is List && list.isNotEmpty) {
        final normTitle = title.toLowerCase();
        final normArtist = artist.toLowerCase();
        Map<String, dynamic>? best;
        var bestScore = -1e9;
        for (final raw in list) {
          if (raw is! Map) continue;
          final map = Map<String, dynamic>.from(raw);
          final syncedStr = '${map['syncedLyrics'] ?? ''}'.trim();
          final plainStr = '${map['plainLyrics'] ?? ''}'.trim();
          final hasSynced = syncedStr.isNotEmpty;
          if (!hasSynced && plainStr.isEmpty) continue;

          final candTitle = '${map['trackName'] ?? ''}'.toLowerCase();
          final candArtist = '${map['artistName'] ?? ''}'.toLowerCase();
          if (!_titlePlausible(candTitle, normTitle)) continue;

          var score = hasSynced ? 220.0 : 0.0;
          final candDur = ((map['duration'] as num?)?.toDouble() ?? 0) * 1000;
          if (track.durationMs > 0 && candDur > 0) {
            final diffSec = (candDur - track.durationMs).abs() / 1000.0;
            if (diffSec > 12) continue;
            score -= diffSec * 4.5;
          }
          score += candTitle == normTitle ? 90 : 45;
          if (normArtist.isNotEmpty &&
              (candArtist.contains(normArtist) ||
                  normArtist.contains(candArtist))) {
            score += 55;
          }
          final sample = hasSynced ? syncedStr : plainStr;
          if (queryHasUrdu && _urduArabicRegex.hasMatch(sample)) score += 40;

          if (score > bestScore) {
            bestScore = score;
            best = map;
          }
        }
        if (best != null && bestScore > 0) {
          return _parseLrcLibEntry(best, track);
        }
      }
    } catch (e) {
      AppLog.instance.debug('lyrics', 'LRCLIB lookup skipped: $e');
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
    final wordTagRe = RegExp(r'<(\d+):(\d{2})(?:[.:](\d{1,3}))?>');

    final entries = <({int startMs, int order, String rawText})>[];
    var order = 0;
    for (final line in normalized.split('\n')) {
      final matches = stampRe.allMatches(line).toList();
      if (matches.isEmpty) continue;
      final content = line.replaceAll(stampRe, '').trim();
      for (final m in matches) {
        final startMs = (_matchToMs(m) - offsetMs).clamp(0, 1 << 30);
        entries.add((startMs: startMs, order: order++, rawText: content));
      }
    }
    entries.sort((a, b) {
      final byTime = a.startMs.compareTo(b.startMs);
      return byTime != 0 ? byTime : a.order.compareTo(b.order);
    });

    final out = <LyricLine>[];
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final cleanText = entry.rawText
          .replaceAll(wordTagRe, '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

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
          entries[i + 1].rawText.replaceAll(wordTagRe, '').trim().isNotEmpty;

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
        hasImplicitGap = hasNextSpoken && (rawEnd - speakEnd) >= 6000;
      } else {
        final estimatedSpeakMs = _estimateSpeakDurationMs(cleanText);
        final gapThreshold = (estimatedSpeakMs + 8500) > 12500
            ? (estimatedSpeakMs + 8500)
            : 12500;
        hasImplicitGap = hasNextSpoken && (rawEnd - start) > gapThreshold;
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
    List<({int startMs, int order, String rawText})> entries,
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
    final cleaned = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(_controlNoiseRegex, '');
    for (final line in cleaned.split('\n')) {
      final text = line.trim();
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

    final future = _resolveAligned(lyrics, romanize: romanize)
        .whenComplete(() => _alignedInflight.remove(key));
    _alignedInflight[key] = future;
    final result = await future;
    if (result != null) {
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

  Future<String?> _getText(
    HttpClient client,
    Uri uri, {
    Duration timeout = _netTimeout,
  }) async {
    final req = await client.getUrl(uri).timeout(timeout);
    req.headers.set(HttpHeaders.userAgentHeader, _ua);
    final res = await req.close().timeout(timeout);
    if (res.statusCode != 200) {
      await res.drain<void>();
      return null;
    }
    return (await res.transform(utf8.decoder).join().timeout(timeout)).trim();
  }

  Future<dynamic> _getJson(HttpClient client, Uri uri) async {
    final body = await _getText(client, uri);
    if (body == null || body.isEmpty) return null;
    return jsonDecode(body);
  }
}
