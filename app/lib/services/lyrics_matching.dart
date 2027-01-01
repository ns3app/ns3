import 'lyric_models.dart';

/// Format / timing fallback ladder (exact order: `ttml > elrc > lrc > plain`).
enum LyricTimingRank {
  empty(0),
  instrumental(1),
  plain(2),
  lrc(3),
  elrc(4),
  ttml(5);

  const LyricTimingRank(this.value);
  final int value;

  bool operator >(LyricTimingRank other) => value > other.value;
  bool operator <(LyricTimingRank other) => value < other.value;
}

/// Pure-Dart lyrics normalization, matching and scoring helpers and
/// `lrclib.rs` candidate selection logic.
class LyricsMatching {
  const LyricsMatching._();

  static final RegExp _controlNoiseRegex =
      RegExp(r'[\u200E\u200F\u202A-\u202E\uFEFF]');

  static final RegExp _nonWordKeepRegex =
      RegExp(r'[^\p{L}\p{N}\s/\\_\-|.&+]+', unicode: true);

  static final RegExp _sepToSpaceRegex = RegExp(r'[/\\_\-|.&+]+');

  static final RegExp _combiningMarksRegex = RegExp(
    r'[\u0300-\u036F\u1AB0-\u1AFF\u1DC0-\u1DFF\u20D0-\u20FF\uFE20-\uFE2F]',
  );

  static final List<RegExp> _simplifyPatterns = [
    r'\s*\(feat\.?.*?\)',
    r'\s*\(ft\.?.*?\)',
    r'\s*\(featuring.*?\)',
    r'\s*\(with.*?\)',
    r'\s*-\s*Remaster(ed)?.*$',
    r'\s*-\s*\d{4}\s*Remaster.*$',
    r'\s*\(Remaster(ed)?.*?\)',
    r'\s*\(Deluxe.*?\)',
    r'\s*\(Bonus.*?\)',
    r'\s*\(Live.*?\)',
    r'\s*\(Acoustic.*?\)',
    r'\s*\(Radio Edit\)',
    r'\s*\(Single Version\)',
    // ns3/YouTube/Bollywood version noise tags (safe across non-Latin titles).
    r'\s*[\(\[][^\)\]]*(?:from\s+"|official|lyric|lyrical|audio|video|slowed|reverb|4k|hd|full\s*song|ost|coke\s*studio)[^\)\]]*[\)\]]',
    r'\s*\|.*$',
    r'\s*[-–—]\s*(?:from|single|official|lyrical|full\s*song|audio|video|ost|coke\s*studio).*$',
  ].map((p) => RegExp(p, caseSensitive: false)).toList(growable: false);

  static final RegExp _instrumentalRegex = RegExp(
    r'(?:^|[\s\[(\-])(?:instrumental|inst\.?)(?:[\s\])]|$)',
    caseSensitive: false,
  );

  static final RegExp _isrcRegex = RegExp(r'^[A-Z0-9]{12}$');

  static final RegExp _artistNoiseWords = RegExp(
    r'\b(?:feat|ft|featuring|with|and)\b',
    caseSensitive: false,
  );

  /// Only standard 12-char alphanumeric ISRCs are allowed into URL paths.
  static String? isrcPath(String raw) {
    final normalized = raw.trim().toUpperCase();
    return _isrcRegex.hasMatch(normalized) ? normalized : null;
  }

  /// Simplified title normalization preserving Unicode letters & numbers.
  static String normalizeTitle(String value) => _normalized(value, false);

  /// Loose artist normalization with diacritic & ligature folding.
  static String normalizeLooseArtist(String value) => _normalized(value, true);

