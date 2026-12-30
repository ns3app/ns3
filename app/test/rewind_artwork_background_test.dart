import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/models.dart';
import 'package:ns3/player/now_playing_screen.dart';
import 'package:ns3/player/player_sheet_controller.dart';
import 'package:ns3/player/rewind_shapes_backdrop.dart';
import 'package:ns3/services/artwork_palette.dart';
import 'package:ns3/services/audio_handler.dart';
import 'package:ns3/services/library_store.dart';
import 'package:ns3/services/player_controller.dart';

class _NowPlayingHarness extends StatefulWidget {
  final void Function(PlayerSheetController) onReady;
  final GlobalKey artKey;

  const _NowPlayingHarness({required this.onReady, required this.artKey});

  @override
  State<_NowPlayingHarness> createState() => _NowPlayingHarnessState();
}

class _NowPlayingHarnessState extends State<_NowPlayingHarness>
    with TickerProviderStateMixin {
  late final PlayerSheetController sheet = PlayerSheetController(vsync: this);

  @override
  void initState() {
    super.initState();
    widget.onReady(sheet);
  }

  @override
  void dispose() {
    sheet.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NowPlayingScreen(
      progress: sheet.animation,
      artworkSlotKey: widget.artKey,
      onCollapse: () {},
      sheetController: sheet,
      track: const Track(
        id: 't1',
        name: 'Track One',
        artists: 'Artist One',
      ),
      playerController: PlayerController.instance,
    );
  }
}

