import 'package:bask/focus/input_mode_tracker.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/media/ids.dart';
import 'package:bask/media/library_query.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_library.dart';
import 'package:bask/media/media_server_client.dart';
import 'package:bask/providers/hidden_libraries_provider.dart';
import 'package:bask/providers/libraries_provider.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/screens/pick_for_me_screen.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/utils/media_server_http_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/multi_server_fixtures.dart';
import '../test_helpers/prefs.dart';

const _films = MediaLibrary(
  id: '1',
  backend: MediaBackend.plex,
  title: 'Films',
  kind: MediaKind.movie,
  serverId: 'server_1',
);
const _hiddenFilms = MediaLibrary(
  id: '2',
  backend: MediaBackend.plex,
  title: 'Hidden',
  kind: MediaKind.movie,
  serverId: 'server_1',
);

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    LocaleSettings.setLocaleSync(AppLocale.en);
    await SettingsService.getInstance();
  });

  testWidgets('offers titles, narrows them, and says so when nothing fits', (tester) async {
    final client = _Client();
    final servers = testMultiServerProvider(MultiServerManager()..debugRegisterClientForTesting(client));
    addTearDown(servers.dispose);
    final hidden = _HiddenLibraries();
    addTearDown(hidden.dispose);

    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<MultiServerProvider>.value(value: servers),
            ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hidden),
            ChangeNotifierProvider<LibrariesProvider>(create: (_) => _Libraries()),
          ],
          child: InputModeTracker(
            child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: const PickForMeScreen()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Quick One'), findsOneWidget);
    expect(find.text('Epic'), findsOneWidget);
    expect(client.libraryIds, everyElement('1'));

    await tester.tap(find.text(t.pickForMe.lengthShort));
    await tester.pumpAndSettle();
    expect(find.text('Quick One'), findsOneWidget);
    expect(find.text('Epic'), findsNothing);

    await tester.tap(find.text(t.pickForMe.lengthMedium));
    await tester.pumpAndSettle();
    expect(find.text(t.pickForMe.nothing), findsOneWidget);
  });
}

class _HiddenLibraries extends HiddenLibrariesProvider {
  @override
  Future<void> ensureInitialized() async {}

  @override
  Set<String> get hiddenLibraryKeys => {_hiddenFilms.globalKey};
}

class _Libraries extends LibrariesProvider {
  @override
  List<MediaLibrary> get libraries => const [_films, _hiddenFilms];
}

class _Client extends Fake implements MediaServerClient {
  final List<String> libraryIds = [];

  @override
  MediaBackend get backend => MediaBackend.plex;

  @override
  ServerId get serverId => ServerId('server_1');

  @override
  String? get serverName => 'Server';

  @override
  Future<LibraryPage<MediaItem>> fetchLibraryPagedContent(
    String libraryId, {
    required LibraryQuery query,
    MediaKind? libraryKind,
    AbortController? abort,
  }) async {
    libraryIds.add(libraryId);
    final items = [
      testMediaItem(id: 'a', title: 'Quick One', durationMs: 80 * 60000, serverId: 'server_1'),
      testMediaItem(id: 'b', title: 'Epic', durationMs: 180 * 60000, serverId: 'server_1'),
    ];
    return LibraryPage(items: items, totalCount: items.length);
  }

  @override
  void close() {}
}
