import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_library.dart';
import 'package:bask/media/media_source_info.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/models/plex/plex_subtitle_search_result.dart';
import 'package:bask/services/plex_client.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/services/subtitle_sync/subtitle_auto_sync.dart';
import 'package:bask/services/subtitle_sync/subtitle_library_check.dart';
import 'package:bask/services/subtitle_sync/subtitle_speech_aligner.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_helpers/media_items.dart';
import '../../test_helpers/prefs.dart';

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
  });

  final library = MediaLibrary(id: '8', backend: MediaBackend.plex, title: 'Movies', kind: MediaKind.movie);

  (SubtitleLibraryCheck, _Plex, _Ears) subject(Map<String, List<MediaSubtitleTrack>> tracks) {
    final plex = _Plex(tracks);
    final ears = _Ears();
    final check = SubtitleLibraryCheck(
      languageCode: 'en',
      mayListen: () => true,
      autoSync: ears,
      pollInterval: Duration.zero,
      waitInterval: Duration.zero,
    );
    addTearDown(check.dispose);
    return (check, plex, ears);
  }

  test('sorts a library into what is off, missing and not listened to yet, across pages', () async {
    final (check, plex, _) = subject({
      'off': [_track(1, selected: false)],
      'none': [],
      'foreign': [_track(2, selected: false, language: 'spa')],
      'signs': [_track(3, selected: false, forced: true)],
      'inside': [_track(4, external: false)],
      'file': [_track(5)],
      for (var i = 0; i < 60; i++) 'more$i': [_track(100 + i, external: false)],
    });
    await check.scan([(client: plex, library: library)]);

    expect(check.finishedScan, isTrue);
    expect(
      {for (final finding in check.findings) finding.item.id: finding.problem},
      {
        'off': SubtitleProblem.off,
        'none': SubtitleProblem.missing,
        'foreign': SubtitleProblem.missing,
        'signs': SubtitleProblem.missing,
      },
    );
    expect((check.fine, check.unheardCount, check.total), (62, 1, 66));
  });

  test('listening tells the wrong files from the late ones', () async {
    final (check, plex, ears) = subject({
      'good': [_track(1)],
      'late': [_track(2)],
      'other': [_track(3)],
      'silent': [_track(4)],
    });
    ears.verdicts.addAll({
      1: SubtitleSyncVerdict.inSync,
      2: SubtitleSyncVerdict.mistimed,
      3: SubtitleSyncVerdict.unrelated,
    });
    await check.scan([(client: plex, library: library)]);
    await check.listen();

    expect(check.corrected, 1);
    expect(check.findings.single.item.id, 'other');
    expect(check.findings.single.problem, SubtitleProblem.unrelated);
    expect(check.unheardCount, 1, reason: 'no answer yet, so it is asked again another time');
    expect(check.fine, 2);
  });

  test('turns on what is there, preferring the track inside the video, without downloading', () async {
    final (check, plex, _) = subject({
      'off': [_track(1, selected: false), _track(2, selected: false, external: false)],
    });
    await check.scan([(client: plex, library: library)]);
    await check.fixAll();

    expect(check.findings.single.fixed, isTrue);
    expect(plex.selected['off'], 2);
    expect(plex.downloads, isEmpty);
  });

  test('fetches for a video without any, skips a release for something else, and keeps one that fits', () async {
    final (check, plex, ears) = subject({'none': []});
    plex.results.addAll([_result('other', title: 'Another.Film.1999'), _result('a'), _result('b')]);
    // The first to arrive follows some other video.
    ears.verdicts[1000] = SubtitleSyncVerdict.unrelated;
    ears.verdicts[1001] = SubtitleSyncVerdict.inSync;
    await check.scan([(client: plex, library: library)]);
    await check.fixAll();

    expect(plex.downloads, ['a', 'b']);
    expect(plex.selected['none'], 1001);
    expect(check.findings.single.fixed, isTrue);
    expect(check.openCount, 0);
  });

  test('says so when nothing suitable turns up, and leaves the selection off', () async {
    final (check, plex, ears) = subject({'none': []});
    plex.results.addAll([_result('a'), _result('b'), _result('c')]);
    ears.verdicts[1000] = ears.verdicts[1001] = SubtitleSyncVerdict.unrelated;
    await check.scan([(client: plex, library: library)]);
    await check.fixAll();

    expect(plex.downloads, ['a', 'b'], reason: 'each leaves a file behind');
    expect(check.findings.single.fixed, isFalse);
    expect(plex.selected['none'], 0);
  });

  test('a provider that refuses ends the run and leaves the titles open', () async {
    final (check, plex, _) = subject({for (var i = 0; i < 5; i++) 'm$i': []});
    plex.searchError = StateError('limit reached');
    await check.scan([(client: plex, library: library)]);
    await expectLater(check.fixAll(), throwsStateError);

    expect(plex.searches, 3);
    expect(check.openCount, 5);
    expect(check.isBusy, isFalse);
  });

  test('stopping keeps what was found and is not reported as a finished check', () async {
    final (check, plex, _) = subject({
      for (var i = 0; i < 120; i++) 'm$i': [_track(i + 1, selected: false)],
    });
    plex.onPage = (start) {
      if (start > 0) check.stop();
    };
    await check.scan([(client: plex, library: library)]);
    expect(check.finishedScan, isFalse);
    expect(check.isBusy, isFalse);
    expect(check.findings, hasLength(50));
  });
}

