import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../paths.dart';
import 'app_log.dart';
import 'library_store.dart';

/// Calendar day formatted as `YYYY-MM-DD` in local time.
String listeningDay(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

/// Minimum listening time (1 min) before a window can tell a Rewind story.
const int listeningRewindMinimumMilliseconds = 60000;

/// Windows a Rewind can look back over. Rolling windows end today; [year]
/// covers the calendar year so far.
enum ListeningRewindPeriod {
  weeks(28),
  quarter(91),
  halfYear(182),
  year(0);

  const ListeningRewindPeriod(this.days);

  final int days;
}

/// The Rewind the Library advertises right now, if any.
enum ListeningRewindSpotlight {
  /// The last four weeks, offered for 7 days at the start of every 28-day cycle.
  monthly(ListeningRewindPeriod.weeks),

  /// The calendar year, offered throughout December.
  yearly(ListeningRewindPeriod.year);

  const ListeningRewindSpotlight(this.period);

  final ListeningRewindPeriod period;

  static const int cycleDays = 28;
  static const int visibleDays = 7;

  /// December shows the year; otherwise the monthly Rewind appears during the
  /// first [visibleDays] of each [cycleDays] cycle anchored on Mon 1 Jan 2024.
  static ListeningRewindSpotlight? at(DateTime now) {
    if (now.month == DateTime.december) return yearly;
    final days = DateTime.utc(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime.utc(2024)).inDays;
    final mod = ((days % cycleDays) + cycleDays) % cycleDays;
    return mod < visibleDays ? monthly : null;
  }
}

/// Local calendar date bounds `[start, end)` and comparison previous window.
class ListeningRewindRange {
  const ListeningRewindRange({
    required this.start,
    required this.end,
    required this.previousStart,
    required this.previousEnd,
  });

  factory ListeningRewindRange.of(ListeningRewindPeriod period, DateTime now) {
    final end = DateTime(now.year, now.month, now.day + 1);
    if (period == ListeningRewindPeriod.year) {
      final isLeap =
          (now.year % 4 == 0 && now.year % 100 != 0) || now.year % 400 == 0;
      final prevDay = (isLeap && now.month == 2 && now.day == 29)
          ? DateTime(now.year - 1, 3, 1)
          : DateTime(now.year - 1, now.month, now.day + 1);
      return ListeningRewindRange(
        start: DateTime(now.year),
        end: end,
        previousStart: DateTime(now.year - 1),
        previousEnd: prevDay,
      );
    }
    final start = DateTime(end.year, end.month, end.day - period.days);
    return ListeningRewindRange(
      start: start,
      end: end,
      previousStart: DateTime(start.year, start.month, start.day - period.days),
      previousEnd: start,
    );
  }

  final DateTime start;
  final DateTime end;
  final DateTime previousStart;
  final DateTime previousEnd;

  DateTime get lastDay => DateTime(end.year, end.month, end.day - 1);
}

class ListeningTrack {
  const ListeningTrack({
    required this.key,
    required this.title,
    required this.artist,
    required this.album,
    this.artwork,
  });

  factory ListeningTrack.fromTrack(Track track) {
    final key = track.id.isNotEmpty
        ? track.id
        : '${track.source}:${track.name.trim().toLowerCase()}:'
            '${track.artists.trim().toLowerCase()}';
    final art = track.images.trim();
    return ListeningTrack(
      key: key,
      title: track.name.trim().isEmpty ? 'Unknown track' : track.name.trim(),
      artist: track.artists.trim(),
      album: track.albumName.trim(),
      artwork: _durableArtwork(art),
    );
  }

  factory ListeningTrack.fromJson(
    Map<String, dynamic> json, {
    String? fallbackArtwork,
  }) =>
      ListeningTrack(
        key: '${json['track_key'] ?? ''}',
        title: '${json['title'] ?? ''}',
        artist: '${json['artist'] ?? ''}',
        album: '${json['album'] ?? ''}',
        artwork: _durableArtwork(json['artwork'] as String?) ?? fallbackArtwork,
      );

  final String key;
  final String title;
  final String artist;
  final String album;
  final String? artwork;
}

String? _durableArtwork(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('http://127.0.0.1') ||
      trimmed.startsWith('http://localhost')) {
    return null;
  }
  return trimmed;
}

