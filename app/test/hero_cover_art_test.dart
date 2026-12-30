import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/backend.dart';
import 'package:ns3/routes/page_transitions.dart';
import 'package:ns3/screens/collection_screen.dart';
import 'package:ns3/services/audio_handler.dart';
import 'package:ns3/widgets/cover_art.dart';

class _DelayedCollectionBackend implements BackendClient {
  final Completer<Map<String, dynamic>> completer;
  _DelayedCollectionBackend(this.completer);

  @override
  Future<dynamic> callProvider(
    String kind,
    String method, {
    List<dynamic> args = const [],
    String? source,
  }) =>
      completer.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() {
    audioHandler = Ns3AudioHandler();
  });

  testWidgets(
    'HeroCoverArt flies on push/pop without duplicating during predictive back',
    (tester) async {
      late AppBackSwipe backSwipe;
      late BuildContext rootContext;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(pageTransitionsTheme: appPageTransitionsTheme),
          home: Builder(
            builder: (context) {
              rootContext = context;
              backSwipe = AppBackSwipe(() => [Navigator.maybeOf(rootContext)]);
              return Scaffold(
                body: Padding(
                  padding: const EdgeInsets.only(left: 24, top: 160),
                  child: GestureDetector(
                    onTap: () => Navigator.of(context).push(
                      SteadyPageRoute<void>(
                        builder: (_) => const Scaffold(
                          body: Padding(
                            padding: EdgeInsets.only(top: 120),
                            child: Center(
                              child: HeroCoverArt(
                                heroTag: 'ns3-test-album-hero',
                                heroCardRadius: 12,
                                heroHeaderRadius: 28,
                                isHeader: true,
                                url: '',
                                size: 196,
                                radius: 28,
                                elevated: true,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    child: const HeroCoverArt(
                      heroTag: 'ns3-test-album-hero',
                      heroCardRadius: 12,
                      url: '',
                      size: 120,
                      radius: 12,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );

      final cardHero = find.byType(HeroCoverArt);
      expect(cardHero, findsOneWidget);
      await tester.tap(cardHero);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      // Mid-push: Hero flight shuttle is active in the overlay with rounded ClipRRect.
      final shuttleClips = find.byWidgetPredicate(
        (w) => w is ClipRRect && w.clipBehavior == Clip.antiAlias,
      );
      expect(shuttleClips, findsWidgets);

      await tester.pumpAndSettle();
      expect(find.byType(CoverArt), findsOneWidget);

      // Predictive back swipe keeps the artwork strictly inside the leaving
      // card with zero separate unscaled Hero flight copy: at most 1 CoverArt
      // on the underlying route and 1 inside the leaving card (never 3).
      final started = backSwipe.handleStartBackGesture(
        PredictiveBackEvent.fromMap(const {
          'touchOffset': [12.0, 300.0],
          'progress': 0.25,
          'swipeEdge': 0,
        }),
      );
      expect(started, isTrue);
      await tester.pump();
      expect(find.byType(CoverArt), findsNWidgets(2));
      expect(
        find.byWidgetPredicate(
          (w) => w is Hero && w.tag == 'ns3-test-album-hero',
        ),
        findsNWidgets(2),
      );

      backSwipe.handleUpdateBackGestureProgress(
        PredictiveBackEvent.fromMap(const {
          'touchOffset': [120.0, 300.0],
          'progress': 0.65,
          'swipeEdge': 0,
        }),
      );
      await tester.pump();
      expect(find.byType(CoverArt), findsNWidgets(2));

      backSwipe.handleCommitBackGesture();
      await tester.pumpAndSettle();
      expect(find.byType(CoverArt), findsOneWidget);

      // Re-open and pop via Navigator (back button path): Hero lands cleanly.
      await tester.tap(cardHero);
      await tester.pumpAndSettle();
      Navigator.of(rootContext).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      // During button pop, Hero flight replaces the source/dest children with
      // a single flying shuttle (1 CoverArt visible onstage).
      expect(find.byType(CoverArt), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byType(CoverArt), findsOneWidget);
    },
  );

  testWidgets(
    'CollectionScreen removes big Album header, preserves Hero across load, and renders tracks without overflow',
    (tester) async {
      final completer = Completer<Map<String, dynamic>>();

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(pageTransitionsTheme: appPageTransitionsTheme),
          home: Builder(
            builder: (context) => Scaffold(
              body: GestureDetector(
                onTap: () => Navigator.of(context).push(
                  SteadyPageRoute<void>(
                    builder: (_) => CollectionScreen(
                      backend: _DelayedCollectionBackend(completer),
                      kind: 'album',
                      id: 'MPREb_test',
                      title: 'Jiyara',
                      initialArtist: 'Kushagra',
                      initialAlbumType: 'single',
                      heroTag: 'ns3-col-test',
                      heroCardRadius: 12,
                    ),
                  ),
                ),
                child: const HeroCoverArt(
                  heroTag: 'ns3-col-test',
                  heroCardRadius: 12,
                  url: '',
                  size: 140,
                  radius: 12,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(HeroCoverArt));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // No oversized "Album" header bar and no TrackListSkeleton overflow.
      expect(find.text('Album'), findsNothing);
      final loadingHeroState = tester.state(
        find.descendant(
          of: find.byType(CollectionScreen),
          matching: find.byType(Hero),
        ),
      );

      // Finish loading tracks mid-push.
      completer.complete({
        'id': 'MPREb_test',
        'name': 'Jiyara',
        'artists': 'Kushagra & Vampire',
        'album_type': 'single',
        'cover_url': '',
        'tracks': [
          {
            'id': 'vid123',
            'name': 'Jiyara',
            'artists': 'Kushagra & Vampire',
            'duration_ms': 165000,
          },
        ],
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Same Hero State instance is preserved across loading -> loaded.
      final loadedHeroState = tester.state(
        find.descendant(
          of: find.byType(CollectionScreen),
          matching: find.byType(Hero),
        ),
      );
      expect(identical(loadingHeroState, loadedHeroState), isTrue);

      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Album'), findsNothing);
      expect(find.text('1 track'), findsOneWidget);
      expect(find.text('This collection has no tracks'), findsNothing);
    },
  );
}
