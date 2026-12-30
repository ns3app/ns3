/// Dependency-free parser for Apple / iTunes Music TTML lyrics.
///
/// Follows Apple's published delivery spec and the AMLL TTML specification:
///
/// - `itunes:timing` is `none`, `line`, or `word`. There is **no**
///   `syllable` value — syllable-synced files declare `word` and encode
///   syllables as flat sibling `<span>` elements.
/// - Word / syllable boundaries are encoded by the **whitespace between
///   spans**: no space = parts of the same word; one literal space = a new
///   word starts. The tokenizer preserves whitespace-only text nodes
///   specifically so this signal survives.
/// - `<p>` is the line unit. `<br/>` is not part of Apple's spec (their
///   validator refuses it); the parser handles it leniently but does not
///   rely on it.
/// - `ttm:role="x-bg"` wraps background-vocal spans and is emitted as a
///   separate [LyricLine] with `role: LyricRole.background`, so the
///   renderer can animate it concurrently with the lead.
/// - `ttm:role="x-translation"` and `ttm:role="x-roman"` are span roles,
///   not word timings. They are collected into the [SyncedLyrics] sidecar
///   maps and **excluded** from the word stream.
/// - `itunes:songPart` (also `itunes:song-part`) on the enclosing `<div>`
///   is copied to every [LyricLine.section] it contains.
/// - `itunes:key` is preserved on [LyricLine.key].
/// - `xml:lang` on `<p>` is preserved on [LyricLine.lang].
///
/// Malformed input returns `null` so callers can fall back to LRC / plain.
library;

import 'dart:math' as math;

import 'lyric_models.dart';

/// Sentinel for a syllable whose `end` was not supplied by the source. The
/// parser resolves it from the next syllable's start or the `<p>` end.
const int _kUnsetEnd = -1;

/// Internal XML node produced by [_TtmlParser._tokenize].
class _Node {
  final String name;
  final Map<String, String> attrs;
  final List<Object> children;

  _Node(this.name, this.attrs, this.children);

  /// Concatenated direct and nested text, whitespace-collapsed.
  String get text {
    final sb = StringBuffer();
    void walk(_Node n) {
      for (final c in n.children) {
        if (c is String) {
          sb.write(c);
        } else {
          walk(c as _Node);
        }
      }
    }

    walk(this);
    return sb.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  bool get hasElementChildren => children.any((c) => c is _Node);
}

class _TtmlParser {
  _TtmlParser._();

  // ---------------------------------------------------------------------------
  // Public API
  // ---------------------------------------------------------------------------

  /// True when [raw] looks like a TTML document rather than LRC / plain text.
  static bool looksLikeTtml(String raw) {
    final s = raw.trimLeft();
    final m = RegExp(
      r'^(?:\uFEFF)?(?:<\?xml[^>]*\?>\s*)?(?:<!--.*?-->\s*)*<([A-Za-z0-9_]+:)?tt[\s>]',
      dotAll: true,
    ).firstMatch(s);
    return m != null;
  }