class ListeningDailyEntry {
  ListeningDailyEntry({
    required this.day,
    required this.track,
    required this.milliseconds,
    required this.plays,
  });

  final String day;
  ListeningTrack track;
  int milliseconds;
  int plays;

  Map<String, dynamic> toJson() => {
        'day': day,
        'track_key': track.key,
        'title': track.title,
        'artist': track.artist,
        'album': track.album,
        if (track.artwork != null) 'artwork': track.artwork,
        'milliseconds': milliseconds,
        'plays': plays,
      };

  factory ListeningDailyEntry.fromJson(Map<String, dynamic> json) =>
      ListeningDailyEntry(
        day: '${json['day'] ?? ''}',
        track: ListeningTrack.fromJson(json),
        milliseconds: (json['milliseconds'] as num?)?.toInt() ?? 0,
        plays: (json['plays'] as num?)?.toInt() ?? 0,
      );
}

class ListeningTotal {
  const ListeningTotal(this.track, this.milliseconds, this.plays);

  final ListeningTrack track;
  final int milliseconds;
  final int plays;
}

class ListeningSummary {
  const ListeningSummary({
    this.milliseconds = 0,
    this.plays = 0,
    this.tracks = const [],
    this.artists = const {},
    this.days = const {},
  });

  final int milliseconds;
  final int plays;
  final List<ListeningTotal> tracks;
  final Map<String, int> artists;
  final Map<String, int> days;

  static final Expando<Map<String, String>> _artistArtworkCache =
      Expando<Map<String, String>>('ListeningSummary.artistArtwork');

  Map<String, String> get artistArtwork {
    final cached = _artistArtworkCache[this];
    if (cached != null) return cached;
    final artwork = <String, String>{};
    final listeningTime = <String, int>{};
    for (final total in tracks) {
      final cover = total.track.artwork;
      if (cover == null || cover.isEmpty) continue;
      for (final artist in _splitArtists(total.track.artist)) {
        if (listeningTime.containsKey(artist) &&
            total.milliseconds <= listeningTime[artist]!) {
          continue;
        }
        artwork[artist] = cover;
        listeningTime[artist] = total.milliseconds;
      }
    }
    _artistArtworkCache[this] = artwork;
    return artwork;
  }
}

class ListeningAlbumTotal {
  const ListeningAlbumTotal({
    required this.album,
    required this.artist,
    required this.milliseconds,
    required this.plays,
    this.artwork,
  });

  final String album;
  final String artist;
  final String? artwork;
  final int milliseconds;
  final int plays;
}

/// The most plays one song received on a single day.
class ListeningReplay {
  const ListeningReplay(this.track, this.day, this.plays);

  final ListeningTrack track;
  final DateTime day;
  final int plays;
}

/// The first song heard in a window: the most played on its first active day.
class ListeningFirstPlay {
  const ListeningFirstPlay(this.track, this.day);

  final ListeningTrack track;
  final DateTime day;
}

/// Year-in-review extras, computed only for a calendar-year Rewind.
class ListeningYearDetails {
  const ListeningYearDetails({
    this.monthlyTopArtists = const {},
    this.loyalArtist,
    this.loyalArtistDays = 0,
    this.firstPlay,
  });

  /// Month (1..12) to the artist heard longest that month.
  final Map<int, String> monthlyTopArtists;

  /// The artist heard on the most distinct days, and on how many.
  final String? loyalArtist;
  final int loyalArtistDays;
  final ListeningFirstPlay? firstPlay;
}

/// Highlights of one Rewind window derived from daily listening totals.
class ListeningRewind {
  const ListeningRewind({
    required this.range,
    required this.summary,
    required this.previousMilliseconds,
    required this.topArtists,
    required this.topAlbums,
    required this.newArtists,
    required this.longestStreak,
    this.peakDay,
    this.peakDayMilliseconds = 0,
    this.favoriteWeekday,
    this.replay,
    this.monthlyMilliseconds = const {},
    this.year,
  });

  /// Songs replayed fewer times than this in one day are not highlighted.
  static const int minimumReplays = 3;

