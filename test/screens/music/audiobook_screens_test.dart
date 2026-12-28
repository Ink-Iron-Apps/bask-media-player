import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:bask/database/app_database.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/media/ids.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_library.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/screens/libraries/libraries_screen.dart';
import 'package:bask/screens/libraries/tabs/library_books_tab.dart';
import 'package:bask/screens/music/audiobook_detail_screen.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/music/music_playback_service.dart';
import 'package:bask/services/playback_launch_observer.dart';
import 'package:bask/services/plex_api_cache.dart';
import 'package:bask/services/plex_client.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/utils/platform_detector.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/backend_client_fixtures.dart';
import '../../test_helpers/library_tab_scaffold.dart';
import '../../test_helpers/multi_server_fixtures.dart';
import '../../test_helpers/prefs.dart';
import '../../test_helpers/stub_music_playback_service.dart';

final _serverId = ServerId('books-server');
final _library = MediaLibrary(
  id: '5',
  backend: MediaBackend.plex,
  title: 'Audiobooks',
  kind: MediaKind.artist,
  serverId: _serverId,
  isAudiobooks: true,
);

Map<String, Object?> _bookJson({int placeMs = 0, bool finished = false, String key = '10', String title = 'Dune'}) => {
  'key': key,
  'title': title,
  'author': 'Frank Herbert',
  'authorKey': '9',
  'narrators': ['Scott Brick'],
  'series': 'Dune Saga',
  'seriesPosition': '1',
  'durationMs': 1200000,
  'placeMs': placeMs,
  'finished': finished,
  'updatedAt': placeMs,
};

class _Player extends StubMusicPlaybackService {
  final started = <(String?, Duration?, MusicPlayContextKind)>[];

  @override
  Future<void> playFromList({
    required List<MediaItem> tracks,
    MediaItem? startTrack,
    required MusicPlayContext playContext,
    bool shuffle = false,
    Duration? initialPosition,
    bool offline = false,
    PlaybackLaunchObserver? launchObserver,
  }) async => started.add((startTrack?.id, initialPosition, playContext.kind));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, Object?> book;
  late List<http.Request> saved;
  late AppDatabase database;
  late MultiServerManager manager;
  late MultiServerProvider provider;

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    LocaleSettings.setLocaleSync(AppLocale.en);
    TvDetectionService.debugSetAppleTVOverride(false);
    await SettingsService.getInstance();
    book = _bookJson(placeMs: 700000);
    saved = [];
    database = AppDatabase.forTesting(NativeDatabase.memory());
    PlexApiCache.initialize(database);
    http.Response json(Object body) =>
        http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    final PlexClient client = testPlexClient(
      serverId: _serverId,
      handler: (request) async {
        if (request.method == 'PUT') {
          saved.add(request);
          return http.Response('', 204);
        }
        return switch (request.url.path) {
          '/bask/books' => json({
            'books': [_bookJson(key: '11', title: 'Dune Messiah'), book],
          }),
          '/bask/books/10' => json({
            ...book,
            'files': [
              {'key': '101', 'startMs': 0, 'durationMs': 600000},
              {'key': '102', 'startMs': 600000, 'durationMs': 600000},
            ],
            'chapters': [
              {'title': 'Opening', 'startMs': 0, 'endMs': 300000},
              {'title': 'Arrakis', 'startMs': 300000, 'endMs': 600000},
              {'title': 'Muad’Dib', 'startMs': 600000, 'endMs': 1200000},
            ],
          }),
          '/library/metadata/10/children' => json({
            'MediaContainer': {
              'size': 2,
              'totalSize': 2,
              'Metadata': [
                for (final id in ['101', '102']) {'ratingKey': id, 'type': 'track', 'title': 'File $id'},
              ],
            },
          }),
          _ => http.Response('not found', 404),
        };
      },
    );
    manager = MultiServerManager()..debugRegisterClientForTesting(client);
    provider = testMultiServerProvider(manager);
  });

  tearDown(() async {
    provider.dispose();
    manager.dispose();
    await database.close();
    TvDetectionService.debugSetAppleTVOverride(null);
  });

  test('an audiobook library opens on its books', () {
    expect(visibleLibraryTabs(_library), [LibraryTabType.books, LibraryTabType.browse]);
  });

  testWidgets('lists a started book under Continue listening and again among all', (tester) async {
    await pumpLibraryTab(
      tester,
      provider: provider,
      tab: LibraryBooksTab(library: _library, isActive: true),
    );
    await tester.pumpAndSettle();

    expect(find.text(t.audiobooks.continueListening), findsOneWidget);
    expect(find.text('Dune'), findsNWidgets(2));
    expect(find.text('Dune Messiah'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  /// The page's tracks come through the client's response cache, whose
  /// database answers in real time rather than in the test's.
  Future<void> settleLoad(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<_Player> pumpBook(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.reset);
    final player = _Player();
    addTearDown(player.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<MultiServerProvider>.value(value: provider),
            ChangeNotifierProvider<MusicPlaybackService>.value(value: player),
          ],
          child: MaterialApp(
            theme: monoTheme(MonoPalette.dark),
            home: AudiobookDetailScreen(
              album: MediaItem(
                id: '10',
                backend: MediaBackend.plex,
                kind: MediaKind.album,
                title: 'Dune',
                serverId: _serverId,
              ),
            ),
          ),
        ),
      ),
    );
    await settleLoad(tester);
    return player;
  }

  testWidgets('continues in the right file, and starts a chapter inside one', (tester) async {
    final player = await pumpBook(tester);

    expect(find.text(t.audiobooks.narratedBy(names: 'Scott Brick')), findsOneWidget);
    await tester.tap(find.text(t.audiobooks.resume));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Arrakis'));
    await tester.pumpAndSettle();

    expect(player.started, [
      ('102', const Duration(seconds: 100), MusicPlayContextKind.audiobook),
      ('101', const Duration(seconds: 300), MusicPlayContextKind.audiobook),
    ]);
  });

  testWidgets('marks the book finished, after which it starts again from the top', (tester) async {
    final player = await pumpBook(tester);
    book = _bookJson(placeMs: 1200000, finished: true);

    await tester.tap(find.byTooltip(t.audiobooks.markFinished));
    await settleLoad(tester);
    expect(saved.single.url.path, '/bask/books/10/place');
    expect(jsonDecode(saved.single.body), {'placeMs': 0, 'finished': true});

    await tester.tap(find.text(t.audiobooks.again));
    await tester.pumpAndSettle();
    expect(player.started.single, ('101', Duration.zero, MusicPlayContextKind.audiobook));
  });
}
