import 'dart:async';

import 'package:bask/focus/input_mode_tracker.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/services/cast/cast_discovery.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/widgets/cast/cast_device_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_helpers/prefs.dart';

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    LocaleSettings.setLocaleSync(AppLocale.en);
    await SettingsService.getInstance();
  });

  Future<CastDevice? Function()> open(WidgetTester tester, Stream<List<CastDevice>> scan) async {
    CastDevice? picked;
    await tester.pumpWidget(
      TranslationProvider(
        child: InputModeTracker(
          child: MaterialApp(
            theme: monoTheme(MonoPalette.dark),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => picked = await Navigator.of(context).push<CastDevice>(
                  MaterialPageRoute(
                    builder: (_) => Material(child: CastDeviceSheet(scan: () => scan)),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    return () => picked;
  }

  testWidgets('lists televisions as they answer and returns the one picked', (tester) async {
    final scan = StreamController<List<CastDevice>>();
    addTearDown(() => unawaited(scan.close()));
    final picked = await open(tester, scan.stream);
    expect(find.text(t.cast.searching), findsOneWidget);

    const device = CastDevice(id: 'a', name: 'Den TV', host: '10.0.0.5', model: 'Chromecast');
    scan.add(const [device]);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Den TV'));
    await tester.pumpAndSettle();
    expect(picked(), device);
  });

  testWidgets('offers the devices running Bask', (tester) async {
    Object? picked;
    const den = (name: 'Den PC', host: null);
    await tester.pumpWidget(
      TranslationProvider(
        child: InputModeTracker(
          child: MaterialApp(
            theme: monoTheme(MonoPalette.dark),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => picked = await Navigator.of(context).push<Object>(
                  MaterialPageRoute(
                    builder: (_) => Material(
                      child: CastDeviceSheet(
                        scan: () => const Stream.empty(),
                        baskDevices: () => Stream.value(const [den]),
                      ),
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text(t.cast.noneFound), findsNothing);
    await tester.tap(find.text('Den PC'));
    await tester.pumpAndSettle();
    expect(picked, den);
  });

  testWidgets('says what to do when nothing answers', (tester) async {
    await open(tester, const Stream.empty());
    expect(find.text(t.cast.searching), findsNothing);
    expect(find.text(t.cast.noneFound), findsOneWidget);
  });

  testWidgets('offers an address added before, once', (tester) async {
    await SettingsService.instance.write(SettingsService.castAddresses, ['10.0.0.9', '10.0.0.5']);
    final picked = await open(tester, Stream.value(const [CastDevice(id: 'a', name: 'Den TV', host: '10.0.0.5')]));
    expect(find.text('Den TV'), findsOneWidget);
    expect(find.text('10.0.0.5'), findsNothing);
    await tester.tap(find.text('10.0.0.9'));
    await tester.pumpAndSettle();
    expect(picked()?.host, '10.0.0.9');
    expect(picked()?.port, 8009);
  });
}
