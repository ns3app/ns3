import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../paths.dart';
import 'app_log.dart';
import 'audio_tagger.dart';

/// One scanned local audio file with embedded-tag metadata and scan stats.
class LocalAudioFile {
  final Track track;
  final String filePath;
  final String format;
  final String tagType;
  final int bitrateKbps;
  final int sampleRate;
  final int bitDepth;
  final int channels;
  final int sizeBytes;
  final int dateAddedMs;
  final int dateModifiedMs;
  final int scannedAtMs;
  final bool hasCover;
  final bool hasLyrics;
  final String coverMime;
  final String tagError;

  const LocalAudioFile({
    required this.track,
    this.filePath = '',
    this.format = '',
    this.tagType = '',
    this.bitrateKbps = 0,
    this.sampleRate = 0,
    this.bitDepth = 0,
    this.channels = 0,
    this.sizeBytes = 0,
    this.dateAddedMs = 0,
    this.dateModifiedMs = 0,
    this.scannedAtMs = 0,
    this.hasCover = false,
    this.hasLyrics = false,
    this.coverMime = '',
    this.tagError = '',
  });

  factory LocalAudioFile.fromJson(Map<String, dynamic> json) {
    final rawTrack = json['track'];
    int integer(String key) => (json[key] as num?)?.toInt() ?? 0;
    String text(String key) => '${json[key] ?? ''}'.trim();
    return LocalAudioFile(
      track: Track.fromJson(
        rawTrack is Map ? Map<String, dynamic>.from(rawTrack) : const {},
      ),
      filePath: text('filePath'),
      format: text('format'),
      tagType: text('tagType'),
      bitrateKbps: integer('bitrateKbps'),
      sampleRate: integer('sampleRate'),
      bitDepth: integer('bitDepth'),
      channels: integer('channels'),
      sizeBytes: integer('sizeBytes'),
      dateAddedMs: integer('dateAddedMs'),
      dateModifiedMs: integer('dateModifiedMs'),
      scannedAtMs: integer('scannedAtMs'),
      hasCover: json['hasCover'] == true,
      hasLyrics: json['hasLyrics'] == true,
      coverMime: text('coverMime'),
      tagError: text('tagError'),
    );
  }

  Map<String, dynamic> toJson() => {
        'track': track.toJson(),
        'filePath': filePath,
        'format': format,
        'tagType': tagType,
        'bitrateKbps': bitrateKbps,
        'sampleRate': sampleRate,
        'bitDepth': bitDepth,
        'channels': channels,
        'sizeBytes': sizeBytes,
        'dateAddedMs': dateAddedMs,
        'dateModifiedMs': dateModifiedMs,
        'scannedAtMs': scannedAtMs,
        'hasCover': hasCover,
        'hasLyrics': hasLyrics,
        'coverMime': coverMime,
        'tagError': tagError,
      };

  LocalAudioFile copyWith({
    Track? track,
    String? filePath,
    String? format,
    String? tagType,
    int? bitrateKbps,
    int? sampleRate,
    int? bitDepth,
    int? channels,
    int? sizeBytes,
    int? dateAddedMs,
    int? dateModifiedMs,
    int? scannedAtMs,
    bool? hasCover,
    bool? hasLyrics,
    String? coverMime,
    String? tagError,
  }) =>
      LocalAudioFile(
        track: track ?? this.track,
        filePath: filePath ?? this.filePath,
        format: format ?? this.format,
        tagType: tagType ?? this.tagType,
        bitrateKbps: bitrateKbps ?? this.bitrateKbps,
        sampleRate: sampleRate ?? this.sampleRate,
        bitDepth: bitDepth ?? this.bitDepth,
        channels: channels ?? this.channels,
        sizeBytes: sizeBytes ?? this.sizeBytes,
        dateAddedMs: dateAddedMs ?? this.dateAddedMs,
        dateModifiedMs: dateModifiedMs ?? this.dateModifiedMs,
        scannedAtMs: scannedAtMs ?? this.scannedAtMs,
        hasCover: hasCover ?? this.hasCover,
        hasLyrics: hasLyrics ?? this.hasLyrics,
        coverMime: coverMime ?? this.coverMime,
        tagError: tagError ?? this.tagError,
      );

