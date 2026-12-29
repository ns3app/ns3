import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MethodCall, StandardMethodCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/widgets/app_page_sheet.dart';

void main() {
  testWidgets(
    'showAppPageSheet opens over shell, closes on X, and previews predictive back',
    (tester) async {
      const codec = StandardMethodCodec();
      Future<bool?> sendBack(String method, [Object? args]) async {
        final data = await tester.binding.defaultBinaryMessenger
            .handlePlatformMessage(
          'flutter/backgesture',
          codec.encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );
        return data == null ? null : codec.decodeEnvelope(data) as bool?;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showAppPageSheet<void>(
                    context: context,
                    builder: (_) => const Scaffold(
                      body: CustomScrollView(
                        primary: true,
                        slivers: [
                          AppSheetHeader(title: 'Settings'),
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.all(20),
                              child: Text('Sheet Body'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  child: const Text('Open Settings'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Sheet Body'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);

      // Predictive back lowers sheet by ~25% of sheet height.
      final fullTop = tester.getTopLeft(find.text('Settings')).dy;
      await sendBack('startBackGesture', {
        'touchOffset': [12.0, 300.0],
        'progress': 0.5,
        'swipeEdge': 0,
      });
      await tester.pump();
      final previewTop = tester.getTopLeft(find.text('Settings')).dy;
      expect(previewTop, greaterThan(fullTop + 40));

      // Cancel springs sheet cleanly back open.
      await sendBack('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Settings')).dy,
        closeTo(fullTop, 2.0),
      );

      // Close button dismisses whole sheet.
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsNothing);
      expect(find.text('Open Settings'), findsOneWidget);
    },
  );
}
