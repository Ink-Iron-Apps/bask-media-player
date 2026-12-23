import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bask/database/app_database.dart';
import 'package:bask/focus/input_mode_tracker.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/media/ids.dart';
import 'package:bask/media/library_query.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_person.dart';
import 'package:bask/media/media_server_client.dart';
import 'package:bask/media/server_capabilities.dart';
import 'package:bask/providers/download_provider.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/screens/actor_media_screen.dart';
import 'package:bask/services/download_manager_service.dart';
import 'package:bask/services/download_storage_service.dart';
import 'package:bask/services/jellyfin_api_cache.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/plex_api_cache.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/utils/media_server_http_client.dart';
import 'package:provider/provider.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/multi_server_fixtures.dart';
import '../test_helpers/paged_fakes.dart';
import '../test_helpers/prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    LocaleSettings.setLocaleSync(AppLocale.en);
  });

  testWidgets('opening a cast member whose server is unavailable shows the load error', (tester) async {
    final multi = testMultiServer();

    await tester.pumpWidget(
      TranslationProvider(
        child: ChangeNotifierProvider<MultiServerProvider>.value(
          value: multi.provider,
          child: MaterialApp(
            theme: monoTheme(MonoPalette.dark),
            home: const ActorMediaScreen(
              actorName: 'Jane Doe',
              personId: 'person_1',
              serverId: 'server_1',
              backend: MediaBackend.jellyfin,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text(t.errors.unableToLoad(context: 'Jane Doe')), findsOneWidget);
  });

  testWidgets('a filmography names the character the person plays in each title', (tester) async {
    final harness = await _createHarness();
    addTearDown(() => harness.dispose());

    await tester.pumpWidget(
      harness.wrap(
        const ActorMediaScreen(
          actorName: 'Jane Doe',
          personId: 'person_1',
          serverId: 'server_1',
          serverName: 'Server',
          backend: MediaBackend.plex,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The page renders before the characters arrive, so both titles are up
    // with their own metadata line first.
    expect(find.text('The Big One'), findsOneWidget);
    expect(find.text('The Other One'), findsOneWidget);

    harness.client.completeCharacters({'movie_1': 'Captain Nemo'});
    await tester.pumpAndSettle();

    // Asked once, for the whole page, with every id on it.
    expect(harness.client.characterRequests, hasLength(1));
    expect(harness.client.characterRequests.single.personId, 'person_1');
    expect(harness.client.characterRequests.single.itemIds, ['movie_1', 'movie_2']);

    // The character replaces that card's metadata line. The title the credit
    // names no character for keeps its own, rather than showing a blank line.
    expect(find.text('Captain Nemo'), findsOneWidget);
    expect(find.text('2001'), findsOneWidget);
  });
}

/// Two titles for one person: the first credits a character, the second does
/// not, so the test can tell a replaced caption from a blanked one.
final _filmography = <MediaItem>[
  testMediaItem(
    id: 'movie_1',
    backend: MediaBackend.plex,
    kind: MediaKind.movie,
    title: 'The Big One',
    year: 1999,
    serverId: 'server_1',
    serverName: 'Server',
  ),
  testMediaItem(
    id: 'movie_2',
    backend: MediaBackend.plex,
    kind: MediaKind.movie,
    title: 'The Other One',
    year: 2001,
    serverId: 'server_1',
    serverName: 'Server',
  ),
];

Future<_ActorHarness> _createHarness() async {
  await SettingsService.getInstance();

  final database = AppDatabase.forTesting(NativeDatabase.memory());
  PlexApiCache.initialize(database);
  JellyfinApiCache.initialize(database);

  final downloadManager = DownloadManagerService(
    database: database,
    storageService: DownloadStorageService.instance,
    clientResolver: (serverId, {clientScopeId}) => null,
  );
  downloadManager.recoveryFuture = Future<void>.value();
  final downloadProvider = DownloadProvider.forTesting(downloadManager: downloadManager, database: database);
  await downloadProvider.ensureInitialized();

  final client = _ActorClient(_filmography);
  final manager = MultiServerManager()..debugRegisterClientForTesting(client);
  final multiServerProvider = testMultiServerProvider(manager);

  return _ActorHarness(
    client: client,
    multiServerProvider: multiServerProvider,
    downloadProvider: downloadProvider,
    dispose: () async {
      downloadProvider.dispose();
      downloadManager.dispose();
      multiServerProvider.dispose();
      manager.dispose();
      await database.close();
    },
  );
}

class _ActorHarness {
  final _ActorClient client;
  final MultiServerProvider multiServerProvider;
  final DownloadProvider downloadProvider;
  final Future<void> Function() dispose;

  const _ActorHarness({
    required this.client,
    required this.multiServerProvider,
    required this.downloadProvider,
    required this.dispose,
  });

  Widget wrap(Widget child) {
    return TranslationProvider(
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          ChangeNotifierProvider<DownloadProvider>.value(value: downloadProvider),
        ],
        child: InputModeTracker(
          child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: child),
        ),
      ),
    );
  }
}

class _ActorClient implements MediaServerClient {
  final List<MediaItem> items;
  final characterRequests = <({String personId, List<String> itemIds})>[];
  final _characters = Completer<Map<String, String>>();

  _ActorClient(this.items);

  /// Answers the pending character lookup, so a test can assert what the page
  /// looks like both before and after the characters arrive.
  void completeCharacters(Map<String, String> characters) => _characters.complete(characters);

  @override
  ServerId get serverId => ServerId('server_1');

  @override
  String? get serverName => 'Server';

  @override
  MediaBackend get backend => MediaBackend.plex;

  @override
  ServerCapabilities get capabilities => ServerCapabilities.plex;

  @override
  Future<LibraryPage<MediaItem>> fetchPersonMediaPage(
    String personId, {
    int? start,
    int? size,
    AbortController? abort,
  }) => Future.value(fakeLibraryPage(items, start: start, size: size));

  @override
  Future<MediaPersonDetails> fetchPersonDetails(String personId, {AbortController? abort}) =>
      Future.value(MediaPersonDetails.empty);

  @override
  Future<Map<String, String>> fetchPersonCharacters(String personId, List<String> itemIds, {AbortController? abort}) {
    characterRequests.add((personId: personId, itemIds: itemIds));
    return _characters.future;
  }

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
