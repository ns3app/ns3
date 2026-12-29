import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/models.dart';
import 'package:ns3/services/lyric_models.dart';
import 'package:ns3/services/lyrics_matching.dart';
import 'package:ns3/services/lyrics_payloads.dart';
import 'package:ns3/services/lyrics_service.dart';

Track _track({
  String id = 't1',
  String name = 'Example Song',
  String artists = 'First Artist & Guest Artist',
  int durationMs = 200000,
  String source = '',
}) =>
    Track(
      id: id,
      name: name,
      artists: artists,
      durationMs: durationMs,
      source: source,
    );

void main() {
  group('LyricsMatching', () {
    test('normalizes titles, folds artist diacritics, and simplifies editions',
        () {
      expect(
        LyricsMatching.simplifyTrack('Song (feat. Guest) (Live)'),
        'song',
      );
      expect(
        LyricsMatching.simplifyTrack('Dil Jaaniye (From "Khandaani Shafakhana")'),
        'dil jaaniye',
      );
      expect(LyricsMatching.normalizeLooseArtist('Beyoncé'), 'beyonce');
      expect(LyricsMatching.normalizeLooseArtist('Đorđe & Groß'), 'djordje gross');
      expect(
        LyricsMatching.primaryArtist('First with Guest, Second'),
        'First with Guest',
      );
      expect(LyricsMatching.isLikelyInstrumental('Theme (Instrumental)'), isTrue);
      expect(LyricsMatching.isLikelyInstrumental('My Song [Inst.]'), isTrue);
      expect(LyricsMatching.isLikelyInstrumental('Instant Love'), isFalse);
      expect(LyricsMatching.isrcPath(' usug11904206 '), 'USUG11904206');
      expect(LyricsMatching.isrcPath('../../secret'), isNull);
    });

    test('matches collaborators, decorated YouTube titles, and clock durations',
        () {
      expect(
        LyricsMatching.artistsMatchAll(
          'Guest Artist, First Artist',
          'First Artist & Guest Artist',
        ),
        isTrue,
      );
      expect(
        LyricsMatching.artistsMatchAll(
          'First Artist',
          'First Artist & Guest Artist',
        ),
        isFalse,
      );
      expect(
        LyricsMatching.titlesMatch(
          'Arijit Singh - Tum Hi Ho Official Video',
          'Tum Hi Ho',
          decorated: true,
        ),
        isTrue,
      );
      expect(
        LyricsMatching.artistInTitle(
          'Arijit Singh - Tum Hi Ho Official Video',
          'Arijit Singh',
        ),
        isTrue,
      );
      expect(LyricsMatching.clockDuration('3:20'), 200.0);
      expect(LyricsMatching.clockDuration('1:02:03'), 3723.0);
    });

    test('selectLrcLib prefers synced over plain within duration tolerance', () {
      final results = [
        {
          'trackName': 'Example',
          'artistName': 'Artist One',
          'duration': 200.0,
          'plainLyrics': 'Plain line',
          'syncedLyrics': '',
        },
        {
          'trackName': 'Example',
          'artistName': 'Artist One',
          'duration': 201.0,
          'plainLyrics': 'Plain line',
          'syncedLyrics': '[00:01.00]Synced line',
        },
        {
          'trackName': 'Example',
          'artistName': 'Artist One',
          'duration': 260.0,
          'plainLyrics': '',
          'syncedLyrics': '[00:01.00]Wrong duration',
        },
      ];
      final picked = LyricsMatching.selectLrcLib(
        results,
        query: 'Artist One Example',
        track: 'Example',
        artist: 'Artist One',
        durationSec: 200.0,
      );
      expect(picked?['syncedLyrics'], '[00:01.00]Synced line');
    });
  });

  group('LyricsPayloads', () {
    test('formatZarzLrcApple preserves background lines and v3 primary side', () {
      const raw = '''
      {
        "type": "syllable",
        "metadata": {
          "agents": [
            {"id": "v1", "type": "person"},
            {"id": "v2", "type": "person"},
            {"id": "v3", "type": "group"}
          ]
        },
        "content": [
          {
            "timestamp": 1000,
            "endtime": 3000,
            "oppositeTurn": true,
            "agent": "v3",
            "text": [
              {"text": "Hello", "part": false, "timestamp": 1000, "endtime": 1800},
              {"text": "world", "part": false, "timestamp": 1800, "endtime": 3000}
            ],
            "backgroundLines": [
              {
                "timestamp": 2000,
                "endtime": 3500,
                "text": [
                  {"text": "ooh", "part": false, "timestamp": 2000, "endtime": 3500}
                ]
              }
            ]
          }
        ]
      }
      ''';
      final elrc = LyricsPayloads.formatZarzLrcApple(raw)!;
      expect(elrc, contains('v1:'));
      expect(elrc, isNot(contains('v2:')));
      expect(elrc, contains('[bg:<00:02.00>'));

      final lines = LyricsService.parseLrc(elrc, totalDurationMs: 5000);
      expect(lines.length, 2);
      expect(lines[0].agentId, 'v1');
      expect(lines[0].role, LyricRole.lead);
      expect(lines[0].text, 'Hello world');
      expect(lines[1].role, LyricRole.background);
      expect(lines[1].text, 'ooh');
    });

    test('formatKpoe splits background syllables and extracts Genius HTML', () {
      final kpoe = LyricsPayloads.formatKpoe({
        'type': 'word',
        'lyrics': [
          {
            'time': 1000,
            'syllabus': [
              {'time': 1000, 'text': 'Sing '},
              {'time': 1500, 'text': 'along'},
              {'time': 1800, 'text': 'yeah', 'isBackground': true},
            ],
          }
        ],
      })!;
      expect(kpoe, contains('[00:01.00]<00:01.00>Sing <00:01.50>along'));
      expect(kpoe, contains('[bg:<00:01.80>yeah]'));

      const html = '''
      <div data-lyrics-container="true">
        <div data-exclude-from-selection="true">Contributors</div>
        First line<br/>Second &amp; third
      </div>
      ''';
      expect(
        LyricsPayloads.extractGeniusText(html),
        'First line\nSecond & third',
      );
      expect(
        LyricsPayloads.detectPayloadError('{"error":"not found"}'),
        'not found',
      );
      expect(LyricsPayloads.decodeBase64Text('SGVsbG8=\r\n'), 'Hello');
    });
  });

  group('LyricsService orchestration', () {
    test('prefers word-synced result from later provider within grace window',
        () async {
      final dir = await Directory.systemTemp.createTemp('ns3_lyr_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      final service = LyricsService.test(
        baseDirectory: dir.path,
        priorityGrace: const Duration(milliseconds: 250),
        builtInFetcher: (providerId, track) async {
          if (providerId == 'apple_music') {
            return const SyncedLyrics(
              isSynced: true,
              timing: LyricTiming.word,
              source: 'Apple Music',
              lines: [
                LyricLine(
                  startMs: 1000,
                  endMs: 3000,
                  text: 'ELRC line',
                  words: [
                    LyricWord(text: 'ELRC', startMs: 1000, endMs: 1800),
                    LyricWord(text: 'line', startMs: 1800, endMs: 3000),
                  ],
                ),
              ],
            );
          }
          if (providerId == 'betterlyrics') {
            await Future<void>.delayed(const Duration(milliseconds: 40));
            return const SyncedLyrics(
              isSynced: true,
              timing: LyricTiming.syllable,
              source: 'BetterLyrics • TTML',
              lines: [
                LyricLine(
                  startMs: 1000,
                  endMs: 3000,
                  text: 'TTML line',
                  words: [
                    LyricWord(text: 'TTML', startMs: 1000, endMs: 1800),
                    LyricWord(text: 'line', startMs: 1800, endMs: 3000),
                  ],
                ),
              ],
            );
          }
          return null;
        },
      );

      final result = await service.load(_track(id: 'race-1'));
      await service.flushDisk();
      expect(result.source, 'BetterLyrics • TTML');
      expect(result.timing, LyricTiming.syllable);
    });

    test('matches exact default 1..10 provider priority and format fallback order',
        () {
      expect(
        LyricsService.defaultProviderIds,
        const [
          'apple_music',
          'betterlyrics',
          'lrcred',
          'lyricsplus',
          'zarz',
          'lrclib',
          'musixmatch',
          'qqmusic',
          'netease',
          'kugou',
        ],
      );

      const plain = SyncedLyrics(
        isSynced: false,
        timing: LyricTiming.none,
        source: 'Plain',
        lines: [LyricLine(startMs: 0, endMs: 0, text: 'Hi', words: [])],
      );
      const lrc = SyncedLyrics(
        isSynced: true,
        timing: LyricTiming.line,
        source: 'LRCLIB',
        lines: [LyricLine(startMs: 0, endMs: 1000, text: 'Hi', words: [])],
      );
      const elrc = SyncedLyrics(
        isSynced: true,
        timing: LyricTiming.word,
        source: 'Apple Music',
        lines: [
          LyricLine(
            startMs: 0,
            endMs: 1000,
            text: 'Hi',
            words: [LyricWord(text: 'Hi', startMs: 0, endMs: 1000)],
          ),
        ],
      );
      const ttml = SyncedLyrics(
        isSynced: true,
        timing: LyricTiming.syllable,
        source: 'lrc.red • TTML',
        lines: [
          LyricLine(
            startMs: 0,
            endMs: 1000,
            text: 'Hi',
            words: [LyricWord(text: 'Hi', startMs: 0, endMs: 1000)],
          ),
        ],
      );
      expect(
        LyricsMatching.timingRank(ttml).value,
        greaterThan(LyricsMatching.timingRank(elrc).value),
      );
      expect(
        LyricsMatching.timingRank(elrc).value,
        greaterThan(LyricsMatching.timingRank(lrc).value),
      );
      expect(
        LyricsMatching.timingRank(lrc).value,
        greaterThan(LyricsMatching.timingRank(plain).value),
      );
    });

    test('answers instrumental heuristic immediately and lists built-in providers',
        () async {
      final dir = await Directory.systemTemp.createTemp('ns3_inst_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final service = LyricsService.test(baseDirectory: dir.path);
      final inst = await service.load(_track(id: 'i1', name: 'Intro (Instrumental)'));
      expect(inst.isInstrumental, isTrue);
      expect(inst.source, 'Heuristic: Instrumental');

      final ids = service.providersFor(_track()).map((p) => p.id).toList();
      expect(
        ids,
        containsAll([
          'lrcred',
          'apple_music',
          'zarz',
          'betterlyrics',
          'lyricsplus',
          'lrclib',
          'netease',
          'musixmatch',
          'qqmusic',
          'kugou',
          'spotify',
          'youtube',
          'genius',
          'lyricsovh',
          'extension',
        ]),
      );
    });
  });
}
