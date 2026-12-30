import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/main.dart';
import 'package:ns3/widgets/grouped_ui_widgets.dart';

void main() {
  testWidgets(
    'RoundedSearchField shows clear button only when non-empty and clears text',
    (tester) async {
      final controller = TextEditingController();
      var cleared = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RoundedSearchField(
              controller: controller,
              hintText: 'Search settings',
              onClear: () => cleared = true,
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.cancel_rounded), findsNothing);
      await tester.enterText(find.byType(TextField), 'amoled');
      await tester.pump();
      expect(find.byIcon(Icons.cancel_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.cancel_rounded));
      await tester.pump();
      expect(controller.text, isEmpty);
      expect(cleared, isTrue);
      controller.dispose();
    },
  );

  testWidgets(
    'GroupedCard and TonalFilterPill render cleanly',
    (tester) async {
      var selected = 'all';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Column(
                children: [
                  Row(
                    children: [
                      TonalFilterPill(
                        label: 'All',
                        selected: selected == 'all',
                        onTap: () => setState(() => selected = 'all'),
                      ),
                      TonalFilterPill(
                        label: 'Albums',
                        selected: selected == 'album',
                        onTap: () => setState(() => selected = 'album'),
                      ),
                    ],
                  ),
                  GroupedCard(
                    children: [
                      GroupedSettingsTile(
                        icon: Icons.palette_outlined,
                        title: 'Appearance',
                        onTap: () {},
                      ),
                      const GroupedRowDivider(),
                      GroupedSettingsTile(
                        icon: Icons.lyrics_outlined,
                        title: 'Lyrics',
                        onTap: () {},
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Lyrics'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right_rounded), findsNWidgets(2));

      await tester.tap(find.text('Albums'));
      await tester.pump();
      expect(selected, 'album');
    },
  );

  testWidgets(
    'connectedSurfaceColor avoids near-black OLED smear fill in AMOLED mode',
    (tester) async {
      Color? amoledCard;
      Color? normalDarkCard;
      await tester.pumpWidget(
        MaterialApp(
          theme: ns3Theme(Brightness.dark, const Color(0xFFD7F36B), true),
          home: Builder(
            builder: (context) {
              amoledCard = connectedSurfaceColor(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ns3Theme(Brightness.dark, const Color(0xFFD7F36B), false),
          home: Builder(
            builder: (context) {
              normalDarkCard = connectedSurfaceColor(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(amoledCard, const Color(0xFF1F1F23));
      expect(normalDarkCard, isNot(const Color(0xFF141414)));
    },
  );
}
