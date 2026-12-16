import 'package:flutter_test/flutter_test.dart';
import 'package:locallink/main.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('LocalLinkApp renders Connect, Chat, Call, and GPS Range tabs',
      (WidgetTester tester) async {
    await tester.pumpWidget(const LocalLinkApp());
    await tester.pump(const Duration(milliseconds: 200));

    final navBar = find.byType(NavigationBar);

    expect(find.text('LocalLink Offline'), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('Connect')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('Chat')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('Call')), findsOneWidget);
    expect(find.descendant(of: navBar, matching: find.text('GPS')), findsOneWidget);

    await tester.tap(find.descendant(of: navBar, matching: find.text('Chat')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Offline Room Chat'), findsOneWidget);

    await tester.tap(find.descendant(of: navBar, matching: find.text('Call')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Call Now'), findsOneWidget);

    await tester.tap(find.descendant(of: navBar, matching: find.text('GPS')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Offline GPS & Range Radar'), findsOneWidget);
    expect(find.text('Hotspot Call Range Tester'), findsOneWidget);
  });
}
