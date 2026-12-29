import 'package:bask/focus/escape_back_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late GlobalKey<NavigatorState> navigatorKey;

  setUp(() => navigatorKey = GlobalKey<NavigatorState>());

  Future<void> pumpApp(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: EscapeBackScope(
        navigatorKey: navigatorKey,
        child: Navigator(
          key: navigatorKey,
          onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('root'))),
        ),
      ),
    ),
  );

  Future<void> openPage(WidgetTester tester, {Widget body = const Text('page')}) async {
    navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => Scaffold(body: body)));
    await tester.pumpAndSettle();
  }

  testWidgets('Escape leaves a page that has nothing focused', (tester) async {
    await pumpApp(tester);
    await openPage(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('page'), findsNothing);
    expect(find.text('root'), findsOneWidget);
  });

  testWidgets('Alt+Left does the same, a bare Left does not', (tester) async {
    await pumpApp(tester);
    await openPage(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('page'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(find.text('page'), findsNothing);
  });

  testWidgets('Escape over a dialog closes the dialog and keeps the page', (tester) async {
    await pumpApp(tester);
    await openPage(tester);
    navigatorKey.currentState!.push(
      DialogRoute<void>(
        context: navigatorKey.currentContext!,
        builder: (_) => const AlertDialog(content: Text('dialog')),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('page'), findsOneWidget);
  });

  testWidgets('Escape in a text field stays with the field', (tester) async {
    await pumpApp(tester);
    await openPage(tester, body: const Column(children: [Text('page'), TextField(autofocus: true)]));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('page'), findsOneWidget);
  });

  testWidgets('Escape on the root page is left alone', (tester) async {
    await pumpApp(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('root'), findsOneWidget);
  });
}