  /// Parses [raw]; returns `null` when the document has no timed lines.
  static SyncedLyrics? parse(
    String raw, {
    int totalDurationMs = 0,
    String source = 'TTML',
  }) {
    if (!looksLikeTtml(raw)) return null;
    final root = _tokenize(raw);
    if (root == null) return null;

    final tt = _firstDescendant(root, 'tt') ?? root;
    final timingAttr = (tt.attrs['timing'] ?? '').toLowerCase();

    // ---- 1. Collect singer registry (<ttm:agent xml:id="..." name="...">) ----
    final agents = <String, String>{};
    void collectAgents(_Node n) {
      if (n.name == 'agent') {
        final id = n.attrs['id'] ?? n.attrs['agent'];
        final label = (n.attrs['name'] ?? n.attrs['singer'] ?? n.attrs['label'] ?? '').trim();
        // Only store human-readable singer labels; never leak raw XML IDs
        // like "v1" or "v2" into the lyrics UI.
        if (id != null &&
            id.isNotEmpty &&
            label.isNotEmpty &&
            label != id) {
          agents[id] = label;
        }
      }
      for (final c in n.children) {
        if (c is _Node) collectAgents(c);
      }
    }

    collectAgents(root);

    // ---- 2. Collect <p> nodes, carrying section context from <div> ----
    final paragraphs = <({_Node node, String? section})>[];
    void collectP(_Node n, String? section) {
      // Apple's docs say `song-part`; every official file uses `songPart`.
      // Accept both, prefer camelCase.
      final sec = n.name == 'div'
          ? (n.attrs['songpart'] ?? n.attrs['song-part'] ?? section)
          : section;
      if (n.name == 'p') {
        paragraphs.add((node: n, section: sec));
        return; // never nest
      }
      for (final c in n.children) {
        if (c is _Node) collectP(c, sec);
      }
    }

    collectP(root, null);
    if (paragraphs.isEmpty) return null;

    // ---- 3. Build lines ----
    final lines = <LyricLine>[];
    final translations = <String, Map<String, String>>{};
    final romanizations = <String, String>{};
    var autoKeyCounter = 0;

    for (final entry in paragraphs) {
      final p = entry.node;
      final section = entry.section;

      final pBegin = _time(p.attrs['begin']);
      final pDur = p.attrs['dur'] != null ? _time(p.attrs['dur']) : null;
      final pEnd =
          _time(p.attrs['end']) ?? (pBegin != null && pDur != null ? pBegin + pDur : null);

      // `ttm:agent` may appear on <p> as `agent` or `singer`; if the agent
      // references an unknown id but carries a name, register it inline.
      final agentId = p.attrs['agent'] ?? p.attrs['singer'];
      final singerLabel = p.attrs['singer'];
      if (agentId != null &&
          singerLabel != null &&
          !agents.containsKey(agentId)) {
        agents[agentId] = singerLabel;
      }

      // Stable line key: prefer the source's `itunes:key`; otherwise assign
      // a synthetic `L{n}` so translations/romanizations still have a link
      // target.
      final rawKey = p.attrs['key'];
      final lineKey = (rawKey != null && rawKey.isNotEmpty)
          ? rawKey
          : 'L${++autoKeyCounter}';

      final builder = _ParagraphBuilder(
        pBegin: pBegin,
        pEnd: pEnd,
        section: section,
        key: lineKey,
        lang: p.attrs['lang'],
        agentId: agentId,
      );

      _walkParagraph(p, builder);
      builder.finish();

      lines.addAll(builder.lines);

      // Merge auxiliary tracks with the line's stable key.
      if (builder.translations.isNotEmpty) {
        translations[lineKey] = Map.unmodifiable(builder.translations);
      }
      if (builder.romanization != null) {
        romanizations[lineKey] = builder.romanization!;
      }
    }

    if (lines.isEmpty) return null;

    // Stable sort by start time (preserve source order on ties).
    final indexed = lines.asMap().entries.toList()
      ..sort((a, b) {
        final t = a.value.startMs.compareTo(b.value.startMs);
        return t != 0 ? t : a.key.compareTo(b.key);
      });
    final sorted = indexed.map((e) => e.value).toList();

    // ---- 4. Determine declared timing granularity ----
    final hasSyllables = sorted.any((l) => l.hasSyllables);
    final hasSpans = sorted.any((l) => l.words.length > 1);
    final LyricTiming timing;
    switch (timingAttr) {
      case 'none':
        timing = hasSpans ? LyricTiming.word : LyricTiming.none;
        break;
      case 'syllable':
        // Non-spec value — tolerate it and upgrade to syllable semantics.
        timing = LyricTiming.syllable;
        break;
      case 'word':
        // Apple's canonical syllable-synced value. Granularity is detected
        // from the data, not from the attribute.
        timing = hasSyllables ? LyricTiming.syllable : LyricTiming.word;
        break;
      case 'line':
        timing = LyricTiming.line;
        break;
      default:
        timing = hasSyllables
            ? LyricTiming.syllable
            : (hasSpans ? LyricTiming.word : LyricTiming.line);
    }

    return SyncedLyrics(
      lines: sorted,
      isSynced: timing != LyricTiming.none,
      source: source,
      timing: timing,
      agents: agents,
      translations: translations,
      romanizations: romanizations,
    );
  }

