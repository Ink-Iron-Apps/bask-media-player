import 'dart:convert';

import 'package:bask/database/app_database.dart';
import 'package:bask/media/ids.dart';
import 'package:bask/screens/settings/device_updates_screen.dart';
import 'package:bask/services/app_update_service.dart';
import 'package:bask/services/device_update_service.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/plex_api_cache.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/backend_client_fixtures.dart';
import '../../test_helpers/prefs.dart';

class _Updates extends AppUpdateService {
  @override
  Future<String> latestVersion() async => '2.63.0';
}

void main() {
  late MultiServerManager servers;

  setUpAll(initializeDateFormatting);

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    PlexApiCache.initialize(db);
    addTearDown(db.close);
    servers = MultiServerManager();
    addTearDown(servers.dispose);
  });

  Future<void> open(WidgetTester tester, Future<http.Response> Function(http.Request) handler) async {
    servers.debugRegisterClientForTesting(testPlexClient(serverId: ServerId('bms'), handler: handler));
    final service = DeviceUpdateService(
      servers: servers,
      isPlaying: () => true,
      updates: _Updates(),
      canUpdate: true,
      describe: () async => (id: 'me', name: 'Phone', platform: 'Android', version: '2.63.0'),
    );
    await tester.pumpWidget(
      Provider.value(
        value: service,
        child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: const DeviceUpdatesScreen()),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('one press asks the devices that are behind', (tester) async {
    final asked = <Object?>[];
    var wanted = '';
    await open(tester, (request) async {
      if (request.method == 'PUT') {
        return http.Response('{"wanted":""}', 200, headers: {'content-type': 'application/json'});
      }
      if (request.method == 'POST') {
        asked.add(jsonDecode(request.body));
        wanted = '2.63.0';
      }
      Map<String, Object?> device(String id, String version, bool updatable, [String wanted = '']) => {
        'id': id,
        'name': id,
        'platform': 'Android TV',
        'version': version,
        'updatable': updatable,
        'wanted': wanted,
        'seenAt': '2026-12-26T20:00:00Z',
      };
      return http.Response(
        jsonEncode({
          'devices': [
            device('me', '2.63.0', true),
            device('office-tv', '2.62.0', true, wanted),
            device('mac', '2.62.0', false),
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    expect(find.textContaining('This device'), findsOneWidget);
    expect(find.textContaining('Has to be updated by hand'), findsOneWidget);
    await tester.tap(find.text('Update 1 to 2.63.0'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(asked, [
      {'version': '2.63.0'},
    ]);
    expect(find.textContaining('Updating to 2.63.0'), findsOneWidget);
  });

  testWidgets('without a server that keeps a list it says what is needed', (tester) async {
    await open(tester, (_) async => http.Response('', 404));
    expect(find.textContaining('up-to-date Bask Media Server'), findsOneWidget);
  });
}