MediaSubtitleTrack _track(
  int id, {
  bool selected = true,
  bool external = true,
  bool forced = false,
  String language = 'eng',
}) => MediaSubtitleTrack(
  id: id,
  codec: 'srt',
  languageCode: language,
  selected: selected,
  forced: forced,
  external: external,
  key: external ? '/library/streams/$id' : null,
);

PlexSubtitleSearchResult _result(String key, {String title = 'Film.2015.1080p'}) =>
    PlexSubtitleSearchResult(id: 0, key: key, title: '$title-$key', downloaded: false, forced: false);

class _Ears extends SubtitleAutoSync {
  final Map<int, SubtitleSyncVerdict> verdicts = {};

  @override
  Future<SubtitleSyncMeasurement?> measure({
    required MediaItem item,
    required String subtitleUri,
    required SpeechSource source,
    bool insist = false,
  }) async {
    final verdict = verdicts[int.parse(subtitleUri.split('/').last)];
    return verdict == null ? null : SubtitleSyncMeasurement(verdict);
  }

  @override
  Future<void> cancel() async {}
}

class _Plex implements PlexClient {
  _Plex(this.tracks);

  final Map<String, List<MediaSubtitleTrack>> tracks;
  final Map<String, int> selected = {};
  final List<PlexSubtitleSearchResult> results = [];
  final List<String> downloads = [];
  Object? searchError;
  int searches = 0;
  void Function(int start)? onPage;

  @override
  Map<String, String> get streamHeaders => const {};

  @override
  Future<({List<PlexSubtitleOverview> rows, int listed, int totalSize})> fetchSubtitleOverviewPage(
    String sectionId, {
    required MediaKind kind,
    required int start,
    int size = 50,
  }) async {
    onPage?.call(start);
    final ids = tracks.keys.skip(start).take(size).toList();
    return (rows: await fetchSubtitleOverview(ids), listed: ids.length, totalSize: tracks.length);
  }

  @override
  Future<List<PlexSubtitleOverview>> fetchSubtitleOverview(List<String> ids) async => [
    for (final id in ids)
      (
        item: testMediaItem(id: id, title: 'Film', year: 2015, serverId: 'server-a', durationMs: 6000000),
        info: MediaSourceInfo(
          videoUrl: 'http://server/$id.mkv',
          audioTracks: const [],
          subtitleTracks: List.of(tracks[id]!),
          chapters: const [],
          partId: tracks.keys.toList().indexOf(id),
        ),
        videoUrl: 'http://server/$id.mkv',
        bitrateKbps: 4000,
      ),
  ];

  @override
  String? buildExternalSubtitleUrl(MediaSubtitleTrack track) =>
      track.isExternal ? 'http://server/library/streams/${track.id}' : null;

  @override
  Future<bool> selectStreams(int partId, {int? audioStreamID, int? subtitleStreamID}) async {
    selected[tracks.keys.elementAt(partId)] = subtitleStreamID!;
    return true;
  }

  @override
  Future<List<PlexSubtitleSearchResult>> searchSubtitles(
    String ratingKey, {
    required String language,
    String? title,
    int hearingImpaired = 0,
    int forced = 0,
  }) async {
    searches++;
    if (searchError case final error?) throw error;
    return results;
  }

  @override
  Future<bool> downloadSubtitle(
    String ratingKey, {
    required String key,
    required String codec,
    required String language,
    required bool hearingImpaired,
    required bool forced,
    required String providerTitle,
  }) async {
    tracks[ratingKey] = [...tracks[ratingKey]!, _track(1000 + downloads.length, selected: false)];
    downloads.add(key);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