  // ---------------------------------------------------------------------------
  // Paragraph walk + builder
  // ---------------------------------------------------------------------------

  /// Walk [p] in document order, dispatching to [builder]. Handles nested
  /// spans, `x-bg` wrappers, and auxiliary `x-translation` / `x-roman`
  /// spans. Timed leaf spans become syllables; whitespace between them is
  /// preserved as word-boundary signal.
  static void _walkParagraph(_Node p, _ParagraphBuilder builder) {
    final hasLeadSpan = p.children.any((c) {
      if (c is! _Node || c.name != 'span') return false;
      final r = (c.attrs['role'] ?? '').toLowerCase();
      return !r.contains('x-translation') &&
          !r.contains('x-roman') &&
          !r.contains('x-bg');
    });
    final bareLead = StringBuffer();
    void flushBareLead() {
      if (hasLeadSpan) return;
      final t = bareLead.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      bareLead.clear();
      if (t.isNotEmpty) builder.addSpan(t, null, null);
    }

    void walk(_Node n) {
      for (final c in n.children) {
        if (c is String) {
          // Whitespace-only text nodes are the word-boundary signal. Do not
          // discard them. When a <p> has no lead <span> elements (line-synced
          // TTML or bare text alongside x-translation/x-roman/x-bg), preserve
          // direct non-whitespace text instead of dropping it.
          if (!hasLeadSpan && identical(n, p)) {
            bareLead.write(c);
          }
          builder.addText(c);
          continue;
        }
        final node = c as _Node;
        if (node.name == 'br') {
          flushBareLead();
          builder.lineBreak();
          continue;
        }
        if (node.name != 'span') {
          // Any other element (rare): walk in.
          walk(node);
          continue;
        }

        final role = (node.attrs['role'] ?? '').toLowerCase();

        // Auxiliary tracks — never part of the word stream.
        if (role.contains('x-translation')) {
          builder.addTranslation(node.attrs['lang'] ?? 'und', node.text);
          continue;
        }
        if (role.contains('x-roman')) {
          builder.addRoman(node.text);
          continue;
        }

        // Background vocal wrapper — enter bg mode, walk inner spans.
        if (role.contains('x-bg')) {
          builder.enterBackground();
          if (node.hasElementChildren) {
            walk(node);
          } else {
            // Defensive: x-bg wrapper with only direct text.
            final t = node.text;
            if (t.isNotEmpty) {
              final b = _time(node.attrs['begin']) ?? builder.pBegin;
              final e = _time(node.attrs['end']) ?? builder.pEnd;
              builder.addSpan(t, b, e);
            }
          }
          builder.exitBackground();
          continue;
        }

        // Regular timed or untimed span.
        final b = _time(node.attrs['begin']);
        var e = _time(node.attrs['end']);
        if (e == null && b != null && node.attrs['dur'] != null) {
          final dur = _time(node.attrs['dur']);
          if (dur != null) e = b + dur;
        }

        if (node.hasElementChildren) {
          // Unusual: nested spans without a role. Walk in to preserve inner
          // granularity; treat the outer span's text as untimed context.
          walk(node);
        } else {
          builder.addSpan(node.text, b, e);
        }
      }
    }

    walk(p);
    flushBareLead();
  }

  // ---------------------------------------------------------------------------
  // Clock / offset time parsing
  // ---------------------------------------------------------------------------

