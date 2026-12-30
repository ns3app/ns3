import '../models.dart';

/// Live library state used while evaluating a [SmartPlaylist].
class SmartPlaylistContext {
  final Set<String> likedIds;
  final Set<String> downloadedIds;
  final Set<String> localIds;
  final Map<String, TrackPlayStat> playStats;
  final int nowMs;

  SmartPlaylistContext({
    Set<String> likedIds = const {},
    Set<String> downloadedIds = const {},
    Set<String> localIds = const {},
    Map<String, TrackPlayStat> playStats = const {},
    int? nowMs,
  })  : likedIds = likedIds,
        downloadedIds = downloadedIds,
        localIds = localIds,
        playStats = playStats,
        nowMs = nowMs ?? DateTime.now().millisecondsSinceEpoch;
}

class SmartPlaylistTemplate {
  final String name;
  final String description;
  final List<SmartPlaylistRule> rules;
  final bool matchAll;
  final String sortBy;
  final bool descending;
  final int limit;

  const SmartPlaylistTemplate({
    required this.name,
    required this.description,
    this.rules = const [],
    this.matchAll = true,
    this.sortBy = 'title',
    this.descending = false,
    this.limit = 100,
  });
}

/// Pure evaluator for rule-based smart playlists.
class SmartPlaylistService {
  const SmartPlaylistService();

  static const SmartPlaylistService instance = SmartPlaylistService();

  static const List<SmartPlaylistTemplate> templates = [
    SmartPlaylistTemplate(
      name: 'Recently played',
      description: 'Songs played in the last 14 days',
      rules: [
        SmartPlaylistRule(
          field: 'lastPlayedDays',
          operator: 'within',
          value: '14',
        ),
      ],
      sortBy: 'lastPlayed',
      descending: true,
      limit: 50,
    ),
    SmartPlaylistTemplate(
      name: 'Most played',
      description: 'Your all-time favourites by play count',
      rules: [
        SmartPlaylistRule(field: 'playCount', operator: 'gte', value: '1'),
      ],
      sortBy: 'playCount',
      descending: true,
      limit: 50,
    ),
    SmartPlaylistTemplate(
      name: 'Never played',
      description: 'Songs in your library with no plays yet',
      rules: [
        SmartPlaylistRule(field: 'lastPlayedDays', operator: 'never'),
      ],
      sortBy: 'title',
      limit: 100,
    ),
    SmartPlaylistTemplate(
      name: 'Forgotten favourites',
      description: 'Liked songs not played in the last 30 days',
      rules: [
        SmartPlaylistRule(field: 'liked', operator: 'is', value: 'true'),
        SmartPlaylistRule(
          field: 'lastPlayedDays',
          operator: 'older_than',
          value: '30',
        ),
      ],
      sortBy: 'lastPlayed',
      limit: 50,
    ),
    SmartPlaylistTemplate(
      name: 'Downloaded',
      description: 'Tracks available offline',
      rules: [
        SmartPlaylistRule(field: 'downloaded', operator: 'is', value: 'true'),
      ],
      sortBy: 'title',
      limit: 200,
    ),
    SmartPlaylistTemplate(
      name: 'Local files',
      description: 'Music scanned from this device',
      rules: [
        SmartPlaylistRule(field: 'local', operator: 'is', value: 'true'),
      ],
      sortBy: 'title',
      limit: 200,
    ),
    SmartPlaylistTemplate(
      name: 'Clean versions',
      description: 'Tracks without explicit metadata',
      rules: [
        SmartPlaylistRule(field: 'explicit', operator: 'is', value: 'false'),
      ],
      sortBy: 'title',
      limit: 100,
    ),
    SmartPlaylistTemplate(
      name: 'Short songs',
      description: 'Tracks under 3 minutes',
      rules: [
        SmartPlaylistRule(
          field: 'durationMinutes',
          operator: 'lte',
          value: '3',
        ),
      ],
      sortBy: 'duration',
      limit: 100,
    ),
  ];

  List<Track> evaluate(
    SmartPlaylist playlist,
    Iterable<Track> pool,
    SmartPlaylistContext context,
  ) {
    final unique = <String, Track>{};
    for (final track in pool) {
      if (track.id.isEmpty) continue;
      final key = '${track.source}|${track.id}';
      unique.putIfAbsent(key, () => track);
    }
    final matched = unique.values.where((track) {
      if (playlist.rules.isEmpty) return true;
      if (playlist.matchAll) {
        return playlist.rules.every(
          (rule) => _matchesRule(rule, track, context),
        );
      }
      return playlist.rules.any(
        (rule) => _matchesRule(rule, track, context),
      );
    }).toList();

    matched.sort((a, b) {
      final result = _compare(playlist.sortBy, a, b, context);
      return playlist.descending ? -result : result;
    });
    final limit = playlist.limit;
    if (limit > 0 && matched.length > limit) {
      return matched.take(limit).toList(growable: false);
    }
    return matched;
  }

  int _compare(
    String sortBy,
    Track a,
    Track b,
    SmartPlaylistContext context,
  ) {
    final sa = context.playStats[a.id] ?? const TrackPlayStat();
    final sb = context.playStats[b.id] ?? const TrackPlayStat();
    switch (_normalizeField(sortBy)) {
      case 'artist':
        return a.artists.toLowerCase().compareTo(b.artists.toLowerCase());
      case 'album':
        return a.albumName.toLowerCase().compareTo(b.albumName.toLowerCase());
      case 'play_count':
        return sa.playCount.compareTo(sb.playCount);
      case 'last_played':
        return sa.lastPlayedMs.compareTo(sb.lastPlayedMs);
      case 'skip_count':
        return sa.skipCount.compareTo(sb.skipCount);
      case 'duration':
        return a.durationMs.compareTo(b.durationMs);
      case 'release_date':
        return a.releaseDate.compareTo(b.releaseDate);
      case 'title':
      default:
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    }
  }

