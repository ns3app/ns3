import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/player/player_sheet_controller.dart';

void main() {
  testWidgets('PlayerSheetController tracks 1:1 drag, velocity, snap & interval', (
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
}