  factory ListeningRewind.compute({
    required ListeningRewindRange range,
    required ListeningSummary summary,
    required int previousMilliseconds,
    Set<String>? newArtistNames,
    ListeningReplay? replay,
    ListeningYearDetails? year,
  }) {
    final artists = summary.artists.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final albums = <(String, String), ListeningAlbumTotal>{};
    for (final total in summary.tracks) {
      final album = total.track.album.trim();
      if (album.isEmpty) continue;
      final key = (album.toLowerCase(), total.track.artist.toLowerCase());
      final existing = albums[key];
      albums[key] = ListeningAlbumTotal(
        album: existing?.album ?? album,
        artist: existing?.artist ?? total.track.artist,
        artwork: existing?.artwork ?? total.track.artwork,
        milliseconds: (existing?.milliseconds ?? 0) + total.milliseconds,
        plays: (existing?.plays ?? 0) + total.plays,
      );
    }
    final topAlbums = albums.values.toList()
      ..sort((a, b) => b.milliseconds.compareTo(a.milliseconds));

    final days = <DateTime, int>{
      for (final entry in summary.days.entries)
        if (entry.value > 0) DateTime.parse(entry.key): entry.value,
    };
    final ordered = days.keys.toList()..sort();
    DateTime? peakDay;
    var peakMilliseconds = 0;
    final weekdays = <int, int>{};
    final months = <int, int>{};
    var longestStreak = 0;
    var streak = 0;
    DateTime? previous;
    for (final day in ordered) {
      final time = days[day]!;
      if (time > peakMilliseconds) {
        peakDay = day;
        peakMilliseconds = time;
      }
      weekdays[day.weekday] = (weekdays[day.weekday] ?? 0) + time;
      months[day.month] = (months[day.month] ?? 0) + time;
      final expected = previous == null
          ? null
          : DateTime(previous.year, previous.month, previous.day + 1);
      streak = expected == day ? streak + 1 : 1;
      if (streak > longestStreak) longestStreak = streak;
      previous = day;
    }
    int? favoriteWeekday;
    for (final entry in weekdays.entries) {
      if (favoriteWeekday == null || entry.value > weekdays[favoriteWeekday]!) {
        favoriteWeekday = entry.key;
      }
    }

    return ListeningRewind(
      range: range,
      summary: summary,
      previousMilliseconds: previousMilliseconds,
      topArtists: artists,
      topAlbums: topAlbums,
      newArtists: newArtistNames == null
          ? const []
          : [
              for (final artist in artists)
                if (newArtistNames.contains(artist.key)) artist.key,
            ],
      longestStreak: longestStreak,
      peakDay: peakDay,
      peakDayMilliseconds: peakMilliseconds,
      favoriteWeekday: favoriteWeekday,
      replay: replay != null && replay.plays >= minimumReplays ? replay : null,
      monthlyMilliseconds: months,
      year: year,
    );
  }

  final ListeningRewindRange range;
  final ListeningSummary summary;
  final int previousMilliseconds;
  final List<MapEntry<String, int>> topArtists;
  final List<ListeningAlbumTotal> topAlbums;
  final List<String> newArtists;
  final DateTime? peakDay;
  final int peakDayMilliseconds;
  final int? favoriteWeekday;
  final int longestStreak;
  final ListeningReplay? replay;
  final Map<int, int> monthlyMilliseconds;
  final ListeningYearDetails? year;

  bool get isEmpty =>
      summary.milliseconds < listeningRewindMinimumMilliseconds ||
      summary.plays <= 0;

  int? get biggestMonth {
    int? best;
    for (final entry in monthlyMilliseconds.entries) {
      if (best == null || entry.value > monthlyMilliseconds[best]!) {
        best = entry.key;
      }
    }
    return best;
  }

  int get dayCount => (range.end.difference(range.start).inHours / 24).round();

  int get activeDays => summary.days.values.where((time) => time > 0).length;

  int get activeDayShare =>
      dayCount <= 0 ? 0 : (activeDays * 100 / dayCount).round().clamp(0, 100);

  int get minutes => (summary.milliseconds / 60000).round();

  int? get changePercent => previousMilliseconds <= 0
      ? null
      : ((summary.milliseconds - previousMilliseconds) *
              100 /
              previousMilliseconds)
          .round();