  /// Parses TTML clock-time (`HH:MM:SS.mmm`, `MM:SS.mmm`) and offset-time
  /// (`12.45s`, `750ms`, `1.5m`, `2h`) into milliseconds.
  static int? _time(String? value) {
    if (value == null) return null;
    final v = value.trim();
    if (v.isEmpty) return null;

    final offset = RegExp(r'^(\d+(?:[.,]\d+)?)(h|m|s|ms)$').firstMatch(v);
    if (offset != null) {
      final num = double.parse(offset.group(1)!.replaceAll(',', '.'));
      switch (offset.group(2)) {
        case 'h':
          return (num * 3600000).round();
        case 'm':
          return (num * 60000).round();
        case 'ms':
          return num.round();
        default:
          return (num * 1000).round();
      }
    }

    final parts = v.split(':');
    if (parts.length > 3) return null;
    final nums = <double>[];
    for (final p in parts) {
      final d = double.tryParse(p.replaceAll(',', '.'));
      if (d == null) return null;
      nums.add(d);
    }
    double seconds;
    if (nums.length == 3) {
      seconds = nums[0] * 3600 + nums[1] * 60 + nums[2];
    } else if (nums.length == 2) {
      seconds = nums[0] * 60 + nums[1];
    } else {
      seconds = nums[0];
    }
    return (seconds * 1000).round();
  }

  // ---------------------------------------------------------------------------
  // XML tokenizer (dependency-free)
  // ---------------------------------------------------------------------------

  static _Node? _tokenize(String s) {
    final root = _Node('#root', const {}, []);
    final stack = <_Node>[root];
    var i = 0;
    final n = s.length;

    void addText(String raw) {
      // Preserve whitespace-only text nodes — they are the word-boundary
      // signal for syllable grouping. Collapse internal runs to a single
      // space so `"  "` and `"\n  "` both become `" "`.
      final t = _decode(raw).replaceAll(RegExp(r'\s+'), ' ');
      if (t.isEmpty) return;
      stack.last.children.add(t);
    }

    while (i < n) {
      final lt = s.indexOf('<', i);
      if (lt < 0) {
        addText(s.substring(i));
        break;
      }
      if (lt > i) addText(s.substring(i, lt));

      if (s.startsWith('<!--', lt)) {
        final e = s.indexOf('-->', lt + 4);
        i = e < 0 ? n : e + 3;
        continue;
      }
      if (s.startsWith('<![CDATA[', lt)) {
        final e = s.indexOf(']]>', lt + 9);
        final rawCdata =
            e < 0 ? s.substring(lt + 9) : s.substring(lt + 9, e);
        if (rawCdata.isNotEmpty) stack.last.children.add(rawCdata);
        i = e < 0 ? n : e + 3;
        continue;
      }
      if (s.startsWith('<!', lt) || s.startsWith('<?', lt)) {
        final e = s.indexOf('>', lt);
        i = e < 0 ? n : e + 1;
        continue;
      }
      if (s.startsWith('</', lt)) {
        final e = s.indexOf('>', lt);
        if (e < 0) {
          i = n;
          break;
        }
        final name = _local(s.substring(lt + 2, e).trim());
        for (var k = stack.length - 1; k > 0; k--) {
          if (stack[k].name == name) {
            stack.removeRange(k, stack.length);
            break;
          }
        }
        i = e + 1;
        continue;
      }

      final e = _tagEnd(s, lt);
      if (e < 0) {
        i = n;
        break;
      }
      var inner = s.substring(lt + 1, e);
      final selfClose = inner.endsWith('/');
      if (selfClose) inner = inner.substring(0, inner.length - 1);
      final node = _open(inner);
      stack.last.children.add(node);
      if (!selfClose) stack.add(node);
      i = e + 1;
    }
    return root;
  }

  static int _tagEnd(String s, int from) {
    var i = from + 1;
    var quote = '';
    while (i < s.length) {
      final c = s[i];
      if (quote.isNotEmpty) {
        if (c == quote) quote = '';
      } else if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '>') {
        return i;
      }
      i++;
    }
    return -1;
  }