  String get extensionLabel {
    final value = format.trim();
    if (value.isNotEmpty) return value.toUpperCase();
    final ext = _extensionOf(filePath);
    return ext.isEmpty ? 'AUDIO' : ext.toUpperCase();
  }
}

class LocalScanResult {
  final int total;
  final int added;
  final int updated;
  final int removed;
  final int tagFailures;
  final int coverCount;
  final int scannedAtMs;

  const LocalScanResult({
    this.total = 0,
    this.added = 0,
    this.updated = 0,
    this.removed = 0,
    this.tagFailures = 0,
    this.coverCount = 0,
    this.scannedAtMs = 0,
  });

  String get summary {
    final parts = <String>['$total local files'];
    if (added > 0) parts.add('$added new');
    if (updated > 0) parts.add('$updated updated');
    if (removed > 0) parts.add('$removed removed');
    if (tagFailures > 0) parts.add('$tagFailures tag read failures');
    return parts.join(' • ');
  }
}

/// Scans Android MediaStore audio rows and enriches them with embedded tags
/// read by the Rust `lofty` helper. The index is persisted atomically to
/// `<files>/local_library.json` and reused across launches.
class LocalLibraryService extends ChangeNotifier {
  LocalLibraryService({
    Future<String> Function()? baseDirectory,
    Future<List<Map<String, dynamic>>> Function()? listAudio,
    Future<AudioTagData> Function(String path)? readTags,
    AudioTagWrite? writeTags,
    DateTime Function()? clock,
  })  : _baseDirectory = baseDirectory ?? filesDir,
        _listAudio = listAudio ?? listDeviceAudio,
        _readTags = readTags ?? AudioTagger.instance.readTags,
        _writeTags = writeTags ?? AudioTagger.instance.writeTags,
        _clock = clock ?? DateTime.now;

  static final LocalLibraryService instance = LocalLibraryService();

  static const int _indexVersion = 1;

  final Future<String> Function() _baseDirectory;
  final Future<List<Map<String, dynamic>>> Function() _listAudio;
  final Future<AudioTagData> Function(String path) _readTags;
  final AudioTagWrite _writeTags;
  final DateTime Function() _clock;

  final List<LocalAudioFile> _files = [];
  int _scannedAtMs = 0;
  bool _loaded = false;
  Future<void>? _initFuture;
  Future<LocalScanResult>? _scanFuture;
  Future<void> _saveTail = Future<void>.value();

  List<LocalAudioFile> get files => List.unmodifiable(_files);
  List<Track> get tracks =>
      _files.map((entry) => entry.track).toList(growable: false);
  int get scannedAtMs => _scannedAtMs;
  bool get loaded => _loaded;
  bool get isEmpty => _files.isEmpty;

  Future<void> init() => _initFuture ??= _load();