  int get topArtistShare => topArtists.isEmpty || summary.milliseconds <= 0
      ? 0
      : (topArtists.first.value * 100 / summary.milliseconds).round();
}

List<String> _splitArtists(String raw) {
  final parts = LibraryStore.splitArtists(raw);
  if (parts.isNotEmpty) return parts;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? const [] : [trimmed];
}

/// Pure elapsed-time listening recorder (never counts seek jumps).
/// Pauses and buffering stop accrual; a play counts once after 30s in a session.
class ListeningRecorder {
  ListeningRecorder({
    required this.write,
    required this.elapsed,
    required this.now,
  });

  final Future<void> Function(List<ListeningDailyEntry>) write;
  final Duration Function() elapsed;
  final DateTime Function() now;
  final Map<(String, String), ListeningDailyEntry> _pending = {};
  Future<void> _writeTail = Future<void>.value();
  int _writing = 0;
  ListeningTrack? _track;
  Duration? _lastElapsed;
  DateTime? _lastDate;
  bool _playing = false;
  bool _enabled = true;
  bool _clearing = false;
  int _sessionMilliseconds = 0;
  bool _counted = false;

  bool get idle => !_playing && _pending.isEmpty && _writing == 0;

  void update(
    ListeningTrack? track, {
    required bool playing,
    bool ended = false,
  }) {
    checkpoint();
    if (_track?.key != track?.key || ended) {
      _sessionMilliseconds = 0;
      _counted = false;
    } else if (track != null &&
        _track != null &&
        track.artwork != null &&
        _track!.artwork == null) {
      // Refresh cached track details once artwork/metadata arrives.
      _track = track;
    }
    _track = track;
    _playing = playing && !ended;
    _lastElapsed = elapsed();
    _lastDate = now();
  }

  void setEnabled(bool enabled) {
    checkpoint();
    _enabled = enabled;
    _lastElapsed = elapsed();
    _lastDate = now();
  }

  void checkpoint() {
    final end = elapsed();
    final date = now();
    final previous = _lastElapsed;
    final startDate = _lastDate;
    _lastElapsed = end;
    _lastDate = date;
    final track = _track;
    if (!_enabled ||
        _clearing ||
        !_playing ||
        track == null ||
        previous == null) {
      return;
    }
    var time = (end - previous).inMilliseconds;
    if (time <= 0) return;
    // Clamp extreme jumps (e.g. clock/suspend anomaly) conservatively to 4h.
    if (time > 4 * 60 * 60 * 1000) {
      time = 0;
      return;
    }
    var cursor = startDate ?? date;
    while (time > 0) {
      final midnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
      final remaining = midnight.difference(cursor).inMilliseconds;
      final chunk = remaining > 0 && remaining < time ? remaining : time;
      final day = listeningDay(cursor);
      final delta = _pending.putIfAbsent(
        (day, track.key),
        () => ListeningDailyEntry(day: day, track: track, milliseconds: 0, plays: 0),
      );
      if (delta.track.artwork == null && track.artwork != null) {
        delta.track = track;
      }
      delta.milliseconds += chunk;
      _sessionMilliseconds += chunk;
      if (!_counted && _sessionMilliseconds >= 30000) {
        delta.plays++;
        _counted = true;
      }
      time -= chunk;
      cursor = midnight;
    }
  }

  Future<void> flush() {
    if (_clearing) return _writeTail;
    checkpoint();
    final batch = _pending.values.toList(growable: false);
    _pending.clear();
    if (batch.isNotEmpty) _writing++;
    _writeTail = _writeTail.then((_) async {
      if (batch.isEmpty) return;
      try {
        await write(batch);
      } catch (error) {
        if (!_clearing) {
          for (final delta in batch) {
            final key = (delta.day, delta.track.key);
            final existing = _pending[key];
            if (existing == null) {
              _pending[key] = delta;
            } else {
              existing.milliseconds += delta.milliseconds;
              existing.plays += delta.plays;
            }
          }
        }
        AppLog.instance.warn('rewind', 'could not persist listening stats: $error');
      } finally {
        _writing--;
      }
    });
    return _writeTail;
  }

