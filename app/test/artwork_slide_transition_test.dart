import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/player/now_playing_screen.dart';

void main() {
  Widget buildHost({
    required String trackKey,
    required String artworkUrl,
    required int skipDirection,
    required double progress,
    bool playing = true,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 300,
            height: 300,
            child: SharedMorphArtwork(
              trackKey: trackKey,
              artworkUrl: artworkUrl,
              skipDirection: skipDirection,
              playing: playing,
              progress: AlwaysStoppedAnimation<double>(progress),
            ),
          ),
        ),
      ),
    );
  }

  double slideOffsetX(WidgetTester tester, String slotKey) {
    final transform = tester.widget<Transform>(
      find.byKey(ValueKey(slotKey)),
    );
    return transform.transform.storage[12];
  }

  testWidgets('next skip slides outgoing left and incoming from right',
      (tester) async {
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-a',
        artworkUrl: '',
        skipDirection: 1,
        progress: 1.0,
      ),
    );
    expect(find.byKey(const ValueKey('art-slot-current-track-a')),
        findsOneWidget);
    expect(slideOffsetX(tester, 'art-slot-current-track-a'), 0.0);

    // No opacity crossfade on song change.
    expect(find.byType(AnimatedSwitcher), findsNothing);

    // Trigger next skip to track B.
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-b',
        artworkUrl: '',
        skipDirection: 1,
        progress: 1.0,
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));

    final curDx = slideOffsetX(tester, 'art-slot-current-track-b');
    final outDx = slideOffsetX(tester, 'art-slot-outgoing-track-a');
    expect(curDx, greaterThan(0.0));
    expect(outDx, lessThan(0.0));
    // Constant gap >= card width (300px) so the two cards never overlap.
    expect(curDx - outDx, greaterThanOrEqualTo(324.0));
    expect(find.byType(AnimatedSwitcher), findsNothing);

    await tester.pumpAndSettle();
    expect(slideOffsetX(tester, 'art-slot-current-track-b'), 0.0);
    expect(find.byKey(const ValueKey('art-slot-outgoing-track-a')),
        findsNothing);
  });

  testWidgets('previous skip slides outgoing right and incoming from left',
      (tester) async {
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-b',
        artworkUrl: '',
        skipDirection: -1,
        progress: 1.0,
      ),
    );
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-a',
        artworkUrl: '',
        skipDirection: -1,
        progress: 1.0,
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));

    final curDx = slideOffsetX(tester, 'art-slot-current-track-a');
    final outDx = slideOffsetX(tester, 'art-slot-outgoing-track-b');
    expect(curDx, lessThan(0.0));
    expect(outDx, greaterThan(0.0));
    expect(outDx - curDx, greaterThanOrEqualTo(324.0));

    await tester.pumpAndSettle();
    expect(slideOffsetX(tester, 'art-slot-current-track-a'), 0.0);
    expect(find.byKey(const ValueKey('art-slot-outgoing-track-b')),
        findsNothing);
  });

  testWidgets('rapid consecutive next skips never overlap or snap back',
      (tester) async {
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-a',
        artworkUrl: '',
        skipDirection: 1,
        progress: 1.0,
      ),
    );
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-b',
        artworkUrl: '',
        skipDirection: 1,
        progress: 1.0,
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    final bMidDx = slideOffsetX(tester, 'art-slot-current-track-b');
    expect(bMidDx, greaterThan(0.0));

    // Skip again to track C while track B is still entering from the right.
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-c',
        artworkUrl: '',
        skipDirection: 1,
        progress: 1.0,
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));

    final cDx = slideOffsetX(tester, 'art-slot-current-track-c');
    final bOutDx = slideOffsetX(tester, 'art-slot-outgoing-track-b');
    // B must keep moving left from its mid-flight position instead of snapping.
    expect(bOutDx, lessThanOrEqualTo(bMidDx));
    expect(cDx - bOutDx, greaterThanOrEqualTo(324.0));

    await tester.pumpAndSettle();
    expect(slideOffsetX(tester, 'art-slot-current-track-c'), 0.0);
    expect(find.byKey(const ValueKey('art-slot-outgoing-track-b')),
        findsNothing);
  });

  testWidgets('mini player clips the slide tightly with zero extra gap',
      (tester) async {
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-a',
        artworkUrl: '',
        skipDirection: 1,
        progress: 0.0,
      ),
    );
    await tester.pumpWidget(
      buildHost(
        trackKey: 'track-b',
        artworkUrl: '',
        skipDirection: 1,
        progress: 0.0,
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));

    final curDx = slideOffsetX(tester, 'art-slot-current-track-b');
    final outDx = slideOffsetX(tester, 'art-slot-outgoing-track-a');
    expect(curDx - outDx, closeTo(300.0, 0.5));
    expect(
      tester.widget<Stack>(
        find.ancestor(
          of: find.byKey(const ValueKey('art-slot-current-track-b')),
          matching: find.byType(Stack),
        ).first,
      ).clipBehavior,
      Clip.hardEdge,
    );

    await tester.pumpAndSettle();
    expect(slideOffsetX(tester, 'art-slot-current-track-b'), 0.0);
  });
}
