import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/backend.dart';
import 'package:ns3/screens/home_screen.dart';
import 'package:ns3/services/audio_handler.dart';
import 'package:ns3/services/library_store.dart';

class _FakeLoadedExtension extends ExtensionInfo {
  const _FakeLoadedExtension() : super(record: const {'name': 'ns3-stream'});

  @override
  bool get enabled => true;

  @override
  bool get loaded => true;
}

class _FakeHomeBackend implements BackendClient {
  final Map<String, dynamic> feed;
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);
  int refreshCalls = 0;
  _FakeHomeBackend(this.feed);

  @override
  List<ExtensionInfo> get extensions => const [_FakeLoadedExtension()];

  @override
  ValueListenable<int> get revision => _revision;

  @override
  Future<dynamic> callProvider(
    String kind,
    String method, {
    List<dynamic> args = const [],
    String? source,
  }) async {
    if (method == 'getHomeFeed') {
      if (args.isNotEmpty && args.first == true) refreshCalls++;
      return feed;
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _sampleHomeFeed() => {
      'region': 'IN',
      'shelves': [
        {
          'title': 'Song mixes',
          'layout': 'list',
          'action': 'play_all',
          'items': [
            for (var i = 1; i <= 10; i++)
              {
                'id': 'trk-$i',
                'name': 'Track $i',
                'artists': 'Artist $i',
                'item_type': 'track',
                'cover_url': '',
              },
          ],
        },
        {
          'title': 'Albums for you',
          'layout': 'carousel',
          'items': [
            {
              'id': 'alb-1',
              'name': 'Hidden Album',
              'artists': 'Someone',
              'item_type': 'album',
              'cover_url': '',
            },
          ],
        },
        {
          'title': 'New releases',
          'layout': 'carousel',
          'items': [
            {
              'id': 'rel-1',
              'name': 'Hidden Release',
              'artists': 'Someone',
              'item_type': 'album',
              'cover_url': '',
            },
          ],
        },
      ],
    };

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    const drmEvents = MethodChannel('com.music.ns3/drmPlayerEvents');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(drmEvents, (_) async => null);
    audioHandler = Ns3AudioHandler();
  });

  for (final size in [const Size(390, 844), const Size(360, 740)]) {
    testWidgets(
      'HomeScreen shows 6 Song mixes rows per page above Listening stats with bouncing scroll and pull-to-refresh at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final dir = Directory.systemTemp.createTempSync('ns3_home_test_');
        LibraryStore.debugBaseDirectory = dir.path;
        addTearDown(() {
          LibraryStore.debugBaseDirectory = null;
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        final backend = _FakeHomeBackend(_sampleHomeFeed());
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomeScreen(backend: backend),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Song mixes'), findsOneWidget);
        expect(find.text('Albums for you'), findsNothing);
        expect(find.text('New releases'), findsNothing);
        expect(find.text('Hidden Album'), findsNothing);
        expect(find.text('Hidden Release'), findsNothing);

        // First page shows tracks 1..6 vertically, while tracks 7..10 live in
        // the next horizontal column.
        for (var i = 1; i <= 6; i++) {
          expect(find.text('Track $i'), findsOneWidget);
        }
        final track1X = tester.getTopLeft(find.text('Track 1')).dx;
        final track6X = tester.getTopLeft(find.text('Track 6')).dx;
        expect((track1X - track6X).abs(), lessThan(1.0));
        expect(find.text('Listening stats'), findsOneWidget);
        expect(find.text('Plays'), findsOneWidget);
        expect(find.text('Time'), findsOneWidget);
        expect(find.text('Tracks'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Listening stats')).dy,
          greaterThan(tester.getBottomLeft(find.text('Track 6')).dy),
        );

        // Vertical viewport uses elastic BouncingScrollPhysics (upward bounce
        // allowed, header collapses on scroll) while downward overscroll drives
        // pull-to-refresh.
        final verticalScrollables = find.byWidgetPredicate(
          (w) => w is Scrollable && w.axis == Axis.vertical,
        );
        expect(verticalScrollables, findsOneWidget);
        final vState = tester.state<ScrollableState>(verticalScrollables);
        expect(vState.widget.physics, isA<AlwaysScrollableScrollPhysics>());
        expect(
          (vState.widget.physics as AlwaysScrollableScrollPhysics).parent,
          isA<BouncingScrollPhysics>(),
        );

        final horizontalScrollables = find.byWidgetPredicate(
          (w) => w is Scrollable && w.axis == Axis.horizontal,
        );
        expect(horizontalScrollables, findsOneWidget);

        // Upward drag bounces past 0 instead of clamping rigidly (first move
        // wins the gesture arena past slop, second move drives overscroll).
        final upGesture = await tester.startGesture(
          tester.getCenter(find.byType(HomeScreen)),
        );
        await upGesture.moveBy(const Offset(0, -30));
        await tester.pump();
        await upGesture.moveBy(const Offset(0, -120));
        await tester.pump();
        expect(vState.position.pixels, greaterThan(0.0));
        await upGesture.up();
        await tester.pumpAndSettle();

        // Pulling down refreshes Song mixes via ExpressiveRefreshIndicator.
        await tester.drag(
          find.byType(HomeScreen),
          const Offset(0, 260),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 400));
        expect(backend.refreshCalls, 1);
        await tester.pumpAndSettle();
      },
    );
  }
}
