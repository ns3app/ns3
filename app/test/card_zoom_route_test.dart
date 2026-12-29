import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/routes/card_zoom_route.dart';
import 'package:ns3/routes/page_transitions.dart';

void main() {
  testWidgets(
    'CardZoomSource opens CardZoomPageRoute from card rect and responds to predictive back',
    (tester) async {
      late AppBackSwipe backSwipe;
      late BuildContext rootContext;
      Route<dynamic>? pushedRoute;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(pageTransitionsTheme: appPageTransitionsTheme),
          home: Builder(
            builder: (context) {
              rootContext = context;
              backSwipe = AppBackSwipe(() => [Navigator.maybeOf(rootContext)]);
              return Scaffold(
                body: Padding(
                  padding: const EdgeInsets.only(left: 24, top: 120),
                  child: CardZoomSource(
                    radius: 12,
                    child: InkWell(
                      onTap: () {
                        final route = cardPageRoute<void>(
                          Navigator.of(context),
                          (_) => const Scaffold(
                            body: Center(child: Text('Album Detail')),
                          ),
                        );
                        pushedRoute = route;
                        Navigator.of(context).push(route);
                      },
                      child: const SizedBox(
                        width: 140,
                        height: 180,
                        child: Text('Album Card'),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );

      final cardRect = tester.getRect(find.text('Album Card'));
      await tester.tap(find.text('Album Card'));
      await tester.pump();
      expect(pushedRoute, isA<CardZoomPageRoute<void>>());

      // Mid-open: scaled between card width (140) and full viewport (800).
      await tester.pump(const Duration(milliseconds: 90));
      expect(find.text('Album Detail'), findsOneWidget);
      final midOpenRect = tester.getRect(find.text('Album Detail'));
      expect(midOpenRect.width, lessThan(cardRect.width + 660));
      final detailTransform = tester
          .widgetList<Transform>(
            find.ancestor(
              of: find.text('Album Detail'),
              matching: find.byType(Transform),
            ),
          )
          .firstWhere((t) => t.transform.storage[0] < 0.999);
      expect(detailTransform.transform.storage[0], lessThan(0.95));
      expect(detailTransform.transform.storage[0], greaterThan(0.1));

      // Settled full screen.
      await tester.pumpAndSettle();
      expect(find.text('Album Detail'), findsOneWidget);

      // Predictive back swipe shrinks route to trailing-edge rounded card.
      final started = backSwipe.handleStartBackGesture(
        PredictiveBackEvent.fromMap(const {
          'touchOffset': [12.0, 300.0],
          'progress': 0.5,
          'swipeEdge': 0,
        }),
      );
      expect(started, isTrue);
      await tester.pump();

      final swipeTransform = tester
          .widgetList<Transform>(
            find.ancestor(
              of: find.text('Album Detail'),
              matching: find.byType(Transform),
            ),
          )
          .firstWhere((t) => t.transform.storage[0] < 0.999);
      // At progress=0.5, scale = 1 - 0.40 * 0.5 = 0.80.
      expect(swipeTransform.transform.storage[0], closeTo(0.80, 0.01));
      final swipeClip = tester
          .widgetList<ClipRRect>(
            find.ancestor(
              of: find.text('Album Detail'),
              matching: find.byType(ClipRRect),
            ),
          )
          .firstWhere((c) => c.clipBehavior == Clip.antiAlias);
      expect(swipeClip.clipBehavior, Clip.antiAlias);

      // Commit back swipe zooms back out and removes Album Detail.
      backSwipe.handleCommitBackGesture();
      await tester.pumpAndSettle();
      expect(find.text('Album Detail'), findsNothing);
      expect(find.text('Album Card'), findsOneWidget);
    },
  );

  testWidgets(
    'CardZoomRow zooms from artwork key bounds even when tapping row title',
    (tester) async {
      Route<dynamic>? pushedRoute;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(pageTransitionsTheme: appPageTransitionsTheme),
          home: Scaffold(
            body: CardZoomRow(
              radius: 10,
              builder: (context, artKey) => ListTile(
                leading: SizedBox(
                  key: artKey,
                  width: 52,
                  height: 52,
                  child: const ColoredBox(color: Colors.blue),
                ),
                title: const Text('My Saved Album'),
                onTap: () {
                  final route = cardPageRoute<void>(
                    Navigator.of(context),
                    (_) => const Scaffold(
                      body: Center(child: Text('Saved Album Page')),
                    ),
                  );
                  pushedRoute = route;
                  Navigator.of(context).push(route);
                },
              ),
            ),
          ),
        ),
      );

      // Tap far right on the title text, NOT directly on the 52x52 artwork.
      await tester.tap(find.text('My Saved Album'));
      await tester.pump();
      expect(pushedRoute, isA<CardZoomPageRoute<void>>());

      // Frame right after launch: scaled down close to 52 / 800 (0.065), NOT 1.0!
      await tester.pump(const Duration(milliseconds: 16));
      final zoomTransform = tester
          .widgetList<Transform>(
            find.ancestor(
              of: find.text('Saved Album Page'),
              matching: find.byType(Transform),
            ),
          )
          .firstWhere((t) => t.transform.storage[0] < 0.999);
      expect(zoomTransform.transform.storage[0], lessThan(0.35));

      await tester.pumpAndSettle();
      expect(find.text('Saved Album Page'), findsOneWidget);
    },
  );
}
