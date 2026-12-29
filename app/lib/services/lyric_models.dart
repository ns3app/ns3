/// Data models for line-, word- and syllable-level synchronized lyrics,
/// including Apple TTML concepts: vocal roles (lead / background),
/// singing agents (duet / multi-vocalist tracks), song sections, line keys,
/// and inline translation / romanization tracks.
library;

/// Granularity declared by the source file (`itunes:timing`).
///
/// Apple's spec only defines `none`, `line`, `word`. A syllable-synced file
/// declares `word` — the distinction is made per-word by inspecting
/// [LyricWord.syllables]. The extra [syllable] value is a semantic
/// convenience for callers that want to force syllable treatment.
enum LyricTiming {
  /// Plain, unsynchronized lyrics.
  none,

  /// One timestamp per line.
  line,

  /// One timestamp per word.
  word,

  /// One timestamp per syllable (finest karaoke sweep).
  syllable,
}

/// Vocal role of a lyric line (`ttm:role`).
enum LyricRole {
  /// Main vocal — drives the active-line highlight and auto-scroll.
  lead,

  /// Background / ad-lib vocal (`ttm:role="x-bg"`). Rendered smaller and
  /// offset, allowed to animate concurrently with the lead line, and
  /// excluded from per-word emphasis per Apple's rule.
  background,
}

/// A single timed syllable inside a word.
///
/// Apple's syllable-synced files emit these as flat sibling `<span>`s,
/// grouped by whitespace: no space between spans = parts of the same word,
/// one literal space = a new word starts. `endMs` is always resolved by the
/// parser before construction — there is no "unset" state here.
class LyricSyllable {
  final String text;
  final int startMs;
  final int endMs;

  const LyricSyllable({
    required this.text,
    required this.startMs,
    required this.endMs,
  });

  int get durationMs => endMs - startMs;

  LyricSyllable copyWith({String? text, int? startMs, int? endMs}) =>
      LyricSyllable(
        text: text ?? this.text,
        startMs: startMs ?? this.startMs,
        endMs: endMs ?? this.endMs,
      );

  @override
  String toString() => 'LyricSyllable("$text" @$startMs-$endMs)';
}

/// A single timed word.
///
/// For syllable-synced Apple TTML, [syllables] holds one entry per timed
/// `<span>` that contributed to this word. For line-synced / plain / LRC
/// sources it stays empty. `isSyllabic` distinguishes the two.
class LyricWord {
  final String text;
  final int startMs;
  final int endMs;

  /// One entry per timed `<span>` contributing to this word.
  ///
  /// - Syllable-synced TTML: `syllables.length >= 1` (usually 2–4).
  /// - Word-synced TTML / Enhanced LRC: one syllable with the word's own
  ///   timing (or empty if the parser chose not to synthesize one).
  /// - Interpolated words: empty.
  final List<LyricSyllable> syllables;

  const LyricWord({
    required this.text,
    required this.startMs,
    required this.endMs,
    this.syllables = const [],
  });

  /// True when this word has more than one timed syllable. The renderer's
  /// emphasis gate uses this: multi-syllable words are typically `.none`
  /// and hand off to the syllable-lift animation.
  bool get isSyllabic => syllables.length > 1;

  int get durationMs => endMs - startMs;

  LyricWord copyWith({
    String? text,
    int? startMs,
    int? endMs,
    List<LyricSyllable>? syllables,
  }) =>
      LyricWord(
        text: text ?? this.text,
        startMs: startMs ?? this.startMs,
        endMs: endMs ?? this.endMs,
        syllables: syllables ?? this.syllables,
      );

  @override
  String toString() =>
      'LyricWord("$text" @$startMs-$endMs, ${syllables.length} syl)';
}

