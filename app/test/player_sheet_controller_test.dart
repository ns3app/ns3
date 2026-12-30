import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/player/artwork_rect_tracker.dart';
import 'package:ns3/player/player_morph_host.dart';
import 'package:ns3/player/player_sheet_controller.dart';

void main() {
  testWidgets(
      'PlayerSheetController tracks 1:1 drag, velocity, snap & interval', (
    tester,
  ) async {
    final controller = PlayerSheetController(vsync: const TestVSync());
    addTearDown(controller.dispose);

    expect(controller.value, 0.0);
    expect(controller.isCollapsed, isTrue);
    expect(controller.isExpanded, isFalse);

    // Guards against non-positive travelDistance.
    controller.handleDragUpdate(-100, 0);
    expect(controller.value, 0.0);

    // Upward drag moves 1:1 with finger.
    controller.handleDragUpdate(-200, 800);
    expect(controller.value, closeTo(0.25, 0.001));
    expect(controller.interval(0.0, 0.25), closeTo(1.0, 0.001));
    expect(controller.interval(0.45, 1.0), 0.0);

    // Low velocity below 0.45 snaps collapsed.
    controller.handleDragEnd(100);
    await tester.pumpAndSettle();
    expect(controller.value, 0.0);
    expect(controller.isCollapsed, isTrue);

    // Fast upward fling expands even from 0.20.
    controller.handleDragUpdate(-160, 800);
    controller.handleDragEnd(-600);
    await tester.pumpAndSettle();
    expect(controller.value, 1.0);
    expect(controller.isExpanded, isTrue);

    // Fast downward fling collapses even from 0.90.
    controller.handleDragUpdate(80, 800);
    controller.handleDragEnd(700);
    await tester.pumpAndSettle();
    expect(controller.value, 0.0);

    // Position above 0.45 with zero velocity snaps expanded.
    controller.handleDragUpdate(-400, 800);
    expect(controller.value, closeTo(0.5, 0.001));
    controller.handleDragEnd(0);
    await tester.pumpAndSettle();
    expect(controller.isExpanded, isTrue);
  });

  testWidgets(
      'PlayerMorphHost keeps Now Playing full-screen across morph and tracks mini dismiss',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = PlayerSheetController(vsync: const TestVSync());
    final tracker = ArtworkRectTracker();
    addTearDown(controller.dispose);
    addTearDown(tracker.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerMorphHost(
            controller: controller,
            rectTracker: tracker,
            miniDismissProgress: controller.miniDismissProgress,
            miniHeight: 68,
            navBarHeight: 56,
            collapsedBottomGap: 6,
            collapsedHorizontalMargin: 10,
            sharedArtwork: const SizedBox.expand(
              key: ValueKey('test-shared-art'),
            ),
            miniPlayer: SizedBox(
              height: 68,
              child: Row(
                children: [
                  const SizedBox(width: 9),
                  SizedBox(
                    key: tracker.miniArtworkKey,
                    width: 50,
                    height: 50,
                  ),
                ],
              ),
            ),
            nowPlaying: Stack(
              key: const ValueKey('test-np-root'),
              children: [
                Positioned(
                  left: 24,
                  top: 60,
                  width: 352,
                  height: 352,
                  child: SizedBox(key: tracker.fullArtworkKey),
                ),
              ],
            ),
            bottomNavigationBar: const SizedBox(height: 56),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final hostRect = tester.getRect(find.byKey(tracker.hostKey));
    expect(hostRect, const Rect.fromLTWH(0, 0, 400, 800));

    final artAtCollapsed = tester.getRect(find.byKey(const ValueKey('test-shared-art')));
    expect(artAtCollapsed, const Rect.fromLTWH(19, 679, 50, 50));

    // Mid-open: Now Playing must cover the ENTIRE viewport (never clipped to a
    // rising partial box), while sharedArtwork swings out through the RIGHT
    // side along a curved arc before settling at fullRect by t == 0.74.
    controller.jumpTo(0.37);
    await tester.pump();
    expect(
      tester.getRect(find.byKey(const ValueKey('test-np-root'))),
      const Rect.fromLTWH(0, 0, 400, 800),
    );
    final artAtArcMid =
        tester.getRect(find.byKey(const ValueKey('test-shared-art')));
    final linearMidCenterX =
        ((19 + 50 / 2) + (24 + 352 / 2)) / 2;
    expect(artAtArcMid.center.dx, greaterThan(linearMidCenterX + 60));
    expect(artAtArcMid.right, lessThanOrEqualTo(400.0));

    // At t == 0.74 artwork has already arrived at fullRect so controls can
    // fade in afterward with zero overlap.
    controller.jumpTo(0.74);
    await tester.pump();
    expect(
      tester.getRect(find.byKey(const ValueKey('test-shared-art'))),
      const Rect.fromLTWH(24, 52, 352, 352),
    );

    // Expanded: artwork settles cleanly on the measured fullRect (24, 60).
    controller.jumpTo(1.0);
    await tester.pump();
    await tester.pump();
    expect(
      tester.getRect(find.byKey(const ValueKey('test-shared-art'))),
      const Rect.fromLTWH(24, 60, 352, 352),
    );

    // Regression: collapsed/translated fullArtworkKey must NEVER poison fullRect.
    controller.jumpTo(0.0);
    tracker.measureNow();
    await tester.pump();
    controller.jumpTo(0.74);
    await tester.pump();
    expect(
      tester.getRect(find.byKey(const ValueKey('test-shared-art'))),
      const Rect.fromLTWH(24, 60, 352, 352),
    );

    // Mini dismiss translates & scales artwork together with the pill.
    controller.jumpTo(0.0);
    controller.miniDismissProgress.value = 0.5;
    await tester.pump();
    final artDismiss = tester.getRect(find.byKey(const ValueKey('test-shared-art')));
    final slotDismiss = tester.getRect(find.byKey(tracker.miniArtworkKey));
    expect(artDismiss.top, greaterThan(artAtCollapsed.top + 35));
    expect(artDismiss.width, lessThan(50));
    expect(artDismiss.left, closeTo(slotDismiss.left, 0.5));
    expect(artDismiss.top, closeTo(slotDismiss.top, 0.5));
    expect(artDismiss.width, closeTo(slotDismiss.width, 0.5));
    expect(artDismiss.height, closeTo(slotDismiss.height, 0.5));
  });

  testWidgets(
      'PlayerSheetController stopAnimation invalidates stale settle completion',
      (tester) async {
    final controller = PlayerSheetController(vsync: const TestVSync());
    addTearDown(controller.dispose);

    controller.expand();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final mid = controller.value;
    expect(mid, greaterThan(0.05));
    expect(mid, lessThan(0.95));

    // Grabbing mid-flight must stop cleanly without snapping to 1.0.
    controller.stopAnimation();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.value, closeTo(mid, 0.001));
  });

  testWidgets('PlayerMorphHost auto-settles if pointers release while mid-flight',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = PlayerSheetController(vsync: const TestVSync());
    final tracker = ArtworkRectTracker();
    addTearDown(controller.dispose);
    addTearDown(tracker.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerMorphHost(
            controller: controller,
            rectTracker: tracker,
            miniDismissProgress: controller.miniDismissProgress,
            onMiniDismissed: () {},
            sharedArtwork: const SizedBox.expand(),
            miniPlayer: SizedBox(
              height: 68,
              child: Row(
                children: [
                  SizedBox(key: tracker.miniArtworkKey, width: 50, height: 50),
                ],
              ),
            ),
            nowPlaying: Stack(
              children: [
                Positioned(
                  left: 24,
                  top: 60,
                  width: 352,
                  height: 352,
                  child: SizedBox(key: tracker.fullArtworkKey),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Simulate a sheet stranded mid-flight with a leftover mini dismiss offset,
    // then tap/release so the idle safety net settles it cleanly to 0.0.
    controller.jumpTo(0.32);
    controller.miniDismissProgress.value = 0.08;
    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(controller.value, 0.0);
    expect(controller.miniDismissProgress.value, 0.0);
  });
}