void main() {
  testWidgets(
      'RewindNowPlayingBackground renders single-pass canvas, zero blur, preserves state across opacity changes, and animates on track change',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RewindNowPlayingBackground(
            trackId: 't1',
            artworkUrl: '',
            isPlaying: false,
            opacity: 0.0,
          ),
        ),
      ),
    );
    final initialState = tester.state(
      find.byType(RewindNowPlayingBackground, skipOffstage: false),
    );
    final hiddenVis = tester.widget<Visibility>(
      find.ancestor(
        of: find.byKey(const ValueKey('np-rewind-shapes-bg')),
        matching: find.byType(Visibility),
      ).first,
    );
    expect(hiddenVis.visible, isFalse);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RewindNowPlayingBackground(
            trackId: 't1',
            artworkUrl: '',
            isPlaying: true,
            opacity: 0.5,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      identical(initialState, tester.state(find.byType(RewindNowPlayingBackground))),
      isTrue,
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RewindNowPlayingBackground(
            trackId: 't1',
            artworkUrl: '',
            isPlaying: true,
            opacity: 1.0,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      identical(initialState, tester.state(find.byType(RewindNowPlayingBackground))),
      isTrue,
    );
    expect(find.byKey(const ValueKey('np-rewind-shapes-bg')), findsOneWidget);
    // Single-pass painter for background + all 4 shapes (plus Scaffold's CustomPaint).
    expect(find.byType(CustomPaint), findsNWidgets(2));
    expect(find.byType(ImageFiltered), findsNothing);

    RewindRoamingShapesPainter currentPainter() {
      final cp = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byKey(const ValueKey('np-rewind-shapes-bg')),
          matching: find.byType(CustomPaint),
        ),
      );
      return cp.painter! as RewindRoamingShapesPainter;
    }

    final before = currentPainter();
    final beforePositions = before.physics.bodies.map((b) => b.pos).toList();

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RewindNowPlayingBackground(
            trackId: 't2',
            artworkUrl: '',
            isPlaying: true,
            skipDirection: -1,
            opacity: 1.0,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 220));
    final mid = currentPainter();
    // Forward round spin in place even on previous-track skip (no backwards kick).
    expect(mid.spinOffset, greaterThan(before.spinOffset));

    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const ValueKey('np-rewind-shapes-bg')), findsOneWidget);

    // Verify continuous ambient roaming motion across frames.
    final t0 = currentPainter();
    await tester.pump(const Duration(milliseconds: 500));
    final t1 = currentPainter();
    expect(t1.elapsedSeconds, greaterThan(t0.elapsedSeconds));
    expect(
      t1.physics.bodies.map((b) => b.pos).toList(),
      isNot(equals(beforePositions)),
    );
  });

  test('RewindBackdropPalette gives each of the 4 shapes a distinct artwork-derived color', () {
    const art = ArtworkPalette(
      dominant: Color(0xFFD95B43), // warm coral/orange
      secondary: Color(0xFF3E6BA8), // blue
      accent: Color(0xFFE0B44A), // gold
      meshColors: [
        Color(0xFFD95B43),
        Color(0xFF2FA38A), // teal (TR)
        Color(0xFF8C4FA3), // plum (BL)
        Color(0xFFE0B44A),
      ],
    );
    final p = RewindBackdropPalette.fromArtworkPalette(art);
    final colors = p.resolvedShapeColors;
    expect(colors.length, 4);
    expect(colors.toSet().length, 4);
    // All 4 shapes should have clearly distinct hues from each other & background.
    final hues = [
      HSLColor.fromColor(p.background).hue,
      for (final c in colors) HSLColor.fromColor(c).hue,
    ];
    for (var i = 0; i < hues.length; i++) {
      for (var j = i + 1; j < hues.length; j++) {
        final d = (hues[i] - hues[j]).abs() % 360.0;
        final dist = d > 180.0 ? 360.0 - d : d;
        expect(dist, greaterThan(20.0));
      }
    }
  });

  test('RewindShapePhysics roams freely, bounces off edges, and never overlaps across viewports', () {
    const viewports = [
      Size(360, 720),
      Size(390, 844),
      Size(412, 915),
      Size(768, 1024),
      Size(844, 390),
    ];
    for (final size in viewports) {
      final physics = RewindShapePhysics()..ensureSize(size);
      final initial = physics.bodies.map((b) => b.pos).toList();
      final minSeenX = List<double>.filled(4, double.infinity);
      final maxSeenX = List<double>.filled(4, -double.infinity);
      var wallBounces = 0;

      // Simulate 45 seconds at 60 FPS across the entire viewport.
      for (var tick = 0; tick < 60 * 45; tick++) {
        final prevVels = physics.bodies.map((b) => b.vel).toList();
        physics.step(1.0 / 60.0);
        final bodies = physics.bodies;
        for (var i = 0; i < bodies.length; i++) {
          final b = bodies[i];
          if (b.pos.dx < minSeenX[i]) minSeenX[i] = b.pos.dx;
          if (b.pos.dx > maxSeenX[i]) maxSeenX[i] = b.pos.dx;
          if (b.vel.dx.sign != prevVels[i].dx.sign ||
              b.vel.dy.sign != prevVels[i].dy.sign) {
            wallBounces++;
          }
          expect(
            b.pos.dx,
            inInclusiveRange(b.maxRadius - 0.5, size.width - b.maxRadius + 0.5),
            reason: 'shape $i escaped horizontally on $size at tick $tick',
          );
          expect(
            b.pos.dy,
            inInclusiveRange(b.maxRadius - 0.5, size.height - b.maxRadius + 0.5),
            reason: 'shape $i escaped vertically on $size at tick $tick',
          );
          for (var j = i + 1; j < bodies.length; j++) {
            final other = bodies[j];
            final dist = (b.pos - other.pos).distance;
            final minDist = b.maxRadius + other.maxRadius + RewindShapePhysics.minGap;
            expect(
              dist,
              greaterThanOrEqualTo(minDist - 0.5),
              reason: 'shapes $i and $j overlapped on $size at tick $tick',
            );
          }
        }
      }
      expect(wallBounces, greaterThan(0), reason: 'expected bounces on $size');
      for (var i = 0; i < 4; i++) {
        expect(
          maxSeenX[i] - minSeenX[i],
          greaterThan(25.0),
          reason: 'shape $i barely roamed horizontally on $size',
        );
      }
      expect(initial.length, 4);
    }
  });

  testWidgets(
      'NowPlayingScreen keeps RewindNowPlayingBackground state alive across full open/close morph',
      (tester) async {
    const drmEvents = MethodChannel('com.music.ns3/drmPlayerEvents');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(drmEvents, (_) async => null);
    audioHandler = Ns3AudioHandler();
    final dir = Directory.systemTemp.createTempSync('ns3_np_bg_test_');
    LibraryStore.debugBaseDirectory = dir.path;
    addTearDown(() {
      LibraryStore.debugBaseDirectory = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late PlayerSheetController sheet;
    await tester.pumpWidget(
      MaterialApp(
        home: _NowPlayingHarness(
          onReady: (c) => sheet = c,
          artKey: GlobalKey(),
        ),
      ),
    );
    await tester.pump();
    final initialBgState = tester.state(
      find.byType(RewindNowPlayingBackground, skipOffstage: false),
    );

    for (final t in [0.0, 0.30, 0.55, 0.72, 0.76, 0.90, 1.0, 0.72, 0.30, 0.0]) {
      sheet.jumpTo(t);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final currentBgState = tester.state(
        find.byType(RewindNowPlayingBackground, skipOffstage: false),
      );
      expect(
        identical(initialBgState, currentBgState),
        isTrue,
        reason: 'RewindNowPlayingBackground remounted at t=$t',
      );
    }
  });
}