  Future<void> _load() async {
    try {
      final base = await _baseDirectory();
      final file = File('$base${Platform.pathSeparator}local_library.json');
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          _scannedAtMs = (decoded['scannedAtMs'] as num?)?.toInt() ?? 0;
          final rawFiles = decoded['files'];
          _files.clear();
          if (rawFiles is List) {
            for (final raw in rawFiles.whereType<Map>()) {
              try {
                final entry =
                    LocalAudioFile.fromJson(Map<String, dynamic>.from(raw));
                if (entry.track.id.isNotEmpty) _files.add(entry);
              } catch (_) {}
            }
          }
        }
      }
    } catch (error, stack) {
      AppLog.instance.warn(
        'local',
        'failed to read local_library.json',
        error: error,
        stack: stack,
      );
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _save() {
    _saveTail = _saveTail.then<void>((_) {}, onError: (_) {}).then((_) async {
      try {
        final base = await _baseDirectory();
        await Directory(base).create(recursive: true);
        final target = File('$base${Platform.pathSeparator}local_library.json');
        final tmp =
            File('$base${Platform.pathSeparator}local_library.json.tmp');
        final payload = jsonEncode({
          'version': _indexVersion,
          'scannedAtMs': _scannedAtMs,
          'files': _files.map((entry) => entry.toJson()).toList(),
        });
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(target.path);
      } catch (error, stack) {
        AppLog.instance.warn(
          'local',
          'failed to save local_library.json',
          error: error,
          stack: stack,
        );
      }
    });
    return _saveTail;
  }

  /// Scan MediaStore audio and optionally read embedded tags. Existing entries
  /// with unchanged `sizeBytes`/`dateModifiedMs` are reused unless
  /// `forceTags` is true.
  Future<LocalScanResult> scan({
    bool enrichTags = true,
    bool forceTags = false,
    void Function(int done, int total)? onProgress,
  }) {
    final active = _scanFuture;
    if (active != null) return active;
    final run = _scanInternal(
      enrichTags: enrichTags,
      forceTags: forceTags,
      onProgress: onProgress,
    ).whenComplete(() {
      _scanFuture = null;
    });
    _scanFuture = run;
    return run;
  }

  Future<LocalScanResult> _scanInternal({
    bool enrichTags = true,
    bool forceTags = false,
    void Function(int done, int total)? onProgress,
  }) async {
    await init();
    final rawList = await _listAudio();
    final seenRawIds = <String>{};
    final rawRows = <Map<String, dynamic>>[];
    for (final row in rawList) {
      final id = _rawString(row, const ['id']);
      if (id.isNotEmpty && !seenRawIds.add(id)) continue;
      rawRows.add(row);
    }
    final now = _clock().millisecondsSinceEpoch;
    final previous = <String, LocalAudioFile>{
      for (final entry in _files) entry.track.id: entry,
    };
    final next = <LocalAudioFile>[];
    final seenIds = <String>{};
    var added = 0;
    var updated = 0;
    var tagFailures = 0;
    var coverCount = 0;

    Future<LocalAudioFile?> processRow(
        Map<String, dynamic> row, int index) async {
      final raw = Track.fromJson(row);
      if (raw.id.isEmpty) return null;
      final filePath = _rawString(row, const ['file_path', 'filePath', 'data']);
      final sizeBytes = _rawInt(row, const ['size_bytes', 'sizeBytes']);
      final dateAddedMs = _rawInt(row, const ['date_added_ms', 'dateAddedMs']);
      final dateModifiedMs =
          _rawInt(row, const ['date_modified_ms', 'dateModifiedMs']);
      final old = previous[raw.id];
      final unchanged = old != null &&
          !forceTags &&
          old.filePath == filePath &&
          old.sizeBytes == sizeBytes &&
          old.dateModifiedMs == dateModifiedMs &&
          old.tagError.isEmpty;
      if (unchanged) {
        return old.copyWith(scannedAtMs: now, dateAddedMs: dateAddedMs);
      }

      AudioTagData? tags;
      String tagError = '';
      if (enrichTags && filePath.isNotEmpty) {
        try {
          tags = await _readTags(filePath);
        } catch (error) {
          tagError = _cleanError(error);
          tagFailures++;
        }
      }

      String coverUri = old?.track.images ?? '';
      bool hasCover = false;
      String coverMime = tags?.coverMime ?? '';
      if (tags != null && tags.coverBase64.isNotEmpty) {
        try {
          final written = await _writeCoverFromBase64(
            raw.id,
            tags.coverBase64,
            coverMime,
          );
          if (written != null) {
            coverUri = Uri.file(written.file.path).toString();
            coverMime = written.mime ?? coverMime;
            hasCover = true;
            coverCount++;
          } else {
            hasCover = tags.hasCover || old?.hasCover == true;
            coverUri = old?.track.images ?? coverUri;
          }
        } catch (_) {
          hasCover = tags.hasCover || old?.hasCover == true;
          coverUri = old?.track.images ?? coverUri;
        }
      } else if (tags != null) {
        hasCover = forceTags ? tags.hasCover : (tags.hasCover || old?.hasCover == true);
        coverUri = hasCover ? (old?.track.images ?? '') : '';
      } else {
        hasCover = old?.hasCover == true;
        coverUri = old?.track.images ?? '';
      }

      final track = _mergeTrack(
        raw: raw,
        tags: tags,
        filePath: filePath,
        coverUri: coverUri,
      );
      final rawFormat = _rawString(row, const ['format']);
      final mime = _rawString(row, const ['mime_type', 'mimeType']);
      final format = (tags?.format.trim().isNotEmpty ?? false)
          ? tags!.format.trim()
          : rawFormat.isNotEmpty
              ? rawFormat
              : _formatFromMimeOrPath(mime, filePath);
      return LocalAudioFile(
        track: track,
        filePath: filePath,
        format: format,
        tagType: tags?.tagType ?? old?.tagType ?? '',
        bitrateKbps: (tags?.bitrateKbps ?? 0) > 0
            ? tags!.bitrateKbps
            : (old?.bitrateKbps ?? 0),
        sampleRate: (tags?.sampleRate ?? 0) > 0
            ? tags!.sampleRate
            : (old?.sampleRate ?? 0),
        bitDepth:
            (tags?.bitDepth ?? 0) > 0 ? tags!.bitDepth : (old?.bitDepth ?? 0),
        channels:
            (tags?.channels ?? 0) > 0 ? tags!.channels : (old?.channels ?? 0),
        sizeBytes: sizeBytes,
        dateAddedMs: dateAddedMs,
        dateModifiedMs: dateModifiedMs,
        scannedAtMs: now,
        hasCover: hasCover,
        hasLyrics: (tags?.hasLyrics ?? false) ||
            (tags?.lyrics.trim().isNotEmpty ?? false) ||
            (old?.hasLyrics ?? false),
        coverMime: coverMime,
        tagError: tagError,
      );
    }

    // Bounded concurrency keeps tag reads responsive without opening hundreds
    // of files at once.
    final results = List<LocalAudioFile?>.filled(rawRows.length, null);
    var cursor = 0;
    var completed = 0;
    Future<void> worker() async {
      while (true) {
        final index = cursor++;
        if (index >= rawRows.length) return;
        try {
          results[index] = await processRow(rawRows[index], index);
        } catch (error) {
          AppLog.instance.debug(
            'local',
            'skipped MediaStore row $index: $error',
          );
          results[index] = null;
        }
        completed++;
        onProgress?.call(completed, rawRows.length);
      }
    }

    final workers =
        rawRows.isEmpty ? 0 : (enrichTags ? 3 : 6).clamp(1, rawRows.length);
    await Future.wait([for (var i = 0; i < workers; i++) worker()]);

    for (final entry in results) {
      if (entry == null) continue;
      if (!seenIds.add(entry.track.id)) continue;
      if (previous.containsKey(entry.track.id)) {
        updated++;
      } else {
        added++;
      }
      next.add(entry);
    }
    final removed = previous.keys.where((id) => !seenIds.contains(id)).length;
    _files
      ..clear()
      ..addAll(next);
    _scannedAtMs = now;
    await _save();
    notifyListeners();
    return LocalScanResult(
      total: _files.length,
      added: added,
      updated: updated,
      removed: removed,
      tagFailures: tagFailures,
      coverCount: coverCount,
      scannedAtMs: now,
    );
  }

  Track _mergeTrack({
    required Track raw,
    required AudioTagData? tags,
    required String filePath,
    required String coverUri,
  }) {
    String pick(String preferred, String fallback) {
      final first = preferred.trim();
      if (first.isNotEmpty) return first;
      return fallback.trim();
    }

    final fallbackName = _fileNameWithoutExtension(filePath);
    final name = pick(
      tags?.title ?? '',
      raw.name.isNotEmpty ? raw.name : fallbackName,
    );
    return raw.copyWith(
      id: raw.id,
      name: name.isEmpty ? 'Audio ${raw.id}' : name,
      artists: pick(tags?.artist ?? '', raw.artists),
      albumName: pick(tags?.album ?? '', raw.albumName),
      durationMs:
          (tags?.durationMs ?? 0) > 0 ? tags!.durationMs : raw.durationMs,
      images: coverUri.trim().isNotEmpty ? coverUri.trim() : raw.images,
      isrc: pick(tags?.isrc ?? '', raw.isrc).toUpperCase(),
      source: 'local',
      filePath: filePath,
      albumArtist: pick(tags?.albumArtist ?? '', raw.albumArtist),
      trackNumber:
          (tags?.trackNumber ?? 0) > 0 ? tags!.trackNumber : raw.trackNumber,
      discNumber:
          (tags?.discNumber ?? 0) > 0 ? tags!.discNumber : raw.discNumber,
      totalTracks:
          (tags?.trackTotal ?? 0) > 0 ? tags!.trackTotal : raw.totalTracks,
      totalDiscs: (tags?.discTotal ?? 0) > 0 ? tags!.discTotal : raw.totalDiscs,
      releaseDate: pick(tags?.releaseDate ?? '', raw.releaseDate),
      genre: pick(tags?.genre ?? '', raw.genre),
      label: pick(tags?.label ?? '', raw.label),
      composer: pick(tags?.composer ?? '', raw.composer),
      copyright: pick(tags?.copyright ?? '', raw.copyright),
      explicit: raw.explicit || (tags?.explicit ?? false),
      comment: pick(tags?.comment ?? '', raw.comment),
      upc: pick(tags?.upc ?? '', raw.upc),
      appleMusicId: raw.appleMusicId,
      previewUrl: raw.previewUrl,
      hiResCover: raw.hiResCover,
      metadataSources: raw.metadataSources,
    );
  }

  /// Read embedded tags directly from a local file path (used to prefill the
  /// retag editor). Returns null when the path cannot be read.
  Future<AudioTagData?> readFileTags(String path) async {
    if (path.trim().isEmpty) return null;
    try {
      return await _readTags(path);
    } catch (_) {
      return null;
    }
  }

  /// Re-run tag extraction for one local file after an external change.
  Future<LocalAudioFile?> refreshFile(String id) async {
    await init();
    final index = _files.indexWhere((entry) => entry.track.id == id);
    if (index < 0) return null;
    final old = _files[index];
    try {
      final tags = await _readTags(old.filePath);
      final raw = old.track;
      final coverUri = old.track.images;
      final track = _mergeTrack(
        raw: raw,
        tags: tags,
        filePath: old.filePath,
        coverUri: coverUri,
      );
      final updated = old.copyWith(
        track: track,
        format: tags.format.trim().isNotEmpty ? tags.format.trim() : old.format,
        tagType: tags.tagType,
        bitrateKbps: tags.bitrateKbps,
        sampleRate: tags.sampleRate,
        bitDepth: tags.bitDepth,
        channels: tags.channels,
        scannedAtMs: _clock().millisecondsSinceEpoch,
        hasCover: tags.hasCover || old.hasCover,
        hasLyrics: tags.hasLyrics || tags.lyrics.trim().isNotEmpty,
        coverMime: tags.coverMime.isNotEmpty ? tags.coverMime : old.coverMime,
        tagError: '',
      );
      _files[index] = updated;
      await _save();
      notifyListeners();
      return updated;
    } catch (error) {
      _files[index] = old.copyWith(
        tagError: _cleanError(error),
        scannedAtMs: _clock().millisecondsSinceEpoch,
      );
      await _save();
      notifyListeners();
      return null;
    }
  }

  /// Write updated tags to a local file and refresh the index entry.
  ///
  /// Throws a descriptive error when the path is missing or Android scoped
  /// storage denies the write. The caller is responsible for updating any
  /// copies in [LibraryStore] via its `updateTrack(overwrite: true)` API.
  Future<LocalAudioFile> retagFile({
    required LocalAudioFile file,
    required Track updatedTrack,
    String? lyrics,
    String? coverPath,
    AudioTagWrite? writeTags,
  }) async {
    await init();
    if (file.filePath.trim().isEmpty) {
      throw Exception('This local file has no readable file path');
    }
    final path = file.filePath;
    final track = updatedTrack.copyWith(
      id: file.track.id,
      source: 'local',
      filePath: path,
    );
    final writer = writeTags ?? _writeTags;
    final existingCover = _existingCoverFilePath(file.track.images);
    final effectiveCover = coverPath ?? existingCover;
    final explicitCover =
        coverPath != null && coverPath.trim().isNotEmpty ? coverPath : null;
    final coverUri = explicitCover != null
        ? Uri.file(explicitCover).toString()
        : (file.track.images.trim().isNotEmpty
            ? file.track.images
            : (effectiveCover != null
                ? Uri.file(effectiveCover).toString()
                : file.track.images));
    final result = await writer(
      path: path,
      track: track,
      coverPath: effectiveCover,
      lyrics: lyrics,
    );
    AudioTagData? tags;
    try {
      tags = await _readTags(path);
    } catch (_) {
      tags = null;
    }
    LocalAudioFile next;
    if (tags != null) {
      next = file.copyWith(
        track: _mergeTrack(
          raw: track,
          tags: tags,
          filePath: path,
          coverUri: coverUri,
        ),
        format: tags.format.trim().isNotEmpty
            ? tags.format.trim()
            : (result.format.trim().isNotEmpty ? result.format : file.format),
        tagType: tags.tagType.isNotEmpty ? tags.tagType : result.tagType,
        bitrateKbps: tags.bitrateKbps > 0 ? tags.bitrateKbps : file.bitrateKbps,
        sampleRate: tags.sampleRate > 0 ? tags.sampleRate : file.sampleRate,
        bitDepth: tags.bitDepth > 0 ? tags.bitDepth : file.bitDepth,
        channels: tags.channels > 0 ? tags.channels : file.channels,
        scannedAtMs: _clock().millisecondsSinceEpoch,
        hasCover: file.hasCover || tags.hasCover || result.hasCover,
        hasLyrics: file.hasLyrics || tags.hasLyrics || result.hasLyrics,
        coverMime: tags.coverMime.isNotEmpty ? tags.coverMime : file.coverMime,
        tagError: '',
      );
    } else {
      next = file.copyWith(
        track: track.copyWith(images: coverUri),
        format: result.format.trim().isNotEmpty ? result.format : file.format,
        tagType: result.tagType.isNotEmpty ? result.tagType : file.tagType,
        scannedAtMs: _clock().millisecondsSinceEpoch,
        hasCover: file.hasCover || result.hasCover,
        hasLyrics: file.hasLyrics || result.hasLyrics,
        tagError: '',
      );
    }
    final index = _files.indexWhere((entry) => entry.track.id == file.track.id);
    if (index >= 0) {
      _files[index] = next;
    } else {
      _files.add(next);
    }
    await _save();
    notifyListeners();
    return next;
  }

  Future<void> removeTracks(Set<String> ids) async {
    if (ids.isEmpty) return;
    await init();
    final before = _files.length;
    _files.removeWhere((entry) => ids.contains(entry.track.id));
    if (_files.length == before) return;
    await _save();
    notifyListeners();
  }

  Map<String, dynamic> exportData() => {
        'version': _indexVersion,
        'scannedAtMs': _scannedAtMs,
        'files': _files.map((entry) => entry.toJson()).toList(),
      };

  Future<void> importData(
    Map<String, dynamic> data, {
    bool merge = false,
  }) async {
    await init();
    final incoming = <LocalAudioFile>[];
    final rawFiles = data['files'];
    if (rawFiles is List) {
      for (final raw in rawFiles.whereType<Map>()) {
        try {
          final entry = LocalAudioFile.fromJson(Map<String, dynamic>.from(raw));
          if (entry.track.id.isNotEmpty) incoming.add(entry);
        } catch (_) {}
      }
    }
    if (!merge) {
      _files
        ..clear()
        ..addAll(incoming);
      _scannedAtMs = (data['scannedAtMs'] as num?)?.toInt() ?? 0;
    } else {
      final byId = {for (final entry in _files) entry.track.id: entry};
      for (final entry in incoming) {
        byId.putIfAbsent(entry.track.id, () => entry);
      }
      _files
        ..clear()
        ..addAll(byId.values);
      final incomingScanned = (data['scannedAtMs'] as num?)?.toInt() ?? 0;
      if (incomingScanned > _scannedAtMs) _scannedAtMs = incomingScanned;
    }
    await _save();
    notifyListeners();
  }

  Future<void> clear() async {
    await init();
    _files.clear();
    _scannedAtMs = 0;
    await _save();
    notifyListeners();
  }

  /* ----------------------------- Cover cache ----------------------------- */

  Future<({File file, String? mime})?> _writeCoverFromBase64(
    String trackId,
    String base64Text,
    String mime,
  ) async {
    final bytes = base64Decode(base64Text);
    if (bytes.isEmpty || bytes.length > 16 * 1024 * 1024) return null;
    final mimeValue = _coverMimeForBytes(bytes) ?? mime.trim();
    final ext = _extensionFromMime(mimeValue);
    final base = await _baseDirectory();
    final dirPath = '$base${Platform.pathSeparator}local_covers';
    final dir = Directory(dirPath);
    await dir.create(recursive: true);
    final file =
        File('$dirPath${Platform.pathSeparator}${_fnvHex(trackId)}$ext');
    final tmp = File('${file.path}.tmp');
    final data = Uint8List.fromList(bytes);
    await tmp.writeAsBytes(data, flush: true);
    await tmp.rename(file.path);
    return (file: file, mime: _coverMimeForBytes(bytes));
  }

  static String? _existingCoverFilePath(String images) {
    final value = images.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('file://')) {
      try {
        return Uri.parse(value).toFilePath();
      } catch (_) {
        return null;
      }
    }
    if (value.startsWith('/')) return value;
    return null;
  }

  String? _coverMimeForBytes(List<int> bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return 'image/gif';
    }
    if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return 'image/bmp';
    }
    if (bytes.length >= 4 &&
        ((bytes[0] == 0x49 &&
                bytes[1] == 0x49 &&
                bytes[2] == 0x2A &&
                bytes[3] == 0x00) ||
            (bytes[0] == 0x4D &&
                bytes[1] == 0x4D &&
                bytes[2] == 0x00 &&
                bytes[3] == 0x2A))) {
      return 'image/tiff';
    }
    return null;
  }

  String _extensionFromMime(String mime) {
    switch (mime.toLowerCase()) {
      case 'image/png':
        return '.png';
      case 'image/gif':
        return '.gif';
      case 'image/bmp':
        return '.bmp';
      case 'image/tiff':
        return '.tif';
      case 'image/jpeg':
      case 'image/jpg':
        return '.jpg';
      default:
        return '.img';
    }
  }

  static String _fnvHex(String input) {
    final bytes = utf8.encode(input);
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final b in bytes) {
      h1 = ((h1 ^ b) * 0x01000193) & 0xFFFFFFFF;
      h2 = ((h2 ^ (b + 31)) * 0x85ebca6b) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }

  String _cleanError(Object error) {
    final text = error is Exception
        ? '$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')
        : '$error';
    return text.trim().isEmpty ? 'tag read failed' : text.trim();
  }
}

