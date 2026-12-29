import 'dart:math' as math;

import '../models.dart';

class TrackStatEntry {
  final Track track;
  final TrackPlayStat stat;

  const TrackStatEntry({required this.track, required this.stat});
}

class ArtistStatEntry {
  final String artist;
  final int playCount;
  final int completedCount;
  final int skipCount;
  final int trackCount;
  final int listeningMs;

  const ArtistStatEntry({
    required this.artist,
    this.playCount = 0,
    this.completedCount = 0,
    this.skipCount = 0,
    this.trackCount = 0,
    this.listeningMs = 0,
  });
}

class GenreStatEntry {
  final String genre;
  final int trackCount;

  const GenreStatEntry({required this.genre, required this.trackCount});
}

/// Listening stats and library totals computed from local play history.
class LibraryStats {
  final int libraryTrackCount;
  final int likedCount;
  final int playlistCount;
  final int smartPlaylistCount;
  final int localCount;
  final int downloadedCount;
  final int totalPlays;
  final int completedPlays;
  final int skipCount;
  final int uniquePlayed;
  final int listeningMs;
  final List<TrackStatEntry> topTracks;
  final List<ArtistStatEntry> topArtists;
  final List<GenreStatEntry> genres;
  final List<Track> recent;

  const LibraryStats({
    this.libraryTrackCount = 0,
    this.likedCount = 0,
    this.playlistCount = 0,
    this.smartPlaylistCount = 0,
    this.localCount = 0,
    this.downloadedCount = 0,
    this.totalPlays = 0,
    this.completedPlays = 0,
    this.skipCount = 0,
    this.uniquePlayed = 0,
    this.listeningMs = 0,
    this.topTracks = const [],
    this.topArtists = const [],
    this.genres = const [],
    this.recent = const [],
  });

  double get completionRate => totalPlays <= 0
      ? 0
      : (completedPlays / totalPlays).clamp(0.0, 1.0).toDouble();

  String get listeningLabel {
    if (listeningMs <= 0) return '0 min';
    final minutes = listeningMs / 60000.0;
    if (minutes < 60) return '${math.max(1, minutes.round())} min';
    final hours = minutes / 60.0;
    if (hours < 24) return '${hours.toStringAsFixed(hours < 10 ? 1 : 0)} h';
    final days = hours / 24.0;
    return '${days.toStringAsFixed(1)} days';
  }

  static LibraryStats compute({
    required List<Track> libraryTracks,
    required List<Track> liked,
    required List<Track> recent,
    required Map<String, TrackPlayStat> playStats,
    List<Track> downloaded = const [],
    List<Track> local = const [],
    int playlistCount = 0,
    int smartPlaylistCount = 0,
  }) {
    final byId = <String, Track>{};
    for (final track in [
      ...libraryTracks,
      ...liked,
      ...recent,
      ...downloaded,
      ...local,
    ]) {
      if (track.id.isEmpty) continue;
      byId.putIfAbsent(track.id, () => track);
    }

    var totalPlays = 0;
    var completedPlays = 0;
    var skipCount = 0;
    var uniquePlayed = 0;
    var listeningMs = 0;
    final playedTracks = <TrackStatEntry>[];
    final artistMap = <String, _MutableArtistStat>{};
    final genreCounts = <String, int>{};

    for (final track in byId.values) {
      final genre = track.genre.trim();
      if (genre.isNotEmpty) {
        final key = genre.toLowerCase();
        genreCounts[key] = (genreCounts[key] ?? 0) + 1;
      }
    }

    for (final entry in playStats.entries) {
      final stat = entry.value;
      totalPlays += stat.playCount;
      completedPlays += stat.completedCount;
      skipCount += stat.skipCount;
      if (stat.playCount > 0 || stat.completedCount > 0 || stat.skipCount > 0) {
        uniquePlayed++;
      }
      final track = byId[entry.key];
      if (track != null && stat.completedCount > 0 && track.durationMs > 0) {
        listeningMs += stat.completedCount * track.durationMs;
      }
      if (track == null || stat.playCount <= 0) continue;
      playedTracks.add(TrackStatEntry(track: track, stat: stat));
      final artists = _splitArtists(track.artists);
      final names = artists.isEmpty ? const ['Unknown artist'] : artists;
      for (final artist in names) {
        final key = artist.toLowerCase();
        final bucket = artistMap.putIfAbsent(
          key,
          () => _MutableArtistStat(artist),
        );
        bucket.playCount += stat.playCount;
        bucket.completedCount += stat.completedCount;
        bucket.skipCount += stat.skipCount;
        bucket.trackCount += 1;
        if (stat.completedCount > 0 && track.durationMs > 0) {
          bucket.listeningMs += stat.completedCount * track.durationMs;
        }
      }
    }

    playedTracks.sort((a, b) {
      final cmp = b.stat.playCount.compareTo(a.stat.playCount);
      if (cmp != 0) return cmp;
      return b.stat.lastPlayedMs.compareTo(a.stat.lastPlayedMs);
    });
    final artistEntries = artistMap.values
        .map(
          (entry) => ArtistStatEntry(
            artist: entry.artist,
            playCount: entry.playCount,
            completedCount: entry.completedCount,
            skipCount: entry.skipCount,
            trackCount: entry.trackCount,
            listeningMs: entry.listeningMs,
          ),
        )
        .toList()
      ..sort((a, b) {
        final cmp = b.playCount.compareTo(a.playCount);
        if (cmp != 0) return cmp;
        return b.completedCount.compareTo(a.completedCount);
      });

    final genreEntries = genreCounts.entries
        .map((entry) =>
            GenreStatEntry(genre: entry.key, trackCount: entry.value))
        .toList()
      ..sort((a, b) => b.trackCount.compareTo(a.trackCount));

    return LibraryStats(
      libraryTrackCount: libraryTracks.length,
      likedCount: liked.length,
      playlistCount: playlistCount,
      smartPlaylistCount: smartPlaylistCount,
      localCount: local.length,
      downloadedCount: downloaded.length,
      totalPlays: totalPlays,
      completedPlays: completedPlays,
      skipCount: skipCount,
      uniquePlayed: uniquePlayed,
      listeningMs: listeningMs,
      topTracks: playedTracks.take(10).toList(growable: false),
      topArtists: artistEntries.take(8).toList(growable: false),
      genres: genreEntries.take(6).toList(growable: false),
      recent: recent.take(10).toList(growable: false),
    );
  }
}

class _MutableArtistStat {
  final String artist;
  int playCount = 0;
  int completedCount = 0;
  int skipCount = 0;
  int trackCount = 0;
  int listeningMs = 0;

  _MutableArtistStat(this.artist);
}

List<String> _splitArtists(String artists) {
  final trimmed = artists.trim();
  if (trimmed.isEmpty) return const [];
  final parts = trimmed.split(
    RegExp(r'\s*(?:,|&|\b(?:feat|ft|featuring)\b\.?)\s*', caseSensitive: false),
  );
  return [
    for (final part in parts)
      if (part.trim().length >= 2) part.trim(),
  ];
}
