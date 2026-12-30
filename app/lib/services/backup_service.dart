import 'dart:convert';
import 'dart:io';

import '../paths.dart';
import 'downloads_manager.dart';
import 'library_store.dart';
import 'local_library_service.dart';

/// Metadata for one saved backup file.
class BackupFileInfo {
  final File file;
  final String name;
  final int bytes;
  final int modifiedAtMs;

  const BackupFileInfo({
    required this.file,
    required this.name,
    required this.bytes,
    required this.modifiedAtMs,
  });

  String get createdAtLabel {
    final date = DateTime.fromMillisecondsSinceEpoch(modifiedAtMs);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}';
  }
}

class BackupSummary {
  final String path;
  final String fileName;
  final int bytes;
  final int createdAtMs;
  final int trackCount;
  final int playlistCount;
  final int smartPlaylistCount;
  final int downloadEntries;
  final int localFiles;
  final List<String> extensionSettings;

  const BackupSummary({
    required this.path,
    required this.fileName,
    this.bytes = 0,
    this.createdAtMs = 0,
    this.trackCount = 0,
    this.playlistCount = 0,
    this.smartPlaylistCount = 0,
    this.downloadEntries = 0,
    this.localFiles = 0,
    this.extensionSettings = const [],
  });

  String get summaryLabel => '$trackCount liked • $playlistCount playlists • '
      '$smartPlaylistCount smart • $downloadEntries offline entries • '
      '$localFiles local files';
}

class ParsedBackup {
  final int version;
  final int createdAtMs;
  final Map<String, dynamic> library;
  final List<dynamic> downloads;
  final Map<String, dynamic>? localLibrary;
  final Map<String, Map<String, dynamic>> extensionSettings;

  const ParsedBackup({
    required this.version,
    required this.createdAtMs,
    required this.library,
    this.downloads = const [],
    this.localLibrary,
    this.extensionSettings = const {},
  });
}

class RestoreResult {
  final bool libraryRestored;
  final int downloadEntries;
  final int localFiles;
  final List<String> extensionSettings;
  final List<String> warnings;

  const RestoreResult({
    this.libraryRestored = false,
    this.downloadEntries = 0,
    this.localFiles = 0,
    this.extensionSettings = const [],
    this.warnings = const [],
  });

  String get summary {
    final parts = <String>[
      if (libraryRestored) 'library restored',
      if (downloadEntries > 0) '$downloadEntries offline entries',
      if (localFiles > 0) '$localFiles local files',
      if (extensionSettings.isNotEmpty)
        '${extensionSettings.length} extension settings',
    ];
    return parts.isEmpty ? 'Nothing restored' : parts.join(' • ');
  }
}

/// Creates and restores ns3 JSON backups in `<files>/backups/`.
///
/// Backups include library data (liked songs, recents, playlists, smart
/// playlists, stats, preferences), offline download metadata, the local scan
/// index and non-secret extension settings. Audio files, covers and extension
/// secrets are intentionally not included.
class BackupService {
  BackupService({
    Future<String> Function()? baseDirectory,
    LibraryStore? store,
    LocalLibraryService? localLibrary,
    DownloadsManager? downloadsManager,
    DateTime Function()? clock,
    this.includeDefaultDownloadsManager = true,
  })  : _baseDirectory = baseDirectory ?? filesDir,
        _store = store,
        _localLibrary = localLibrary,
        _downloadsManager = downloadsManager,
        _clock = clock ?? DateTime.now;

  static final BackupService instance = BackupService();

  static const String formatName = 'ns3-backup';
  static const int formatVersion = 1;

  final Future<String> Function() _baseDirectory;
  final LibraryStore? _store;
  final LocalLibraryService? _localLibrary;
  final DownloadsManager? _downloadsManager;
  final DateTime Function() _clock;
  final bool includeDefaultDownloadsManager;

  LibraryStore get _library => _store ?? LibraryStore.instance;
  LocalLibraryService get _local =>
      _localLibrary ?? LocalLibraryService.instance;
  DownloadsManager? get _downloads =>
      _downloadsManager ??
      (includeDefaultDownloadsManager ? DownloadsManager.instance : null);

  Future<Directory> _backupDir() async {
    final base = await _baseDirectory();
    final dir = Directory('$base${Platform.pathSeparator}backups');
    await dir.create(recursive: true);
    return dir;
  }

  Future<BackupSummary> createBackup({
    bool includeDownloads = true,
    bool includeLocalLibrary = true,
    bool includeExtensionSettings = true,
    bool saveToFile = true,
  }) async {
    final base = await _baseDirectory();
    final now = _clock();
    final nowMs = now.millisecondsSinceEpoch;
    final library = _library.exportData();

    var downloads = <dynamic>[];
    if (includeDownloads) {
      try {
        final file = File('$base${Platform.pathSeparator}downloads.json');
        if (await file.exists()) {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map && decoded['entries'] is List) {
            downloads = List<dynamic>.from(decoded['entries'] as List);
          }
        }
      } catch (_) {
        downloads = <dynamic>[];
      }
    }

