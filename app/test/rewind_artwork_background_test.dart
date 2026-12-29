import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/player/rewind_shapes_backdrop.dart';
import 'package:ns3/services/artwork_palette.dart';

void main() {
  testWidgets(
      'RewindNowPlayingBackground renders 4 expressive shapes, zero blur, and animates on track change',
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
    expect(find.byKey(const ValueKey('np-rewind-shapes-bg')), findsNothing);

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
    expect(find.byKey(const ValueKey('np-rewind-shapes-bg')), findsOneWidget);
    expect(find.byType(CustomPaint), findsNWidgets(5)); // 4 shapes + Scaffold
    expect(find.byType(ImageFiltered), findsNothing);

    final beforeTransforms = tester
        .widgetList<Transform>(
          find.descendant(
            of: find.byKey(const ValueKey('np-rewind-shapes-bg')),
            matching: find.byType(Transform),
          ),
        )
        .map((t) => t.transform.storage[0])
        .toList();

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RewindNowPlayingBackground(
            trackId: 't2',
            artworkUrl: '',
            isPlaying: true,
            skipDirection: 1,
            opacity: 1.0,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 220));
    final midTransforms = tester
        .widgetList<Transform>(
          find.descendant(
            of: find.byKey(const ValueKey('np-rewind-shapes-bg')),
            matching: find.byType(Transform),
          ),
        )
        .map((t) => t.transform.storage[0])
        .toList();
    expect(midTransforms, isNot(equals(beforeTransforms)));

    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const ValueKey('np-rewind-shapes-bg')), findsOneWidget);

    // Verify continuous endless ambient motion across frames without snapping.
    final t0 = tester
        .widgetList<Transform>(
          find.descendant(
            of: find.byKey(const ValueKey('np-rewind-shapes-bg')),
            matching: find.byType(Transform),
          ),
        )
        .map((t) => t.transform.storage[0])
        .toList();
    await tester.pump(const Duration(milliseconds: 500));
    final t1 = tester
        .widgetList<Transform>(
          find.descendant(
            of: find.byKey(const ValueKey('np-rewind-shapes-bg')),
            matching: find.byType(Transform),
          ),
        )
        .map((t) => t.transform.storage[0])
        .toList();
    expect(t1, isNot(equals(t0)));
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

  testWidgets('RewindNowPlayingBackground keeps all 4 shapes non-overlapping across sizes', (tester) async {
    const viewports = [
      Size(360, 720),
      Size(390, 844),
      Size(412, 915),
      Size(768, 1024),
      Size(844, 390),
    ];
    for (final size in viewports) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RewindNowPlayingBackground(
              trackId: 't-${size.width}x${size.height}',
              artworkUrl: '',
              isPlaying: true,
              opacity: 1.0,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 220));
      final rects = [
        for (var i = 0; i < 4; i++)
          tester.getRect(find.byKey(ValueKey('rw-shape-$i'))),
      ];
      for (var i = 0; i < 4; i++) {
        for (var j = i + 1; j < 4; j++) {
          final ri = rects[i].width * 0.5 * 1.075;
          final rj = rects[j].width * 0.5 * 1.075;
          final d = (rects[i].center - rects[j].center).distance;
          expect(
            d,
            greaterThanOrEqualTo(ri + rj),
            reason: 'shapes $i and $j overlapped on $size',
          );
        }
      }
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
