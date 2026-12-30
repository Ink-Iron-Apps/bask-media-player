import 'package:bask/focus/input_mode_tracker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<FocusNode> nodes;
  setUp(() => nodes = [for (var i = 0; i < 100; i++) FocusNode(debugLabel: 'row $i')]);
  tearDown(() {
    for (final node in nodes) {
      node.dispose();
    }
  });

  Future<ScrollController> pump(WidgetTester tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      InputModeTracker(
        child: MaterialApp(
          home: Scaffold(
            body: ListView.builder(
              controller: controller,
              itemExtent: 100,
              itemCount: 100,
              itemBuilder: (_, i) => TextButton(focusNode: nodes[i], onPressed: () {}, child: Text('row $i')),
            ),
          ),
        ),
      ),
    );
    nodes[0].requestFocus();
    await tester.pump();
    return controller;
  }

  Future<void> wheel(WidgetTester tester, double by) async {
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(const Offset(400, 300)));
    await tester.sendEventToBinding(mouse.scroll(Offset(0, by)));
    await tester.pumpAndSettle();
  }

  // Near enough that the focused row is still built, and far enough that not.
  for (final distance in [150.0, 5000.0]) {
    testWidgets('an arrow key starts from what is in view after scrolling $distance', (tester) async {
      final controller = await pump(tester);
      await wheel(tester, distance);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      final focused = nodes.indexWhere((node) => node.hasPrimaryFocus);
      expect(focused, greaterThanOrEqualTo((distance / 100).floor()));
      expect(controller.offset, closeTo(distance, 100));

      // And carries on from there.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(nodes[focused + 1].hasPrimaryFocus, isTrue);
    });
  }

  testWidgets('End and Home go to the last and first row', (tester) async {
    final controller = await pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(controller.offset, controller.position.maxScrollExtent);
    expect(nodes[99].hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    expect(nodes[0].hasPrimaryFocus, isTrue);
  });

  testWidgets('End from a bar that scrolls away goes to the end of the list under it', (tester) async {
    final tab = FocusNode(debugLabel: 'tab');
    addTearDown(tab.dispose);
    await tester.pumpWidget(
      InputModeTracker(
        child: MaterialApp(
          home: Scaffold(
            body: NestedScrollView(
              headerSliverBuilder: (_, _) => [
                SliverAppBar(
                  title: TextButton(focusNode: tab, onPressed: () {}, child: const Text('tab')),
                ),
              ],
              body: ListView.builder(
                itemExtent: 100,
                itemCount: 100,
                itemBuilder: (_, i) => TextButton(focusNode: nodes[i], onPressed: () {}, child: Text('row $i')),
              ),
            ),
          ),
        ),
      ),
    );
    tab.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(nodes[99].hasPrimaryFocus, isTrue);
    expect(find.text('row 99').hitTestable(), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(nodes[0].hasPrimaryFocus, isTrue);
  });

  testWidgets('Home and End stay with a text field being typed in', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      InputModeTracker(
        child: MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: controller,
              children: const [TextField(autofocus: true), SizedBox(height: 5000)],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
  });

  testWidgets('an arrow key moves on from a focused row that is still in view', (tester) async {
    await pump(tester);
    await wheel(tester, 50);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(nodes[1].hasPrimaryFocus, isTrue);
  });
}