    Map<String, dynamic>? localLibrary;
    if (includeLocalLibrary) {
      await _local.init();
      localLibrary = _local.exportData();
    }

    final extensionSettings = <String, Map<String, dynamic>>{};
    if (includeExtensionSettings) {
      final root = Directory('$base${Platform.pathSeparator}extension-data');
      if (await root.exists()) {
        await for (final entity in root.list()) {
          if (entity is! Directory) continue;
          final name = entity.uri.pathSegments
              .where((segment) => segment.isNotEmpty)
              .last;
          if (!_isSafeExtensionName(name)) continue;
          final settingsFile =
              File('${entity.path}${Platform.pathSeparator}settings.json');
          if (!await settingsFile.exists()) continue;
          try {
            final decoded = jsonDecode(await settingsFile.readAsString());
            if (decoded is Map) {
              extensionSettings[name] = Map<String, dynamic>.from(decoded);
            }
          } catch (_) {}
        }
      }
    }

    final payload = <String, dynamic>{
      'format': formatName,
      'version': formatVersion,
      'createdAtMs': nowMs,
      'appVersion': '1.0.0',
      'library': library,
      'downloads': downloads,
      if (localLibrary != null) 'localLibrary': localLibrary,
      if (extensionSettings.isNotEmpty) 'extensionSettings': extensionSettings,
    };
    final content = const JsonEncoder.withIndent('  ').convert(payload);
    var path = '';
    var bytes = utf8.encode(content).length;
    if (saveToFile) {
      final dir = await _backupDir();
      final stamp = _timestamp(now);
      final file = File(
        '${dir.path}${Platform.pathSeparator}ns3-backup-$stamp.json',
      );
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(file.path);
      path = file.path;
      bytes = await file.length();
    } else {
      path = 'memory://ns3-backup-${_timestamp(now)}.json';
    }

