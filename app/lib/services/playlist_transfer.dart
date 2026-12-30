import 'dart:convert';
import 'dart:io';

import '../models.dart';
import '../paths.dart';

class PlaylistImportResult {
  final String name;
  final List<Track> tracks;
  final int resolvedTracks;
  final int unresolvedTracks;
  final List<String> warnings;
  final String format;

  const PlaylistImportResult({
    required this.name,
    this.tracks = const [],
    this.resolvedTracks = 0,
    this.unresolvedTracks = 0,
    this.warnings = const [],
    this.format = '',
  });

  String get summary {
    final parts = <String>[
      '${tracks.length} ${tracks.length == 1 ? 'track' : 'tracks'}',
    ];
    if (resolvedTracks > 0) parts.add('$resolvedTracks matched in library');
    if (unresolvedTracks > 0) parts.add('$unresolvedTracks new/unresolved');
    return parts.join(' • ');
  }
}

class PlaylistExportResult {
  final String name;
  final String format;
  final String content;
  final String? savedPath;

  const PlaylistExportResult({
    required this.name,
    required this.format,
    required this.content,
    this.savedPath,
  });
}

/// Imports/exports user playlists as NS3 JSON envelopes or M3U/M3U8.
///
/// M3U export includes a base64url `#NS3TRACK:` comment line after each
/// `#EXTINF` so a round-trip through ns3 restores full rich metadata while
/// other players still see standard `#EXTINF` + file path/stream entries.
class PlaylistTransferService {
  PlaylistTransferService({
    Future<String> Function()? baseDirectory,
    DateTime Function()? clock,
  })  : _baseDirectory = baseDirectory ?? filesDir,
        _clock = clock ?? DateTime.now;

  final Future<String> Function() _baseDirectory;
  final DateTime Function() _clock;

  static const String _m3uHeader = '#EXTM3U';
  static const String _trackMetaPrefix = '#NS3TRACK:';

