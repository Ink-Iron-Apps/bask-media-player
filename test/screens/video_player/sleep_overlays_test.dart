import 'package:bask/i18n/strings.g.dart';
import 'package:bask/screens/video_player/widgets/player_prompt_overlays.dart';
import 'package:bask/widgets/video_controls/player_chrome_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() => LocaleSettings.setLocaleSync(AppLocale.en));

  testWidgets('offers the way back with the time it goes to, and nothing without one', (tester) async {
    final chrome = PlayerChromeController(initiallyVisible: false);
    final decline = FocusNode();
    final accept = FocusNode();
    addTearDown(() {
      chrome.dispose();
      decline.dispose();
      accept.dispose();
    });
    var accepted = 0;
    var declined = 0;
    Widget overlay(Duration? target) => MaterialApp(
      home: Stack(
        children: [
          VideoPlayerReturnFromSleepOverlay(
            target: target,
            declineFocusNode: decline,
            acceptFocusNode: accept,
            chromeController: chrome,
            onDecline: () => declined++,
            onAccept: () => accepted++,
          ),
        ],
      ),
    );

    await tester.pumpWidget(overlay(null));
    expect(find.text('Go back'), findsNothing);

    await tester.pumpWidget(overlay(const Duration(minutes: 48, seconds: 10)));
    expect(find.textContaining('48:10'), findsOneWidget);
    await tester.tap(find.text('Go back'));
    await tester.tap(find.text('Keep playing'));
    expect((accepted, declined), (1, 1));
  });

  testWidgets('the picture darkens as the prompt counts down', (tester) async {
    final countdown = ValueNotifier<int>(30);
    addTearDown(countdown.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(children: [VideoPlayerSleepDim(visible: true, countdown: countdown)]),
      ),
    );
    double opacity() => tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    expect(opacity(), 0);
    countdown.value = 0;
    await tester.pump();
    expect(opacity(), closeTo(0.8, 0.001));
  });
}