  Future<void> clear(Future<void> Function() clearStore) async {
    if (_clearing) return;
    _clearing = true;
    _pending.clear();
    final op = _writeTail.then((_) => clearStore());
    _writeTail = op.catchError((Object error) {
      AppLog.instance.warn('rewind', 'could not clear listening stats: $error');
    });
    try {
      await op;
      _sessionMilliseconds = 0;
      _counted = false;
    } finally {
      _lastElapsed = elapsed();
      _lastDate = now();
      _clearing = false;
    }
  }
}

/// JSON-backed daily listening store (`<files>/listening_history.json`) with
/// zero SQLite dependency and atomic temp-file writes.
class ListeningStatisticsStore {
  ListeningStatisticsStore._();

  static final ListeningStatisticsStore instance = ListeningStatisticsStore._();

  /// Test override for the app-private directory.
  static String? debugBaseDirectory;

  static const int _retentionDays = 760; // Keep just over 2 calendar years.

  final List<ListeningDailyEntry> _entries = [];
  bool _loaded = false;
  Future<void>? _loadFuture;
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  Future<File> _file() async {
    final base = debugBaseDirectory ?? await filesDir();
    return File('$base/listening_history.json');
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final inflight = _loadFuture;
    if (inflight != null) {
      await inflight;
      return;
    }
    final next = _loadFromDisk();
    _loadFuture = next;
    try {
      await next;
    } finally {
      _loadFuture = null;
    }
  }

  Future<void> _saveTail = Future<void>.value();
  static final RegExp _dayRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  Future<void> _loadFromDisk() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        final rawEntries = decoded is Map
            ? (decoded['entries'] as List? ?? const [])
            : (decoded is List ? decoded : const []);
        _entries.clear();
        for (final item in rawEntries) {
          if (item is! Map) continue;
          final entry =
              ListeningDailyEntry.fromJson(Map<String, dynamic>.from(item));
          if (!_dayRe.hasMatch(entry.day) || entry.track.key.isEmpty) continue;
          _entries.add(entry);
        }
      }
      _loaded = true;
    } catch (error) {
      AppLog.instance.warn('rewind', 'failed to load listening_history.json: $error');
      _loaded = true;
    }
  }

  Future<void> _saveToDisk() {
    final cutoff = listeningDay(
      DateTime.now().subtract(const Duration(days: _retentionDays)),
    );
    _entries.removeWhere((e) => e.day.compareTo(cutoff) < 0);
    final payload = jsonEncode({
      'version': 1,
      'entries': [for (final e in _entries) e.toJson()],
    });
    final op = _saveTail.then((_) async {
      final target = await _file();
      await target.parent.create(recursive: true);
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsString(payload, flush: true);
      await tmp.rename(target.path);
    });
    _saveTail = op.catchError((_) {});
    return op;
  }

  Future<void> add(List<ListeningDailyEntry> deltas) async {
    if (deltas.isEmpty) return;
    await ensureLoaded();
    final byKey = <(String, String), ListeningDailyEntry>{
      for (final e in _entries) (e.day, e.track.key): e,
    };
    for (final delta in deltas) {
      if (delta.milliseconds <= 0 && delta.plays <= 0) continue;
      final key = (delta.day, delta.track.key);
      final existing = byKey[key];
      if (existing == null) {
        final copy = ListeningDailyEntry(
          day: delta.day,
          track: delta.track,
          milliseconds: delta.milliseconds,
          plays: delta.plays,
        );
        byKey[key] = copy;
        _entries.add(copy);
      } else {
        existing.track = ListeningTrack(
          key: existing.track.key,
          title: delta.track.title.isNotEmpty
              ? delta.track.title
              : existing.track.title,
          artist: delta.track.artist.isNotEmpty
              ? delta.track.artist
              : existing.track.artist,
          album: delta.track.album.isNotEmpty
              ? delta.track.album
              : existing.track.album,
          artwork: delta.track.artwork ?? existing.track.artwork,
        );
        existing.milliseconds += delta.milliseconds;
        existing.plays += delta.plays;
      }
    }
    await _saveToDisk();
    revision.value++;
  }

  Future<void> clear() async {
    await ensureLoaded();
    _entries.clear();
    await _saveToDisk();
    revision.value++;
  }

  @visibleForTesting
  Future<void> debugReset() async {
    _entries.clear();
    _loaded = false;
    _loadFuture = null;
    revision.value = 0;
  }

  Future<bool> hasStory(ListeningRewindRange range) async {
    await ensureLoaded();
    return hasListeningRewindStory(_entries, range);
  }

  Future<ListeningRewind> readRewind(
    ListeningRewindRange range, {
    bool yearly = false,
  }) async {
    await ensureLoaded();
    return computeListeningRewindFromEntries(_entries, range, yearly: yearly);
  }
}

