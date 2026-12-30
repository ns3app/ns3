import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../models.dart';
import '../paths.dart';
import 'app_log.dart';
import 'lyrics_service.dart';

/// Curated Material 3 Expressive accent palette options.
class Ns3Accent {
  final String name;
  final Color color;
  const Ns3Accent(this.name, this.color);
}

const List<Ns3Accent> ns3Accents = [
  Ns3Accent('Lime', Color(0xFFD7F36B)),
  Ns3Accent('Indigo', Color(0xFF8C9EFF)),
  Ns3Accent('Teal', Color(0xFF4DD0E1)),
  Ns3Accent('Coral', Color(0xFFFF8A80)),
  Ns3Accent('Amber', Color(0xFFFFD54F)),
  Ns3Accent('Violet', Color(0xFFCE93D8)),
];

/// Supported audio quality IDs matching the bundled extension manifest.
const List<({String id, String label, String description})> ns3AudioQualities =
    [
  (
    id: 'BEST',
    label: 'Best Available',
    description: 'Highest bitrate stream offered by the source',
  ),
  (
    id: 'OPUS_HIGH',
    label: 'Opus High',
    description: 'Efficient Opus audio in a WebM container',
  ),
  (
    id: 'M4A_128',
    label: 'M4A 128 kbps',
    description: 'AAC audio in an MP4 container',
  ),
];

/// Local user library, personalization stats, cached home snapshot & preferences.
class LibraryStore extends ChangeNotifier {
  LibraryStore._();

  static final LibraryStore instance = LibraryStore._();

  static const int _maxRecent = 100;
  static const int _maxSearchHistory = 20;

  /// Test override for the app-private data directory.
  static String? debugBaseDirectory;

  final List<Track> _liked = [];
  final List<Track> _recent = [];
  final List<UserPlaylist> _playlists = [];
  final List<SmartPlaylist> _smartPlaylists = [];
  final List<SavedCollection> _savedCollections = [];
  final List<String> _searchHistory = [];
  final Map<String, TrackPlayStat> _playStats = {};
  final Map<String, int> _artistAffinity = {};
  final Set<String> _dislikedIds = {};
  final Set<String> _dislikedArtists = {};
  int _tasteVersion = 0;
  int _tasteResetCount = 0;

  ThemeMode _themeMode = ThemeMode.dark;
  bool _dynamicColor = true;
  bool _amoledBlack = false;
  int _accentIndex = 0;
  String _audioQuality = 'BEST';
  bool _autoplayRecommendations = true;
  bool _restoreSession = true;
  int _cacheLimitMb = 500;
  bool _useMusicBrainz = false;
  String _proxyMode = 'off';
  String _proxyCustomUrl = '';
  String _proxyCountry = '';
  bool _proxyDirectFallback = true;
  List<String> _lyricsProviders =
      List<String>.of(LyricsService.defaultProviderIds);
  bool _lyricsPreferBestFormat = true;
  bool _loaded = false;
  Future<void> _saveTail = Future<void>.value();
  Future<void> _homeSaveTail = Future<void>.value();

  List<Track> get liked => List.unmodifiable(_liked);
  List<Track> get recent => List.unmodifiable(_recent);
  List<UserPlaylist> get playlists => List.unmodifiable(_playlists);
  List<SmartPlaylist> get smartPlaylists => List.unmodifiable(_smartPlaylists);
  Map<String, TrackPlayStat> get playStats => Map.unmodifiable(_playStats);
  List<SavedCollection> get savedCollections =>
      List.unmodifiable(_savedCollections);
  List<String> get searchHistory => List.unmodifiable(_searchHistory);
  Set<String> get dislikedIds => Set.unmodifiable(_dislikedIds);
  int get tasteVersion => _tasteVersion;
  int get tasteResetCount => _tasteResetCount;

  ThemeMode get themeMode => _themeMode;
  bool get dynamicColor => _dynamicColor;
  bool get amoledBlack => _amoledBlack;
  int get accentIndex => _accentIndex.clamp(0, ns3Accents.length - 1);
  Color get seedColor => ns3Accents[accentIndex].color;
  String get audioQuality => _audioQuality;
  bool get autoplayRecommendations => _autoplayRecommendations;
  bool get restoreSession => _restoreSession;
  int get cacheLimitMb => _cacheLimitMb;
  bool get useMusicBrainz => _useMusicBrainz;
  String get proxyMode => _proxyMode;
  String get proxyCustomUrl => _proxyCustomUrl;
  String get proxyCountry => _proxyCountry;
  bool get proxyDirectFallback => _proxyDirectFallback;
  List<String> get lyricsProviders => List.unmodifiable(_lyricsProviders);
  bool get lyricsPreferBestFormat => _lyricsPreferBestFormat;
  bool get loaded => _loaded;

  bool isLiked(String id) => _liked.any((track) => track.id == id);

  bool isDisliked(String id) => _dislikedIds.contains(id);

  bool isCollectionSaved(String id) =>
      _savedCollections.any((entry) => entry.id == id);

  TrackPlayStat statOf(String id) => _playStats[id] ?? const TrackPlayStat();

  int playCountOf(String id) => _playStats[id]?.playCount ?? 0;

  List<String> playlistsContaining(String trackId) => [
        for (final pl in _playlists)
          if (pl.tracks.any((t) => t.id == trackId)) pl.name,
      ];

