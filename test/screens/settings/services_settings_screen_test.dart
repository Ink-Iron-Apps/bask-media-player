import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/providers/seerr_account_provider.dart';
import 'package:bask/providers/trackers_provider.dart';
import 'package:bask/screens/settings/services_settings_screen.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/utils/build_features.dart';

import '../../test_helpers/prefs.dart';

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    await SettingsService.getInstance();
  });
  tearDown(() => BuildFeatures.debugTrackersOverride = null);

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
    TranslationProvider(
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => TrackersProvider()),
          ChangeNotifierProvider(create: (_) => SeerrAccountProvider()),
        ],
        child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: const ServicesSettingsScreen()),
      ),
    ),
  );

  testWidgets('offers only Seerr by default', (tester) async {
    await pump(tester);

    expect(find.text('Seerr'), findsOneWidget);
    for (final name in ['Trakt', 'MyAnimeList', 'AniList', 'Simkl', 'MDBList']) {
      expect(find.text(name), findsNothing, reason: name);
    }
  });

  testWidgets('offers the trackers in a build that has them', (tester) async {
    BuildFeatures.debugTrackersOverride = true;
    await pump(tester);

    expect(find.text('Trakt'), findsOneWidget);
    expect(find.text('Seerr'), findsOneWidget);
  });
}
