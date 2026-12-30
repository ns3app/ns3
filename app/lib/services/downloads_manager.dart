import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../backend.dart';
import '../models.dart';
import '../paths.dart';
import 'app_log.dart';
import 'download_enrichment.dart';
import 'library_store.dart';
import 'metadata_service.dart';
import 'provider_guard.dart';
import 'song_cache.dart';

/// Lifecycle of an offline download entry.
enum DownloadStatus { queued, downloading, paused, completed, failed }

const Object _unset = Object();

/// Persisted metadata + live progress for one offline track.
@immutable
class DownloadEntry {
  final Track track;
  final DownloadStatus status;
  final double progress;
  final int bytes;
  final int? totalBytes;
  final String error;
  final String quality;
  final String format;
  final String mimeType;
  final bool isHls;
  final String localFile;
  final int createdAtMs;
  final int completedAtMs;
  final int updatedAtMs;
  final bool tagged;
  final bool embeddedCover;
  final bool embeddedLyrics;
  final String tagError;
  final String coverFile;
  final String lyricsFile;

  const DownloadEntry({
    required this.track,
    this.status = DownloadStatus.queued,
    this.progress = 0,
    this.bytes = 0,
    this.totalBytes,
    this.error = '',
    this.quality = '',
    this.format = '',
    this.mimeType = '',
    this.isHls = false,
    this.localFile = '',
    this.createdAtMs = 0,
    this.completedAtMs = 0,
    this.updatedAtMs = 0,
    this.tagged = false,
    this.embeddedCover = false,
    this.embeddedLyrics = false,
    this.tagError = '',
    this.coverFile = '',
    this.lyricsFile = '',
  });

  String get key => DownloadsManager.keyFor(track.id, source: track.source);

  String get dirName => DownloadsManager.dirNameForKey(key);

  bool get isCompleted => status == DownloadStatus.completed;
  bool get isActive =>
      status == DownloadStatus.queued || status == DownloadStatus.downloading;
  bool get isPaused => status == DownloadStatus.paused;
  bool get hasError => status == DownloadStatus.failed;

  int get percent => (progress.clamp(0.0, 1.0) * 100).round();

  DownloadEntry copyWith({
    Track? track,
    DownloadStatus? status,
    double? progress,
    int? bytes,
    Object? totalBytes = _unset,
    String? error,
    String? quality,
    String? format,
    String? mimeType,
    bool? isHls,
    String? localFile,
    int? createdAtMs,
    int? completedAtMs,
    int? updatedAtMs,
    bool? tagged,
    bool? embeddedCover,
    bool? embeddedLyrics,
    String? tagError,
    String? coverFile,
    String? lyricsFile,
  }) {
    return DownloadEntry(
      track: track ?? this.track,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      bytes: bytes ?? this.bytes,
      totalBytes:
          identical(totalBytes, _unset) ? this.totalBytes : totalBytes as int?,
      error: error ?? this.error,
      quality: quality ?? this.quality,
      format: format ?? this.format,
      mimeType: mimeType ?? this.mimeType,
      isHls: isHls ?? this.isHls,
      localFile: localFile ?? this.localFile,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      completedAtMs: completedAtMs ?? this.completedAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      tagged: tagged ?? this.tagged,
      embeddedCover: embeddedCover ?? this.embeddedCover,
      embeddedLyrics: embeddedLyrics ?? this.embeddedLyrics,
      tagError: tagError ?? this.tagError,
      coverFile: coverFile ?? this.coverFile,
      lyricsFile: lyricsFile ?? this.lyricsFile,
    );
  }

  Map<String, dynamic> toJson() => {
        'track': track.toJson(),
        'status': status.name,
        'progress': progress,
        'bytes': bytes,
        if (totalBytes != null) 'totalBytes': totalBytes,
        'error': error,
        'quality': quality,
        'format': format,
        'mimeType': mimeType,
        'isHls': isHls,
        'localFile': localFile,
        'createdAtMs': createdAtMs,
        'completedAtMs': completedAtMs,
        'updatedAtMs': updatedAtMs,
        'tagged': tagged,
        'embeddedCover': embeddedCover,
        'embeddedLyrics': embeddedLyrics,
        'tagError': tagError,
        'coverFile': coverFile,
        'lyricsFile': lyricsFile,
      };