  /// Most frequently played tracks across recent history (personalized Listen Again).
  List<Track> topPlayedTracks({int limit = 12}) {
    final byId = <String, Track>{};
    for (final t in [..._recent, ..._liked]) {
      byId.putIfAbsent(t.id, () => t);
    }
    final list = byId.values.toList()
      ..sort((a, b) {
        final sa = statOf(a.id);
        final sb = statOf(b.id);
        final countCmp = sb.playCount.compareTo(sa.playCount);
        if (countCmp != 0) return countCmp;
        return sb.lastPlayedMs.compareTo(sa.lastPlayedMs);
      });
    return list.take(limit).toList();
  }

  /// Liked songs the user hasn't played recently (YT Music "Forgotten favorites").
  List<Track> forgottenFavorites(
      {int limit = 10, Set<String> exclude = const {}}) {
    final recentIds = _recent.take(12).map((t) => t.id).toSet();
    final out = _liked
        .where((t) => !recentIds.contains(t.id) && !exclude.contains(t.id))
        .toList()
      ..sort(
        (a, b) =>
            statOf(a.id).lastPlayedMs.compareTo(statOf(b.id).lastPlayedMs),
      );
    return out.take(limit).toList();
  }

  /// Top positive-affinity artists sorted by likes, full plays, minus skips.
  List<String> topArtists({int limit = 6}) {
    final entries = _artistAffinity.entries
        .where((e) =>
            e.value > 0 && !_dislikedArtists.contains(e.key.toLowerCase()))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.take(limit).map((e) => e.key).toList();
  }

  /// Artists suppressed by explicit "Not interested" or repeated early skips.
  List<String> suppressedArtists() {
    final out = <String>{..._dislikedArtists};
    for (final entry in _artistAffinity.entries) {
      if (entry.value <= -4) out.add(entry.key.toLowerCase());
    }
    return out.toList();
  }

  /// Split an artist credit string into individual normalized artist names.
  static List<String> splitArtists(String artists) {
    final trimmed = artists.trim();
    if (trimmed.isEmpty) return const [];
    final parts = trimmed.split(
      RegExp(r'\s*(?:,|&|\bfeat\.?\b|\bft\.?\b)\s*', caseSensitive: false),
    );
    return [
      for (final p in parts)
        if (p.trim().isNotEmpty) p.trim(),
    ];
  }

  /// Deduplicated songs from Liked songs and all local playlists (newest first).
  List<Track> get libraryTracks {
    final seen = <String>{};
    final out = <Track>[];
    for (final t in _liked) {
      if (t.id.isEmpty || !seen.add(t.id)) continue;
      out.add(t);
    }
    for (final pl in _playlists) {
      for (var i = pl.tracks.length - 1; i >= 0; i--) {
        final t = pl.tracks[i];
        if (t.id.isEmpty || !seen.add(t.id)) continue;
        out.add(t);
      }
    }
    return out;
  }

  /// Albums grouped from liked/playlist songs (plus saved albums in Library).
  List<({String name, String artists, String coverUrl, List<Track> tracks})>
      get libraryAlbums {
    final map = <String,
        ({String name, String artists, String coverUrl, List<Track> tracks})>{};
    for (final t in libraryTracks) {
      final album = t.albumName.trim();
      if (album.isEmpty) continue;
      final key = album.toLowerCase();
      final existing = map[key];
      if (existing == null) {
        map[key] = (
          name: album,
          artists: t.artists,
          coverUrl: t.images,
          tracks: [t],
        );
      } else {
        existing.tracks.add(t);
        if (existing.coverUrl.isEmpty && t.images.isNotEmpty) {
          map[key] = (
            name: existing.name,
            artists: existing.artists,
            coverUrl: t.images,
            tracks: existing.tracks,
          );
        }
      }
    }
    final list = map.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  /// Artists grouped from liked/playlist songs (sorted A–Z).
  List<({String name, String coverUrl, List<Track> tracks})>
      get libraryArtists {
    final map =
        <String, ({String name, String coverUrl, List<Track> tracks})>{};
    for (final t in libraryTracks) {
      final parts = splitArtists(t.artists);
      final names = parts.isNotEmpty ? parts : const ['Unknown artist'];
      for (final raw in names) {
        final key = raw.toLowerCase();
        final existing = map[key];
        if (existing == null) {
          map[key] = (name: raw, coverUrl: t.images, tracks: [t]);
        } else {
          existing.tracks.add(t);
          if (existing.coverUrl.isEmpty && t.images.isNotEmpty) {
            map[key] = (
              name: existing.name,
              coverUrl: t.images,
              tracks: existing.tracks,
            );
          }
        }
      }
    }
    final list = map.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  /// Most recently added liked/playlist tracks for the Library grid.
  List<Track> recentlyAddedTracks({int limit = 30}) =>
      libraryTracks.take(limit).toList(growable: false);

  /// Build a taste profile for YouTube Music Home personalization (no login).
  Map<String, dynamic> tasteProfile() {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final candidates = <String, Track>{};
    for (final t in [..._liked, ..._recent]) {
      if (t.id.isEmpty ||
          t.id.startsWith('local:') ||
          _dislikedIds.contains(t.id)) {
        continue;
      }
      candidates.putIfAbsent(t.id, () => t);
    }

    int scoreTrack(Track t) {
      final stat = statOf(t.id);
      var score = 0;
      if (isLiked(t.id)) score += 8;
      score += stat.completedCount * 4;
      score += stat.playCount.clamp(0, 8);
      score -= stat.skipCount * 3;
      if (stat.lastPlayedMs > 0) {
        final ageHours = (nowMs - stat.lastPlayedMs) / 3600000.0;
        if (ageHours < 24) {
          score += 5;
        } else if (ageHours < 24 * 7) {
          score += 3;
        } else if (ageHours < 24 * 30) {
          score += 1;
        }
      }
      return score;
    }

    final ranked = candidates.values.toList()
      ..sort((a, b) => scoreTrack(b).compareTo(scoreTrack(a)));

    // Keep artist diversity in seeds (max 2 tracks per primary artist).
    final seedIds = <String>[];
    final artistCounts = <String, int>{};
    for (final t in ranked) {
      if (scoreTrack(t) <= 0) continue;
      final artists = splitArtists(t.artists);
      final primary = artists.isNotEmpty ? artists.first.toLowerCase() : '';
      if (primary.isNotEmpty && (artistCounts[primary] ?? 0) >= 2) continue;
      if (primary.isNotEmpty) {
        artistCounts[primary] = (artistCounts[primary] ?? 0) + 1;
      }
      seedIds.add(t.id);
      if (seedIds.length >= 10) break;
    }

    return {
      'seedIds': seedIds,
      'topArtists': topArtists(limit: 8),
      'dislikedIds': _dislikedIds.toList(),
      'dislikedArtists': suppressedArtists(),
      'searchQueries': _searchHistory.take(4).toList(),
    };
  }

  /// Concise summary for Settings -> Data -> Reset taste profile.
  String get tasteSummary {
    final artistsCount = topArtists(limit: 50).length;
    final hidden = _dislikedIds.length;
    return '$artistsCount artists • ${_liked.length} likes • $hidden hidden';
  }

  UserPlaylist? playlistById(String id) {
    for (final pl in _playlists) {
      if (pl.id == id) return pl;
    }
    return null;
  }

  Future<String> _dataDir() async => debugBaseDirectory ?? await filesDir();

  Future<void> load() async {
    try {
      final file = File('${await _dataDir()}/library.json');
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          _applyData(Map<String, dynamic>.from(decoded), merge: false);
        }
      }
    } catch (error, stack) {
      AppLog.instance.warn(
        'library',
        'failed to read library.json',
        error: error,
        stack: stack,
      );
    }
    _loaded = true;
    notifyListeners();
  }

