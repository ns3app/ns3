import 'dart:convert';

import 'lyrics_matching.dart';

/// Pure-Dart lyrics payload parsers plus Genius
/// HTML lyric extraction and provider ID parsing.
class LyricsPayloads {
  const LyricsPayloads._();

  static final RegExp _appleVocalLine = RegExp(
    r'^\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]\s*(v[1-9]\d*):',
    caseSensitive: false,
  );

  static String formatTimestamp(int ms) {
    final safe = ms < 0 ? 0 : ms;
    final mins = safe ~/ 60000;
    final secs = (safe % 60000) ~/ 1000;
    final cs = (safe % 1000) ~/ 10;
    return '[${mins.toString().padLeft(2, '0')}:'
        '${secs.toString().padLeft(2, '0')}.'
        '${cs.toString().padLeft(2, '0')}]';
  }

  static String formatInlineTimestamp(int ms) {
    final safe = ms < 0 ? 0 : ms;
    final mins = safe ~/ 60000;
    final secs = (safe % 60000) ~/ 1000;
    final cs = (safe % 1000) ~/ 10;
    return '<${mins.toString().padLeft(2, '0')}:'
        '${secs.toString().padLeft(2, '0')}.'
        '${cs.toString().padLeft(2, '0')}>';
  }

  static String spotifyId(String raw) {
    var value = raw.trim();
    if (value.toLowerCase().startsWith('deezer:')) return '';
    if (value.toLowerCase().startsWith('spotify:')) {
      value = value.split(':').last;
    }
    if (value.contains('spotify.com/track/')) {
      value = value.split('/track/')[1];
    }
    value = value.split('?').first.trim();
    return RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(value) ? value : '';
  }

  static String deezerId(String raw) {
    var value = raw.trim();
    if (value.toLowerCase().startsWith('deezer:')) {
      value = value.substring(7).trim();
    }
    if (value.contains('deezer.com/')) {
      value = value.split('/').last;
    }
    value = value.split('?').first.trim();
    return RegExp(r'^\d+$').hasMatch(value) ? value : '';
  }

