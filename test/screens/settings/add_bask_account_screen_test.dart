import 'package:bask/exceptions/media_server_exceptions.dart';
import 'package:bask/focus/input_mode_tracker.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/screens/settings/add_bask_account_screen.dart';
import 'package:bask/services/bask_account_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/utils/device_identity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers the first check with "not yet" and the second with "expired".
class _FakeService extends BaskAccountService {
  int polls = 0;

  @override
  Future<BaskLinkRequest> startLink({required String deviceName}) async => (
    userCode: 'ABCD-EFGH',
    deviceCode: 'device-secret',
    page: Uri.parse('https://account.example/link?code=ABCD-EFGH'),
    interval: const Duration(seconds: 5),
    expiresIn: const Duration(minutes: 10),
  );

  @override
  Future<BaskAccountSession?> pollLink(String deviceCode) async {
    if (++polls == 1) return null;
    throw MediaServerAuthException('gone', statusCode: 410, display: t.addServer.baskAccountCodeExpired);
  }
}

void main() {
  tearDown(() => DeviceIdentityService.debugOverride(null));

  testWidgets('shows a code and asks for nothing to be typed, then offers another when it expires', (tester) async {
    // Set here and not in setUp, so its future belongs to the test's own clock.
    DeviceIdentityService.debugOverride(const DeviceIdentity(platform: 'Linux', isTv: false));
    final service = _FakeService();
    await tester.pumpWidget(
      MaterialApp(
        theme: monoTheme(MonoPalette.dark),
        home: InputModeTracker(child: AddBaskAccountScreen(serviceFactory: () => service)),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('ABCD-EFGH'), findsOneWidget);
    expect(find.textContaining('account.example/link and enter'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(service.polls, 1);
    expect(find.text('ABCD-EFGH'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.textContaining('has expired'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });
}
