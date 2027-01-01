import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/screens/settings/about_screen.dart';
import 'package:bask/theme/mono_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('credits Plezy, names the license and says where the source is', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: const AboutScreen()),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Based on Plezy by edde746'), findsOneWidget);
    expect(find.textContaining('GNU General Public License, version 3'), findsOneWidget);
    expect(find.text('github.com/Ink-Iron-Apps/bask-media-player'), findsOneWidget);
  });

  test('ships the license text', () async {
    expect(await rootBundle.loadString('LICENSE'), contains('GNU GENERAL PUBLIC LICENSE'));
  });
}
