import 'dart:convert';
import 'dart:io';

import 'package:bask/database/app_database.dart';
import 'package:bask/media/ids.dart';
import 'package:bask/services/app_update_service.dart';
import 'package:bask/services/device_update_service.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/plex_api_cache.dart';
import 'package:bask/services/settings_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/prefs.dart';

class _Updates extends AppUpdateService {
  bool mayInstall = true;
  bool installFails = false;
  int downloads = 0;
  final installed = <bool>[];

  @override
  Future<bool> canRequestInstall() async => mayInstall;

  @override
  Future<AvailableUpdate?> checkForUpdate() async =>
      const AvailableUpdate(version: '2.63.0', assetUrl: 'https://api/x', assetName: 'x.apk');

  @override
  Future<File> download(AvailableUpdate update, {void Function(double)? onProgress}) async {
    downloads++;
    return File('x.apk');
  }

  @override
  Future<void> install(File file, {bool unattended = false}) async {
    installed.add(unattended);
    if (installFails) throw const AppUpdateException('No room.');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late MultiServerManager servers;
  late _Updates updates;
  late List<Map<String, dynamic>> reports;
  late String wanted;
  late bool playing;
  var listed = true;

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    PlexApiCache.initialize(db);
    addTearDown(db.close);
    servers = MultiServerManager();
    addTearDown(servers.dispose);
    updates = _Updates();
    reports = [];
    wanted = '';
    playing = false;
    listed = true;
    servers.debugRegisterClientForTesting(
      testPlexClient(
        serverId: ServerId('bms'),
        handler: (request) async {
          expect(request.url.path, '/bask/devices/me');
          reports.add(jsonDecode(request.body) as Map<String, dynamic>);
          if (!listed) return http.Response('', 404);
          return http.Response(jsonEncode({'wanted': wanted}), 200, headers: {'content-type': 'application/json'});
        },
      ),
    );
    addTearDown(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
  });

  DeviceUpdateService service({bool canUpdate = true}) => DeviceUpdateService(
    servers: servers,
    isPlaying: () => playing,
    updates: updates,
    canUpdate: canUpdate,
    describe: () async => (id: 'me', name: 'Phone', platform: 'Android', version: '2.62.0'),
  );

  void leaveApp() {
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      binding.handleAppLifecycleStateChanged(state);
    }
  }

  test('it says what it is, and asks a server without a list only once', () async {
    listed = false;
    final device = service();
    await device.checkIn();
    await device.checkIn();
    expect(reports, [
      {'name': 'Phone', 'platform': 'Android', 'version': '2.62.0', 'updatable': true, 'note': ''},
    ]);
  });

  test('an update waits for playback to end and for the app to be left, then is tried once', () async {
    wanted = '2.63.0';
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final device = service();

    await device.checkIn();
    expect(updates.downloads, 1);
    expect(updates.installed, isEmpty, reason: 'somebody is using it');

    leaveApp();
    playing = true;
    await device.checkIn();
    expect(updates.installed, isEmpty, reason: 'something is playing');

    playing = false;
    updates.installFails = true;
    await device.checkIn();
    expect(updates.installed, [true]);
    expect(updates.downloads, 1, reason: 'it was downloaded already');

    await device.checkIn();
    expect(reports.last['note'], 'No room.');
    // As after a restart, which forgets everything but what was stored.
    await service().checkIn();
    expect(updates.installed, [true]);
    expect(updates.downloads, 1);
  });

  test('it leaves alone what it cannot or need not do', () async {
    leaveApp();
    wanted = '2.61.0';
    await service().checkIn();
    wanted = '2.63.0';
    await service(canUpdate: false).checkIn();
    updates.mayInstall = false;
    final device = service();
    await device.checkIn();
    await device.checkIn();

    expect(updates.downloads, 0);
    expect(reports.last['note'], contains('not allowed to install'));
  });
}