  static String _normalized(String value, bool artist) {
    var text = value.replaceAll(_controlNoiseRegex, '').trim().toLowerCase();
    if (artist) {
      text = _foldLatin(text);
    }
    text = text.replaceAll(_nonWordKeepRegex, '');
    text = text.replaceAll(_sepToSpaceRegex, ' ');
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static const Map<String, String> _foldMap = {
    'đ': 'dj',
    'ß': 'ss',
    'æ': 'ae',
    'œ': 'oe',
    'ø': 'o',
    'ł': 'l',
    'à': 'a',
    'á': 'a',
    'â': 'a',
    'ã': 'a',
    'ä': 'a',
    'å': 'a',
    'ā': 'a',
    'ă': 'a',
    'ą': 'a',
    'è': 'e',
    'é': 'e',
    'ê': 'e',
    'ë': 'e',
    'ē': 'e',
    'ĕ': 'e',
    'ė': 'e',
    'ę': 'e',
    'ě': 'e',
    'ì': 'i',
    'í': 'i',
    'î': 'i',
    'ï': 'i',
    'ī': 'i',
    'ĭ': 'i',
    'į': 'i',
    'ı': 'i',
    'ò': 'o',
    'ó': 'o',
    'ô': 'o',
    'õ': 'o',
    'ö': 'o',
    'ō': 'o',
    'ŏ': 'o',
    'ő': 'o',
    'ù': 'u',
    'ú': 'u',
    'û': 'u',
    'ü': 'u',
    'ū': 'u',
    'ŭ': 'u',
    'ů': 'u',
    'ű': 'u',
    'ų': 'u',
    'ý': 'y',
    'ÿ': 'y',
    'ñ': 'n',
    'ç': 'c',
    'ć': 'c',
    'č': 'c',
    'ś': 's',
    'š': 's',
    'ź': 'z',
    'ż': 'z',
    'ž': 'z',
    'ř': 'r',
    'ď': 'd',
    'ť': 't',
    'ń': 'n',
    'ň': 'n',
    'ğ': 'g',
    'ş': 's',
    'ș': 's',
    'ț': 't',
  };

  static String _foldLatin(String input) {
    final stripped = input.replaceAll(_combiningMarksRegex, '');
    final out = StringBuffer();
    for (final rune in stripped.runes) {
      final ch = String.fromCharCode(rune);
      out.write(_foldMap[ch] ?? ch);
    }
    return out.toString();
  }

  /// Strips edition/feature tags and normalizes the title for matching.
  static String simplifyTrack(String value) {
    var out = value.replaceAll(_controlNoiseRegex, '');
    for (final pattern in _simplifyPatterns) {
      out = out.replaceAll(pattern, '');
    }
    final norm = normalizeTitle(out.trim());
    return norm.isEmpty ? out.trim() : norm;
  }

  /// Extracts the primary credited artist using standard separator order.
  static String primaryArtist(String value) {
    final cleaned = value.replaceAll(_controlNoiseRegex, '');
    final lowered = cleaned.toLowerCase();
    for (final sep in const [
      ', ',
      '; ',
      ' & ',
      ' feat. ',
      ' ft. ',
      ' featuring ',
      ' with ',
      ' × ',
      ' x ',
      '، ',
    ]) {
      final idx = lowered.indexOf(sep);
      if (idx > 0 && idx <= cleaned.length) {
        return cleaned.substring(0, idx).trim();
      }
    }
    return cleaned.trim();
  }

  /// Sorted normalized words across all credited artists (ignoring connectors).
  static List<String> artistWordList(String value) {
    final norm = normalizeLooseArtist(value).replaceAll(_artistNoiseWords, ' ');
    final words = norm.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList()
      ..sort();
    return words;
  }

  static bool containsWords(String haystack, String needle) {
    final h = haystack.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final n = needle.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (n.isEmpty || n.length > h.length) return false;
    for (var i = 0; i <= h.length - n.length; i++) {
      var all = true;
      for (var j = 0; j < n.length; j++) {
        if (h[i + j] != n[j]) {
          all = false;
          break;
        }
      }
      if (all) return true;
    }
    return false;
  }

  static bool titlesMatch(
    String candidate,
    String expected, {
    bool decorated = false,
  }) {
    final c = simplifyTrack(candidate).toLowerCase().trim();
    final e = simplifyTrack(expected).toLowerCase().trim();
    if (c.isEmpty || e.isEmpty) return false;
    return c == e || (decorated && containsWords(c, e));
  }

  static bool artistsMatch(String candidate, String expected) {
    final eNorm = normalizeLooseArtist(primaryArtist(expected));
    if (eNorm.isEmpty) return true;
    final cNorm = normalizeLooseArtist(primaryArtist(candidate));
    final cWords = cNorm.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList()
      ..sort();
    final eWords = eNorm.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList()
      ..sort();
    if (cWords.length != eWords.length) return false;
    for (var i = 0; i < cWords.length; i++) {
      if (cWords[i] != eWords[i]) return false;
    }
    return true;
  }

  /// Preserves every collaborator (used for `lrc.red` exact recording match).
  static bool artistsMatchAll(String candidate, String expected) {
    final e = artistWordList(expected);
    if (e.isEmpty) return true;
    final c = artistWordList(candidate);
    if (c.length != e.length) return false;
    for (var i = 0; i < c.length; i++) {
      if (c[i] != e[i]) return false;
    }
    return true;
  }

  static bool durationMatches(
    double candidateSec,
    double expectedSec, {
    double tolerance = 10.0,
  }) {
    return candidateSec <= 0.0 ||
        expectedSec <= 0.0 ||
        (candidateSec - expectedSec).abs() <= tolerance;
  }

  static bool artistInTitle(String candidateTitle, String artist) {
    final expected = normalizeLooseArtist(primaryArtist(artist));
    if (expected.isEmpty) return false;
    return containsWords(normalizeLooseArtist(candidateTitle), expected);
  }

  static bool isLikelyInstrumental(String title) =>
      _instrumentalRegex.hasMatch(title.trim());

  /// Candidate score: title (50) + artist (60) + duration (20).
  static int score({
    required String candidateTitle,
    required String candidateArtist,
    required double candidateDurationSec,
    required String title,
    required String artist,
    required double durationSec,
  }) {
    final t = simplifyTrack(title).toLowerCase().trim();
    final ct = simplifyTrack(candidateTitle).toLowerCase().trim();
    final a = primaryArtist(artist).toLowerCase().trim();
    final ca = primaryArtist(candidateArtist).toLowerCase().trim();

    int part(String c, String e, int weight) {
      if (e.isEmpty) return 0;
      if (c == e) return weight;
      if (c.contains(e) || e.contains(c)) return weight ~/ 2;
      return 0;
    }

    final durBonus = (durationSec > 0 &&
            candidateDurationSec > 0 &&
            (candidateDurationSec - durationSec).abs() <= 10.0)
        ? 20
        : 0;
    return part(ct, t, 50) + part(ca, a, 60) + durBonus;
  }

  static double clockDuration(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 0.0;
    var total = 0;
    for (final segment in trimmed.split(':')) {
      final value = int.tryParse(segment.trim());
      if (value == null || value < 0) return 0.0;
      total = total * 60 + value;
    }
    return total.toDouble();
  }

  /// Strict title + artist + duration match used across providers.
  static bool matchesTrack({
    required String candidateTitle,
    required String candidateArtist,
    required double candidateDurationSec,
    required String title,
    required String artist,
    required double durationSec,
    bool decoratedTitle = false,
    bool allowArtistInTitle = false,
  }) {
    if (!titlesMatch(candidateTitle, title, decorated: decoratedTitle)) {
      return false;
    }
    final artistOk = artistsMatch(candidateArtist, artist) ||
        (allowArtistInTitle && artistInTitle(candidateTitle, artist));
    if (!artistOk) return false;
    return durationMatches(candidateDurationSec, durationSec);
  }

  /// Selects the highest-scoring allowed candidate (stable on ties).
  static T? selectBest<T>(
    Iterable<T> candidates, {
    required ({
      String title,
      String artist,
      double durationSec,
      bool allowed,
    }) Function(T item) fields,
    required String title,
    required String artist,
    required double durationSec,
  }) {
    T? best;
    var bestScore = -1;
    for (final item in candidates) {
      final f = fields(item);
      if (!f.allowed) continue;
      final s = score(
        candidateTitle: f.title,
        candidateArtist: f.artist,
        candidateDurationSec: f.durationSec,
        title: title,
        artist: artist,
        durationSec: durationSec,
      );
      if (s > bestScore) {
        best = item;
        bestScore = s;
      }
    }
    return best;
  }

  /// LRCLIB selector: prefers synced over plain among matched rows.
  static Map<String, dynamic>? selectLrcLib(
    List<dynamic> rawResults, {
    required String query,
    required String track,
    required String artist,
    required double durationSec,
    bool preferUrdu = false,
  }) {
    final urduRe = RegExp(
      r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
    );
    Map<String, dynamic>? bestSynced;
    var bestSyncedScore = -1e9;
    Map<String, dynamic>? bestPlain;
    var bestPlainScore = -1e9;

    for (final raw in rawResults) {
      if (raw is! Map) continue;
      final map = Map<String, dynamic>.from(raw);
      final candDur = (map['duration'] as num?)?.toDouble() ?? 0.0;
      if (!durationMatches(candDur, durationSec)) continue;

      final candTitle = '${map['trackName'] ?? map['name'] ?? ''}'.trim();
      final candArtist = '${map['artistName'] ?? ''}'.trim();
      final ok = (track.trim().isNotEmpty || artist.trim().isNotEmpty)
          ? (titlesMatch(candTitle, track) && artistsMatch(candArtist, artist))
          : (containsWords(
                normalizeLooseArtist(query),
                normalizeLooseArtist(simplifyTrack(candTitle)),
              ) &&
              containsWords(
                normalizeLooseArtist(query),
                normalizeLooseArtist(primaryArtist(candArtist)),
              ));
      if (!ok) continue;

      final syncedStr = '${map['syncedLyrics'] ?? ''}'.trim();
      final plainStr = '${map['plainLyrics'] ?? ''}'.trim();
      var s = score(
        candidateTitle: candTitle,
        candidateArtist: candArtist,
        candidateDurationSec: candDur,
        title: track,
        artist: artist,
        durationSec: durationSec,
      ).toDouble();
      if (durationSec > 0 && candDur > 0) {
        s -= (candDur - durationSec).abs() * 0.5;
      }
      if (preferUrdu &&
          urduRe.hasMatch(syncedStr.isNotEmpty ? syncedStr : plainStr)) {
        s += 40.0;
      }

      if (syncedStr.isNotEmpty) {
        if (s > bestSyncedScore) {
          bestSyncedScore = s;
          bestSynced = map;
        }
      } else if (plainStr.isNotEmpty) {
        if (s > bestPlainScore) {
          bestPlainScore = s;
          bestPlain = map;
        }
      }
    }
    return bestSynced ?? bestPlain;
  }

  /// Ranks a [SyncedLyrics] bundle using exact `ttml > elrc > lrc > plain`.
  static LyricTimingRank timingRank(SyncedLyrics lyrics) {
    if (lyrics.isInstrumental) return LyricTimingRank.instrumental;
    if (lyrics.isSynced) {
      final isTtml = lyrics.source.toUpperCase().contains('TTML') ||
          lyrics.timing == LyricTiming.syllable ||
          lyrics.lines.any(
            (l) =>
                l.hasSyllables ||
                l.isBackground ||
                l.agentId != null ||
                l.hasSection,
          );
      if (isTtml) return LyricTimingRank.ttml;
      if (lyrics.timing == LyricTiming.word || lyrics.hasWordTimings) {
        return LyricTimingRank.elrc;
      }
      if (lyrics.lines.isNotEmpty) return LyricTimingRank.lrc;
    }
    if (lyrics.lines.any((l) => l.text.trim().isNotEmpty && !l.isInstrumentalGap)) {
      return LyricTimingRank.plain;
    }
    return LyricTimingRank.empty;
  }

  /// True when raw text contains real lyric words (not solely blank/markers).
  static bool hasUsableContent(String raw) {
    for (final line in raw.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      if (RegExp(r'^\[(?:ti|ar|al|au|by|offset|re|ve|length|id):', caseSensitive: false)
          .hasMatch(t)) {
        continue;
      }
      final stripped = t
          .replaceAll(RegExp(r'\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]'), '')
          .replaceAll(RegExp(r'</?\d{1,3}:\d{2}(?:[.:]\d{1,3})?>'), '')
          .trim();
      if (stripped.isNotEmpty &&
          !RegExp(r'^[♪♫\s.\-•]+$').hasMatch(stripped) &&
          !RegExp(r'^\[?instrumental\]?$', caseSensitive: false)
              .hasMatch(stripped)) {
        return true;
      }
    }
    return false;
  }
}