  String encodeJson(UserPlaylist playlist) {
    final payload = {
      'format': 'ns3-playlist',
      'version': 1,
      'exportedAtMs': _clock().millisecondsSinceEpoch,
      'playlist': {
        'name': playlist.name,
        'tracks': playlist.tracks.map((track) => track.toJson()).toList(),
      },
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  String encodeM3u(UserPlaylist playlist) {
    final buffer = StringBuffer()
      ..writeln(_m3uHeader)
      ..writeln('#PLAYLIST:${_cleanLine(playlist.name)}');
    for (final track in playlist.tracks) {
      final seconds =
          track.durationMs > 0 ? (track.durationMs / 1000).round() : -1;
      final label = [
        if (track.artists.trim().isNotEmpty) track.artists.trim(),
        if (track.name.trim().isNotEmpty) track.name.trim(),
      ].join(' - ');
      buffer.writeln('#EXTINF:$seconds,${_cleanLine(label)}');
      final meta = base64Url.encode(utf8.encode(jsonEncode(track.toJson())));
      buffer.writeln('$_trackMetaPrefix$meta');
      buffer.writeln(_m3uLocation(track));
    }
    return buffer.toString();
  }

  String _m3uLocation(Track track) {
    final path = track.filePath.trim();
    if (path.isNotEmpty) return path.replaceAll(RegExp(r'[\r\n]+'), '');
    if (track.id.startsWith('local:')) {
      final raw = track.id.substring('local:'.length);
      if (raw.startsWith('file://') || raw.startsWith('/')) {
        return raw.replaceAll(RegExp(r'[\r\n]+'), '');
      }
    }
    final source = Uri.encodeComponent(track.source);
    final id = Uri.encodeComponent(track.id);
    return 'ns3://$source/$id';
  }

  String _cleanLine(String value) =>
      value.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();

  /// Parse NS3 JSON, a raw playlist JSON object, or M3U/M3U8 text. Existing
  /// library/local tracks are matched by id, file path or title/artist so
  /// imported entries keep their original playable ids when possible.
  PlaylistImportResult parseImport(
    String rawText, {
    String? suggestedName,
    Iterable<Track> knownTracks = const [],
  }) {
    final text = rawText.trim();
    if (text.isEmpty) {
      throw const FormatException('Playlist content is empty');
    }
    final known = knownTracks.where((track) => track.id.isNotEmpty).toList();
    if (text.startsWith('{') || text.startsWith('[')) {
      return _parseJsonImport(text, suggestedName, known);
    }
    return _parseM3uImport(text, suggestedName, known);
  }

  PlaylistImportResult _parseJsonImport(
    String text,
    String? suggestedName,
    List<Track> known,
  ) {
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (error) {
      throw FormatException('Invalid playlist JSON: $error');
    }
    Map<String, dynamic> root;
    if (decoded is Map) {
      root = Map<String, dynamic>.from(decoded);
    } else if (decoded is List) {
      root = {'name': suggestedName ?? 'Imported playlist', 'tracks': decoded};
    } else {
      throw const FormatException('Playlist JSON must be an object or list');
    }
    final playlistRaw = root['playlist'];
    final source =
        playlistRaw is Map ? Map<String, dynamic>.from(playlistRaw) : root;
    final rawTracks = source['tracks'] ?? source['items'];
    if (rawTracks is! List) {
      throw const FormatException('Playlist JSON has no tracks list');
    }
    final warnings = <String>[];
    final tracks = <Track>[];
    var resolved = 0;
    for (final raw in rawTracks) {
      if (raw is! Map) continue;
      final map = Map<String, dynamic>.from(raw);
      final parsed = Track.fromJson(map);
      if (parsed.id.isEmpty && parsed.name.isEmpty) continue;
      final match = _resolveTrack(parsed, known);
      if (match != null) {
        tracks.add(match);
        resolved++;
      } else {
        if (parsed.id.isEmpty) {
          tracks.add(
            parsed.copyWith(
              id: _syntheticId(parsed),
              source: parsed.source.isEmpty ? 'import' : parsed.source,
            ),
          );
        } else {
          tracks.add(parsed);
        }
      }
    }
    final name =
        '${source['name'] ?? root['name'] ?? suggestedName ?? 'Imported playlist'}'
            .trim();
    if (tracks.isEmpty) warnings.add('No tracks found in playlist JSON');
    return PlaylistImportResult(
      name: name.isEmpty ? 'Imported playlist' : name,
      tracks: tracks,
      resolvedTracks: resolved,
      unresolvedTracks: tracks.length - resolved,
      warnings: List.unmodifiable(warnings),
      format: 'json',
    );
  }

  PlaylistImportResult _parseM3uImport(
    String text,
    String? suggestedName,
    List<Track> known,
  ) {
    final lines = const LineSplitter().convert(text);
    var name = suggestedName ?? '';
    String? pendingInfo;
    Track? pendingMeta;
    final tracks = <Track>[];
    final warnings = <String>[];
    var resolved = 0;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTM3U')) continue;
      if (line.toUpperCase().startsWith('#PLAYLIST:')) {
        final value = line.substring('#PLAYLIST:'.length).trim();
        if (value.isNotEmpty &&
            (suggestedName == null || suggestedName.isEmpty)) {
          name = value;
        }
        continue;
      }
      if (line.toUpperCase().startsWith('#EXTINF:')) {
        pendingInfo = line.substring('#EXTINF:'.length);
        continue;
      }
      if (line.startsWith(_trackMetaPrefix)) {
        try {
          final encoded = line.substring(_trackMetaPrefix.length).trim();
          final decoded =
              utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
          final map = jsonDecode(decoded);
          if (map is Map) {
            pendingMeta = Track.fromJson(Map<String, dynamic>.from(map));
          }
        } catch (_) {
          warnings.add('Skipped malformed NS3TRACK metadata line');
        }
        continue;
      }
      if (line.startsWith('#')) continue;

      Track? track;
      if (pendingMeta != null) {
        track = pendingMeta;
        if (track.id.isEmpty && track.name.isEmpty) track = null;
        pendingMeta = null;
      }
      if (track == null && pendingInfo != null) {
        track = _trackFromExtinf(pendingInfo, line);
      }
      track ??= _trackFromLocation(line);
      pendingInfo = null;
      if (track == null || (track.id.isEmpty && track.name.isEmpty)) continue;
      final match = _resolveTrack(track, known);
      if (match != null) {
        tracks.add(match);
        resolved++;
      } else {
        final id = track.id.isEmpty ? _syntheticId(track) : track.id;
        tracks.add(
          track.copyWith(
            id: id,
            source: track.source.isEmpty ? 'import' : track.source,
          ),
        );
      }
    }
    if (lines.isEmpty) warnings.add('M3U playlist is empty');
    if (name.trim().isEmpty) {
      name = suggestedName ?? 'Imported playlist';
    }
    return PlaylistImportResult(
      name: name.trim(),
      tracks: tracks,
      resolvedTracks: resolved,
      unresolvedTracks: tracks.length - resolved,
      warnings: List.unmodifiable(warnings),
      format: 'm3u',
    );
  }

  Track? _trackFromExtinf(String info, String location) {
    final comma = info.indexOf(',');
    final durationPart = comma >= 0 ? info.substring(0, comma) : info;
    final titlePart = comma >= 0 ? info.substring(comma + 1).trim() : '';
    final seconds = int.tryParse(durationPart.trim()) ?? -1;
    var artists = '';
    var title = titlePart;
    final dash = titlePart.indexOf(' - ');
    if (dash >= 0) {
      artists = titlePart.substring(0, dash).trim();
      title = titlePart.substring(dash + 3).trim();
    }
    if (title.isEmpty && artists.isEmpty) return _trackFromLocation(location);
    final path = _pathFromLocation(location);
    return Track(
      id: '',
      name: title.isEmpty ? _baseName(path) : title,
      artists: artists,
      durationMs: seconds > 0 ? seconds * 1000 : 0,
      filePath: path,
      source: 'import',
    );
  }

  Track? _trackFromLocation(String location) {
    final path = _pathFromLocation(location);
    if (location.startsWith('ns3://')) {
      final uri = Uri.tryParse(location);
      if (uri == null) return null;
      final segments =
          uri.pathSegments.where((segment) => segment.isNotEmpty).toList();
      final id = segments.join('/');
      if (id.isEmpty) return null;
      return Track(
        id: id,
        name: '',
        source: Uri.decodeComponent(uri.host),
      );
    }
    final name = _baseName(path);
    return Track(
      id: '',
      name: name.isEmpty ? 'Untitled import' : name,
      filePath: path,
      source: 'import',
    );
  }

  String _pathFromLocation(String location) {
    final trimmed = location.trim();
    if (trimmed.startsWith('ns3://')) return '';
    if (trimmed.startsWith('file://')) {
      try {
        return Uri.parse(trimmed).toFilePath();
      } catch (_) {
        return trimmed;
      }
    }
    return trimmed;
  }

  String _baseName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final name = normalized.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  Track? _resolveTrack(Track candidate, List<Track> known) {
    if (candidate.id.isNotEmpty) {
      for (final track in known) {
        if (track.id == candidate.id &&
            (candidate.source.isEmpty || track.source == candidate.source)) {
          return track;
        }
      }
    }
    final candidatePath = candidate.filePath.trim();
    if (candidatePath.isNotEmpty) {
      for (final track in known) {
        if (track.filePath.trim() == candidatePath) return track;
      }
    }
    final title = candidate.name.trim().toLowerCase();
    final artist = candidate.artists.trim().toLowerCase();
    if (title.isEmpty) return null;
    for (final track in known) {
      if (track.name.trim().toLowerCase() != title) continue;
      if (artist.isNotEmpty &&
          track.artists.trim().toLowerCase().isNotEmpty &&
          track.artists.trim().toLowerCase() != artist) {
        continue;
      }
      if (candidate.durationMs > 0 &&
          track.durationMs > 0 &&
          (candidate.durationMs - track.durationMs).abs() > 5000) {
        continue;
      }
      return track;
    }
    return null;
  }

  String _syntheticId(Track track) {
    final seed = [
      track.name,
      track.artists,
      track.filePath,
      track.source,
      track.durationMs.toString(),
    ].join('|');
    var hash = 0x811c9dc5;
    for (final unit in seed.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return 'import:${hash.toRadixString(16).padLeft(8, '0')}';
  }

  /// Write JSON and/or M3U playlists into `<files>/exports/playlists/`.
  Future<List<PlaylistExportResult>> writeExports(
    UserPlaylist playlist, {
    bool json = true,
    bool m3u = true,
  }) async {
    final baseDir = await _baseDirectory();
    final directoryPath = '$baseDir${Platform.pathSeparator}exports'
        '${Platform.pathSeparator}playlists';
    await Directory(directoryPath).create(recursive: true);
    final rawName =
        playlist.name.trim().isEmpty ? 'playlist' : playlist.name.trim();
    var hash = 0x811c9dc5;
    for (final unit in utf8.encode(rawName)) {
      hash = ((hash ^ unit) * 0x01000193) & 0xFFFFFFFF;
    }
    final cleaned = rawName
        .replaceAll(RegExp(r'[^A-Za-z0-9._ -]+'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceFirst(RegExp(r'^\.+'), '');
    final baseName = cleaned.isEmpty ? 'playlist' : cleaned;
    final prefix =
        baseName.length > 48 ? baseName.substring(0, 48) : baseName;
    final safeName = '${prefix}_${hash.toRadixString(16).padLeft(8, '0')}';
    final results = <PlaylistExportResult>[];
    if (json) {
      final content = encodeJson(playlist);
      final file =
          File('$directoryPath${Platform.pathSeparator}$safeName.json');
      await _atomicWrite(file, content);
      final savedPath = file.path;
      results.add(
        PlaylistExportResult(
          name: playlist.name,
          format: 'json',
          content: content,
          savedPath: savedPath,
        ),
      );
    }
    if (m3u) {
      final content = encodeM3u(playlist);
      final file =
          File('$directoryPath${Platform.pathSeparator}$safeName.m3u8');
      await _atomicWrite(file, content);
      final savedPath = file.path;
      results.add(
        PlaylistExportResult(
          name: playlist.name,
          format: 'm3u8',
          content: content,
          savedPath: savedPath,
        ),
      );
    }
    return results;
  }

  Future<void> _atomicWrite(File file, String content) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(file.path);
  }

  /// List previously exported playlist files (newest first).
  Future<List<File>> listExportFiles() async {
    final baseDir = await _baseDirectory();
    final dir = Directory(
      '$baseDir${Platform.pathSeparator}exports${Platform.pathSeparator}playlists',
    );
    if (!await dir.exists()) return const [];
    final entries = <({File file, DateTime modified})>[];
    await for (final entity in dir.list()) {
      if (entity is File &&
          (entity.path.endsWith('.json') || entity.path.endsWith('.m3u8'))) {
        try {
          final stat = await entity.stat();
          entries.add((file: entity, modified: stat.modified));
        } catch (_) {}
      }
    }
    entries.sort((a, b) => b.modified.compareTo(a.modified));
    return entries.map((e) => e.file).toList();
  }
}