  /// Detects JSON error payloads returned by proxy lyrics endpoints so error
  /// text is never displayed as song lyrics.
  static String? detectPayloadError(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return null;
      final hasLyricsField = decoded['lyrics'] != null ||
          decoded['lyric'] != null ||
          decoded['content'] != null ||
          decoded['elrc'] != null ||
          decoded['elrcMultiPerson'] != null ||
          decoded['lyrics_text'] != null ||
          decoded['plain'] != null ||
          decoded['plain_lyrics'] != null ||
          decoded['ttmlContent'] != null;
      if (hasLyricsField) return null;
      final err = decoded['error'] ?? decoded['message'] ?? decoded['msg'];
      if (err is String && err.trim().isNotEmpty) return err.trim();
      if (decoded['success'] == false) return 'provider returned error';
    } catch (_) {}
    return null;
  }

  static bool isNotFoundMessage(String message) {
    final lower = message.toLowerCase();
    return lower.contains('not found') ||
        lower.contains('no lyrics') ||
        lower.contains('no songs') ||
        lower.contains('empty');
  }

  static String? decodeBase64Text(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\r\n]'), '').trim();
    if (cleaned.isEmpty) return null;
    try {
      return utf8.decode(base64Decode(cleaned), allowMalformed: true);
    } catch (_) {
      try {
        final padded = cleaned.padRight(
          cleaned.length + (4 - cleaned.length % 4) % 4,
          '=',
        );
        return utf8.decode(base64Decode(padded), allowMalformed: true);
      } catch (_) {
        return null;
      }
    }
  }

  static int? _asInt(Object? value) {
    if (value is num) return value.round();
    if (value is String) return num.tryParse(value.trim())?.round();
    return null;
  }

  static bool _asBool(Object? value) {
    if (value is bool) return value;
    if (value is String) return value.toLowerCase() == 'true';
    if (value is num) return value != 0;
    return false;
  }

  static void _appendPaxDetails(
    StringBuffer out,
    List<dynamic> details,
    bool wordTiming,
  ) {
    var lastStart = '';
    for (final raw in details) {
      if (raw is! Map) continue;
      final text = '${raw['text'] ?? ''}';
      final part = _asBool(raw['part']);
      final ts = _asInt(raw['timestamp']);
      final end = _asInt(raw['endtime']);
      if (wordTiming && ts != null) {
        final tag = formatInlineTimestamp(ts);
        if (tag != lastStart) {
          out.write(tag);
          lastStart = tag;
        }
      }
      out.write(text);
      if (!part) out.write(' ');
      if (wordTiming && end != null) {
        out.write(formatInlineTimestamp(end));
      }
    }
  }

  /// Corrects proxy `oppositeTurn` flips on group agents (e.g. `v3` stays `v1`).
  static String _appleVocalSides(String text, Map<String, dynamic> payload) {
    final voices = <String, String>{};
    final meta = payload['metadata'];
    var personCount = 0;
    if (meta is Map && meta['agents'] is List) {
      for (final rawAgent in meta['agents'] as List) {
        if (rawAgent is! Map) continue;
        final id = '${rawAgent['id'] ?? ''}'.trim();
        final kind = '${rawAgent['type'] ?? ''}'.trim().toLowerCase();
        final idLow = id.toLowerCase();
        if (id.isEmpty) continue;
        int voice;
        if (idLow == 'v1' || idLow == 'v3' || kind == 'group') {
          if (idLow == 'v1') personCount = personCount < 1 ? 1 : personCount;
          voice = 1;
        } else if (idLow == 'v2') {
          personCount = personCount < 2 ? 2 : personCount;
          voice = 2;
        } else if (kind == 'person') {
          personCount++;
          voice = personCount;
        } else {
          continue;
        }
        voices[id] = 'v$voice';
      }
    }
    final content = payload['content'] is List
        ? (payload['content'] as List).whereType<Map>().toList()
        : const <Map>[];
    for (final line in content) {
      final agent = '${line['agent'] ?? ''}'.trim();
      final low = agent.toLowerCase();
      if (low == 'v1' || low == 'v3') {
        voices.putIfAbsent(agent, () => 'v1');
      } else if (low == 'v2') {
        voices.putIfAbsent(agent, () => 'v2');
      }
    }
    if (voices.isEmpty || content.isEmpty) return text;

    final out = <String>[];
    for (final line in text.split('\n')) {
      final m = _appleVocalLine.firstMatch(line);
      if (m == null) {
        out.add(line);
        continue;
      }
      final mins = int.parse(m.group(1)!);
      final secs = int.parse(m.group(2)!);
      var frac = m.group(3) ?? '0';
      if (frac.length == 1) frac = '${frac}00';
      if (frac.length == 2) frac = '${frac}0';
      final startMs = mins * 60000 + secs * 1000 + int.parse(frac);

      Map? best;
      var bestDist = 11;
      for (final source in content) {
        final agent = '${source['agent'] ?? ''}'.trim();
        final ts = _asInt(source['timestamp']);
        if (agent.isEmpty || ts == null) continue;
        final d = (ts - startMs).abs();
        if (d < bestDist) {
          bestDist = d;
          best = source;
        }
      }
      if (best == null) {
        out.add(line);
        continue;
      }
      final agent = '${best['agent'] ?? ''}'.trim();
      final voice = voices[agent];
      if (voice == null) {
        out.add(line);
        continue;
      }
      final ambiguous = content.any((other) {
        final ts = _asInt(other['timestamp']);
        final oa = '${other['agent'] ?? ''}'.trim();
        return ts != null && (ts - startMs).abs() == bestDist && voices[oa] != voice;
      });
      if (ambiguous) {
        out.add(line);
        continue;
      }
      final prefixStart = m.group(0)!.length - m.group(4)!.length - 1;
      out.add(
        '${line.substring(0, prefixStart)}$voice:${line.substring(m.group(0)!.length)}',
      );
    }
    return out.join('\n');
  }

  static String formatPaxContent(
    String kind,
    List<dynamic> lines, {
    bool multiPerson = true,
    bool wordTiming = true,
  }) {
    final isSyllable = kind.trim().toLowerCase() == 'syllable';
    final out = StringBuffer();
    for (var i = 0; i < lines.length; i++) {
      final raw = lines[i];
      if (raw is! Map) continue;
      if (i > 0) out.writeln();
      final ts = _asInt(raw['timestamp']) ?? 0;
      final textList = raw['text'] is List ? raw['text'] as List : const [];
      if (isSyllable) {
        out.write(formatTimestamp(ts));
        if (multiPerson) {
          out.write(_asBool(raw['oppositeTurn']) ? 'v2:' : 'v1:');
        }
        _appendPaxDetails(out, textList, wordTiming);
        final bgText = raw['backgroundText'] ?? raw['background_text'];
        if (_asBool(raw['background']) &&
            multiPerson &&
            bgText is List &&
            bgText.isNotEmpty) {
          out.write('\n[bg:');
          _appendPaxDetails(out, bgText, wordTiming);
          out.write(']');
        }
      } else if (textList.isNotEmpty && textList.first is Map) {
        out.write(formatTimestamp(ts));
        out.write('${(textList.first as Map)['text'] ?? ''}');
      }
    }
    return out.toString().trim();
  }

  /// Parses Zarz-LRC `v=1` JSON payload preserving background groups and exact
  /// word/syllable boundaries.
  static String? formatZarzLrcApple(
    String raw, {
    bool multiPerson = true,
    bool wordTiming = true,
  }) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final payload = Map<String, dynamic>.from(decoded);
      final kind = '${payload['type'] ?? ''}'.trim().toLowerCase();
      final plain = '${payload['plain'] ?? ''}'.trim();
      if (kind == 'unsynced' && plain.isNotEmpty) return plain;
      if (kind != 'syllable' && kind != 'line' && kind != 'unsynced') {
        return null;
      }
      final content = payload['content'];
      if (content is! List || content.isEmpty) return null;

      final timed = kind != 'unsynced';
      final words = wordTiming && kind == 'syllable';
      final out = StringBuffer();
      for (final rawLine in content) {
        if (rawLine is! Map) continue;
        final details = rawLine['text'] is List ? rawLine['text'] as List : const [];
        final hasText = details.any(
          (d) => d is Map && '${d['text'] ?? ''}'.trim().isNotEmpty,
        );
        if (!hasText) continue;
        if (out.isNotEmpty) out.writeln();
        if (timed) {
          out.write(formatTimestamp(_asInt(rawLine['timestamp']) ?? 0));
          if (multiPerson) {
            out.write(_asBool(rawLine['oppositeTurn']) ? 'v2:' : 'v1:');
          }
        }
        _appendPaxDetails(out, details, words);
        final bgLines = rawLine['backgroundLines'] ?? rawLine['background_lines'];
        if (timed && multiPerson && bgLines is List) {
          for (final rawBg in bgLines) {
            if (rawBg is! Map) continue;
            final bgDetails = rawBg['text'] is List ? rawBg['text'] as List : const [];
            final bgHasText = bgDetails.any(
              (d) => d is Map && '${d['text'] ?? ''}'.trim().isNotEmpty,
            );
            if (!bgHasText) continue;
            out.write('\n[bg:');
            out.write(formatInlineTimestamp(_asInt(rawBg['timestamp']) ?? 0));
            _appendPaxDetails(out, bgDetails, words);
            out.write(formatInlineTimestamp(_asInt(rawBg['endtime']) ?? 0));
            out.write(']');
          }
        }
      }
      final built = out.toString().trim();
      if (built.isEmpty) return null;
      return (timed && multiPerson) ? _appleVocalSides(built, payload) : built;
    } catch (_) {
      return null;
    }
  }

  /// Parses Paxsenix Apple Music payloads (`ttmlContent`, `elrcMultiPerson`,
  /// `elrc`, `content`, `plain`, string, or bare line array).
  static String? formatApple(
    String raw, {
    bool multiPerson = true,
    bool wordTiming = true,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[') && !trimmed.startsWith('"')) {
      return trimmed;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is String) {
        return decoded.trim().isEmpty ? null : decoded.trim();
      }
      if (decoded is List && decoded.isNotEmpty) {
        final built = formatPaxContent(
          'Syllable',
          decoded,
          multiPerson: multiPerson,
          wordTiming: wordTiming,
        );
        return built.isEmpty ? null : built;
      }
      if (decoded is Map) {
        final payload = Map<String, dynamic>.from(decoded);
        final ttml = '${payload['ttmlContent'] ?? ''}'.trim();
        if (ttml.isNotEmpty) return ttml;
        final elrcMulti = '${payload['elrcMultiPerson'] ?? ''}'.trim();
        if (wordTiming && multiPerson && elrcMulti.isNotEmpty) {
          return _appleVocalSides(elrcMulti, payload);
        }
        final elrc = '${payload['elrc'] ?? ''}'.trim();
        if (wordTiming && elrc.isNotEmpty) {
          return multiPerson ? _appleVocalSides(elrc, payload) : elrc;
        }
        final content = payload['content'];
        final plain = '${payload['plain'] ?? ''}'.trim();
        if (content is List && content.isNotEmpty) {
          final text = formatPaxContent(
            '${payload['type'] ?? 'Syllable'}',
            content,
            multiPerson: multiPerson,
            wordTiming: wordTiming,
          );
          if (text.isNotEmpty) {
            return multiPerson ? _appleVocalSides(text, payload) : text;
          }
        }
        if (plain.isNotEmpty) return plain;
      }
    } catch (_) {
      if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return trimmed;
    }
    return null;
  }

  /// Parses proxy payloads (Spotify / Deezer / YouTube) supporting all
  /// key aliases.
  static String? parseProxyLyrics(String raw, {bool multiPerson = false}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (detectPayloadError(trimmed) != null) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is String) {
        return decoded.trim().isEmpty ? null : decoded.trim();
      }
      if (decoded is Map) {
        for (final key in const ['lyrics', 'lyric', 'lyrics_text', 'plain_lyrics']) {
          final value = decoded[key];
          if (value is String && value.trim().isNotEmpty) return value.trim();
        }
        final lyricsArr = decoded['lyrics'];
        if (lyricsArr is List && lyricsArr.isNotEmpty) {
          final built = formatPaxContent(
            'Syllable',
            lyricsArr,
            multiPerson: multiPerson,
            wordTiming: true,
          );
          if (built.isNotEmpty) return built;
        }
        final content = decoded['content'];
        if (content is List && content.isNotEmpty) {
          final kind = '${decoded['type'] ?? 'Syllable'}';
          final built = formatPaxContent(
            kind,
            content,
            multiPerson: multiPerson,
            wordTiming: true,
          );
          if (built.isNotEmpty) return built;
        }
      }
    } catch (_) {
      if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return trimmed;
    }
    return null;
  }

  /// Parses LyricsPlus (KPOE v2) syllable JSON into ELRC with `[bg:...]` vocals.
  static String? formatKpoe(
    Map<String, dynamic> payload, {
    bool multiPerson = true,
    bool wordTiming = true,
  }) {
    final rawLines = payload['lyrics'];
    if (rawLines is! List || rawLines.isEmpty) return null;
    final kind = '${payload['type'] ?? ''}'.trim().toLowerCase();
    final isWord = kind == 'word' || kind == 'syllable';
    final out = <String>[];

    String formatSyllables(List<Map> items) {
      final buf = StringBuffer();
      for (final d in items) {
        final t = _asInt(d['time']) ?? 0;
        buf.write(formatInlineTimestamp(t));
        buf.write('${d['text'] ?? ''}');
      }
      return buf.toString();
    }

    for (final rawLine in rawLines) {
      if (rawLine is! Map) continue;
      final lineMs = _asInt(rawLine['time']) ?? 0;
      final stamp = formatTimestamp(lineMs);
      final rawSyl = rawLine['syllabus'];
      final syllabus = rawSyl is List ? rawSyl.whereType<Map>().toList() : const <Map>[];

      if (isWord && wordTiming && syllabus.isNotEmpty) {
        var main = syllabus.where((d) => !_asBool(d['isBackground'])).toList();
        var bg = syllabus.where((d) => _asBool(d['isBackground'])).toList();
        if (main.isEmpty) {
          main = syllabus;
          bg = const [];
        }
        final buf = StringBuffer('$stamp${formatSyllables(main)}');
        if (multiPerson && bg.isNotEmpty) {
          buf.write('\n[bg:${formatSyllables(bg)}]');
        }
        out.add(buf.toString());
      } else {
        var text = '${rawLine['text'] ?? ''}'.trim();
        if (text.isEmpty && syllabus.isNotEmpty) {
          text = syllabus.map((d) => '${d['text'] ?? ''}').join().trim();
        }
        if (text.isNotEmpty) out.add('$stamp$text');
      }
    }
    final joined = out.join('\n').trim();
    return joined.isEmpty ? null : joined;
  }

  /// Extracts lyrics from Genius HTML `div[data-lyrics-container="true"]`
  /// containers while skipping `data-exclude-from-selection="true"` nodes.
  static String? extractGeniusText(String html) {
    if (html.isEmpty || html.length > 8 * 1024 * 1024) return null;
    final openRe = RegExp(
      r'<(div)\b[^>]*data-lyrics-container\s*=\s*"true"[^>]*>',
      caseSensitive: false,
    );
    final tagRe = RegExp(r'<(/?)([a-zA-Z0-9]+)\b([^>]*)>');
    final sections = <String>[];

    var lastClosedEnd = 0;
    for (final open in openRe.allMatches(html)) {
      if (open.start < lastClosedEnd) continue;
      var depth = 1;
      var skipDepth = 0;
      var cursor = open.end;
      final buf = StringBuffer();

      for (final tag in tagRe.allMatches(html, open.end)) {
        if (skipDepth == 0 && tag.start > cursor) {
          buf.write(html.substring(cursor, tag.start));
        }
        final isClose = tag.group(1) == '/';
        final name = tag.group(2)!.toLowerCase();
        final attrs = tag.group(3) ?? '';
        final selfClose = attrs.trimRight().endsWith('/') ||
            name == 'br' ||
            name == 'img' ||
            name == 'hr' ||
            name == 'input';

        if (name == 'br') {
          if (skipDepth == 0) buf.write('\n');
        } else if (!isClose && !selfClose) {
          if (skipDepth > 0) {
            skipDepth++;
          } else if (RegExp(
            r'data-exclude-from-selection\s*=\s*"true"',
            caseSensitive: false,
          ).hasMatch(attrs)) {
            skipDepth = 1;
          }
          if (name == 'div') depth++;
        } else if (isClose) {
          if (skipDepth > 0) skipDepth--;
          if (name == 'div') {
            depth--;
            if (depth == 0) {
              cursor = tag.end;
              lastClosedEnd = tag.end;
              break;
            }
          }
        }
        cursor = tag.end;
      }

      final cleaned = _decodeHtmlEntities(buf.toString())
          .replaceAll('\u00A0', ' ')
          .replaceAll(RegExp(r'\n{3,}'), '\n\n')
          .trim();
      if (cleaned.isNotEmpty && LyricsMatching.hasUsableContent(cleaned)) {
        sections.add(cleaned);
      }
    }
    return sections.isEmpty ? null : sections.join('\n');
  }

  static String _decodeHtmlEntities(String input) => input
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&#x27;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&nbsp;', ' ')
      .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
        final code = int.tryParse(m.group(1)!);
        return (code != null && code >= 0 && code <= 0x10FFFF)
            ? String.fromCharCode(code)
            : m.group(0)!;
      })
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
        final code = int.tryParse(m.group(1)!, radix: 16);
        return (code != null && code >= 0 && code <= 0x10FFFF)
            ? String.fromCharCode(code)
            : m.group(0)!;
      })
      .replaceAll('&amp;', '&');
}