  static _Node _open(String body) {
    var i = 0;
    while (i < body.length && body[i].trim().isNotEmpty) {
      i++;
    }
    final name = _local(body.substring(0, i));
    final attrs = <String, String>{};
    while (i < body.length) {
      while (i < body.length && body[i].trim().isEmpty) {
        i++;
      }
      final start = i;
      while (i < body.length && body[i] != '=' && body[i].trim().isNotEmpty) {
        i++;
      }
      if (i >= body.length) break;
      final key = _local(body.substring(start, i));
      if (body[i] != '=') continue;
      i++;
      while (i < body.length && body[i].trim().isEmpty) {
        i++;
      }
      if (i >= body.length) break;
      final q = body[i];
      if (q != '"' && q != "'") continue;
      final close = body.indexOf(q, i + 1);
      if (close < 0) break;
      attrs[key] = _decode(body.substring(i + 1, close));
      i = close + 1;
    }
    return _Node(name, attrs, []);
  }

  static String _local(String qualified) {
    final c = qualified.lastIndexOf(':');
    return (c < 0 ? qualified : qualified.substring(c + 1)).toLowerCase();
  }

  static String _decode(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAllMapped(
        RegExp('&#x([0-9a-fA-F]+);'),
        (m) {
          final code = int.tryParse(m.group(1)!, radix: 16);
          return (code != null && code >= 0 && code <= 0x10FFFF)
              ? String.fromCharCode(code)
              : m.group(0)!;
        },
      )
      .replaceAllMapped(
        RegExp(r'&#(\d+);'),
        (m) {
          final code = int.tryParse(m.group(1)!);
          return (code != null && code >= 0 && code <= 0x10FFFF)
              ? String.fromCharCode(code)
              : m.group(0)!;
        },
      )
      .replaceAll('&amp;', '&');

  static _Node? _firstDescendant(_Node root, String name) {
    for (final c in root.children) {
      if (c is _Node) {
        if (c.name == name) return c;
        final d = _firstDescendant(c, name);
        if (d != null) return d;
      }
    }
    return null;
  }
}

/// Builds one `LyricLine` (plus optional background and auxiliary tracks)
/// from a single `<p>` element.
///
/// State machine:
/// - `_pendingSpace` marks "the next timed span starts a new word".
/// - `_currentSyllables` accumulates syllables of the word being built.
/// - `_inBg` switches which accumulator receives timed spans.
/// - `_leadWords` / `_bgWords` collect completed words.
/// - `lineBreak()` flushes everything (for `<br/>`).
class _ParagraphBuilder {
  final int? pBegin;
  final int? pEnd;
  final String? section;
  final String? key;
  final String? lang;
  final String? agentId;

  final List<LyricLine> lines = [];
  final Map<String, String> translations = {};
  String? romanization;

  final List<LyricWord> _leadWords = [];
  final List<LyricWord> _bgWords = [];
  List<LyricSyllable> _currentSyllables = [];
  List<LyricSyllable> _currentBgSyllables = [];
  int _bgDepth = 0;
  bool get _inBg => _bgDepth > 0;
  bool _pendingSpace = true;

  _ParagraphBuilder({
    this.pBegin,
    this.pEnd,
    this.section,
    this.key,
    this.lang,
    this.agentId,
  });

  // ---- whitespace / aux ------------------------------------------------------

  void addText(String raw) {
    if (raw.contains(' ')) _pendingSpace = true;
  }

  void addTranslation(String language, String text) {
    final t = text.trim();
    if (t.isNotEmpty) translations[language] = t;
  }

  void addRoman(String text) {
    final t = text.trim();
    if (t.isNotEmpty) romanization = t;
  }

  // ---- backgrounds -----------------------------------------------------------

  void enterBackground() {
    // Flush the lead word in progress so a bg phrase doesn't accidentally
    // get attached to the lead word's syllables.
    if (_bgDepth == 0) _flushLeadWord();
    _bgDepth++;
    _pendingSpace = true;
  }

