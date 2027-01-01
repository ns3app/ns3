import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/services/lyrics_matching.dart';
import 'package:ns3/services/lyrics_service.dart';

void main() {
  test('parseLrc strips closing end-time tags and preserves exact word timings', () {
    const raw = '[00:26.350]Dekho </00:26.824> dekho </00:27.200> jaise </00:27.630> mere </00:28.190> iraaday</00:29.120>\n'
        '[00:29.500]Waise </00:30.196>kahaan </00:30.773>tere </00:31.372> yahan </00:31.946> the</00:32.317>\n'
        '[00:33.000]Kya </00:33.500>baat';

    final lines = LyricsService.parseLrc(raw, totalDurationMs: 40000);
    expect(lines.length, 3);

    expect(lines[0].text, 'Dekho dekho jaise mere iraaday');
    expect(lines[0].words.map((w) => w.text).toList(),
        ['Dekho', 'dekho', 'jaise', 'mere', 'iraaday']);
    expect(lines[0].words[0].startMs, 26350);
    expect(lines[0].words[0].endMs, 26824);
    expect(lines[0].words[1].startMs, 26824);
    expect(lines[0].words[1].endMs, 27200);
    expect(lines[0].words[4].startMs, 28190);
    expect(lines[0].words[4].endMs, 29120);

    expect(lines[1].text, 'Waise kahaan tere yahan the');
    expect(lines[1].words.map((w) => w.text).toList(),
        ['Waise', 'kahaan', 'tere', 'yahan', 'the']);
    expect(lines[1].text.contains('</'), isFalse);

    expect(lines[2].text, 'Kya baat');
    expect(lines[2].words.map((w) => w.text).toList(), ['Kya', 'baat']);
  });

  test('parseLrc handles paired open/close tags and previously cached malformed lines', () {
    const paired = '[00:10.00]<00:10.00>Hello</00:10.45> <00:10.60>world</00:11.10>\n'
        '[00:26.35]<00:26.35>Dekho <00:26.70></00:26.824> <00:26.82>dekho';

    final lines = LyricsService.parseLrc(paired, totalDurationMs: 30000);
    final lyricLines = lines.where((l) => !l.isInstrumentalGap).toList();
    expect(lyricLines.length, 2);

    expect(lyricLines[0].text, 'Hello world');
    expect(lyricLines[0].words.length, 2);
    expect(lyricLines[0].words[0].startMs, 10000);
    expect(lyricLines[0].words[0].endMs, 10450);
    expect(lyricLines[0].words[1].startMs, 10600);
    expect(lyricLines[0].words[1].endMs, 11100);

    expect(lyricLines[1].text, 'Dekho dekho');
    expect(lyricLines[1].words.map((w) => w.text).toList(), ['Dekho', 'dekho']);
    expect(lyricLines[1].text.contains('</'), isFalse);
  });

  test('parseLrc strips closing tags in background vocal lines', () {
    const raw = '[00:10.00]<00:10.00>Main</00:10.50>\n'
        '[bg:<00:10.20>Ooh</00:10.80> <00:10.90>yeah</00:11.40>]';

    final lines = LyricsService.parseLrc(raw, totalDurationMs: 20000);
    expect(lines.length, 2);
    expect(lines[1].isBackground, isTrue);
    expect(lines[1].text, 'Ooh yeah');
    expect(lines[1].words.map((w) => w.text).toList(), ['Ooh', 'yeah']);
  });

  test('hasUsableContent ignores bare closing timestamp tags', () {
    expect(LyricsMatching.hasUsableContent('[00:10.00]</00:10.50>'), isFalse);
    expect(LyricsMatching.hasUsableContent('[00:10.00]Hello</00:10.50>'), isTrue);
  });
}
