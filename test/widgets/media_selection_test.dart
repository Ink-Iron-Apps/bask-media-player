import 'package:bask/database/app_database.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/profiles/active_profile_provider.dart';
import 'package:bask/providers/download_provider.dart';
import 'package:bask/providers/media_selection.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/providers/offline_mode_provider.dart';
import 'package:bask/services/download_manager_service.dart';
import 'package:bask/services/download_storage_service.dart';
import 'package:bask/services/jellyfin_api_cache.dart';
import 'package:bask/services/jellyfin_client.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/plex_api_cache.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/widgets/episode_card.dart';
import 'package:bask/widgets/media_card.dart';
import 'package:bask/widgets/media_context_menu.dart';
import 'package:bask/widgets/media_selection_bar.dart';
import 'package:bask/widgets/music/mini_player.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/http_fixtures.dart';
import '../test_helpers/media_items.dart';
import '../test_helpers/multi_server_fixtures.dart';
import '../test_helpers/prefs.dart';
import '../test_helpers/profile_stack.dart';

MediaItem _movie(String id, {String serverId = 'srv-1'}) => testMediaItem(
  id: id,
  backend: MediaBackend.jellyfin,
  kind: MediaKind.movie,
  title: 'Movie $id',
  serverId: serverId,
  libraryId: 'lib-1',
);

