import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/screens/listening_rewind_screen.dart';
import 'package:ns3/services/listening_rewind.dart';

void main() {
  group('ListeningRewindSpotlight', () {
    test('uses December yearly and 28-day monthly cycle', () {
      expect(
        ListeningRewindSpotlight.at(DateTime(2026, 12, 29)),
        ListeningRewindSpotlight.yearly,
      );
      expect(
        ListeningRewindSpotlight.at(DateTime(2024, 1, 1)),
        ListeningRewindSpotlight.monthly,
      );
      expect(
        ListeningRewindSpotlight.at(DateTime(2024, 1, 7)),
        ListeningRewindSpotlight.monthly,
      );
      expect(ListeningRewindSpotlight.at(DateTime(2024, 1, 8)), isNull);
      expect(
        ListeningRewindSpotlight.at(DateTime(2024, 1, 29)),
        ListeningRewindSpotlight.monthly,
      );
      expect(ListeningRewindSpotlight.at(DateTime(2024, 2, 5)), isNull);
    });
  });

  group('ListeningRecorder & JSON store', () {
    test('accrues elapsed time, splits midnight, counts play once at 30s',
        () async {
      final tmp = await Directory.systemTemp.createTemp('ns3_rewind_test_');
      addTearDown(() async {
        ListeningStatisticsStore.debugBaseDirectory = null;
        await ListeningStatisticsStore.instance.debugReset();
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      ListeningStatisticsStore.debugBaseDirectory = tmp.path;
      await ListeningStatisticsStore.instance.debugReset();

      var fakeElapsed = Duration.zero;
      var fakeNow = DateTime(2026, 12, 28, 23, 59, 40);
      final recorder = ListeningRecorder(
        write: ListeningStatisticsStore.instance.add,
        elapsed: () => fakeElapsed,
        now: () => fakeNow,
      );

      const track = ListeningTrack(
        key: 't1',
        title: 'Midnight Song',
        artist: 'Artist A, Artist B',
        album: 'Night Album',
        artwork: 'https://example.com/art.jpg',
      );

      recorder.update(track, playing: true);
      fakeElapsed = const Duration(seconds: 40);
      fakeNow = DateTime(2026, 12, 29, 0, 0, 20);
      recorder.update(track, playing: false);
      // Paused time should not accrue.
      fakeElapsed = const Duration(seconds: 120);
      fakeNow = DateTime(2026, 12, 29, 0, 1, 40);
      await recorder.flush();

      final range = ListeningRewindRange.of(
        ListeningRewindPeriod.weeks,
        DateTime(2026, 12, 29),
      );
      final rewind = await ListeningStatisticsStore.instance.readRewind(range);
      expect(rewind.summary.milliseconds, 40000);
      expect(rewind.summary.plays, 1);
      expect(rewind.summary.days['2026-12-28'], 20000);
      expect(rewind.summary.days['2026-12-29'], 20000);
      expect(rewind.longestStreak, 2);
      expect(rewind.isEmpty, isTrue); // < 60,000 ms
    });
  });

  group('computeListeningRewindFromEntries', () {
    test('computes highlights, discoveries, replay, and year details', () {
      const a = ListeningTrack(
        key: 'a',
        title: 'Song A',
        artist: 'Arijit, Pritam',
        album: 'Album One',
        artwork: 'https://example.com/a.jpg',
      );
      const b = ListeningTrack(
        key: 'b',
        title: 'Song B',
        artist: 'Shreya',
        album: 'Album Two',
        artwork: 'https://example.com/b.jpg',
      );
      final entries = [
        // Prior year baseline for changePercent + newArtists.
        ListeningDailyEntry(
          day: '2025-11-10',
          track: a,
          milliseconds: 120000,
          plays: 1,
        ),
        ListeningDailyEntry(
          day: '2026-01-05',
          track: a,
          milliseconds: 180000,
          plays: 2,
        ),
        ListeningDailyEntry(
          day: '2026-01-06',
          track: a,
          milliseconds: 240000,
          plays: 3,
        ),
        ListeningDailyEntry(
          day: '2026-05-10',
          track: b,
          milliseconds: 300000,
          plays: 4,
        ),
        ListeningDailyEntry(
          day: '2026-12-29',
          track: a,
          milliseconds: 180000,
          plays: 1,
        ),
      ];
      final range = ListeningRewindRange.of(
        ListeningRewindPeriod.year,
        DateTime(2026, 12, 29),
      );
      final rewind = computeListeningRewindFromEntries(
        entries,
        range,
        yearly: true,
      );

      expect(rewind.isEmpty, isFalse);
      expect(rewind.summary.milliseconds, 900000);
      expect(rewind.summary.plays, 10);
      expect(rewind.previousMilliseconds, 120000);
      expect(rewind.changePercent, 650);
      expect(rewind.newArtists, ['Shreya']);
      expect(rewind.longestStreak, 2);
      expect(rewind.peakDay, DateTime(2026, 5, 10));
      expect(rewind.replay?.track.key, 'b');
      expect(rewind.replay?.plays, 4);
      expect(rewind.topAlbums.first.album, 'Album One');
      expect(rewind.year?.firstPlay?.track.key, 'a');
      expect(rewind.year?.firstPlay?.day, DateTime(2026, 1, 5));
      expect(rewind.year?.loyalArtistDays, 3);
      expect(rewind.year?.monthlyTopArtists[5], 'Shreya');
    });

    test('omits newArtists when no prior history exists', () {
      const a = ListeningTrack(
        key: 'a',
        title: 'Only Song',
        artist: 'Solo',
        album: 'Debut',
      );
      final entries = [
        ListeningDailyEntry(
          day: '2026-12-28',
          track: a,
          milliseconds: 180000,
          plays: 2,
        ),
      ];
      final range = ListeningRewindRange.of(
        ListeningRewindPeriod.weeks,
        DateTime(2026, 12, 29),
      );
      final rewind = computeListeningRewindFromEntries(entries, range);
      expect(rewind.newArtists, isEmpty);
      expect(rewind.replay, isNull); // < 3 plays
    });
  });

  testWidgets('RewindShareCard renders 1080x1920 layout with ns3 brand',
      (tester) async {
    const t = ListeningTrack(
      key: 'x',
      title: 'Starlight',
      artist: 'Nova',
      album: 'Orbit',
    );
    final rewind = computeListeningRewindFromEntries(
      [
        ListeningDailyEntry(
          day: '2026-12-28',
          track: t,
          milliseconds: 300000,
          plays: 3,
        ),
      ],
      ListeningRewindRange.of(
        ListeningRewindPeriod.weeks,
        DateTime(2026, 12, 29),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FittedBox(
            child: RewindShareCard(
              rewind: rewind,
              period: ListeningRewindPeriod.weeks,
              coverColor: Colors.indigo,
            ),
          ),
        ),
      ),
    );
    expect(find.text('ns3'), findsOneWidget);
    expect(find.text('Starlight'), findsOneWidget);
    expect(find.text('Nova'), findsNWidgets(2));
  });
}