  List<Track> _parseTracks(Object? raw) => ((raw as List?) ?? const [])
      .whereType<Map>()
      .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
      .toList();

  List<UserPlaylist> _parsePlaylists(Object? raw) =>
      ((raw as List?) ?? const [])
          .whereType<Map>()
          .map(
            (e) => UserPlaylist.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList();

  List<SavedCollection> _parseCollections(Object? raw) =>
      ((raw as List?) ?? const [])
          .whereType<Map>()
          .map(
            (e) => SavedCollection.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList();

  List<SmartPlaylist> _parseSmartPlaylists(Object? raw) =>
      ((raw as List?) ?? const [])
          .whereType<Map>()
          .map(
            (e) => SmartPlaylist.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList();

  List<String> _parseStrings(Object? raw, {bool lower = false}) => [
        for (final entry in (raw as List?) ?? const [])
          if ('$entry'.trim().isNotEmpty)
            lower ? '$entry'.trim().toLowerCase() : '$entry'.trim(),
      ];

  /// Apply a persisted library/backup payload either as a full replacement or
  /// by merging missing entries into the current in-memory library.
  void _applyData(Map<String, dynamic> data, {required bool merge}) {
    if (!merge) {
      _liked
        ..clear()
        ..addAll(_parseTracks(data['liked']));
      _recent
        ..clear()
        ..addAll(_parseTracks(data['recent']));
      _playlists
        ..clear()
        ..addAll(_parsePlaylists(data['playlists']));
      _smartPlaylists
        ..clear()
        ..addAll(_parseSmartPlaylists(data['smartPlaylists']));
      _savedCollections
        ..clear()
        ..addAll(_parseCollections(data['savedCollections']));
      _searchHistory
        ..clear()
        ..addAll(_parseStrings(data['searchHistory']));
      _playStats.clear();
      final rawStats = data['playStats'];
      if (rawStats is Map) {
        for (final entry in rawStats.entries) {
          if (entry.value is Map) {
            _playStats['${entry.key}'] = TrackPlayStat.fromJson(
              Map<String, dynamic>.from(entry.value as Map),
            );
          }
        }
      }
      _artistAffinity.clear();
      final rawAffinity = data['artistAffinity'];
      if (rawAffinity is Map) {
        for (final entry in rawAffinity.entries) {
          final value = (entry.value as num?)?.toInt() ?? 0;
          if (value != 0) _artistAffinity['${entry.key}'] = value;
        }
      }
      _dislikedIds
        ..clear()
        ..addAll(_parseStrings(data['dislikedIds']));
      _dislikedArtists
        ..clear()
        ..addAll(_parseStrings(data['dislikedArtists'], lower: true));

      final themeName = data['themeMode'] as String?;
      _themeMode = ThemeMode.values.firstWhere(
        (mode) => mode.name == themeName,
        orElse: () => ThemeMode.dark,
      );
      _dynamicColor = data['dynamicColor'] != false;
      _amoledBlack = data['amoledBlack'] == true;
      final accent = (data['accentIndex'] as num?)?.toInt() ?? 0;
      _accentIndex = accent.clamp(0, ns3Accents.length - 1);
      final quality = data['audioQuality'] as String?;
      if (quality != null &&
          ns3AudioQualities.any((item) => item.id == quality)) {
        _audioQuality = quality;
      }
      if (data.containsKey('autoplayRecommendations')) {
        _autoplayRecommendations = data['autoplayRecommendations'] == true;
      }
      if (data.containsKey('restoreSession')) {
        _restoreSession = data['restoreSession'] == true;
      }
      final limitMb = (data['cacheLimitMb'] as num?)?.toInt();
      if (limitMb != null && const [250, 500, 1024, 2048].contains(limitMb)) {
        _cacheLimitMb = limitMb;
      }
      _useMusicBrainz = data['useMusicBrainz'] == true;
      final proxyMode = '${data['proxyMode'] ?? 'off'}'.toLowerCase();
      if (const ['off', 'free', 'custom'].contains(proxyMode)) {
        _proxyMode = proxyMode;
      }
      _proxyCustomUrl = '${data['proxyCustomUrl'] ?? ''}'.trim();
      _proxyCountry = '${data['proxyCountry'] ?? ''}'.trim().toUpperCase();
      if (data.containsKey('proxyDirectFallback')) {
        _proxyDirectFallback = data['proxyDirectFallback'] == true;
      }
      if (data.containsKey('lyricsProviders')) {
        _lyricsProviders = LyricsService.normalizeProviderIds(
          _parseStrings(data['lyricsProviders']),
        );
      } else {
        _lyricsProviders = List<String>.of(LyricsService.defaultProviderIds);
      }
      if (data.containsKey('lyricsPreferBestFormat')) {
        _lyricsPreferBestFormat = data['lyricsPreferBestFormat'] == true;
      } else {
        _lyricsPreferBestFormat = true;
      }
      LyricsService.instance.setPreferredProviders(_lyricsProviders);
      LyricsService.instance.preferBestTiming = _lyricsPreferBestFormat;
      return;
    }

    // Merge mode: add missing entries without clobbering local ones.
    final likedIds = _liked.map((track) => track.id).toSet();
    for (final track in _parseTracks(data['liked'])) {
      if (track.id.isNotEmpty && likedIds.add(track.id)) _liked.add(track);
    }
    final recentIds = _recent.map((track) => track.id).toSet();
    for (final track in _parseTracks(data['recent'])) {
      if (track.id.isNotEmpty && recentIds.add(track.id)) _recent.add(track);
    }
    if (_recent.length > _maxRecent) {
      _recent.removeRange(_maxRecent, _recent.length);
    }
    final playlistIds = _playlists.map((pl) => pl.id).toSet();
    for (final incoming in _parsePlaylists(data['playlists'])) {
      if (incoming.id.isEmpty) continue;
      if (playlistIds.add(incoming.id)) {
        _playlists.add(incoming);
      } else {
        final index =
            _playlists.indexWhere((existing) => existing.id == incoming.id);
        final existing = _playlists[index];
        final trackIds = existing.tracks.map((track) => track.id).toSet();
        final mergedTracks = [
          ...existing.tracks,
          for (final track in incoming.tracks)
            if (trackIds.add(track.id)) track,
        ];
        _playlists[index] = existing.copyWith(tracks: mergedTracks);
      }
    }
    final smartIds = _smartPlaylists.map((pl) => pl.id).toSet();
    for (final playlist in _parseSmartPlaylists(data['smartPlaylists'])) {
      if (playlist.id.isNotEmpty && smartIds.add(playlist.id)) {
        _smartPlaylists.add(playlist);
      }
    }
    final collectionIds =
        _savedCollections.map((collection) => collection.id).toSet();
    for (final collection in _parseCollections(data['savedCollections'])) {
      if (collection.id.isNotEmpty && collectionIds.add(collection.id)) {
        _savedCollections.add(collection);
      }
    }
    final historyLower = _searchHistory.map((q) => q.toLowerCase()).toSet();
    for (final query in _parseStrings(data['searchHistory'])) {
      if (historyLower.add(query.toLowerCase())) _searchHistory.add(query);
    }
    if (_searchHistory.length > _maxSearchHistory) {
      _searchHistory.removeRange(_maxSearchHistory, _searchHistory.length);
    }
    final rawStats = data['playStats'];
    if (rawStats is Map) {
      for (final entry in rawStats.entries) {
        if (entry.value is! Map) continue;
        final key = '${entry.key}';
        final incoming = TrackPlayStat.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
        final existing = _playStats[key];
        if (existing == null) {
          _playStats[key] = incoming;
        } else {
          _playStats[key] = TrackPlayStat(
            playCount: existing.playCount > incoming.playCount
                ? existing.playCount
                : incoming.playCount,
            lastPlayedMs: existing.lastPlayedMs > incoming.lastPlayedMs
                ? existing.lastPlayedMs
                : incoming.lastPlayedMs,
            completedCount: existing.completedCount > incoming.completedCount
                ? existing.completedCount
                : incoming.completedCount,
            skipCount: existing.skipCount > incoming.skipCount
                ? existing.skipCount
                : incoming.skipCount,
          );
        }
      }
    }
    final rawAffinity = data['artistAffinity'];
    if (rawAffinity is Map) {
      for (final entry in rawAffinity.entries) {
        final key = '${entry.key}';
        if (_artistAffinity.containsKey(key)) continue;
        final value = (entry.value as num?)?.toInt() ?? 0;
        if (value != 0) _artistAffinity[key] = value;
      }
    }
    _dislikedIds.addAll(_parseStrings(data['dislikedIds']));
    _dislikedArtists
        .addAll(_parseStrings(data['dislikedArtists'], lower: true));
  }

  /// Cached home feed snapshot so Home renders in 0ms on app launch.
  Future<HomeFeed?> loadHomeCache() async {
    try {
      final file = File('${await _dataDir()}/home_cache.json');
      if (!await file.exists()) return null;
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return HomeFeed.fromJson(data);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveHomeCache(HomeFeed feed) {
    final payload = jsonEncode(feed.toJson());
    final op = _homeSaveTail.then((_) async {
      try {
        final base = await _dataDir();
        final tmp = File('$base/home_cache.json.tmp');
        final target = File('$base/home_cache.json');
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(target.path);
      } catch (_) {}
    });
    _homeSaveTail = op.catchError((_) {});
    return op;
  }

  void _bumpArtistAffinity(String artists, int weight) {
    final parts = splitArtists(artists);
    if (parts.isEmpty) return;
    for (final name in parts) {
      final next = ((_artistAffinity[name] ?? 0) + weight).clamp(-20, 200);
      if (next == 0) {
        _artistAffinity.remove(name);
      } else {
        _artistAffinity[name] = next;
      }
      if (weight > 0 && next >= 0) {
        _dislikedArtists.remove(name.toLowerCase());
      }
    }
    if (_artistAffinity.length > 140) {
      final sorted = _artistAffinity.entries.toList()
        ..sort((a, b) => b.value.abs().compareTo(a.value.abs()));
      _artistAffinity
        ..clear()
        ..addEntries(sorted.take(100));
    }
  }

  Map<String, dynamic> _toJson() => {
        'liked': _liked.map((track) => track.toJson()).toList(),
        'recent': _recent.map((track) => track.toJson()).toList(),
        'playlists': _playlists.map((pl) => pl.toJson()).toList(),
        'smartPlaylists': _smartPlaylists.map((pl) => pl.toJson()).toList(),
        'savedCollections':
            _savedCollections.map((entry) => entry.toJson()).toList(),
        'searchHistory': _searchHistory,
        'playStats': _playStats.map((k, v) => MapEntry(k, v.toJson())),
        'artistAffinity': _artistAffinity,
        'dislikedIds': _dislikedIds.toList(),
        'dislikedArtists': _dislikedArtists.toList(),
        'themeMode': _themeMode.name,
        'dynamicColor': _dynamicColor,
        'amoledBlack': _amoledBlack,
        'accentIndex': _accentIndex,
        'audioQuality': _audioQuality,
        'autoplayRecommendations': _autoplayRecommendations,
        'restoreSession': _restoreSession,
        'cacheLimitMb': _cacheLimitMb,
        'useMusicBrainz': _useMusicBrainz,
        'proxyMode': _proxyMode,
        'proxyCustomUrl': _proxyCustomUrl,
        'proxyCountry': _proxyCountry,
        'proxyDirectFallback': _proxyDirectFallback,
        'lyricsProviders': _lyricsProviders,
        'lyricsPreferBestFormat': _lyricsPreferBestFormat,
      };

  /// Snapshot of all library/playlist/settings data for backup export.
  Map<String, dynamic> exportData() => _toJson();

  /// Restore a previously exported payload. [merge] keeps current entries and
  /// adds missing ones; otherwise the library and preferences are replaced.
  Future<void> restoreData(
    Map<String, dynamic> data, {
    bool merge = false,
  }) async {
    _applyData(data, merge: merge);
    _tasteVersion++;
    notifyListeners();
    await _save();
  }

  Future<void> _save() {
    final payload = jsonEncode(_toJson());
    final op = _saveTail.then((_) async {
      try {
        final base = await _dataDir();
        final target = File('$base/library.json');
        final tmp = File('$base/library.json.tmp');
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(target.path);
      } catch (error, stack) {
        AppLog.instance.warn(
          'library',
          'failed to save library.json',
          error: error,
          stack: stack,
        );
      }
    });
    _saveTail = op.catchError((_) {});
    return op;
  }

  /// Merge enriched metadata into every persisted copy of [track] (liked,
  /// recent and playlist entries) without overwriting existing values.
  Future<void> updateTrack(Track track, {bool overwrite = false}) async {
    if (track.id.isEmpty) return;
    bool matches(Track entry) =>
        entry.id == track.id &&
        (entry.source.isEmpty ||
            track.source.isEmpty ||
            entry.source == track.source);
    var changed = false;
    Track merge(Track entry) {
      final merged = overwrite
          ? track.copyWith(
              metadataSources: {
                ...entry.metadataSources,
                ...track.metadataSources,
              },
            )
          : entry.mergeMissing(track);
      if (jsonEncode(merged.toJson()) != jsonEncode(entry.toJson())) {
        changed = true;
      }
      return merged;
    }

    for (var i = 0; i < _liked.length; i++) {
      if (matches(_liked[i])) _liked[i] = merge(_liked[i]);
    }
    for (var i = 0; i < _recent.length; i++) {
      if (matches(_recent[i])) _recent[i] = merge(_recent[i]);
    }
    for (var p = 0; p < _playlists.length; p++) {
      final playlist = _playlists[p];
      var playlistChanged = false;
      final tracks = playlist.tracks.map((entry) {
        if (!matches(entry)) return entry;
        final merged = overwrite
            ? track.copyWith(
                metadataSources: {
                  ...entry.metadataSources,
                  ...track.metadataSources,
                },
              )
            : entry.mergeMissing(track);
        if (jsonEncode(merged.toJson()) != jsonEncode(entry.toJson())) {
          playlistChanged = true;
          changed = true;
        }
        return merged;
      }).toList(growable: false);
      if (playlistChanged) {
        _playlists[p] = playlist.copyWith(tracks: tracks);
      }
    }
    if (!changed) return;
    notifyListeners();
    await _save();
  }

  /* -------------------------------- Likes --------------------------------- */

  Future<void> toggleLike(Track track) async {
    if (track.id.isEmpty) return;
    final index = _liked.indexWhere((entry) => entry.id == track.id);
    if (index >= 0) {
      _liked.removeAt(index);
      _bumpArtistAffinity(track.artists, -4);
    } else {
      _liked.insert(0, track);
      _dislikedIds.remove(track.id);
      _bumpArtistAffinity(track.artists, 5);
    }
    _tasteVersion++;
    notifyListeners();
    await _save();
  }

  /// Mark or unmark a song as "Not interested" so it stays out of Home & radio.
  Future<bool> toggleNotInterested(Track track) async {
    if (track.id.isEmpty) return false;
    final added = _dislikedIds.add(track.id);
    if (added) {
      _liked.removeWhere((entry) => entry.id == track.id);
      _bumpArtistAffinity(track.artists, -6);
    } else {
      _dislikedIds.remove(track.id);
      _bumpArtistAffinity(track.artists, 3);
    }
    _tasteVersion++;
    notifyListeners();
    await _save();
    return added;
  }

  /// Record a completed (or >=70%) listen — strong positive taste signal.
  Future<void> recordComplete(Track track) async {
    if (track.id.isEmpty) return;
    final prev = _playStats[track.id] ?? const TrackPlayStat();
    _playStats[track.id] = TrackPlayStat(
      playCount: prev.playCount,
      lastPlayedMs: DateTime.now().millisecondsSinceEpoch,
      completedCount: prev.completedCount + 1,
      skipCount: prev.skipCount,
    );
    _bumpArtistAffinity(track.artists, 3);
    _tasteVersion++;
    notifyListeners();
    await _save();
  }

  /// Record an early skip (<25s & <25% duration) — negative taste signal.
  Future<void> recordSkip(Track track) async {
    if (track.id.isEmpty || isLiked(track.id)) return;
    final prev = _playStats[track.id] ?? const TrackPlayStat();
    _playStats[track.id] = TrackPlayStat(
      playCount: prev.playCount,
      lastPlayedMs: prev.lastPlayedMs,
      completedCount: prev.completedCount,
      skipCount: prev.skipCount + 1,
    );
    _bumpArtistAffinity(track.artists, -2);
    _tasteVersion++;
    notifyListeners();
    await _save();
  }

  /// Reset learned taste signals without removing liked songs or playlists.
  Future<void> resetTaste() async {
    _playStats.clear();
    _artistAffinity.clear();
    _dislikedIds.clear();
    _dislikedArtists.clear();
    _tasteVersion++;
    _tasteResetCount++;
    notifyListeners();
    await _save();
  }

  Future<void> removeLikedAt(int index) async {
    if (index < 0 || index >= _liked.length) return;
    _liked.removeAt(index);
    notifyListeners();
    await _save();
  }

  Future<void> insertLikedAt(int index, Track track) async {
    if (isLiked(track.id)) return;
    _liked.insert(index.clamp(0, _liked.length), track);
    notifyListeners();
    await _save();
  }

  /* -------------------------------- Recent -------------------------------- */

  Future<void> addRecent(Track track) async {
    if (track.id.isEmpty) return;
    _recent.removeWhere((entry) => entry.id == track.id);
    _recent.insert(0, track);
    if (_recent.length > _maxRecent) {
      _recent.removeRange(_maxRecent, _recent.length);
    }
    final prev = _playStats[track.id] ?? const TrackPlayStat();
    _playStats[track.id] = TrackPlayStat(
      playCount: prev.playCount + 1,
      lastPlayedMs: DateTime.now().millisecondsSinceEpoch,
      completedCount: prev.completedCount,
      skipCount: prev.skipCount,
    );
    _bumpArtistAffinity(track.artists, 1);
    notifyListeners();
    await _save();
  }

  Future<void> removeRecentAt(int index) async {
    if (index < 0 || index >= _recent.length) return;
    _recent.removeAt(index);
    notifyListeners();
    await _save();
  }

  Future<void> insertRecentAt(int index, Track track) async {
    _recent.removeWhere((entry) => entry.id == track.id);
    _recent.insert(index.clamp(0, _recent.length), track);
    notifyListeners();
    await _save();
  }

  /* ------------------------------ Playlists ------------------------------- */

  Future<UserPlaylist> createPlaylist(
    String name, {
    List<Track> initialTracks = const [],
  }) async {
    final trimmed = name.trim().isEmpty ? 'Untitled playlist' : name.trim();
    final id = 'pl_${DateTime.now().microsecondsSinceEpoch}';
    final playlist = UserPlaylist(
      id: id,
      name: trimmed,
      tracks: List<Track>.from(initialTracks),
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _playlists.insert(0, playlist);
    notifyListeners();
    await _save();
    return playlist;
  }

  Future<void> renamePlaylist(String playlistId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    final idx = _playlists.indexWhere((pl) => pl.id == playlistId);
    if (idx < 0) return;
    _playlists[idx] = _playlists[idx].copyWith(name: trimmed);
    notifyListeners();
    await _save();
  }

  Future<void> deletePlaylist(String playlistId) async {
    final before = _playlists.length;
    _playlists.removeWhere((pl) => pl.id == playlistId);
    if (_playlists.length == before) return;
    notifyListeners();
    await _save();
  }

  Future<bool> addTrackToPlaylist(String playlistId, Track track) async {
    final idx = _playlists.indexWhere((pl) => pl.id == playlistId);
    if (idx < 0) return false;
    final current = _playlists[idx];
    if (current.tracks.any((t) => t.id == track.id)) return false;
    final next = List<Track>.from(current.tracks)..add(track);
    _playlists[idx] = current.copyWith(tracks: next);
    notifyListeners();
    await _save();
    return true;
  }

  Future<void> removeTrackFromPlaylist(String playlistId, int index) async {
    final idx = _playlists.indexWhere((pl) => pl.id == playlistId);
    if (idx < 0) return;
    final current = _playlists[idx];
    if (index < 0 || index >= current.tracks.length) return;
    final next = List<Track>.from(current.tracks)..removeAt(index);
    _playlists[idx] = current.copyWith(tracks: next);
    notifyListeners();
    await _save();
  }

  Future<void> insertTrackIntoPlaylist(
    String playlistId,
    int index,
    Track track,
  ) async {
    final idx = _playlists.indexWhere((pl) => pl.id == playlistId);
    if (idx < 0) return;
    final current = _playlists[idx];
    final next = List<Track>.from(current.tracks)
      ..insert(index.clamp(0, current.tracks.length), track);
    _playlists[idx] = current.copyWith(tracks: next);
    notifyListeners();
    await _save();
  }

  Future<void> reorderPlaylistTrack(
    String playlistId,
    int oldIndex,
    int newIndex,
  ) async {
    final idx = _playlists.indexWhere((pl) => pl.id == playlistId);
    if (idx < 0) return;
    final current = _playlists[idx];
    if (oldIndex < 0 || oldIndex >= current.tracks.length) return;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    target = target.clamp(0, current.tracks.length - 1);
    if (oldIndex == target) return;
    final next = List<Track>.from(current.tracks);
    final moved = next.removeAt(oldIndex);
    next.insert(target, moved);
    _playlists[idx] = current.copyWith(tracks: next);
    notifyListeners();
    await _save();
  }

  /* --------------------------- Smart playlists ---------------------------- */

  Future<SmartPlaylist> createSmartPlaylist({
    required String name,
    List<SmartPlaylistRule> rules = const [],
    bool matchAll = true,
    String sortBy = 'title',
    bool descending = false,
    int limit = 100,
  }) async {
    final trimmed = name.trim().isEmpty ? 'Smart playlist' : name.trim();
    final playlist = SmartPlaylist(
      id: 'smart_${DateTime.now().microsecondsSinceEpoch}',
      name: trimmed,
      rules: List<SmartPlaylistRule>.from(rules),
      matchAll: matchAll,
      sortBy: sortBy,
      descending: descending,
      limit: limit.clamp(1, 1000),
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _smartPlaylists.insert(0, playlist);
    notifyListeners();
    await _save();
    return playlist;
  }

  SmartPlaylist? smartPlaylistById(String id) {
    for (final playlist in _smartPlaylists) {
      if (playlist.id == id) return playlist;
    }
    return null;
  }

  Future<void> updateSmartPlaylist(SmartPlaylist playlist) async {
    final index =
        _smartPlaylists.indexWhere((entry) => entry.id == playlist.id);
    if (index < 0) return;
    _smartPlaylists[index] = playlist;
    notifyListeners();
    await _save();
  }

  Future<void> deleteSmartPlaylist(String id) async {
    final before = _smartPlaylists.length;
    _smartPlaylists.removeWhere((entry) => entry.id == id);
    if (_smartPlaylists.length == before) return;
    notifyListeners();
    await _save();
  }

  /// Remove tracks from liked songs, recent history and every playlist.
  Future<void> removeTracks(Set<String> ids) async {
    if (ids.isEmpty) return;
    var changed = false;
    final likedBefore = _liked.length;
    _liked.removeWhere((track) => ids.contains(track.id));
    if (_liked.length != likedBefore) changed = true;
    final recentBefore = _recent.length;
    _recent.removeWhere((track) => ids.contains(track.id));
    if (_recent.length != recentBefore) changed = true;
    for (var i = 0; i < _playlists.length; i++) {
      final playlist = _playlists[i];
      final tracks =
          playlist.tracks.where((track) => !ids.contains(track.id)).toList();
      if (tracks.length != playlist.tracks.length) {
        _playlists[i] = playlist.copyWith(tracks: tracks);
        changed = true;
      }
    }
    if (!changed) return;
    notifyListeners();
    await _save();
  }

  /* -------------------------- Saved collections --------------------------- */

  Future<void> toggleSavedCollection(SavedCollection item) async {
    final idx = _savedCollections.indexWhere((entry) => entry.id == item.id);
    if (idx >= 0) {
      _savedCollections.removeAt(idx);
    } else {
      _savedCollections.insert(0, item);
    }
    notifyListeners();
    await _save();
  }

  /* ---------------------------- Search history ---------------------------- */

  Future<void> addSearchQuery(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    _searchHistory.removeWhere(
      (entry) => entry.toLowerCase() == trimmed.toLowerCase(),
    );
    _searchHistory.insert(0, trimmed);
    if (_searchHistory.length > _maxSearchHistory) {
      _searchHistory.removeRange(_maxSearchHistory, _searchHistory.length);
    }
    notifyListeners();
    await _save();
  }

  Future<void> removeSearchQuery(String query) async {
    _searchHistory.remove(query);
    notifyListeners();
    await _save();
  }

  Future<void> clearSearchHistory() async {
    if (_searchHistory.isEmpty) return;
    _searchHistory.clear();
    notifyListeners();
    await _save();
  }

  /* ----------------------------- Preferences ------------------------------ */

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    await _save();
  }

  Future<void> setAccentIndex(int index) async {
    final safe = index.clamp(0, ns3Accents.length - 1);
    if (_accentIndex == safe && !_dynamicColor) return;
    _accentIndex = safe;
    _dynamicColor = false;
    notifyListeners();
    await _save();
  }

  Future<void> setDynamicColor(bool value) async {
    if (_dynamicColor == value) return;
    _dynamicColor = value;
    notifyListeners();
    await _save();
  }

  Future<void> setAmoledBlack(bool value) async {
    if (_amoledBlack == value) return;
    _amoledBlack = value;
    notifyListeners();
    await _save();
  }

  Future<void> setRestoreSession(bool value) async {
    if (_restoreSession == value) return;
    _restoreSession = value;
    notifyListeners();
    await _save();
  }

  Future<void> setCacheLimitMb(int mb) async {
    if (!const [250, 500, 1024, 2048].contains(mb)) return;
    if (_cacheLimitMb == mb) return;
    _cacheLimitMb = mb;
    notifyListeners();
    await _save();
  }

  Future<void> unhideTrackId(String id) async {
    if (!_dislikedIds.remove(id)) return;
    _tasteVersion++;
    notifyListeners();
    await _save();
  }

  /// Display metadata for hidden track IDs when available in recent history.
  Track? trackById(String id) {
    for (final t in [..._recent, ..._liked]) {
      if (t.id == id) return t;
    }
    return null;
  }

  Future<void> setAudioQuality(String quality) async {
    if (_audioQuality == quality) return;
    if (!ns3AudioQualities.any((item) => item.id == quality)) return;
    _audioQuality = quality;
    notifyListeners();
    await _save();
  }

  Future<void> setAutoplayRecommendations(bool value) async {
    if (_autoplayRecommendations == value) return;
    _autoplayRecommendations = value;
    notifyListeners();
    await _save();
  }

  Future<void> setUseMusicBrainz(bool value) async {
    if (_useMusicBrainz == value) return;
    _useMusicBrainz = value;
    notifyListeners();
    await _save();
  }

  Future<void> setProxyConfig({
    String? mode,
    String? customUrl,
    String? country,
    bool? directFallback,
  }) async {
    var changed = false;
    if (mode != null && const ['off', 'free', 'custom'].contains(mode)) {
      if (_proxyMode != mode) {
        _proxyMode = mode;
        changed = true;
      }
    }
    if (customUrl != null) {
      final cleaned = customUrl.trim();
      if (_proxyCustomUrl != cleaned) {
        _proxyCustomUrl = cleaned;
        changed = true;
      }
    }
    if (country != null) {
      final cleaned = country.trim().toUpperCase();
      if (_proxyCountry != cleaned) {
        _proxyCountry = cleaned;
        changed = true;
      }
    }
    if (directFallback != null && _proxyDirectFallback != directFallback) {
      _proxyDirectFallback = directFallback;
      changed = true;
    }
    if (!changed) return;
    notifyListeners();
    await _save();
  }

  Future<void> setLyricsProviders(List<String> ids) async {
    final normalized = LyricsService.normalizeProviderIds(ids);
    _lyricsProviders = normalized;
    LyricsService.instance.setPreferredProviders(normalized);
    notifyListeners();
    await _save();
  }

  Future<void> setLyricsPreferBestFormat(bool value) async {
    if (_lyricsPreferBestFormat == value) return;
    _lyricsPreferBestFormat = value;
    LyricsService.instance.preferBestTiming = value;
    notifyListeners();
    await _save();
  }

  Future<void> resetLyricsSettings() async {
    _lyricsProviders = List<String>.of(LyricsService.defaultProviderIds);
    _lyricsPreferBestFormat = true;
    LyricsService.instance.setPreferredProviders(_lyricsProviders);
    LyricsService.instance.preferBestTiming = true;
    LyricsService.instance.clearMemoryCache();
    notifyListeners();
    await _save();
  }

  Future<void> clear() async {
    _liked.clear();
    _recent.clear();
    _playlists.clear();
    _smartPlaylists.clear();
    _savedCollections.clear();
    _searchHistory.clear();
    _playStats.clear();
    _artistAffinity.clear();
    _dislikedIds.clear();
    _dislikedArtists.clear();
    _tasteVersion++;
    _tasteResetCount++;
    notifyListeners();
    await _save();
  }
}
