import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bask/database/app_database.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_part.dart';
import 'package:bask/media/media_stream.dart';
import 'package:bask/media/media_version.dart';
import 'package:bask/providers/download_provider.dart';
import 'package:bask/services/download_manager_service.dart';
import 'package:bask/services/download_storage_service.dart';
import 'package:bask/services/jellyfin_api_cache.dart';
import 'package:bask/services/plex_api_cache.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:bask/utils/platform_detector.dart';
import 'package:bask/widgets/collapsible_text.dart';
import 'package:bask/widgets/episode_card.dart';
import 'package:bask/widgets/media_progress_bar.dart';
import 'package:provider/provider.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    TvDetectionService.debugSetAppleTVOverride(false);
    LocaleSettings.setLocaleSync(AppLocale.en);
    await SettingsService.getInstance();
  });

  tearDown(() {
    TvDetectionService.debugSetAppleTVOverride(null);
  });

  testWidgets('overflowing summary stays in card semantics without an Expand label', (tester) async {
    final semantics = tester.ensureSemantics();
    const summary =
        'The expedition follows a careful team through an unfamiliar landscape while each discovery changes their plans.';
    final episode = testMediaItem(
      id: 'semantic_episode',
      backend: MediaBackend.jellyfin,
      kind: MediaKind.episode,
      title: 'A Difficult Crossing',
      index: 3,
      summary: summary,
      durationMs: 42 * 60 * 1000,
    );

    await _pumpEpisodeCard(tester, episode);

    final summaryText = tester.widget<Text>(
      find.descendant(of: find.byType(CollapsibleText), matching: find.byType(Text)).first,
    );
    expect(summaryText.textSpan, isNotNull);
    expect(summaryText.textSpan!.toPlainText(), isNot(summary));

    final semanticNodes = <SemanticsNode>[];
    void collectSemantics(SemanticsNode node) {
      semanticNodes.add(node);
      node.visitChildren((child) {
        collectSemantics(child);
        return true;
      });
    }

    collectSemantics(tester.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!);
    final cardSemantics = semanticNodes.singleWhere((node) => node.label.contains('A Difficult Crossing'));
    expect(cardSemantics.label, contains('The expedition follows a careful team'));
    expect(cardSemantics.label, isNot(contains('Expand')));
    expect(cardSemantics.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  });

  testWidgets('shows file size alongside media quality labels', (tester) async {
    final episode = testMediaItem(
      id: 'sized_episode',
      backend: MediaBackend.plex,
      kind: MediaKind.episode,
      title: 'A Large Episode',
      index: 4,
      durationMs: 52 * 60 * 1000,
      mediaVersions: const [
        MediaVersion(
          id: 'source',
          videoResolution: '1080',
          parts: [
            MediaPart(
              id: 'part-1',
              sizeBytes: 1536 * 1024 * 1024,
              streams: [
                MediaStream(id: 'audio', kind: MediaStreamKind.audio, codec: 'eac3', channels: 6, selected: true),
              ],
            ),
          ],
        ),
      ],
    );

    await _pumpEpisodeCard(tester, episode);

    final metadataWrap = find.ancestor(of: find.text('1.50 GB'), matching: find.byType(Wrap));
    expect(metadataWrap, findsOneWidget);
    expect(find.descendant(of: metadataWrap, matching: find.text('EAC3 5.1')), findsOneWidget);
  });

  testWidgets('downloaded episode shows the resume progress bar', (tester) async {
    final episode = testMediaItem(
      id: 'resumable_episode',
      backend: MediaBackend.plex,
      kind: MediaKind.episode,
      title: 'Halfway There',
      index: 5,
      durationMs: 40 * 60 * 1000,
      viewOffsetMs: 20 * 60 * 1000,
    );

    await _pumpEpisodeCard(tester, episode);

    expect(find.byType(MediaProgressBar), findsOneWidget);
  });

  testWidgets('an unwatched row offers the watched toggle in its corner', (tester) async {
    await _pumpEpisodeCard(
      tester,
      testMediaItem(
        id: 'toggle_unwatched',
        backend: MediaBackend.plex,
        kind: MediaKind.episode,
        title: 'Not Yet Seen',
        index: 1,
        durationMs: 30 * 60 * 1000,
      ),
    );

    expect(find.byTooltip(t.tooltips.markAsWatched), findsOneWidget);
    expect(find.byTooltip(t.tooltips.markAsUnwatched), findsNothing);
  });

  testWidgets('a watched row offers the toggle the other way round', (tester) async {
    await _pumpEpisodeCard(
      tester,
      testMediaItem(
        id: 'toggle_watched',
        backend: MediaBackend.plex,
        kind: MediaKind.episode,
        title: 'Seen It',
        index: 2,
        durationMs: 30 * 60 * 1000,
        viewCount: 1,
      ),
    );

    expect(find.byTooltip(t.tooltips.markAsUnwatched), findsOneWidget);
    expect(find.byTooltip(t.tooltips.markAsWatched), findsNothing);
  });

  testWidgets('a part-played row offers to finish it, not to clear it', (tester) async {
    await _pumpEpisodeCard(
      tester,
      testMediaItem(
        id: 'toggle_partial',
        backend: MediaBackend.plex,
        kind: MediaKind.episode,
        title: 'Halfway There',
        index: 3,
        durationMs: 40 * 60 * 1000,
        viewOffsetMs: 20 * 60 * 1000,
      ),
    );

    expect(find.byTooltip(t.tooltips.markAsWatched), findsOneWidget);
  });

  testWidgets('turning watched indicators off takes the toggle with them', (tester) async {
    await SettingsService.instance.write(SettingsService.showWatchedIndicators, false);

    await _pumpEpisodeCard(
      tester,
      testMediaItem(
        id: 'toggle_hidden',
        backend: MediaBackend.plex,
        kind: MediaKind.episode,
        title: 'Hidden State',
        index: 4,
        durationMs: 30 * 60 * 1000,
      ),
    );

    expect(find.byTooltip(t.tooltips.markAsWatched), findsNothing);
    expect(find.byTooltip(t.tooltips.markAsUnwatched), findsNothing);
  });

  testWidgets('TV keeps the row free of a toggle it cannot point at', (tester) async {
    TvDetectionService.debugSetAppleTVOverride(true);

    await _pumpEpisodeCard(
      tester,
      testMediaItem(
        id: 'toggle_tv',
        backend: MediaBackend.plex,
        kind: MediaKind.episode,
        title: 'On The Big Screen',
        index: 5,
        durationMs: 30 * 60 * 1000,
      ),
    );

    expect(find.byTooltip(t.tooltips.markAsWatched), findsNothing);
  });
}

Future<void> _pumpEpisodeCard(WidgetTester tester, MediaItem episode) async {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  PlexApiCache.initialize(db);
  JellyfinApiCache.initialize(db);
  final downloadManager = DownloadManagerService(
    database: db,
    storageService: DownloadStorageService.instance,
    clientResolver: (serverId, {clientScopeId}) => null,
  );
  downloadManager.recoveryFuture = Future<void>.value();
  final downloadProvider = DownloadProvider.forTesting(downloadManager: downloadManager, database: db);
  await downloadProvider.ensureInitialized();
  addTearDown(() async {
    downloadProvider.dispose();
    downloadManager.dispose();
    await db.close();
  });

  await tester.pumpWidget(
    TranslationProvider(
      child: ChangeNotifierProvider<DownloadProvider>.value(
        value: downloadProvider,
        child: MaterialApp(
          theme: monoTheme(MonoPalette.dark),
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: EpisodeCard(episode: episode, isOffline: true, onTap: () {}),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}
