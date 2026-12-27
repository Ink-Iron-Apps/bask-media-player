import 'dart:convert';

import 'package:bask/database/app_database.dart';
import 'package:bask/media/ids.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/plex_api_cache.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/services/settings_sync_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/prefs.dart';

/// A server that keeps settings, or one that has never heard of them.
class _Server {
  _Server({this.keepsSettings = true});

  final bool keepsSettings;
  final Map<String, Object?> shared = {};
  int asked = 0;
  int saves = 0;
  int? failWith;
  void Function()? whileAsked;

  Future<http.Response> answer(http.Request request) async {
    expect(request.url.path, '/bask/settings');
    asked++;
    whileAsked?.call();
    if (failWith case final code?) return http.Response('', code);
    if (!keepsSettings) return http.Response('not found', 404);
    if (request.method == 'PUT') {
      saves++;
      shared.addAll((jsonDecode(request.body) as Map)['settings'] as Map<String, dynamic>);
      return http.Response('', 204);
    }
    return http.Response(jsonEncode({'settings': shared}), 200, headers: {'content-type': 'application/json'});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SettingsService settings;
  late MultiServerManager servers;

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    settings = await SettingsService.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    PlexApiCache.initialize(db);
    addTearDown(db.close);
    servers = MultiServerManager();
    addTearDown(servers.dispose);
  });

  void add(String id, _Server server) =>
      servers.debugRegisterClientForTesting(testPlexClient(serverId: ServerId(id), handler: server.answer));

  SettingsSyncService service() {
    final sync = SettingsSyncService(settings: settings, servers: servers, debounce: const Duration(milliseconds: 5));
    addTearDown(sync.dispose);
    return sync;
  }

  test('joining takes what is shared and offers what is not', () async {
    final server = _Server()..shared['seek_time_small'] = 15;
    add('bms', server);
    await settings.write(SettingsService.seekTimeSmall, 5);
    await settings.write(SettingsService.hideSpoilers, true);

    expect(await service().setEnabled(true), SettingsSyncOutcome.synced);

    expect(settings.read(SettingsService.seekTimeSmall), 15);
    // Only what somebody chose is sent, not a page of defaults.
    expect(server.shared, {'seek_time_small': 15, 'hide_spoilers': true});
  });

  test('a change on either side reaches the other, and the later hand wins a clash', () async {
    final server = _Server();
    add('bms', server);
    final sync = service();
    await sync.setEnabled(true);

    await settings.write(SettingsService.seekTimeLarge, 60);
    server.shared['hide_spoilers'] = true;
    await sync.sync();
    expect(server.shared['seek_time_large'], 60);
    expect(settings.read(SettingsService.hideSpoilers), isTrue);

    await settings.write(SettingsService.seekTimeLarge, 45);
    server.shared['seek_time_large'] = 90;
    await sync.sync();
    expect(server.shared['seek_time_large'], 45);
    expect(settings.read(SettingsService.seekTimeLarge), 45);

    // Put back to its default here, which the others have to hear about.
    await settings.reset(SettingsService.hideSpoilers);
    await sync.sync();
    expect(server.shared['hide_spoilers'], isFalse);

    final saves = server.saves;
    await sync.sync();
    expect(server.saves, saves, reason: 'nothing changed, so nothing is sent');
  });

  test('a change is sent by itself, and not while sharing is off', () async {
    final server = _Server();
    add('bms', server);
    final sync = service()..start();
    await settings.write(SettingsService.seekTimeSmall, 20);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(server.asked, 0);

    await sync.setEnabled(true);
    await settings.write(SettingsService.seekTimeSmall, 25);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(server.shared['seek_time_small'], 25);

    await sync.setEnabled(false);
    await settings.write(SettingsService.seekTimeSmall, 30);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(server.shared['seek_time_small'], 25);
  });

  test('a setting changed by hand while the server answers is not overwritten', () async {
    final server = _Server();
    add('bms', server);
    final sync = service();
    await sync.setEnabled(true);
    server.shared['seek_time_small'] = 15;
    server.whileAsked = () => settings.write(SettingsService.seekTimeSmall, 40);

    await sync.sync();
    expect(settings.read(SettingsService.seekTimeSmall), 40);
    server.whileAsked = null;
    await sync.sync();
    expect(server.shared['seek_time_small'], 40);
  });

  test('a value this build cannot use is left alone, and the rest still arrive', () async {
    final server = _Server()
      ..shared.addAll({
        'skip_intro_mode': 'a choice from the future',
        'seek_time_small': 5000,
        'auto_remove_watched_downloads': true,
        'hide_spoilers': true,
      });
    add('bms', server);

    expect(await service().setEnabled(true), SettingsSyncOutcome.synced);

    expect(settings.read(SettingsService.skipIntroMode), SettingsService.skipIntroMode.resolvedDefault);
    expect(settings.read(SettingsService.seekTimeSmall), 10);
    expect(settings.read(SettingsService.autoRemoveWatchedDownloads), isFalse);
    expect(settings.read(SettingsService.hideSpoilers), isTrue);
  });

  test('it stays off without a server that keeps settings, and passes over one that does not', () async {
    final plex = _Server(keepsSettings: false);
    add('a-plex', plex);
    final sync = service();
    expect(await sync.setEnabled(true), SettingsSyncOutcome.unavailable);
    expect(settings.read(SettingsService.syncSettings), isFalse);

    final server = _Server();
    add('bms', server);
    expect(await sync.setEnabled(true), SettingsSyncOutcome.synced);
    final asked = plex.asked;
    await sync.sync();
    expect(plex.asked, asked, reason: 'it has already said no');

    server.failWith = 500;
    expect(await sync.sync(), SettingsSyncOutcome.failed);
    expect(settings.read(SettingsService.syncSettings), isTrue, reason: 'a server that is down comes back');
  });

  test('nothing that belongs to a device or deletes anything is shared', () {
    final shared = SettingsService.sharedPrefs.toSet();
    expect(SettingsService.portablePrefs.toSet().containsAll(shared), isTrue);
    for (final pref in <Pref<Object?>>[
      SettingsService.autoRemoveWatchedDownloads,
      SettingsService.downloadStorageBudgetGB,
      SettingsService.volume,
      SettingsService.audioPassthrough,
      SettingsService.defaultQualityPreset,
      SettingsService.syncSettings,
    ]) {
      expect(shared.contains(pref), isFalse, reason: pref.key);
    }
  });
}