  factory DownloadEntry.fromJson(Map<String, dynamic> json) {
    final rawTrack = json['track'];
    final track = rawTrack is Map
        ? Track.fromJson(Map<String, dynamic>.from(rawTrack))
        : const Track(id: '', name: '');
    final statusName = '${json['status'] ?? DownloadStatus.queued.name}';
    final status = DownloadStatus.values.firstWhere(
      (value) => value.name == statusName,
      orElse: () => DownloadStatus.queued,
    );
    return DownloadEntry(
      track: track,
      status: status,
      progress: ((json['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt(),
      error: '${json['error'] ?? ''}',
      quality: '${json['quality'] ?? ''}',
      format: '${json['format'] ?? ''}',
      mimeType: '${json['mimeType'] ?? ''}',
      isHls: json['isHls'] == true,
      localFile: '${json['localFile'] ?? ''}',
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      completedAtMs: (json['completedAtMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      tagged: json['tagged'] == true,
      embeddedCover: json['embeddedCover'] == true,
      embeddedLyrics: json['embeddedLyrics'] == true,
      tagError: '${json['tagError'] ?? ''}',
      coverFile: '${json['coverFile'] ?? ''}',
      lyricsFile: '${json['lyricsFile'] ?? ''}',
    );
  }
}

/// Result of a completed host-side download.
@immutable
class _DownloadedResult {
  final String localFile;
  final bool isHls;
  final int bytes;

  const _DownloadedResult({
    required this.localFile,
    required this.isHls,
    required this.bytes,
  });
}

/// Resolves a playable [StreamInfo] for a track.
typedef DownloadStreamResolver = Future<StreamInfo> Function(
  Track track,
  String quality,
);

/// Local playable source returned by [DownloadsManager.getPlayable].
@immutable
class OfflineAudio {
  final Uri uri;
  final bool isHls;
  final String path;
  final String format;
  final String mimeType;
  final String quality;

  const OfflineAudio({
    required this.uri,
    required this.isHls,
    required this.path,
    this.format = '',
    this.mimeType = '',
    this.quality = '',
  });
}

/// Persistent offline download queue + host-side downloader.
///
/// Downloads are resolved through the activation provider chain
/// (`download_provider` → `getDownloadUrl`) and written into
/// `<filesDir>/downloads/<key>/`. HLS playlists are localised with relative
/// segment/key/map URIs, and progressive files are stored as `audio.<ext>`.
/// The result can be played without any network request.
class DownloadsManager extends ChangeNotifier {
  DownloadsManager._({
    String? baseDirOverride,
    DownloadStreamResolver? resolverOverride,
    DownloadPostProcessor? postProcessor,
    this.maxConcurrent = 2,
    DateTime Function()? now,
  })  : _baseDirOverride = baseDirOverride,
        _resolverOverride = resolverOverride,
        _postProcessorOverride = postProcessor,
        _now = now ?? DateTime.now;

  static final DownloadsManager instance = DownloadsManager._();

  /// Isolated instance for tests (no MethodChannel/native dependencies).
  ///
  /// When [postProcessor] is omitted in test mode the download completion
  /// pipeline is a no-op so tests stay fully offline.
  @visibleForTesting
  factory DownloadsManager.test({
    required String baseDirectory,
    required DownloadStreamResolver resolver,
    DownloadPostProcessor? postProcessor,
    int maxConcurrent = 2,
    DateTime Function()? now,
  }) =>
      DownloadsManager._(
        baseDirOverride: baseDirectory,
        resolverOverride: resolver,
        postProcessor: postProcessor,
        maxConcurrent: maxConcurrent,
        now: now,
      );

  static const int _hlsConcurrency = 4;
  static const int _maxErrorChars = 300;
  static const int _progressNotifyIntervalMs = 80;

  final String? _baseDirOverride;
  final DownloadStreamResolver? _resolverOverride;
  final DownloadPostProcessor? _postProcessorOverride;
  final DateTime Function() _now;
  final int maxConcurrent;

  BackendClient? _backend;
  String? _baseDirCache;
  Future<void>? _initFuture;
  final Map<String, DownloadEntry> _entries = {};
  final List<String> _pending = [];
  final Map<String, _ActiveDownload> _active = {};

  Timer? _notifyTimer;
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _saveTail = Future<void>.value();
  bool _disposed = false;

  static String keyFor(String trackId, {String source = ''}) =>
      SongCacheManager.cacheKey(trackId, source: source);

  /// Stable, collision-resistant directory name for a track key.
  static String dirNameForKey(String key) {
    var safe = key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (safe.length > 64) safe = safe.substring(0, 64);
    if (safe.isEmpty || safe == '.' || safe == '..') safe = 'track';
    var hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return '${safe}_${hash.toRadixString(16).padLeft(8, '0')}';
  }

  /// Attach the backend used to resolve stream URLs, then resume queued work.
  Future<void> attach(BackendClient backend) async {
    _backend = backend;
    MetadataService.instance.attach(backend);
    await init();
    _pump();
  }

  DownloadPostProcessor get _postProcessorForRun {
    final override = _postProcessorOverride;
    if (override != null) return override;
    if (_resolverOverride != null) return noOpDownloadPostProcessor;
    return DownloadEnrichmentPipeline.standard.process;
  }

  Future<void> init() => _initFuture ??= _load();

  Future<String> _baseDir() async {
    final cached = _baseDirCache;
    if (cached != null) return cached;
    final resolved = _baseDirOverride ?? await filesDir();
    _baseDirCache = resolved;
    return resolved;
  }

  Future<Directory> _rootDir() async =>
      Directory('${await _baseDir()}${Platform.pathSeparator}downloads');

  String _cleanError(Object error) {
    var text = '$error'
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .replaceFirst(RegExp(r'^StateError:\s*'), '')
        .replaceAll(RegExp(r'https?://\S+'), '[url]')
        .trim();
    if (text.isEmpty) text = 'Download failed';
    if (text.length > _maxErrorChars) {
      text = '${text.substring(0, _maxErrorChars)}…';
    }
    return text;
  }

  Future<void> _load() async {
    try {
      final root = await _rootDir();
      await root.create(recursive: true);
      final manifestFile = File('${await _baseDir()}/downloads.json');
      final loaded = <String, DownloadEntry>{};
      var dirty = false;
      if (await manifestFile.exists()) {
        final decoded = jsonDecode(await manifestFile.readAsString());
        if (decoded is Map && decoded['entries'] is List) {
          for (final raw in decoded['entries'] as List) {
            if (raw is! Map) continue;
            try {
              final entry = DownloadEntry.fromJson(
                Map<String, dynamic>.from(raw),
              );
              if (entry.track.id.isEmpty) continue;
              loaded[entry.key] = entry;
            } catch (_) {}
          }
        }
      }

      // Remove abandoned staging directories from a killed process.
      try {
        await for (final entity in root.list()) {
          if (entity is! Directory) continue;
          final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
          if (name.endsWith('.part')) {
            try {
              await entity.delete(recursive: true);
            } catch (_) {}
          }
        }
      } catch (_) {}

      for (final key in loaded.keys.toList(growable: false)) {
        var entry = loaded[key]!;
        if (entry.status == DownloadStatus.completed) {
          final file = await _fileForEntry(entry);
          if (file == null ||
              !await file.exists() ||
              await file.length() == 0) {
            loaded[key] = entry.copyWith(
              status: DownloadStatus.failed,
              error: 'Downloaded file is missing',
              localFile: '',
              progress: 0,
              bytes: 0,
              totalBytes: null,
              updatedAtMs: _now().millisecondsSinceEpoch,
            );
            dirty = true;
            continue;
          }
          if (entry.isHls && !await _hlsFilesIntact(file)) {
            loaded[key] = entry.copyWith(
              status: DownloadStatus.failed,
              error: 'Downloaded files are incomplete',
              localFile: '',
              progress: 0,
              bytes: 0,
              totalBytes: null,
              updatedAtMs: _now().millisecondsSinceEpoch,
            );
            dirty = true;
            continue;
          }
          final bytes = await _entryDirBytes(entry);
          if (bytes > 0 && bytes != entry.bytes) {
            loaded[key] = entry.copyWith(bytes: bytes, totalBytes: bytes);
            dirty = true;
          }
        } else if (entry.status == DownloadStatus.downloading) {
          loaded[key] = entry.copyWith(
            status: DownloadStatus.queued,
            progress: 0,
            bytes: 0,
            totalBytes: null,
            error: '',
            updatedAtMs: _now().millisecondsSinceEpoch,
          );
          dirty = true;
        } else if (entry.status == DownloadStatus.failed) {
          // Keep failed entries visible so the user can retry/remove them.
        }
      }

      _entries
        ..clear()
        ..addAll(loaded);
      _pending.clear();
      for (final entry in _entries.values) {
        if (entry.status == DownloadStatus.queued &&
            !_pending.contains(entry.key)) {
          _pending.add(entry.key);
        }
      }
      if (dirty) await _save();
    } catch (error, stack) {
      AppLog.instance.warn(
        'downloads',
        'failed to read downloads.json',
        error: error,
        stack: stack,
      );
    } finally {
      if (!_disposed) notifyListeners();
    }
  }

  /// Verifies that a local HLS playlist still points at non-empty files.
  Future<bool> _hlsFilesIntact(File playlist) async {
    try {
      if (!playlist.path.toLowerCase().endsWith('.m3u8')) return true;
      final text = await playlist.readAsString();
      final dir = playlist.parent;
      final uriAttr = RegExp(r'URI="([^"]+)"');
      final refs = <String>[];
      for (final raw in text.split('\n')) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        if (trimmed.startsWith('#')) {
          if (trimmed.startsWith('#EXT-X-KEY:') ||
              trimmed.startsWith('#EXT-X-MAP:') ||
              trimmed.startsWith('#EXT-X-SESSION-KEY:')) {
            final match = uriAttr.firstMatch(trimmed);
            if (match != null) refs.add(match.group(1)!);
          }
        } else {
          refs.add(trimmed);
        }
      }
      if (refs.isEmpty) return false;
      for (final ref in refs) {
        if (ref.contains('://') ||
            ref.startsWith('/') ||
            ref.contains('..') ||
            ref.contains('\\')) {
          return false;
        }
        final child = File('${dir.path}${Platform.pathSeparator}$ref');
        if (!await child.exists() || await child.length() == 0) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Directory?> _entryDirFor(DownloadEntry entry) async {
    final root = await _rootDir();
    return Directory('${root.path}${Platform.pathSeparator}${entry.dirName}');
  }

  Future<File?> _fileForEntry(DownloadEntry entry) async {
    final name = entry.localFile;
    if (name.isEmpty ||
        name.contains('/') ||
        name.contains('\\') ||
        name.contains('..')) {
      return null;
    }
    final dir = await _entryDirFor(entry);
    if (dir == null) return null;
    return File('${dir.path}${Platform.pathSeparator}$name');
  }

  Future<int> _entryDirBytes(DownloadEntry entry) async {
    try {
      final dir = await _entryDirFor(entry);
      if (dir == null || !await dir.exists()) return 0;
      var bytes = 0;
      await for (final entity in dir.list(recursive: true)) {
        if (entity is File) {
          try {
            bytes += await entity.length();
          } catch (_) {}
        }
      }
      return bytes;
    } catch (_) {
      return 0;
    }
  }

  List<DownloadEntry> get entries => List.unmodifiable(_entries.values);

  DownloadEntry? entryForTrack(Track track) =>
      _entries[keyFor(track.id, source: track.source)];

  DownloadEntry? entryForKey(String key) => _entries[key];

  bool isDownloadedSync(String trackId, {String source = ''}) =>
      !isOnlineOnlySource(source) &&
      _entries[keyFor(trackId, source: source)]?.status ==
      DownloadStatus.completed;

  int get completedCount =>
      _entries.values.where((e) => e.status == DownloadStatus.completed).length;

  int get activeCount => _entries.values
      .where(
        (e) =>
            e.status == DownloadStatus.queued ||
            e.status == DownloadStatus.downloading ||
            e.status == DownloadStatus.paused,
      )
      .length;

  int get failedCount =>
      _entries.values.where((e) => e.status == DownloadStatus.failed).length;

  int get totalBytes => _entries.values
      .where((e) => e.status == DownloadStatus.completed)
      .fold<int>(0, (sum, e) => sum + e.bytes);

  List<Track> get downloadedTracks => [
        for (final entry in _entries.values)
          if (entry.status == DownloadStatus.completed) entry.track,
      ];

  String get summaryLabel {
    if (_entries.isEmpty) return 'No offline downloads';
    final parts = <String>[];
    if (completedCount > 0) {
      parts.add('$completedCount ${completedCount == 1 ? 'song' : 'songs'}');
    }
    if (activeCount > 0) parts.add('$activeCount active');
    if (failedCount > 0) parts.add('$failedCount failed');
    if (totalBytes > 0) parts.add(formatBytes(totalBytes));
    return parts.isEmpty ? 'No offline downloads' : parts.join(' • ');
  }

  /// Resolves the local playable file for a completed offline track.
  Future<OfflineAudio?> getPlayable(
    String trackId, {
    String source = '',
  }) async {
    if (isOnlineOnlySource(source)) return null;
    await init();
    final key = keyFor(trackId, source: source);
    final entry = _entries[key];
    if (entry == null || entry.status != DownloadStatus.completed) {
      return null;
    }
    if (isOnlineOnlySource(entry.track.source)) return null;
    final file = await _fileForEntry(entry);
    final missing =
        file == null || !await file.exists() || await file.length() == 0;
    final incomplete = !missing && entry.isHls && !await _hlsFilesIntact(file);
    if (missing || incomplete) {
      _entries[key] = entry.copyWith(
        status: DownloadStatus.failed,
        error: missing
            ? 'Downloaded file is missing'
            : 'Downloaded files are incomplete',
        localFile: '',
        progress: 0,
        bytes: 0,
        totalBytes: null,
        updatedAtMs: _now().millisecondsSinceEpoch,
      );
      unawaited(_save());
      if (!_disposed) notifyListeners();
      return null;
    }
    return OfflineAudio(
      uri: Uri.file(file.path),
      isHls: entry.isHls,
      path: file.path,
      format: entry.format,
      mimeType: entry.mimeType,
      quality: entry.quality,
    );
  }

  bool _enqueueOne(Track track, String? quality) {
    if (track.id.isEmpty ||
        track.id.startsWith('local:') ||
        isOnlineOnlySource(track.source)) {
      return false;
    }
    final key = keyFor(track.id, source: track.source);
    final existing = _entries[key];
    final now = _now().millisecondsSinceEpoch;
    if (existing != null) {
      if (existing.status == DownloadStatus.completed ||
          existing.status == DownloadStatus.queued ||
          existing.status == DownloadStatus.downloading) {
        return false;
      }
      // Paused/failed entries restart from scratch.
      _entries[key] = existing.copyWith(
        track: track,
        status: DownloadStatus.queued,
        progress: 0,
        bytes: 0,
        totalBytes: null,
        error: '',
        quality: quality ?? existing.quality,
        format: '',
        mimeType: '',
        isHls: false,
        localFile: '',
        completedAtMs: 0,
        updatedAtMs: now,
        tagged: false,
        embeddedCover: false,
        embeddedLyrics: false,
        tagError: '',
        coverFile: '',
        lyricsFile: '',
      );
    } else {
      _entries[key] = DownloadEntry(
        track: track,
        status: DownloadStatus.queued,
        quality: quality ?? LibraryStore.instance.audioQuality,
        createdAtMs: now,
        updatedAtMs: now,
      );
    }
    if (!_pending.contains(key)) _pending.add(key);
    return true;
  }

  /// Queue [track] for offline download. Returns true when newly queued.
  Future<bool> downloadTrack(Track track, {String? quality}) async {
    if (isOnlineOnlySource(track.source)) return false;
    await init();
    final added = _enqueueOne(track, quality);
    if (!added) return false;
    await _save();
    if (!_disposed) notifyListeners();
    _pump();
    return true;
  }

  /// Queue multiple tracks (album/playlist). Returns how many were added.
  Future<int> downloadTracks(
    Iterable<Track> tracks, {
    String? quality,
  }) async {
    final candidates =
        tracks.where((t) => !isOnlineOnlySource(t.source)).toList();
    if (candidates.isEmpty) return 0;
    await init();
    var added = 0;
    final seen = <String>{};
    for (final track in candidates) {
      final key = keyFor(track.id, source: track.source);
      if (!seen.add(key)) continue;
      if (_enqueueOne(track, quality)) added++;
    }
    if (added == 0) return 0;
    await _save();
    if (!_disposed) notifyListeners();
    _pump();
    return added;
  }

  Future<bool> pause(String key) async {
    await init();
    final entry = _entries[key];
    if (entry == null) return false;
    if (entry.status == DownloadStatus.queued) {
      _pending.remove(key);
      _entries[key] = entry.copyWith(
        status: DownloadStatus.paused,
        updatedAtMs: _now().millisecondsSinceEpoch,
      );
      await _save();
      if (!_disposed) notifyListeners();
      return true;
    }
    if (entry.status == DownloadStatus.downloading) {
      _entries[key] = entry.copyWith(
        status: DownloadStatus.paused,
        updatedAtMs: _now().millisecondsSinceEpoch,
      );
      _active[key]?.token.cancel();
      await _abortActive(key);
      await _save();
      if (!_disposed) notifyListeners();
      return true;
    }
    return false;
  }

  Future<bool> resume(String key) async {
    await init();
    final entry = _entries[key];
    if (entry == null || entry.status != DownloadStatus.paused) return false;
    _entries[key] = entry.copyWith(
      status: DownloadStatus.queued,
      progress: 0,
      bytes: 0,
      totalBytes: null,
      error: '',
      updatedAtMs: _now().millisecondsSinceEpoch,
      tagged: false,
      embeddedCover: false,
      embeddedLyrics: false,
      tagError: '',
      coverFile: '',
      lyricsFile: '',
    );
    if (!_pending.contains(key)) _pending.add(key);
    await _save();
    if (!_disposed) notifyListeners();
    _pump();
    return true;
  }

  Future<bool> retry(String key) async {
    await init();
    final entry = _entries[key];
    if (entry == null || entry.status != DownloadStatus.failed) return false;
    _entries[key] = entry.copyWith(
      status: DownloadStatus.queued,
      progress: 0,
      bytes: 0,
      totalBytes: null,
      error: '',
      updatedAtMs: _now().millisecondsSinceEpoch,
      tagged: false,
      embeddedCover: false,
      embeddedLyrics: false,
      tagError: '',
      coverFile: '',
      lyricsFile: '',
    );
    if (!_pending.contains(key)) _pending.add(key);
    await _save();
    if (!_disposed) notifyListeners();
    _pump();
    return true;
  }

  /// Cancel/remove a download (active or completed) and delete its files.
  Future<bool> cancel(String key) async {
    await init();
    final entry = _entries.remove(key);
    if (entry == null) return false;
    _pending.remove(key);
    if (!_disposed) notifyListeners();
    await _abortActive(key);
    await _deleteEntryDirs(entry);
    await _save();
    if (!_disposed) notifyListeners();
    _pump();
    return true;
  }

  Future<bool> remove(String key) => cancel(key);

  Future<bool> removeTrack(Track track) =>
      remove(keyFor(track.id, source: track.source));

  Future<void> _deleteEntryDirs(DownloadEntry entry) async {
    try {
      final root = await _rootDir();
      final dir = Directory(
        '${root.path}${Platform.pathSeparator}${entry.dirName}',
      );
      if (await dir.exists()) await dir.delete(recursive: true);
      final part = Directory(
        '${root.path}${Platform.pathSeparator}${entry.dirName}.part',
      );
      if (await part.exists()) await part.delete(recursive: true);
    } catch (error) {
      AppLog.instance.warn(
        'downloads',
        'could not delete download files for ${entry.track.id}: $error',
      );
    }
  }

  Future<void> _abortActive(String key) async {
    final active = _active[key];
    if (active == null) return;
    active.token.cancel();
    try {
      await active.finished.future.timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  bool _clearing = false;

  /// Cancel active/queued work and delete every offline file.
  Future<void> clearAll() async {
    await init();
    _clearing = true;
    try {
      _pending.clear();
      _entries.clear();
      if (!_disposed) notifyListeners();
      final active = _active.values.toList(growable: false);
      for (final run in active) {
        run.token.cancel();
      }
      for (final run in active) {
        try {
          await run.finished.future.timeout(const Duration(seconds: 5));
        } catch (_) {}
      }
      try {
        final base = await _baseDir();
        final root = Directory('$base${Platform.pathSeparator}downloads');
        if (await root.exists()) await root.delete(recursive: true);
        await root.create(recursive: true);
      } catch (error) {
        AppLog.instance.warn('downloads', 'failed to clear downloads: $error');
      }
      await _save();
    } finally {
      _clearing = false;
      if (!_disposed) notifyListeners();
      _pump();
    }
  }

  void _pump() {
    if (_disposed || _clearing) return;
    if (_resolverOverride == null && _backend == null) return;
    var changed = false;
    final deferred = <String>[];
    while (_active.length < maxConcurrent && _pending.isNotEmpty) {
      final key = _pending.removeAt(0);
      if (_active.containsKey(key)) {
        deferred.add(key);
        continue;
      }
      final entry = _entries[key];
      if (entry == null || entry.status != DownloadStatus.queued) continue;
      final now = _now().millisecondsSinceEpoch;
      _entries[key] = entry.copyWith(
        status: DownloadStatus.downloading,
        progress: 0,
        bytes: 0,
        totalBytes: null,
        error: '',
        updatedAtMs: now,
      );
      final run = _ActiveDownload();
      _active[key] = run;
      changed = true;
      unawaited(_run(key, _entries[key]!, run));
    }
    if (deferred.isNotEmpty) _pending.addAll(deferred);
    if (changed && !_disposed) notifyListeners();
  }

  DownloadStreamResolver? get _resolver {
    final override = _resolverOverride;
    if (override != null) return override;
    final backend = _backend;
    if (backend == null) return null;
    return (track, quality) => _resolveViaBackend(backend, track, quality);
  }

  Future<StreamInfo> _resolveViaBackend(
    BackendClient backend,
    Track track,
    String quality,
  ) async {
    final raw = track.source.isNotEmpty
        ? await backend.callProvider(
            'download_provider',
            'getDownloadUrl',
            args: [track.id, quality],
            source: track.source,
          )
        : await backend.call('getDownloadUrl', [track.id, quality]);
    if (raw is! Map) {
      throw Exception('Extension returned an invalid stream response');
    }
    return StreamInfo.fromJson(Map<String, dynamic>.from(raw));
  }

  Future<void> _run(
    String key,
    DownloadEntry entry,
    _ActiveDownload run,
  ) async {
    final token = run.token;
    final base = await _baseDir();
    final rootPath = '$base${Platform.pathSeparator}downloads';
    final root = Directory(rootPath);
    final staging = Directory(
      '$rootPath${Platform.pathSeparator}${entry.dirName}.part',
    );
    final finalDir = Directory(
      '$rootPath${Platform.pathSeparator}${entry.dirName}',
    );
    try {
      if (isOnlineOnlySource(entry.track.source)) {
        throw Exception(
          'Apple Music is online streaming only and cannot be downloaded',
        );
      }
      final resolver = _resolver;
      if (resolver == null) throw StateError('Downloads are not attached');
      final quality = entry.quality.isNotEmpty
          ? entry.quality
          : LibraryStore.instance.audioQuality;
      token.check();
      final info = await resolver(entry.track, quality);
      token.check();
      if (info.needsDrm ||
          info.drm ||
          info.drmScheme.isNotEmpty ||
          info.errorType == 'drm_protected') {
        throw Exception(
          'DRM-protected streams cannot be downloaded for offline playback',
        );
      }
      if (info.isDash) {
        throw Exception(
          'DASH streams cannot be downloaded for offline playback',
        );
      }
      if (!info.success || !info.hasPlayableUri) {
        throw Exception(
          info.error.isNotEmpty
              ? info.error
              : 'No playable stream found for this track',
        );
      }

      final headers = <String, String>{...info.headers};
      if (info.userAgent.isNotEmpty &&
          !headers.keys.any((k) => k.toLowerCase() == 'user-agent')) {
        headers['User-Agent'] = info.userAgent;
      }

      await root.create(recursive: true);
      if (await staging.exists()) await staging.delete(recursive: true);
      await staging.create(recursive: true);

      final looksHls = info.isHls ||
          (info.url.isNotEmpty &&
              (Uri.tryParse(info.url)?.path.toLowerCase().endsWith('.m3u8') ??
                  false));
      final _DownloadedResult result;
      if (looksHls) {
        result = await _downloadHls(
          key,
          info,
          headers,
          staging,
          token,
        );
      } else {
        result = await _downloadProgressive(
          key,
          info,
          headers,
          staging,
          token,
        );
      }
      token.check();

      if (await finalDir.exists()) await finalDir.delete(recursive: true);
      await staging.rename(finalDir.path);
      final completedFile = File(
        '${finalDir.path}${Platform.pathSeparator}${result.localFile}',
      );
      if (!await completedFile.exists() || await completedFile.length() == 0) {
        throw Exception('Downloaded file is missing after finalizing');
      }
      final before = _entries[key];
      if (before == null ||
          before.status != DownloadStatus.downloading ||
          token.cancelled) {
        return;
      }
      DownloadPostProcessResult processed;
      try {
        processed = await _postProcessorForRun(
          DownloadPostProcessInput(
            track: before.track,
            directory: finalDir.path,
            audioFileName: result.localFile,
            isHls: result.isHls,
            format: info.format,
            isCancelled: () => token.cancelled,
          ),
        );
      } catch (error, stack) {
        AppLog.instance.warn(
          'downloads',
          'post-processing failed for ${entry.track.id}',
          error: error,
          stack: stack,
        );
        processed = DownloadPostProcessResult.unchanged(
          before.track,
          tagError: _cleanError(error),
        );
      }
      token.check();
      final current = _entries[key];
      if (current == null ||
          current.status != DownloadStatus.downloading ||
          token.cancelled) {
        return;
      }
      var bytes = 0;
      await for (final file in finalDir.list(recursive: true)) {
        if (file is File) bytes += await file.length();
      }
      final now = _now().millisecondsSinceEpoch;
      _entries[key] = current.copyWith(
        track: processed.track,
        status: DownloadStatus.completed,
        progress: 1,
        bytes: bytes,
        totalBytes: bytes,
        error: '',
        format: info.format,
        mimeType: info.mimeType,
        quality: current.quality.isNotEmpty ? current.quality : quality,
        isHls: result.isHls,
        localFile: result.localFile,
        completedAtMs: now,
        updatedAtMs: now,
        tagged: processed.embeddedTags,
        embeddedCover: processed.embeddedCover,
        embeddedLyrics: processed.embeddedLyrics,
        tagError: processed.tagError,
        coverFile: processed.coverFile,
        lyricsFile: processed.lyricsFile,
      );
      await _save();
      unawaited(LibraryStore.instance.updateTrack(processed.track));
      if (!_disposed) notifyListeners();
      AppLog.instance.info(
        'downloads',
        'completed ${entry.track.id} (${formatBytes(bytes)})',
      );
    } on _DownloadCancelled {
      // Pause/cancel/remove changed the entry already.
    } catch (error, stack) {
      if (!token.cancelled) {
        // Clean staging/final files before publishing the failure so callers
        // observing `failed` never see half-written download directories.
        await _cleanupDownloadDirs(staging, finalDir);
        final current = _entries[key];
        if (current != null && current.status == DownloadStatus.downloading) {
          _entries[key] = current.copyWith(
            status: DownloadStatus.failed,
            error: _cleanError(error),
            updatedAtMs: _now().millisecondsSinceEpoch,
          );
          await _save();
          if (!_disposed) notifyListeners();
          AppLog.instance.warn(
            'downloads',
            'download failed for ${entry.track.id}',
            error: error,
            stack: stack,
          );
        }
      }
    } finally {
      final status = _entries[key]?.status;
      if (status != DownloadStatus.completed) {
        await _cleanupDownloadDirs(staging, finalDir);
      }
      if (identical(_active[key], run)) _active.remove(key);
      if (!run.finished.isCompleted) run.finished.complete();
      if (!_disposed) _pump();
    }
  }

  Future<void> _cleanupDownloadDirs(
      Directory staging, Directory finalDir) async {
    try {
      if (await staging.exists()) await staging.delete(recursive: true);
    } catch (_) {}
    try {
      if (await finalDir.exists()) await finalDir.delete(recursive: true);
    } catch (_) {}
  }

  void _progress(
    String key,
    _DownloadToken token, {
    double? ratio,
    int? bytes,
    int? totalBytes,
  }) {
    if (token.cancelled) return;
    final current = _entries[key];
    if (current == null || current.status != DownloadStatus.downloading) {
      return;
    }
    _entries[key] = current.copyWith(
      progress:
          ratio == null ? current.progress : ratio.clamp(0.0, 1.0).toDouble(),
      bytes: bytes ?? current.bytes,
      totalBytes: totalBytes,
      updatedAtMs: _now().millisecondsSinceEpoch,
    );
    _notifyProgress();
  }

  void _notifyProgress() {
    if (_disposed) return;
    final elapsed =
        DateTime.now().difference(_lastProgressNotify).inMilliseconds;
    if (elapsed >= _progressNotifyIntervalMs) {
      _lastProgressNotify = DateTime.now();
      notifyListeners();
      return;
    }
    if (_notifyTimer != null) return;
    _notifyTimer = Timer(
      Duration(milliseconds: _progressNotifyIntervalMs - elapsed),
      () {
        _notifyTimer = null;
        _lastProgressNotify = DateTime.now();
        if (!_disposed) notifyListeners();
      },
    );
  }

  /// Restore offline entries from a backup payload. Active states are paused
  /// so a restored backup never unexpectedly starts network transfers.
  Future<int> restoreBackupEntries(
    List<dynamic> rawEntries, {
    bool merge = false,
  }) async {
    await init();
    final incoming = <String, DownloadEntry>{};
    for (final raw in rawEntries) {
      if (raw is! Map) continue;
      try {
        final entry = DownloadEntry.fromJson(Map<String, dynamic>.from(raw));
        if (entry.track.id.isEmpty) continue;
        final paused = entry.status == DownloadStatus.downloading ||
            entry.status == DownloadStatus.queued;
        incoming[entry.key] = paused
            ? entry.copyWith(
                status: DownloadStatus.paused,
                progress: 0,
                bytes: 0,
                totalBytes: null,
                error: '',
                updatedAtMs: _now().millisecondsSinceEpoch,
              )
            : entry;
      } catch (_) {}
    }
    if (merge) {
      for (final entry in incoming.entries) {
        _entries.putIfAbsent(entry.key, () => entry.value);
      }
    } else {
      _pending.clear();
      final active = _active.values.toList(growable: false);
      for (final run in active) {
        run.token.cancel();
      }
      for (final run in active) {
        try {
          await run.finished.future.timeout(const Duration(seconds: 5));
        } catch (_) {}
      }
      _entries
        ..clear()
        ..addAll(incoming);
    }
    await _save();
    if (!_disposed) notifyListeners();
    return _entries.length;
  }

  Future<void> _save() {
    final snapshot =
        _entries.values.map((entry) => entry.toJson()).toList(growable: false);
    _saveTail = _saveTail.then<void>((_) {}, onError: (_) {}).then((_) async {
      try {
        final base = await _baseDir();
        final target = File('$base${Platform.pathSeparator}downloads.json');
        final tmp = File('$base${Platform.pathSeparator}downloads.json.tmp');
        await tmp.writeAsString(
          jsonEncode({'version': 1, 'entries': snapshot}),
          flush: true,
        );
        await tmp.rename(target.path);
      } catch (error) {
        AppLog.instance.warn(
          'downloads',
          'failed to save downloads.json: $error',
        );
      }
    });
    return _saveTail;
  }

  void _checkHttpUri(Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw Exception('Unsupported download URL scheme `${uri.scheme}`');
    }
  }

  void _applyHeaders(
    HttpClientRequest request,
    Map<String, String> headers,
  ) {
    for (final entry in headers.entries) {
      final key = entry.key;
      if (key.isEmpty || key.toLowerCase() == 'accept-encoding') continue;
      request.headers.set(key, entry.value);
    }
    // Files are saved byte-for-byte; never negotiate transparent compression.
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
  }

  Future<HttpClientResponse> _openGet(
    HttpClient client,
    Uri uri,
    Map<String, String> headers,
    _DownloadToken token, {
    Duration connectTimeout = const Duration(seconds: 20),
    Duration responseTimeout = const Duration(seconds: 30),
    void Function(Uri finalUri)? onResolvedUri,
  }) async {
    var current = uri;
    var sameOrigin = true;
    for (var hop = 0; hop <= 5; hop++) {
      token.check();
      _checkHttpUri(current);
      sameOrigin = sameOrigin &&
          current.scheme == uri.scheme &&
          current.host == uri.host &&
          current.port == uri.port;
      final request = await client.getUrl(current).timeout(connectTimeout);
      request.followRedirects = false;
      final hopHeaders = sameOrigin
          ? headers
          : {
              for (final entry in headers.entries)
                if (entry.key.toLowerCase() != 'authorization' &&
                    entry.key.toLowerCase() != 'cookie')
                  entry.key: entry.value,
            };
      _applyHeaders(request, hopHeaders);
      final response = await request.close().timeout(responseTimeout);
      token.check();
      final status = response.statusCode;
      final isRedirect = status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308;
      if (!isRedirect) {
        onResolvedUri?.call(current);
        return response;
      }
      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.drain<void>().catchError((_) {});
      if (location == null || location.isEmpty) {
        throw Exception('HTTP $status redirect without Location header');
      }
      if (hop == 5) {
        throw Exception('Too many redirects while downloading');
      }
      current = current.resolve(location);
    }
    throw Exception('Too many redirects while downloading');
  }

  Future<_DownloadedResult> _downloadProgressive(
    String key,
    StreamInfo info,
    Map<String, String> headers,
    Directory staging,
    _DownloadToken token,
  ) async {
    final uri = Uri.tryParse(info.url);
    if (uri == null) throw Exception('Invalid download URL');
    _checkHttpUri(uri);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    token.client = client;
    try {
      token.check();
      final response = await _openGet(client, uri, headers, token);
      token.check();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>().catchError((_) {});
        throw Exception('HTTP ${response.statusCode}');
      }
      final total = response.contentLength > 0 ? response.contentLength : null;
      final ext = _extensionFor(info, uri);
      final file = File(
        '${staging.path}${Platform.pathSeparator}audio$ext',
      );
      final sink = file.openWrite();
      var received = 0;
      try {
        await for (final chunk
            in response.timeout(const Duration(seconds: 45))) {
          token.check();
          sink.add(chunk);
          received += chunk.length;
          _progress(
            key,
            token,
            ratio: total != null && total > 0 ? received / total : null,
            bytes: received,
            totalBytes: total,
          );
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (!await file.exists() || await file.length() == 0) {
        throw Exception('Downloaded empty file');
      }
      return _DownloadedResult(
        localFile: 'audio$ext',
        isHls: false,
        bytes: received,
      );
    } finally {
      token.client = null;
      client.close(force: true);
    }
  }

  Future<_DownloadedResult> _downloadHls(
    String key,
    StreamInfo info,
    Map<String, String> headers,
    Directory staging,
    _DownloadToken token,
  ) async {
    final initial = info.hlsSourceUri;
    final playlistUri = Uri.tryParse(initial);
    if (playlistUri == null) throw Exception('Invalid HLS playlist URL');
    _checkHttpUri(playlistUri);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = _hlsConcurrency;
    token.client = client;
    try {
      token.check();
      var resolvedUri = playlistUri;
      final firstFetch =
          await _fetchText(client, resolvedUri, headers, token);
      resolvedUri = firstFetch.finalUri;
      var playlistText = firstFetch.body;
      if (_isMasterPlaylist(playlistText)) {
        final variant = _pickVariant(playlistText, resolvedUri);
        if (variant == null) {
          throw Exception('HLS master playlist has no playable variant');
        }
        resolvedUri = variant;
        token.check();
        final nextFetch =
            await _fetchText(client, resolvedUri, headers, token);
        resolvedUri = nextFetch.finalUri;
        playlistText = nextFetch.body;
        if (_isMasterPlaylist(playlistText)) {
          throw Exception('Nested HLS master playlists are not supported');
        }
      }

      final parsed = _parseMediaPlaylist(playlistText, resolvedUri, staging);
      if (parsed.jobs.isEmpty) {
        throw Exception('HLS playlist has no segments');
      }
      await staging.create(recursive: true);

      var completed = 0;
      var bytes = 0;
      var cursor = 0;
      Object? firstError;
      final total = parsed.jobs.length;
      final workerCount = math.min(_hlsConcurrency, total);
      final workers = List.generate(workerCount, (_) async {
        while (true) {
          if (token.cancelled) {
            firstError ??= const _DownloadCancelled();
            break;
          }
          if (firstError != null) break;
          final index = cursor++;
          if (index >= total) break;
          final job = parsed.jobs[index];
          try {
            final fileBytes = await _downloadUrlToFile(
                client, job.uri, job.file, headers, token);
            completed++;
            bytes += fileBytes;
            _progress(
              key,
              token,
              ratio: completed / total,
              bytes: bytes,
              totalBytes: null,
            );
          } catch (error) {
            if (error is _DownloadCancelled || token.cancelled) {
              firstError ??= const _DownloadCancelled();
            } else {
              firstError ??= error;
            }
            break;
          }
        }
      });
      await Future.wait(workers);
      if (token.cancelled) throw const _DownloadCancelled();
      if (firstError != null) {
        if (firstError is _DownloadCancelled) {
          throw const _DownloadCancelled();
        }
        throw Exception(_cleanError(firstError!));
      }

      final playlistFile = File(
        '${staging.path}${Platform.pathSeparator}index.m3u8',
      );
      await playlistFile.writeAsString(parsed.localPlaylist, flush: true);
      final totalBytes = bytes + await playlistFile.length();
      return _DownloadedResult(
        localFile: 'index.m3u8',
        isHls: true,
        bytes: totalBytes,
      );
    } finally {
      token.client = null;
      client.close(force: true);
    }
  }

  bool _isMasterPlaylist(String text) {
    if (text.contains('#EXT-X-STREAM-INF')) return true;
    return text.contains('#EXT-X-MEDIA:') && !text.contains('#EXTINF');
  }

  Uri? _pickVariant(String text, Uri base) {
    final lines = text.split('\n');
    Uri? best;
    var bestBandwidth = -1;
    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trim();
      if (!trimmed.startsWith('#EXT-X-STREAM-INF')) continue;
      final match = RegExp(r'BANDWIDTH=(\d+)').firstMatch(trimmed);
      final bandwidth = int.tryParse(match?.group(1) ?? '') ?? 0;
      for (var j = i + 1; j < lines.length; j++) {
        final candidate = lines[j].trim();
        if (candidate.isEmpty) continue;
        if (candidate.startsWith('#')) continue;
        if (best == null || bandwidth > bestBandwidth) {
          best = base.resolve(candidate);
          bestBandwidth = bandwidth;
        }
        break;
      }
    }
    if (best != null) return best;
    for (final line in lines) {
      final trimmed = line.trim();
      if (!trimmed.startsWith('#EXT-X-MEDIA:')) continue;
      final match = RegExp(r'URI="([^"]*)"').firstMatch(trimmed);
      if (match != null) return base.resolve(match.group(1)!);
    }
    return null;
  }

  _ParsedPlaylist _parseMediaPlaylist(
    String text,
    Uri base,
    Directory staging,
  ) {
    final lines = text.split('\n');
    final localLines = <String>[];
    final jobs = <_PlaylistJob>[];
    final namesByUri = <String, String>{};
    final uriAttr = RegExp(r'URI="([^"]*)"');
    var segIndex = 0;
    var auxIndex = 0;

    File localFileFor(String name) => File(
          '${staging.path}${Platform.pathSeparator}$name',
        );

    String allocateName(
      Uri uri,
      String prefix,
      int index,
      String fallbackExt,
    ) {
      final ext = _safeExtension(uri, fallbackExt);
      final name = '$prefix${index.toString().padLeft(4, '0')}$ext';
      namesByUri[uri.toString()] = name;
      return name;
    }

    for (final raw in lines) {
      final line = raw.trimRight();
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        localLines.add(line);
        continue;
      }
      if (trimmed.startsWith('#')) {
        if (trimmed.startsWith('#EXT-X-KEY:') ||
            trimmed.startsWith('#EXT-X-MAP:') ||
            trimmed.startsWith('#EXT-X-SESSION-KEY:')) {
          final match = uriAttr.firstMatch(line);
          if (match != null) {
            final rawUri = match.group(1)!;
            final resolved = base.resolve(rawUri);
            _checkHttpUri(resolved);
            var name = namesByUri[resolved.toString()];
            if (name == null) {
              name = allocateName(resolved, 'aux_', auxIndex++, '.bin');
              jobs.add(
                _PlaylistJob(uri: resolved, file: localFileFor(name)),
              );
            }
            localLines.add(
              line.replaceRange(match.start, match.end, 'URI="$name"'),
            );
            continue;
          }
        }
        localLines.add(line);
        continue;
      }

      final resolved = base.resolve(trimmed);
      _checkHttpUri(resolved);
      var name = namesByUri[resolved.toString()];
      if (name == null) {
        name = allocateName(resolved, 'seg_', segIndex++, '.ts');
        jobs.add(_PlaylistJob(uri: resolved, file: localFileFor(name)));
      }
      localLines.add(name);
    }
    return _ParsedPlaylist(
      localPlaylist: localLines.join('\n'),
      jobs: jobs,
    );
  }

  String _safeExtension(Uri uri, String fallback) {
    if (uri.pathSegments.isEmpty) return fallback;
    final last = uri.pathSegments.last;
    final dot = last.lastIndexOf('.');
    if (dot <= 0 || dot >= last.length - 1) return fallback;
    final ext = last.substring(dot).toLowerCase();
    if (RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(ext)) return ext;
    return fallback;
  }

  Future<({String body, Uri finalUri})> _fetchText(
    HttpClient client,
    Uri uri,
    Map<String, String> headers,
    _DownloadToken token,
  ) async {
    token.check();
    _checkHttpUri(uri);
    var resolved = uri;
    final response = await _openGet(
      client,
      uri,
      headers,
      token,
      responseTimeout: const Duration(seconds: 25),
      onResolvedUri: (finalUri) => resolved = finalUri,
    );
    token.check();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.drain<void>().catchError((_) {});
      throw Exception('HTTP ${response.statusCode} while fetching playlist');
    }
    final body = await response
        .transform(const Utf8Decoder(allowMalformed: true))
        .join()
        .timeout(const Duration(seconds: 45));
    return (body: body, finalUri: resolved);
  }

  Future<int> _downloadUrlToFile(
    HttpClient client,
    Uri uri,
    File file,
    Map<String, String> headers,
    _DownloadToken token,
  ) async {
    token.check();
    _checkHttpUri(uri);
    final response = await _openGet(client, uri, headers, token);
    token.check();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.drain<void>().catchError((_) {});
      throw Exception('HTTP ${response.statusCode} for ${uri.path}');
    }
    final sink = file.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 45))) {
        token.check();
        sink.add(chunk);
        received += chunk.length;
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (!await file.exists() || await file.length() == 0) {
      throw Exception('Downloaded empty HLS file');
    }
    return received;
  }

  String _extensionFor(StreamInfo info, Uri uri) {
    final format = info.format.toLowerCase();
    if (format == 'm4a' || format == 'mp4' || format == 'aac') return '.m4a';
    if (format == 'webm') return '.webm';
    if (format == 'opus') return '.opus';
    if (format == 'ogg') return '.ogg';
    if (format == 'mp3') return '.mp3';
    if (format == 'flac') return '.flac';
    final mime = info.mimeType.toLowerCase();
    if (mime.contains('mp4') || mime.contains('m4a') || mime.contains('aac')) {
      return '.m4a';
    }
    if (mime.contains('webm')) return '.webm';
    if (mime.contains('mpeg') || mime.contains('mp3')) return '.mp3';
    if (mime.contains('flac')) return '.flac';
    if (mime.contains('ogg') || mime.contains('opus')) return '.opus';
    final path = uri.path.toLowerCase();
    for (final ext in const [
      '.m4a',
      '.webm',
      '.mp3',
      '.flac',
      '.opus',
      '.ogg',
      '.aac'
    ]) {
      if (path.endsWith(ext)) return ext;
    }
    return '.audio';
  }

  @override
  void dispose() {
    _disposed = true;
    _notifyTimer?.cancel();
    _notifyTimer = null;
    for (final run in _active.values) {
      run.token.cancel();
    }
    super.dispose();
  }
}

class _ActiveDownload {
  final _DownloadToken token = _DownloadToken();
  final Completer<void> finished = Completer<void>();
}

class _DownloadToken {
  bool cancelled = false;
  HttpClient? client;

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    try {
      client?.close(force: true);
    } catch (_) {}
  }

  void check() {
    if (cancelled) throw const _DownloadCancelled();
  }
}

class _DownloadCancelled implements Exception {
  const _DownloadCancelled();
}

class _ParsedPlaylist {
  final String localPlaylist;
  final List<_PlaylistJob> jobs;

  const _ParsedPlaylist({required this.localPlaylist, required this.jobs});
}

class _PlaylistJob {
  final Uri uri;
  final File file;

  const _PlaylistJob({required this.uri, required this.file});
}