    final liked = library['liked'];
    final playlists = library['playlists'];
    final smart = library['smartPlaylists'];
    final localFiles = localLibrary?['files'];
    return BackupSummary(
      path: path,
      fileName: path.split(Platform.pathSeparator).last,
      bytes: bytes,
      createdAtMs: nowMs,
      trackCount: liked is List ? liked.length : 0,
      playlistCount: playlists is List ? playlists.length : 0,
      smartPlaylistCount: smart is List ? smart.length : 0,
      downloadEntries: downloads.length,
      localFiles: localFiles is List ? localFiles.length : 0,
      extensionSettings: extensionSettings.keys.toList()..sort(),
    );
  }

  Future<List<BackupFileInfo>> listBackups() async {
    final dir = await _backupDir();
    final files = <BackupFileInfo>[];
    await for (final entity in dir.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      final stat = await entity.stat();
      files.add(
        BackupFileInfo(
          file: entity,
          name: entity.uri.pathSegments.last,
          bytes: stat.size,
          modifiedAtMs: stat.modified.millisecondsSinceEpoch,
        ),
      );
    }
    files.sort((a, b) => b.modifiedAtMs.compareTo(a.modifiedAtMs));
    return files;
  }

  Future<String> captureBackupText({
    bool includeDownloads = true,
    bool includeLocalLibrary = true,
    bool includeExtensionSettings = true,
  }) async {
    final summary = await createBackup(
      includeDownloads: includeDownloads,
      includeLocalLibrary: includeLocalLibrary,
      includeExtensionSettings: includeExtensionSettings,
      saveToFile: true,
    );
    return File(summary.path).readAsString();
  }

  ParsedBackup parseBackup(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Backup file is empty');
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (error) {
      throw FormatException('Invalid backup JSON: $error');
    }
    if (decoded is! Map) {
      throw const FormatException('Backup must be a JSON object');
    }
    final root = Map<String, dynamic>.from(decoded);
    if (root['format'] != formatName) {
      throw const FormatException('Not an ns3 backup file');
    }
    final version = (root['version'] as num?)?.toInt() ?? 0;
    if (version <= 0 || version > formatVersion) {
      throw FormatException('Unsupported backup version: $version');
    }
    final libraryRaw = root['library'];
    if (libraryRaw is! Map) {
      throw const FormatException('Backup is missing library data');
    }
    final library = Map<String, dynamic>.from(libraryRaw);
    final downloadsRaw = root['downloads'];
    final downloads =
        downloadsRaw is List ? List<dynamic>.from(downloadsRaw) : <dynamic>[];
    final localRaw = root['localLibrary'];
    final localLibrary =
        localRaw is Map ? Map<String, dynamic>.from(localRaw) : null;
    final extRaw = root['extensionSettings'];
    final extensionSettings = <String, Map<String, dynamic>>{};
    if (extRaw is Map) {
      for (final entry in extRaw.entries) {
        final name = '${entry.key}';
        if (!_isSafeExtensionName(name) || entry.value is! Map) continue;
        extensionSettings[name] = Map<String, dynamic>.from(entry.value as Map);
      }
    }
    return ParsedBackup(
      version: version,
      createdAtMs: (root['createdAtMs'] as num?)?.toInt() ?? 0,
      library: library,
      downloads: downloads,
      localLibrary: localLibrary,
      extensionSettings: extensionSettings,
    );
  }

  Future<RestoreResult> restoreBackup(
    String text, {
    bool merge = false,
    bool restoreDownloads = true,
    bool restoreLocalLibrary = true,
    bool restoreExtensionSettings = true,
  }) async {
    final parsed = parseBackup(text);
    final warnings = <String>[];
    await _library.restoreData(parsed.library, merge: merge);

    var downloadEntries = 0;
    final manager = _downloads;
    if (restoreDownloads && (parsed.downloads.isNotEmpty || !merge)) {
      if (manager != null) {
        try {
          downloadEntries = await manager.restoreBackupEntries(
            parsed.downloads,
            merge: merge,
          );
        } catch (error) {
          warnings.add('Offline metadata restore failed: $error');
        }
      } else {
        final base = await _baseDirectory();
        final file = File('$base${Platform.pathSeparator}downloads.json');
        final existing = <String, Map<String, dynamic>>{};
        if (merge && await file.exists()) {
          try {
            final decoded = jsonDecode(await file.readAsString());
            if (decoded is Map && decoded['entries'] is List) {
              for (final raw in decoded['entries'] as List) {
                if (raw is! Map) continue;
                final map = Map<String, dynamic>.from(raw);
                final track = map['track'];
                final id = track is Map ? '${track['id'] ?? ''}' : '';
                if (id.isNotEmpty) {
                  existing[DownloadsManager.keyFor(
                    id,
                    source: track is Map ? '${track['source'] ?? ''}' : '',
                  )] = map;
                }
              }
            }
          } catch (_) {}
        }
        final merged = merge ? <String, Map<String, dynamic>>{} : null;
        if (merged != null) merged.addAll(existing);
        for (final raw in parsed.downloads) {
          if (raw is! Map) continue;
          final map = Map<String, dynamic>.from(raw);
          final track = map['track'];
          final id = track is Map ? '${track['id'] ?? ''}' : '';
          if (id.isEmpty) continue;
          final key = DownloadsManager.keyFor(
            id,
            source: track is Map ? '${track['source'] ?? ''}' : '',
          );
          if (merged != null) {
            merged.putIfAbsent(key, () => map);
          } else {
            existing[key] = map;
          }
          downloadEntries++;
        }
        final entries = (merged ?? existing).values.toList();
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(
          jsonEncode({'version': 1, 'entries': entries}),
          flush: true,
        );
        await tmp.rename(file.path);
        downloadEntries = entries.length;
      }
    }

    var localFiles = 0;
    if (restoreLocalLibrary && parsed.localLibrary != null) {
      await _local.importData(parsed.localLibrary!, merge: merge);
      final rawFiles = parsed.localLibrary!['files'];
      localFiles = rawFiles is List ? rawFiles.length : 0;
    }

    final restoredExtensions = <String>[];
    if (restoreExtensionSettings && parsed.extensionSettings.isNotEmpty) {
      final base = await _baseDirectory();
      for (final entry in parsed.extensionSettings.entries) {
        final dir = Directory(
          '$base${Platform.pathSeparator}extension-data'
          '${Platform.pathSeparator}${entry.key}',
        );
        await dir.create(recursive: true);
        final file = File('${dir.path}${Platform.pathSeparator}settings.json');
        Map<String, dynamic> merged = Map<String, dynamic>.from(entry.value);
        if (merge && await file.exists()) {
          try {
            final existing = jsonDecode(await file.readAsString());
            if (existing is Map) {
              merged = {
                ...Map<String, dynamic>.from(existing),
                ...merged,
              };
            }
          } catch (_) {}
        }
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(merged), flush: true);
        await tmp.rename(file.path);
        restoredExtensions.add(entry.key);
      }
    }

    return RestoreResult(
      libraryRestored: true,
      downloadEntries: downloadEntries,
      localFiles: localFiles,
      extensionSettings: restoredExtensions,
      warnings: warnings,
    );
  }

  Future<String> readBackupFile(File file) => file.readAsString();

  static bool _isSafeExtensionName(String name) =>
      name.isNotEmpty &&
      name != '.' &&
      !name.contains('/') &&
      !name.contains('\\') &&
      !name.contains('..');

  static String _timestamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}${two(time.month)}${two(time.day)}-'
        '${two(time.hour)}${two(time.minute)}${two(time.second)}';
  }
}