/// One lyric line.
///
/// For Apple TTML sources this carries:
/// - [role]: lead vs. background (`ttm:role="x-bg"`).
/// - [agentId]: singer for duet layouts (`ttm:agent` / `xml:id`).
/// - [section]: `itunes:songPart` from the enclosing `<div>`.
/// - [key]: `itunes:key` — the link target for sidecar translations.
/// - [lang]: `xml:lang` on the `<p>` — used by the emphasis gate
///   (Arabic/Hebrew/Chinese/Japanese have no emphasis capability).
class LyricLine {
  final int startMs;
  final int endMs;
  final String text;
  final List<LyricWord> words;
  final bool isInstrumentalGap;
  final LyricRole role;
  final String? agentId;
  final String? section;
  final String? key;
  final String? lang;

  const LyricLine({
    required this.startMs,
    required this.endMs,
    required this.text,
    required this.words,
    this.isInstrumentalGap = false,
    this.role = LyricRole.lead,
    this.agentId,
    this.section,
    this.key,
    this.lang,
  });

  bool get isBlank => text.trim().isEmpty;
  bool get isBackground => role == LyricRole.background;
  bool get isLead => role == LyricRole.lead;
  bool get hasSection => section != null && section!.isNotEmpty;
  bool get hasKey => key != null && key!.isNotEmpty;

  /// True when the line overlaps [other] in time — used to let background
  /// vocals animate at the same moment as the lead line.
  bool overlaps(LyricLine other) =>
      startMs < other.endMs && other.startMs < endMs;

  /// True when at least one word carries multiple timed syllables.
  bool get hasSyllables => words.any((w) => w.isSyllabic);

  LyricLine copyWith({
    int? startMs,
    int? endMs,
    String? text,
    List<LyricWord>? words,
    bool? isInstrumentalGap,
    LyricRole? role,
    String? agentId,
    String? section,
    String? key,
    String? lang,
  }) =>
      LyricLine(
        startMs: startMs ?? this.startMs,
        endMs: endMs ?? this.endMs,
        text: text ?? this.text,
        words: words ?? this.words,
        isInstrumentalGap: isInstrumentalGap ?? this.isInstrumentalGap,
        role: role ?? this.role,
        agentId: agentId ?? this.agentId,
        section: section ?? this.section,
        key: key ?? this.key,
        lang: lang ?? this.lang,
      );
}

/// Complete lyrics bundle for a track.
class SyncedLyrics {
  final List<LyricLine> lines;
  final bool isSynced;
  final String source;
  final bool isInstrumental;

  /// Timing granularity declared by the source.
  final LyricTiming timing;

  /// Singer registry from `<ttm:agent xml:id="...">`, in document order.
  /// Values are display labels when the source provides them, else the id.
  final Map<String, String> agents;

  /// Inline `ttm:role="x-translation"` spans, keyed by line `itunes:key`
  /// (or `L{n}` fallback if the `<p>` has no key). One entry per xml:lang,
  /// e.g. `translations['L1']!['en'] == 'The Story You Don\'t Know'`.
  final Map<String, Map<String, String>> translations;

  /// Inline `ttm:role="x-roman"` spans, keyed by line `itunes:key`
  /// (or `L{n}` fallback). e.g. `romanizations['L1'] == 'kimi no shiranai'`.
  final Map<String, String> romanizations;

  const SyncedLyrics({
    this.lines = const [],
    this.isSynced = false,
    this.source = '',
    this.isInstrumental = false,
    this.timing = LyricTiming.line,
    this.agents = const {},
    this.translations = const {},
    this.romanizations = const {},
  });

  bool get hasLyrics => lines.any((l) => !l.isInstrumentalGap && !l.isBlank);

  bool get hasWordTimings =>
      isSynced &&
      (timing == LyricTiming.word || timing == LyricTiming.syllable) &&
      lines.any((l) => l.words.isNotEmpty);

  /// The reliable signal for "syllable-synced": `itunes:timing` only ever
  /// says `word`, so syllable granularity must be detected from the data.
  bool get hasSyllableTimings =>
      isSynced && lines.any((l) => l.words.any((w) => w.syllables.length > 1));

  /// True when any line is flagged `ttm:role="x-bg"`.
  bool get hasBackgroundVocals => lines.any((l) => l.isBackground);

