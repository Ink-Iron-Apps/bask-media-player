import 'dart:convert';

import 'package:bask/database/app_database.dart';
import 'package:bask/focus/input_mode_tracker.dart';
import 'package:bask/media/ids.dart';
import 'package:bask/models/plex/plex_config.dart';
import 'package:bask/navigation/main_screen_scope.dart';
import 'package:bask/providers/download_provider.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/screens/playlist/playlist_detail_screen.dart';
import 'package:bask/screens/playlists_screen.dart';
import 'package:bask/services/download_manager_service.dart';
import 'package:bask/services/download_storage_service.dart';
import 'package:bask/services/plex_api_cache.dart';
import 'package:bask/services/plex_client.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/utils/library_refresh_notifier.dart';
import 'package:bask/utils/platform_detector.dart';
import 'package:bask/widgets/card_inflation_budget.dart';
import 'package:bask/widgets/focusable_media_card.dart';
import 'package:bask/widgets/focusable_tab_chip.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/multi_server_fixtures.dart';
import '../test_helpers/prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    CardInflationBudget.reset();
    TvDetectionService.debugSetAppleTVOverride(false);
    await SettingsService.getInstance();
  });

  tearDown(() => TvDetectionService.debugSetAppleTVOverride(null));

  testWidgets('video and music playlists each have a tab', (tester) async {
    final server = _Server('one', video: ['Bedtime'], audio: ['Road trip']);
    await _pump(tester, [server]);
    expect(find.text('Bedtime'), findsOneWidget);
    expect(find.text('Road trip'), findsNothing);

    await tester.tap(find.widgetWithText(FocusableTabChip, 'Music'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text('Road trip'), findsOneWidget);
    expect(find.text('Bedtime'), findsNothing);
  });

  testWidgets('the playlists of every server are listed together', (tester) async {
    await _pump(tester, [
      _Server('one', video: ['Alpha', 'Zulu']),
      _Server('two', video: ['mike']),
    ]);
    expect(_titles(tester), ['Alpha', 'mike', 'Zulu']);
  });

  testWidgets('a server that fails does not hide the others', (tester) async {
    await _pump(tester, [
      _Server('one', video: ['Alpha']),
      _Server('two', video: ['Bravo'])..failing = true,
    ]);
    expect(_titles(tester), ['Alpha']);
  });

  testWidgets('with no server answering, it says so', (tester) async {
    await _pump(tester, [
      _Server('one', video: ['Alpha'])..failing = true,
    ]);
    expect(find.byType(FocusableMediaCard), findsNothing);
    expect(find.text('No playlists found'), findsNothing);
    expect(find.text('Retry'), findsWidgets);
  });

  testWidgets('a playlist made meanwhile shows up', (tester) async {
    final server = _Server('one', video: ['Alpha']);
    await _pump(tester, [server]);

    server.video.add('Bravo');
    LibraryRefreshNotifier().notifyPlaylistsChanged();
    await tester.pumpAndSettle();
    expect(_titles(tester), ['Alpha', 'Bravo']);

    // Made on another device: seen the next time the screen is opened.
    server.video.add('Charlie');
    (tester.state(find.byType(PlaylistsScreen)) as dynamic).onTabShown();
    await tester.pumpAndSettle();
    expect(_titles(tester), ['Alpha', 'Bravo', 'Charlie']);
  });

  testWidgets('a timeline is offered where the server has one, and taken as a playlist', (tester) async {
    final server = _Server('one', video: ['Alpha'])..timelines.add('Star Trek');
    await _pump(tester, [
      server,
      _Server('two', video: ['Bravo']),
    ]);
    await tester.tap(find.byTooltip('Timelines'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Star Trek, in release order (284)'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(server.taken, ['/bask/timelines/0']);
    // Opened, and on the list for next time.
    expect(find.byType(PlaylistDetailScreen), findsOneWidget);
    Navigator.of(tester.element(find.byType(PlaylistDetailScreen))).pop();
    await tester.pumpAndSettle();
    expect(_titles(tester), ['Alpha', 'Bravo', 'Star Trek']);
  });

  testWidgets('without timelines there is no button for them', (tester) async {
    await _pump(tester, [
      _Server('one', video: ['Alpha']),
    ]);
    expect(find.byTooltip('Timelines'), findsNothing);
  });

  testWidgets('a remote reaches the tabs, the grid and the sidebar', (tester) async {
    var sidebar = 0;
    await _pump(tester, [
      _Server('one', video: ['Bedtime'], audio: ['Road trip']),
    ], onSidebar: () => sidebar++);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    (tester.state(find.byType(PlaylistsScreen)) as dynamic).focusActiveTabIfReady();
    await tester.pumpAndSettle();
    expect(_focusedCard(tester), 'Bedtime');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(_focusedCard(tester), isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('Road trip'), findsOneWidget);
    expect(_focusedCard(tester), isNull, reason: 'moving along the tabs stays on them');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(_focusedCard(tester), 'Road trip');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(sidebar, 1);
  });
}

List<String> _titles(WidgetTester tester) => [
  for (final card in tester.widgetList<FocusableMediaCard>(find.byType(FocusableMediaCard)))
    (card.item as dynamic).title as String,
];

String? _focusedCard(WidgetTester tester) {
  for (final card in tester.widgetList<FocusableMediaCard>(find.byType(FocusableMediaCard))) {
    if (card.focusNode?.hasFocus ?? false) return (card.item as dynamic).title as String;
  }
  return null;
}

class _Server {
  final String id;
  final List<String> video;
  final List<String> audio;
  final timelines = <String>[];
  final taken = <String>[];
  bool failing = false;

  _Server(this.id, {this.video = const [], this.audio = const []});

  PlexClient client() => testPlexClient(
    config: PlexConfig(
      baseUrl: 'https://$id.example.com',
      token: 'token',
      clientIdentifier: 'client-id',
      product: 'Bask',
      version: 'test',
    ),
    serverId: ServerId(id),
    httpClient: MockClient((request) async {
      http.Response json(Object body) =>
          http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
      final path = request.url.path;
      if (path == '/bask/timelines' && timelines.isNotEmpty) {
        return json({
          'timelines': [
            for (final (index, title) in timelines.indexed)
              {'id': '$index', 'title': title, 'story': false, 'held': 284},
          ],
        });
      }
      if (request.method == 'POST' && path.startsWith('/bask/timelines/')) {
        taken.add(path);
        video.add(timelines[int.parse(path.split('/').last)]);
        return json({'playlist': 'video-${video.length - 1}'});
      }
      if (path.startsWith('/playlists/video-')) {
        final entries = path.endsWith('/items');
        final index = int.parse(path.split('/')[2].split('-').last);
        return json({
          'MediaContainer': {
            'size': entries ? 0 : 1,
            'totalSize': entries ? 0 : 1,
            'Metadata': [
              if (!entries)
                {
                  'ratingKey': 'video-$index',
                  'type': 'playlist',
                  'playlistType': 'video',
                  'title': video[index],
                  'smart': false,
                },
            ],
          },
        });
      }
      if (path != '/playlists') return http.Response('not found', 404);
      if (failing) return http.Response('broken', 500);
      final type = request.url.queryParameters['playlistType'];
      final titles = type == 'audio' ? audio : video;
      return http.Response(
        jsonEncode({
          'MediaContainer': {
            'size': titles.length,
            'totalSize': titles.length,
            'Metadata': [
              // Both servers count from the same number.
              for (final (index, title) in titles.indexed)
                {'ratingKey': '$type-$index', 'type': 'playlist', 'playlistType': type, 'title': title, 'smart': false},
            ],
          },
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
}

Future<void> _pump(WidgetTester tester, List<_Server> servers, {VoidCallback? onSidebar}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1280, 720);
  addTearDown(tester.view.reset);
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  PlexApiCache.initialize(db);
  final downloadManager = DownloadManagerService(
    database: db,
    storageService: DownloadStorageService.instance,
    clientResolver: (_, {clientScopeId}) => null,
  )..recoveryFuture = Future<void>.value();
  final downloads = DownloadProvider.forTesting(downloadManager: downloadManager, database: db);
  addTearDown(downloadManager.dispose);
  addTearDown(downloads.dispose);
  final provider = testMultiServer(clients: [for (final server in servers) server.client()]).provider;

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<MultiServerProvider>.value(value: provider),
        ChangeNotifierProvider<DownloadProvider>.value(value: downloads),
      ],
      child: InputModeTracker(
        child: MaterialApp(
          theme: monoTheme(MonoPalette.dark),
          home: MainScreenFocusScope(
            focusSidebar: onSidebar ?? () {},
            sideNavigationWidth: 0,
            child: const PlaylistsScreen(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