String _rawString(Map<String, dynamic> row, List<String> keys) {
  for (final key in keys) {
    final value = row[key];
    if (value == null) continue;
    final text = '$value'.trim();
    if (text.isNotEmpty && text != '<unknown>') return text;
  }
  return '';
}

int _rawInt(Map<String, dynamic> row, List<String> keys) {
  for (final key in keys) {
    final value = row[key];
    if (value is num) return value.toInt();
    if (value is String) {
      final parsed = int.tryParse(value.trim());
      if (parsed != null) return parsed;
    }
  }
  return 0;
}

String _extensionOf(String path) {
  final slash = path.lastIndexOf(RegExp(r'[/\\]'));
  final name = slash >= 0 ? path.substring(slash + 1) : path;
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1).toLowerCase();
}

String _fileNameWithoutExtension(String path) {
  final slash = path.lastIndexOf(RegExp(r'[/\\]'));
  final name = slash >= 0 ? path.substring(slash + 1) : path;
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

String _formatFromMimeOrPath(String mime, String path) {
  final normalized = mime.toLowerCase();
  if (normalized.contains('flac')) return 'flac';
  if (normalized.contains('mpeg') || normalized.contains('mp3')) return 'mp3';
  if (normalized.contains('mp4') || normalized.contains('m4a')) return 'm4a';
  if (normalized.contains('ogg')) return 'ogg';
  if (normalized.contains('opus')) return 'opus';
  if (normalized.contains('wav')) return 'wav';
  return _extensionOf(path);
}