  void exitBackground() {
    if (_bgDepth == 0) return;
    _bgDepth--;
    if (_bgDepth == 0) _flushBgWord();
    _pendingSpace = true;
  }

  // ---- line breaks -----------------------------------------------------------

  void lineBreak() {
    _flushLeadWord();
    _emitLeadLine();
    _pendingSpace = true;
  }

  // ---- timed spans -----------------------------------------------------------

  void addSpan(String rawText, int? begin, int? end) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return;

    // Span with internal whitespace: Apple's files don't usually emit these,
    // but treat them defensively. Timed: split into per-word spans with
    // interpolated timing. Untimed: split and interpolate across the <p>.
    if (RegExp(r'\s').hasMatch(trimmed)) {
      _addInternalWhitespaceSpan(trimmed, begin, end);
      return;
    }

    if (_inBg) {
      // Background vocal — skip untimed; bg spans must carry timing to
      // participate in the concurrent-animation model.
      if (begin == null) return;
      if (_pendingSpace) _flushBgWord();
      _currentBgSyllables.add(LyricSyllable(
        text: trimmed,
        startMs: begin,
        endMs: end ?? _kUnsetEnd,
      ));
      _pendingSpace = false;
      return;
    }

    if (begin == null) {
      // Untimed span in the lead stream: flush the current word and emit
      // interpolated words across the <p>'s span.
      _flushLeadWord();
      _emitInterpolated(trimmed);
      _pendingSpace = true;
      return;
    }

    // Timed span — syllable candidate.
    if (_pendingSpace) _flushLeadWord();
    _currentSyllables.add(LyricSyllable(
      text: trimmed,
      startMs: begin,
      endMs: end ?? _kUnsetEnd,
    ));
    _pendingSpace = false;
  }

  void _addInternalWhitespaceSpan(String text, int? begin, int? end) {
    final parts =
        text.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return;

    if (_inBg) {
      if (begin == null) return;
      _flushBgWord();
      final int totalMs = ((end ?? begin + 60) - begin)
          .clamp(parts.length * 60, math.max(20000, parts.length * 60))
          .toInt();
      final perPart = totalMs ~/ parts.length;
      for (var i = 0; i < parts.length; i++) {
        final wStart = begin + i * perPart;
        final wEnd =
            i == parts.length - 1 ? begin + totalMs : begin + (i + 1) * perPart;
        _bgWords.add(LyricWord(
          text: parts[i],
          startMs: wStart,
          endMs: wEnd,
        ));
      }
      _pendingSpace = true;
      return;
    }

    if (begin == null) {
      _flushLeadWord();
      _emitInterpolated(text);
      _pendingSpace = true;
      return;
    }

    // Timed span with internal whitespace — emit separate words.
    _flushLeadWord();
    final int totalMs = ((end ?? begin + 60) - begin)
        .clamp(parts.length * 60, math.max(20000, parts.length * 60))
        .toInt();
    final perPart = totalMs ~/ parts.length;
    for (var i = 0; i < parts.length; i++) {
      final wStart = begin + i * perPart;
      final wEnd =
          i == parts.length - 1 ? begin + totalMs : begin + (i + 1) * perPart;
      _leadWords.add(LyricWord(
        text: parts[i],
        startMs: wStart,
        endMs: wEnd,
      ));
    }
    _pendingSpace = true;
  }

  void _emitInterpolated(String text) {
    final parts =
        text.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return;
    final start = pBegin ?? 0;
    final end = pEnd ?? start + parts.length * 200;
    final int span = (end - start)
        .clamp(parts.length * 60, math.max(20000, parts.length * 60))
        .toInt();
    final weights = parts.map((p) => p.length + 1.4).toList();
    final total = weights.fold<double>(0, (a, b) => a + b);
    var cursor = start.toDouble();
    for (var i = 0; i < parts.length; i++) {
      final dur = span * (weights[i] / total);
      _leadWords.add(LyricWord(
        text: parts[i],
        startMs: cursor.round(),
        endMs: i == parts.length - 1 ? (start + span) : (cursor + dur).round(),
      ));
      cursor += dur;
    }
  }

