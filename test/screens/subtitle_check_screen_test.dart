import 'package:bask/focus/input_mode_tracker.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/media/ids.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_library.dart';
import 'package:bask/media/media_source_info.dart';
import 'package:bask/providers/hidden_libraries_provider.dart';
import 'package:bask/providers/libraries_provider.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/screens/subtitle_check_screen.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/plex_client.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/services/subtitle_sync/subtitle_library_check.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/utils/active_client_scope.dart';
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

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    LocaleSettings.setLocaleSync(AppLocale.en);
    await SettingsService.getInstance();
  });

  testWidgets('checks a library, lists what is wrong and fixes it', (tester) async {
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
            child: MaterialApp(
              theme: monoTheme(MonoPalette.dark),
              home: SubtitleCheckScreen(
                check: SubtitleLibraryCheck(languageCode: 'en', mayListen: () => false),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(t.subtitleCheck.start));
    await tester.pumpAndSettle();
    expect(find.text('Quiet One'), findsOneWidget);
    expect(find.text('${t.subtitleCheck.off} (1)'), findsOneWidget);
    expect(find.text(t.subtitleCheck.fine(count: 1)), findsOneWidget);

    await tester.tap(find.text(t.subtitleCheck.fixAll(count: 1)));
    await tester.pumpAndSettle();
    expect(client.selected, [7]);
    expect(find.text(t.subtitleCheck.fixAll(count: 1)), findsNothing);
    expect(find.bySemanticsLabel(RegExp(t.subtitleCheck.fixed)), findsOneWidget);
  });
}

class _HiddenLibraries extends HiddenLibrariesProvider {
  @override
  Set<String> get hiddenLibraryKeys => const {};
}

class _Libraries extends LibrariesProvider {
  @override
  List<MediaLibrary> get libraries => const [_films];
}

class _Client extends Fake implements PlexClient {
  final List<int?> selected = [];

  @override
  MediaBackend get backend => MediaBackend.plex;

  @override
  ServerId get serverId => ServerId('server_1');

  @override
  String? get serverName => 'Server';

  @override
  PlexProfileScopeId get profileScopeId => buildPlexProfileScopeId(serverId: serverId, profileId: 'viewer');

  @override
  set profileScopeId(PlexProfileScopeId value) {}

  @override
  void close() {}

  @override
  String? buildExternalSubtitleUrl(MediaSubtitleTrack track) => null;

  @override
  Future<({List<PlexSubtitleOverview> rows, int listed, int totalSize})> fetchSubtitleOverviewPage(
    String sectionId, {
    required MediaKind kind,
    required int start,
    int size = 50,
  }) async => (rows: await fetchSubtitleOverview(const ['1', '2']), listed: 2, totalSize: 2);

  @override
  Future<List<PlexSubtitleOverview>> fetchSubtitleOverview(List<String> ids) async => [
    for (final id in ids)
      (
        item: testMediaItem(id: id, title: id == '1' ? 'Quiet One' : 'Good One', serverId: 'server_1'),
        info: MediaSourceInfo(
          videoUrl: '',
          audioTracks: const [],
          subtitleTracks: [
            MediaSubtitleTrack(id: 7, languageCode: 'eng', codec: 'srt', selected: id != '1', forced: false),
          ],
          chapters: const [],
          partId: 1,
        ),
        videoUrl: 'http://server/$id',
        bitrateKbps: null,
      ),
  ];

  @override
  Future<bool> selectStreams(int partId, {int? audioStreamID, int? subtitleStreamID}) async {
    selected.add(subtitleStreamID);
    return true;
  }
}