  bool _matchesRule(
    SmartPlaylistRule rule,
    Track track,
    SmartPlaylistContext context,
  ) {
    final field = _normalizeField(rule.field);
    final op = rule.operator.trim().toLowerCase();
    final value = rule.value.trim();
    final stat = context.playStats[track.id] ?? const TrackPlayStat();

    switch (field) {
      case 'title':
        return _textMatch(track.name, op, value);
      case 'artist':
        return _textMatch(track.artists, op, value);
      case 'album':
        return _textMatch(track.albumName, op, value);
      case 'album_artist':
        return _textMatch(track.albumArtist, op, value);
      case 'genre':
        return _textMatch(track.genre, op, value);
      case 'isrc':
        return _textMatch(track.isrc, op, value.replaceAll(' ', ''));
      case 'label':
        return _textMatch(track.label, op, value);
      case 'composer':
        return _textMatch(track.composer, op, value);
      case 'comment':
        return _textMatch(track.comment, op, value);
      case 'liked':
        return _boolMatch(
          context.likedIds.contains(track.id),
          op,
          value,
        );
      case 'downloaded':
        return _boolMatch(
          context.downloadedIds.contains(track.id),
          op,
          value,
        );
      case 'local':
        return _boolMatch(
          context.localIds.contains(track.id) || track.filePath.isNotEmpty,
          op,
          value,
        );
      case 'explicit':
      case 'is_explicit':
        return _boolMatch(track.explicit, op, value);
      case 'play_count':
        return _numberMatch(stat.playCount, op, value);
      case 'completed_count':
        return _numberMatch(stat.completedCount, op, value);
      case 'skip_count':
        return _numberMatch(stat.skipCount, op, value);
      case 'duration_minutes':
        return _numberMatch(track.durationMs / 60000.0, op, value);
      case 'release_year':
        final year = int.tryParse(
              RegExp(r'^\d{4}')
                      .firstMatch(track.releaseDate.trim())
                      ?.group(0) ??
                  '',
            ) ??
            0;
        return _numberMatch(year.toDouble(), op, value);
      case 'last_played_days':
        final last = stat.lastPlayedMs;
        if (op == 'never' || op == 'not_played') return last <= 0;
        if (op == 'played' || op == 'ever') return last > 0;
        final days = double.tryParse(value);
        if (days == null) return false;
        if (op == 'within') {
          if (last <= 0) return false;
          return context.nowMs - last <= days * 86400000.0;
        }
        if (op == 'older_than' || op == 'before') {
          return last <= 0 || context.nowMs - last > days * 86400000.0;
        }
        if (last <= 0) return false;
        final ageDays = (context.nowMs - last) / 86400000.0;
        return _numberMatch(ageDays, op, value);
      default:
        return false;
    }
  }

  String _normalizeField(String field) {
    return field
        .trim()
        .replaceAllMapped(
          RegExp(r'(?<=[a-z0-9])([A-Z])'),
          (match) => '_${match.group(1)}',
        )
        .toLowerCase();
  }

  bool _textMatch(String source, String op, String value) {
    final haystack = source.toLowerCase();
    final needle = value.toLowerCase();
    switch (op) {
      case 'contains':
      case 'has':
      case 'includes':
        return needle.isEmpty || haystack.contains(needle);
      case 'not_contains':
      case 'excludes':
        return needle.isNotEmpty && !haystack.contains(needle);
      case 'equals':
      case 'eq':
      case 'is':
      case '==':
        return haystack == needle;
      case 'not_equals':
      case 'ne':
      case 'is_not':
      case '!=':
        return haystack != needle;
      case 'starts_with':
      case 'starts':
        return haystack.startsWith(needle);
      case 'ends_with':
      case 'ends':
        return haystack.endsWith(needle);
      case 'is_empty':
      case 'empty':
        return source.trim().isEmpty;
      case 'is_not_empty':
      case 'not_empty':
        return source.trim().isNotEmpty;
      case 'matches':
        try {
          return needle.isNotEmpty &&
              RegExp(needle, caseSensitive: false).hasMatch(source);
        } catch (_) {
          return false;
        }
      default:
        return false;
    }
  }

  bool _parseBool(String value) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'false' || normalized == '0' || normalized == 'no') {
      return false;
    }
    return true;
  }

  bool _boolMatch(bool source, String op, String value) {
    final expected = _parseBool(value);
    switch (op) {
      case 'is':
      case 'equals':
      case 'eq':
      case '==':
        return source == expected;
      case 'is_not':
      case 'not_equals':
      case 'ne':
      case '!=':
        return source != expected;
      default:
        return source == expected;
    }
  }

  bool _numberMatch(num source, String op, String value) {
    final target = double.tryParse(value);
    if (target == null) return false;
    switch (op) {
      case 'gte':
      case '>=':
      case 'at_least':
        return source >= target;
      case 'lte':
      case '<=':
      case 'at_most':
        return source <= target;
      case 'gt':
      case '>':
        return source > target;
      case 'lt':
      case '<':
        return source < target;
      case 'eq':
      case 'equals':
      case '==':
        return (source - target).abs() < 0.000001;
      case 'not_equals':
      case 'ne':
      case '!=':
        return (source - target).abs() >= 0.000001;
      default:
        return false;
    }
  }
}