  // ---- word flush + finalization --------------------------------------------

  void _flushLeadWord() {
    if (_currentSyllables.isEmpty) return;
    final fixed = _resolveEnds(_currentSyllables, pEnd);
    final wordText = fixed.map((s) => s.text).join();
    _leadWords.add(LyricWord(
      text: wordText,
      startMs: fixed.first.startMs,
      endMs: fixed.last.endMs,
      syllables: List.unmodifiable(fixed),
    ));
    _currentSyllables = [];
  }

  void _flushBgWord() {
    if (_currentBgSyllables.isEmpty) return;
    final fixed = _resolveEnds(_currentBgSyllables, pEnd);
    final wordText = fixed.map((s) => s.text).join();
    _bgWords.add(LyricWord(
      text: wordText,
      startMs: fixed.first.startMs,
      endMs: fixed.last.endMs,
      syllables: List.unmodifiable(fixed),
    ));
    _currentBgSyllables = [];
  }

  void _emitLeadLine() {
    if (_leadWords.isEmpty) return;
    final lineText = _leadWords.map((w) => w.text).join(' ');
    lines.add(LyricLine(
      startMs: pBegin ?? _leadWords.first.startMs,
      endMs: pEnd ?? _leadWords.last.endMs,
      text: lineText,
      words: List.unmodifiable(_leadWords),
      role: LyricRole.lead,
      agentId: agentId,
      section: section,
      key: key,
      lang: lang,
    ));
    _leadWords.clear();
  }

  void finish() {
    _flushLeadWord();
    _flushBgWord();
    _emitLeadLine();
    if (_bgWords.isNotEmpty) {
      final lineText = _bgWords.map((w) => w.text).join(' ');
      lines.add(LyricLine(
        startMs: _bgWords.first.startMs,
        endMs: _bgWords.last.endMs,
        text: lineText,
        words: List.unmodifiable(_bgWords),
        role: LyricRole.background,
        section: section,
        key: key == null ? null : '$key-bg',
        lang: lang,
      ));
      _bgWords.clear();
    }
  }

  /// Resolve any syllable whose `end` was unset (`_kUnsetEnd`) by walking
  /// forward to the next syllable's `start`, then to the `<p>` end, then to
  /// a small fallback. Apple's model uses a tight `maxEndTimeOffset 0.5`
  /// tolerance — we mimic the intent by never guessing widely when a real
  /// anchor is available.
  static List<LyricSyllable> _resolveEnds(
    List<LyricSyllable> syllables,
    int? pEnd,
  ) {
    if (syllables.isEmpty) return syllables;
    final fixed = <LyricSyllable>[];
    for (var i = 0; i < syllables.length; i++) {
      final s = syllables[i];
      var endMs = s.endMs;
      if (endMs < 0) {
        if (i + 1 < syllables.length) {
          endMs = syllables[i + 1].startMs;
        } else if (pEnd != null && pEnd > s.startMs) {
          endMs = pEnd;
        } else {
          endMs = s.startMs + 400;
        }
      }
      if (endMs <= s.startMs) endMs = s.startMs + 60;
      fixed.add(LyricSyllable(text: s.text, startMs: s.startMs, endMs: endMs));
    }
    return fixed;
  }
}

/// Public thin wrapper — kept for API compatibility with the previous
/// `TtmlParser` class name.
class TtmlParser {
  const TtmlParser._();

  static bool looksLikeTtml(String raw) => _TtmlParser.looksLikeTtml(raw);

  static SyncedLyrics? parse(
    String raw, {
    int totalDurationMs = 0,
    String source = 'TTML',
  }) =>
      _TtmlParser.parse(raw, totalDurationMs: totalDurationMs, source: source);
}