bool hasListeningRewindStory(
  Iterable<ListeningDailyEntry> entries,
  ListeningRewindRange range,
) {
  final start = listeningDay(range.start);
  final end = listeningDay(range.end);
  var ms = 0;
  var plays = 0;
  for (final e in entries) {
    if (e.milliseconds <= 0) continue;
    if (e.day.compareTo(start) < 0 || e.day.compareTo(end) >= 0) continue;
    ms += e.milliseconds;
    plays += e.plays;
    if (ms >= listeningRewindMinimumMilliseconds && plays > 0) return true;
  }
  return false;
}

ListeningRewind computeListeningRewindFromEntries(
  Iterable<ListeningDailyEntry> entries,
  ListeningRewindRange range, {
  bool yearly = false,
}) {
  final start = listeningDay(range.start);
  final end = listeningDay(range.end);
  final prevStart = listeningDay(range.previousStart);
  final prevEnd = listeningDay(range.previousEnd);

  var previousMs = 0;
  var hasHistory = false;
  final firstDays = <String, String>{};

  final trackMs = <String, int>{};
  final trackPlays = <String, int>{};
  final trackLatestDay = <String, String>{};
  final trackLatest = <String, ListeningTrack>{};
  final trackCoverDay = <String, String>{};
  final trackCover = <String, String>{};
  final artistMs = <String, int>{};
  final dayMs = <String, int>{};

  ListeningReplay? bestReplay;
  var bestReplayMs = 0;

  // Year extras.
  final monthlyArtists = <int, Map<String, int>>{};
  final artistDays = <String, Set<String>>{};
  final artistYearMs = <String, int>{};
  String? firstActiveDay;
  ListeningDailyEntry? firstDayBest;

  for (final e in entries) {
    final day = e.day;
    if (day.compareTo(start) < 0) hasHistory = true;
    if (day.compareTo(prevStart) >= 0 && day.compareTo(prevEnd) < 0) {
      previousMs += e.milliseconds;
    }
    if (e.milliseconds > 0 && day.compareTo(end) < 0) {
      for (final artist in _splitArtists(e.track.artist)) {
        final prev = firstDays[artist];
        if (prev == null || day.compareTo(prev) < 0) {
          firstDays[artist] = day;
        }
      }
    }
    if (day.compareTo(start) < 0 || day.compareTo(end) >= 0) continue;

    final key = e.track.key;
    trackMs[key] = (trackMs[key] ?? 0) + e.milliseconds;
    trackPlays[key] = (trackPlays[key] ?? 0) + e.plays;
    final prevDay = trackLatestDay[key];
    if (prevDay == null || day.compareTo(prevDay) >= 0) {
      trackLatestDay[key] = day;
      trackLatest[key] = e.track;
    }
    if (e.track.artwork != null && e.track.artwork!.isNotEmpty) {
      final prevCoverDay = trackCoverDay[key];
      if (prevCoverDay == null || day.compareTo(prevCoverDay) >= 0) {
        trackCoverDay[key] = day;
        trackCover[key] = e.track.artwork!;
      }
    }
    for (final artist in _splitArtists(e.track.artist)) {
      artistMs[artist] = (artistMs[artist] ?? 0) + e.milliseconds;
    }
    dayMs[day] = (dayMs[day] ?? 0) + e.milliseconds;

    if (bestReplay == null ||
        e.plays > bestReplay.plays ||
        (e.plays == bestReplay.plays && e.milliseconds > bestReplayMs)) {
      bestReplay = ListeningReplay(e.track, DateTime.parse(day), e.plays);
      bestReplayMs = e.milliseconds;
    }

    if (yearly && e.milliseconds > 0) {
      final month = int.parse(day.substring(5, 7));
      final bucket = monthlyArtists.putIfAbsent(month, () => <String, int>{});
      for (final artist in _splitArtists(e.track.artist)) {
        bucket[artist] = (bucket[artist] ?? 0) + e.milliseconds;
        artistDays.putIfAbsent(artist, () => <String>{}).add(day);
        artistYearMs[artist] = (artistYearMs[artist] ?? 0) + e.milliseconds;
      }
      if (firstActiveDay == null || day.compareTo(firstActiveDay) < 0) {
        firstActiveDay = day;
        firstDayBest = e;
      } else if (day == firstActiveDay && firstDayBest != null) {
        if (e.plays > firstDayBest.plays ||
            (e.plays == firstDayBest.plays &&
                e.milliseconds > firstDayBest.milliseconds)) {
          firstDayBest = e;
        }
      }
    }
  }

  final tracks = <ListeningTotal>[
    for (final key in trackMs.keys)
      ListeningTotal(
        ListeningTrack(
          key: key,
          title: trackLatest[key]!.title,
          artist: trackLatest[key]!.artist,
          album: trackLatest[key]!.album,
          artwork: trackLatest[key]!.artwork ?? trackCover[key],
        ),
        trackMs[key]!,
        trackPlays[key]!,
      ),
  ]..sort((a, b) => b.milliseconds.compareTo(a.milliseconds));

  final covers = <String, String?>{
    for (final t in tracks) t.track.key: t.track.artwork,
  };

  final summary = ListeningSummary(
    milliseconds: tracks.fold(0, (sum, t) => sum + t.milliseconds),
    plays: tracks.fold(0, (sum, t) => sum + t.plays),
    tracks: tracks,
    artists: artistMs,
    days: dayMs,
  );

  final newArtistNames = !hasHistory
      ? null
      : {
          for (final entry in firstDays.entries)
            if (entry.value.compareTo(start) >= 0) entry.key,
        };

  ListeningReplay? resolvedReplay;
  if (bestReplay != null) {
    final rt = bestReplay.track;
    resolvedReplay = ListeningReplay(
      ListeningTrack(
        key: rt.key,
        title: rt.title,
        artist: rt.artist,
        album: rt.album,
        artwork: rt.artwork ?? covers[rt.key],
      ),
      bestReplay.day,
      bestReplay.plays,
    );
  }

  ListeningYearDetails? yearDetails;
  if (yearly) {
    final monthlyTop = <int, String>{};
    for (final m in monthlyArtists.entries) {
      String? best;
      for (final a in m.value.entries) {
        if (best == null || a.value > m.value[best]!) best = a.key;
      }
      if (best != null) monthlyTop[m.key] = best;
    }
    String? loyalArtist;
    var loyalDays = 0;
    var loyalTime = 0;
    for (final a in artistDays.entries) {
      final time = artistYearMs[a.key] ?? 0;
      if (a.value.length > loyalDays ||
          (a.value.length == loyalDays && time > loyalTime)) {
        loyalArtist = a.key;
        loyalDays = a.value.length;
        loyalTime = time;
      }
    }
    ListeningFirstPlay? firstPlay;
    if (firstDayBest != null && firstActiveDay != null) {
      final ft = firstDayBest.track;
      firstPlay = ListeningFirstPlay(
        ListeningTrack(
          key: ft.key,
          title: ft.title,
          artist: ft.artist,
          album: ft.album,
          artwork: ft.artwork ?? covers[ft.key],
        ),
        DateTime.parse(firstActiveDay),
      );
    }
    yearDetails = ListeningYearDetails(
      monthlyTopArtists: monthlyTop,
      loyalArtist: loyalArtist,
      loyalArtistDays: loyalDays,
      firstPlay: firstPlay,
    );
  }

  return ListeningRewind.compute(
    range: range,
    summary: summary,
    previousMilliseconds: previousMs,
    newArtistNames: newArtistNames,
    replay: resolvedReplay,
    year: yearDetails,
  );
}

final Stopwatch _listeningClock = Stopwatch()..start();

final ListeningRecorder listeningRecorder = ListeningRecorder(
  write: ListeningStatisticsStore.instance.add,
  elapsed: () => _listeningClock.elapsed,
  now: DateTime.now,
);
