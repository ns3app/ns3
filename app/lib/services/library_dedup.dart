import '../models.dart';

enum DuplicateMatchReason { isrc, metadata }

/// A set of tracks that represent the same recording.
class DuplicateGroup {
  final List<Track> tracks;
  final DuplicateMatchReason reason;

  const DuplicateGroup({required this.tracks, required this.reason});

  String get isrc {
    for (final track in tracks) {
      if (normalizeIsrc(track.isrc).isNotEmpty) return track.isrc.trim();
    }
    return '';
  }

  String get reasonLabel => reason == DuplicateMatchReason.isrc
      ? 'Matching ISRC'
      : 'Matching metadata';
}

String normalizeIsrc(String value) =>
    value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

final RegExp _dedupAlphaNumRe = RegExp(r'[\p{L}\p{N}]', unicode: true);

String normalizeDedupText(String value) {
  final buffer = StringBuffer();
  var lastSpace = true;
  for (final rune in value.toLowerCase().trim().runes) {
    final char = String.fromCharCode(rune);
    final isAlphaNum = _dedupAlphaNumRe.hasMatch(char);
    if (isAlphaNum) {
      buffer.write(char);
      lastSpace = false;
    } else if (!lastSpace) {
      buffer.write(' ');
      lastSpace = true;
    }
  }
  return buffer.toString().trim();
}

String _primaryArtist(String artists) {
  final parts = artists
      .split(RegExp(r'\s*(?:,|&|\b(?:feat|ft|featuring)\b\.?)\s*',
          caseSensitive: false))
      .map(normalizeDedupText)
      .where((part) => part.isNotEmpty)
      .toList();
  return parts.isEmpty ? '' : parts.first;
}

bool _metadataMatch(Track a, Track b) {
  final titleA = normalizeDedupText(a.name);
  final titleB = normalizeDedupText(b.name);
  if (titleA.isEmpty || titleA != titleB) return false;
  final artistA = _primaryArtist(a.artists);
  final artistB = _primaryArtist(b.artists);
  if (artistA.isEmpty || artistA != artistB) return false;
  if (a.durationMs > 0 && b.durationMs > 0) {
    return (a.durationMs - b.durationMs).abs() <= 5000;
  }
  final albumA = normalizeDedupText(a.albumName);
  final albumB = normalizeDedupText(b.albumName);
  return albumA.isNotEmpty && albumA == albumB;
}

/// Finds duplicate recordings in [tracks] by exact ISRC first, then by
/// normalized title + primary artist + duration (within 5 seconds).
class LibraryDedupService {
  const LibraryDedupService();

  List<DuplicateGroup> findDuplicates(Iterable<Track> tracks) {
    // Collapse exact copies of the same library item first.
    final unique = <Track>[];
    final seenIds = <String>{};
    for (final track in tracks) {
      if (track.id.isEmpty) continue;
      final key = '${track.source}|${track.id}';
      if (seenIds.add(key)) unique.add(track);
    }
    if (unique.length < 2) return const [];

    final parent = List<int>.generate(unique.length, (index) => index);
    int find(int index) {
      var current = index;
      while (parent[current] != current) {
        parent[current] = parent[parent[current]];
        current = parent[current];
      }
      return current;
    }

    void union(int a, int b) {
      final rootA = find(a);
      final rootB = find(b);
      if (rootA != rootB) parent[rootB] = rootA;
    }

    final byIsrc = <String, int>{};
    for (var i = 0; i < unique.length; i++) {
      final isrc = normalizeIsrc(unique[i].isrc);
      if (isrc.isEmpty) continue;
      final existing = byIsrc[isrc];
      if (existing != null) {
        union(existing, i);
      } else {
        byIsrc[isrc] = i;
      }
    }

    final byFingerprint = <String, List<int>>{};
    for (var i = 0; i < unique.length; i++) {
      final title = normalizeDedupText(unique[i].name);
      final artist = _primaryArtist(unique[i].artists);
      if (title.isEmpty || artist.isEmpty) continue;
      final fingerprint = '$title|$artist';
      final candidates = byFingerprint.putIfAbsent(fingerprint, () => []);
      for (final candidate in candidates) {
        if (_metadataMatch(unique[i], unique[candidate])) {
          union(candidate, i);
        }
      }
      candidates.add(i);
    }

    final groups = <int, List<int>>{};
    for (var i = 0; i < unique.length; i++) {
      groups.putIfAbsent(find(i), () => []).add(i);
    }
    final duplicateGroups = <DuplicateGroup>[];
    for (final indices in groups.values) {
      if (indices.length < 2) continue;
      final members = indices.map((index) => unique[index]).toList();
      final isrcs = members
          .map((track) => normalizeIsrc(track.isrc))
          .where((value) => value.isNotEmpty)
          .toSet();
      final reason = isrcs.length == 1 &&
              members.every((track) => normalizeIsrc(track.isrc) == isrcs.first)
          ? DuplicateMatchReason.isrc
          : DuplicateMatchReason.metadata;
      duplicateGroups.add(
        DuplicateGroup(tracks: members, reason: reason),
      );
    }
    return duplicateGroups;
  }

  /// Standard key used by the UI to suggest the copy worth keeping.
  static int recommendedKeepIndex(DuplicateGroup group) {
    var best = 0;
    var bestScore = -1;
    for (var i = 0; i < group.tracks.length; i++) {
      final track = group.tracks[i];
      var score = 0;
      if (normalizeIsrc(track.isrc).isNotEmpty) score += 8;
      if (track.images.trim().isNotEmpty) score += 4;
      if (track.filePath.trim().isNotEmpty) score += 2;
      if (track.albumName.trim().isNotEmpty) score += 2;
      if (track.durationMs > 0) score += 1;
      if (track.hasRichMetadata) score += 2;
      if (score > bestScore) {
        bestScore = score;
        best = i;
      }
    }
    return best;
  }
}