void main() {
  testWidgets('a click with Control held picks a title instead of opening it', (tester) async {
    final shell = await _pump(tester, [_movie('1'), _movie('2')]);

    await _click(tester, 'Movie 1');
    expect(shell.opened, ['1']);
    expect(shell.selection.isEmpty, isTrue);

    await _controlClick(tester, 'Movie 1');
    await _controlClick(tester, 'Movie 2');
    expect(shell.opened, ['1']);
    expect(shell.selection.items.map((item) => item.id), ['1', '2']);
    expect(find.text(t.selection.count(count: 2)), findsOneWidget);

    await _controlClick(tester, 'Movie 1');
    expect(shell.selection.items.map((item) => item.id), ['2']);
  });

  testWidgets('a right-click on a picked title adds all of them to a playlist', (tester) async {
    final shell = await _pump(tester, [_movie('1'), _movie('2'), _movie('3')]);
    await _controlClick(tester, 'Movie 1');
    await _controlClick(tester, 'Movie 3');

    await _click(tester, 'Movie 3', buttons: kSecondaryButton);
    expect(find.byType(MediaSelectionBar), findsOneWidget);
    await tester.tap(find.text(t.selection.addToPlaylist));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Road trip'));
    await tester.pumpAndSettle();

    expect(shell.posts.single.url.path, '/Playlists/pl-1/Items');
    expect(shell.posts.single.url.queryParameters['Ids'], '1,3');
    expect(shell.selection.isEmpty, isTrue);
  });

  testWidgets('and to a collection', (tester) async {
    final shell = await _pump(tester, [_movie('1'), _movie('2')]);
    await _controlClick(tester, 'Movie 1');
    await _controlClick(tester, 'Movie 2');

    await _click(tester, 'Movie 1', buttons: kSecondaryButton);
    await tester.tap(find.text(t.selection.addToCollection));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Heists'));
    await tester.pumpAndSettle();

    expect(shell.posts.single.url.path, '/Collections/col-1/Items');
    expect(shell.posts.single.url.queryParameters['Ids'], '1,2');
    expect(shell.selection.isEmpty, isTrue);
  });

  testWidgets('what could not be added stays picked', (tester) async {
    final shell = await _pump(tester, [_movie('1')], postStatus: 500);
    await _controlClick(tester, 'Movie 1');
    await _click(tester, 'Movie 1', buttons: kSecondaryButton);
    await tester.tap(find.text(t.selection.addToPlaylist));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Road trip'));
    await tester.pumpAndSettle();

    expect(shell.posts, isNotEmpty);
    expect(shell.selection.length, 1);
  });

  testWidgets('a title of another server is refused, and says so', (tester) async {
    final shell = await _pump(tester, [_movie('1'), _movie('2', serverId: 'srv-2')]);
    await _controlClick(tester, 'Movie 1');
    await _controlClick(tester, 'Movie 2');
    expect(shell.selection.items.map((item) => item.id), ['1']);
    expect(find.text(t.selection.oneServer), findsOneWidget);
  });

  testWidgets('by touch, the menu picks the first and taps pick the rest', (tester) async {
    final shell = await _pump(tester, [_movie('1'), _movie('2')]);
    await tester.longPress(find.text('Movie 1'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(t.selection.select));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.selection.select));
    await tester.pumpAndSettle();
    expect(shell.selection.length, 1);

    await tester.tap(find.text('Movie 2'));
    await tester.pump();
    expect(shell.selection.length, 2);
    expect(shell.opened, isEmpty);
  });

  testWidgets('a poster is picked by its picture and by its title link', (tester) async {
    final shell = await _pump(
      tester,
      [_movie('1')],
      build: (item, onOpen) => Align(
        child: MediaCard(item: item, width: 130, height: 180, viewModeOverride: ViewMode.grid),
      ),
    );
    await _controlClick(tester, 'Movie 1');
    expect(shell.selection.length, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(tester.getTopLeft(find.byType(MediaCard)) + const Offset(60, 60), kind: PointerDeviceKind.mouse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(shell.selection.isEmpty, isTrue);
  });

  testWidgets('an episode row is picked instead of played', (tester) async {
    final episode = testMediaItem(
      id: 'e1',
      backend: MediaBackend.jellyfin,
      kind: MediaKind.episode,
      title: 'Pilot',
      index: 1,
      serverId: 'srv-1',
    );
    final shell = await _pump(tester, [episode], build: (item, onOpen) => EpisodeCard(episode: item, onTap: onOpen));
    await _controlClick(tester, '1. Pilot');
    expect(shell.selection.length, 1);
    expect(shell.opened, isEmpty);
    await _click(tester, '1. Pilot');
    expect(shell.opened, ['e1']);
  });

  testWidgets('scrolling by touch picks nothing', (tester) async {
    final shell = await _pump(tester, [for (var i = 0; i < 30; i++) _movie('$i')]);
    shell.selection.toggle(_movie('0'));
    await tester.pump();
    await tester.drag(find.text('Movie 3'), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(shell.selection.length, 1);
    expect(shell.opened, isEmpty);
  });

  testWidgets('Escape and the bar both let go', (tester) async {
    final shell = await _pump(tester, [_movie('1')]);
    await _controlClick(tester, 'Movie 1');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(shell.selection.isEmpty, isTrue);

    await _controlClick(tester, 'Movie 1');
    await tester.tap(find.byType(IconButton));
    await tester.pump();
    expect(shell.selection.isEmpty, isTrue);
  });

  testWidgets('Escape with a menu open only closes the menu', (tester) async {
    final shell = await _pump(tester, [_movie('1')]);
    await _controlClick(tester, 'Movie 1');
    await _click(tester, 'Movie 1', buttons: kSecondaryButton);
    expect(find.text(t.selection.addToPlaylist), findsOneWidget);
    expect(find.text(t.selection.hintPointer), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text(t.selection.addToPlaylist), findsNothing);
    expect(shell.selection.length, 1);
  });
}

Future<void> _click(WidgetTester tester, String title, {int buttons = kPrimaryButton}) async {
  await tester.tap(find.text(title), kind: PointerDeviceKind.mouse, buttons: buttons);
  await tester.pumpAndSettle();
}

Future<void> _controlClick(WidgetTester tester, String title) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await _click(tester, title);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

class _Shell {
  final selection = MediaSelection();
  final List<String> opened = [];
  final List<http.Request> posts = [];
}

Future<_Shell> _pump(
  WidgetTester tester,
  List<MediaItem> items, {
  int postStatus = 204,
  Widget Function(MediaItem item, VoidCallback onOpen)? build,
}) async {
  LocaleSettings.setLocaleSync(AppLocale.en);
  resetSharedPreferencesForTest();
  await SettingsService.getInstance();
  final shell = _Shell();
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  PlexApiCache.initialize(db);
  JellyfinApiCache.initialize(db);
  final downloadManager = DownloadManagerService(
    database: db,
    storageService: DownloadStorageService.instance,
    clientResolver: (serverId, {clientScopeId}) => null,
  )..recoveryFuture = Future<void>.value();
  final downloads = DownloadProvider.forTesting(downloadManager: downloadManager, database: db);
  await downloads.ensureInitialized();
  final client = JellyfinClient.forTesting(
    connection: testJellyfinConnection(isAdministrator: true),
    httpClient: MockClient((request) async {
      if (request.method == 'POST') {
        shell.posts.add(request);
        return http.Response('', postStatus);
      }
      final playlists = request.url.queryParameters['IncludeItemTypes'] == 'Playlist';
      return jsonResponse({
        'Items': [
          playlists
              ? {'Id': 'pl-1', 'Name': 'Road trip', 'Type': 'Playlist', 'MediaType': 'Video'}
              : {'Id': 'col-1', 'Name': 'Heists', 'Type': 'BoxSet'},
        ],
        'TotalRecordCount': 1,
      });
    }),
  );
  final manager = MultiServerManager()..debugRegisterJellyfinClientForTesting(client);
  final servers = testMultiServerProvider(manager);
  final offline = OfflineModeProvider(manager);
  final stack = await ProfileStack.create(withStorage: false);
  final routes = MusicUiRouteObserver();
  final insets = MiniPlayerInsetController();
  addTearDown(() async {
    await stack.dispose();
    offline.dispose();
    servers.dispose();
    manager.dispose();
    shell.selection.dispose();
    insets.dispose();
    downloads.dispose();
    downloadManager.dispose();
    await db.close();
  });

  await tester.pumpWidget(
    TranslationProvider(
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider<MultiServerProvider>.value(value: servers),
          ChangeNotifierProvider<ActiveProfileProvider>.value(value: stack.active),
          ChangeNotifierProvider<OfflineModeProvider>.value(value: offline),
          ChangeNotifierProvider<DownloadProvider>.value(value: downloads),
          ChangeNotifierProvider<MediaSelection>.value(value: shell.selection),
          ChangeNotifierProvider<MiniPlayerInsetController>.value(value: insets),
          Provider<MusicUiRouteObserver>.value(value: routes),
        ],
        child: MaterialApp(
          theme: monoTheme(MonoPalette.dark),
          navigatorObservers: [routes],
          builder: (_, navigator) => Stack(
            children: [
              navigator!,
              const Positioned.fill(child: MediaSelectionBar()),
            ],
          ),
          home: Scaffold(
            body: ListView(
              children: [
                for (final item in items)
                  (build ?? (item, onOpen) => _Row(item: item, onOpen: onOpen))(item, () => shell.opened.add(item.id)),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  return shell;
}

/// A title the way the cards build one: the menu outside, the tap inside.
class _Row extends StatefulWidget {
  const _Row({required this.item, required this.onOpen});

  final MediaItem item;
  final VoidCallback onOpen;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  final _menu = GlobalKey<MediaContextMenuState>();
  Offset? _at;

  void _open() => _menu.currentState!.showContextMenu(context, position: _at);

  @override
  Widget build(BuildContext context) => MediaContextMenu(
    key: _menu,
    item: widget.item,
    selectable: true,
    child: InkWell(
      onTap: widget.onOpen,
      onTapDown: (details) => _at = details.globalPosition,
      onLongPress: _open,
      onSecondaryTapDown: (details) => _at = details.globalPosition,
      onSecondaryTap: _open,
      child: SizedBox(height: 60, child: Text(widget.item.title!)),
    ),
  );
}