  /// Ordered, de-duplicated lead agents — two or more means a duet layout.
  List<String> get leadAgents {
    final out = <String>[];
    for (final l in lines) {
      final id = l.agentId;
      if (l.isLead && id != null && !out.contains(id)) out.add(id);
    }
    return out;
  }

  bool get isDuet => leadAgents.length > 1;

  /// 0-based column for duet layout; always 0 for solo tracks.
  int agentColumn(String? agentId) {
    final cols = leadAgents;
    if (cols.length < 2 || agentId == null) return 0;
    final idx = cols.indexOf(agentId);
    return idx < 0 ? 0 : idx.clamp(0, 1);
  }

  String get plainText => lines
      .where((l) => !l.isInstrumentalGap && !l.isBlank)
      .map((l) => l.text)
      .join('\n')
      .trim();

  /// Lead lines only, in order — used for share sheets and romanization so
  /// background ad-libs never shift the aligned secondary text.
  List<LyricLine> get leadLines =>
      lines.where((l) => l.isLead && !l.isInstrumentalGap).toList();

  /// Serialize these lyrics to standard / enhanced LRC text.
  ///
  /// Line-level timestamps are used for plain or line-synced lyrics;
  /// word-synced lyrics additionally emit `<mm:ss.xx>` word tags so an
  /// external player can still animate karaoke-style timing. Unsynced lyrics
  /// are written as plain text lines.
  String toLrc() {
    if (!isSynced) {
      return lines
              .where((l) => !l.isInstrumentalGap && !l.isBlank)
              .map((l) => l.text.trim())
              .where((text) => text.isNotEmpty)
              .join('\n') +
          '\n';
    }
    final buffer = StringBuffer();
    for (final line in lines) {
      if (line.isBlank) continue;
      final stamp = _lrcTimestamp(line.startMs);
      buffer.write('[$stamp]');
      if (hasWordTimings && line.words.length > 1) {
        for (var i = 0; i < line.words.length; i++) {
          final word = line.words[i];
          final wordText = word.text.trim();
          if (wordText.isEmpty) continue;
          buffer.write('<${_lrcTimestamp(word.startMs)}>$wordText');
          if (i < line.words.length - 1) buffer.write(' ');
        }
      } else {
        buffer.write(line.text.trim());
      }
      buffer.writeln();
    }
    return buffer.toString();
  }

  static String _lrcTimestamp(int ms) {
    final clamped = ms < 0 ? 0 : ms;
    final minutes = clamped ~/ 60000;
    final seconds = (clamped % 60000) ~/ 1000;
    final centis = ((clamped % 1000) / 10).floor();
    final m = minutes.toString().padLeft(2, '0');
    final s = seconds.toString().padLeft(2, '0');
    final c = centis.toString().padLeft(2, '0');
    return '$m:$s.$c';
  }

  /// Look up a translation for [line] in [language], or `null` if absent.
  String? translationFor(LyricLine line, String language) {
    final k = line.key;
    if (k == null) return null;
    return translations[k]?[language];
  }

  /// Look up a romanization for [line], or `null` if absent.
  String? romanizationFor(LyricLine line) {
    final k = line.key;
    if (k == null) return null;
    return romanizations[k];
  }

  SyncedLyrics copyWith({
    List<LyricLine>? lines,
    bool? isSynced,
    String? source,
    bool? isInstrumental,
    LyricTiming? timing,
    Map<String, String>? agents,
    Map<String, Map<String, String>>? translations,
    Map<String, String>? romanizations,
  }) =>
      SyncedLyrics(
        lines: lines ?? this.lines,
        isSynced: isSynced ?? this.isSynced,
        source: source ?? this.source,
        isInstrumental: isInstrumental ?? this.isInstrumental,
        timing: timing ?? this.timing,
        agents: agents ?? this.agents,
        translations: translations ?? this.translations,
        romanizations: romanizations ?? this.romanizations,
      );
}
