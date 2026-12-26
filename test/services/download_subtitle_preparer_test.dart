import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_source_info.dart';
import 'package:bask/models/plex/plex_subtitle_search_result.dart';
import 'package:bask/models/plex/plex_video_playback_data.dart';
import 'package:bask/services/download_subtitle_preparer.dart';
import 'package:bask/services/exact_subtitle_fetcher.dart';
import 'package:bask/services/plex_client.dart';
import 'package:bask/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

const _release = 'Film.2001.1080p.BluRay-GRP';

MediaSubtitleTrack _track(int id, {String? key, String? title, bool selected = false, bool fromProvider = false}) =>
    MediaSubtitleTrack(
      id: id,
      key: key,
      title: title,
      languageCode: 'eng',
      selected: selected,
      forced: false,
      fromProvider: fromProvider,
    );

class _FakePlexClient implements PlexClient {
  _FakePlexClient({required this.tracks, this.arrives = true, this.alreadyDownloaded = false});

  List<MediaSubtitleTrack> tracks;
  final bool arrives;
  final bool alreadyDownloaded;
  int refreshes = 0;
  int searches = 0;
  int downloads = 0;
  final List<int?> selections = [];

  @override
  Future<PlexVideoPlaybackData> getVideoPlaybackData(
    String ratingKey, {
    int mediaIndex = 0,
    String? selectedMediaSourceId,
    String? preferredVersionSignature,
    Duration? position,
    bool forceRefresh = false,
  }) async {
    expect(forceRefresh, isTrue, reason: 'a cached row can predate the choice being looked for');
    refreshes++;
    return PlexVideoPlaybackData(
      videoUrl: 'https://example.test/video',
      mediaInfo: MediaSourceInfo(
        videoUrl: 'https://example.test/video',
        audioTracks: const [],
        subtitleTracks: tracks,
        chapters: const [],
        partId: 5,
      ),
      availableVersions: const [],
    );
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
    return [
      PlexSubtitleSearchResult(
        id: 0,
        key: 'hash',
        perfectMatch: true,
        title: _release,
        downloaded: alreadyDownloaded,
        codec: 'srt',
        languageCode: 'eng',
        providerTitle: 'OpenSubtitles',
      ),
    ];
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
    downloads++;
    if (arrives) tracks = [...tracks, _track(9, key: '/library/streams/9', title: _release, fromProvider: true)];
    return true;
  }

  @override
  Future<bool> selectStreams(int partId, {int? audioStreamID, int? subtitleStreamID}) async {
    expect(partId, 5);
    selections.add(subtitleStreamID);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final MediaItem movie = testMediaItem(
    id: 'movie-1',
    title: 'Film',
    year: 2001,
    libraryId: 'lib-1',
    serverId: 'server-a',
  );

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
    ExactSubtitleFetcher.resetForTesting();
  });

  Future<bool> prepare(_FakePlexClient client, {bool searchForMatch = true}) => DownloadSubtitlePreparer.prepare(
    metadata: movie,
    client: client,
    mediaIndex: 0,
    searchForMatch: searchForMatch,
    pollInterval: Duration.zero,
    pollAttempts: 2,
  );

  test('replaces a selected sidecar with the match, then refreshes the cached selection', () async {
    final client = _FakePlexClient(tracks: [_track(1, key: '/library/streams/1', selected: true)]);

    expect(await prepare(client), isTrue);

    expect(client.downloads, 1);
    expect(client.selections, [9]);
    expect(client.refreshes, 3, reason: 'before, on arrival, and after selecting');
  });

  test('keeps a fetched subtitle the viewer already settled on', () async {
    final client = _FakePlexClient(tracks: [_track(4, key: '/library/streams/4', selected: true, fromProvider: true)]);

    expect(await prepare(client), isTrue);

    expect(client.searches, 0);
    expect(client.selections, isEmpty);
    expect(client.refreshes, 1);
  });

  test('keeps an embedded track, which was cut with the file', () async {
    final client = _FakePlexClient(tracks: [_track(2, selected: true)]);

    expect(await prepare(client), isTrue);
    expect(client.searches, 0);
  });

  test('fetches the match but leaves subtitles off when they are off', () async {
    final client = _FakePlexClient(tracks: [_track(1, key: '/library/streams/1')]);

    expect(await prepare(client), isTrue);

    expect(client.downloads, 1);
    expect(client.selections, isEmpty);
  });

  test('selects a match the library already holds without fetching it again', () async {
    final client = _FakePlexClient(
      alreadyDownloaded: true,
      tracks: [
        _track(1, key: '/library/streams/1', selected: true),
        _track(9, key: '/library/streams/9', title: _release, fromProvider: true),
      ],
    );

    expect(await prepare(client), isTrue);

    expect(client.downloads, 0);
    expect(client.selections, [9]);
  });

  test('a match that has not arrived keeps the work pending, and a retry searches again', () async {
    final client = _FakePlexClient(arrives: false, tracks: [_track(1, key: '/library/streams/1', selected: true)]);

    expect(await prepare(client), isFalse);
    expect(await prepare(client), isFalse);
    expect(client.searches, 2);
    expect(client.selections, isEmpty);
  });

  test('only refreshes when no search is wanted', () async {
    final client = _FakePlexClient(tracks: [_track(1, key: '/library/streams/1', selected: true)]);

    expect(await prepare(client, searchForMatch: false), isTrue);
    expect(client.refreshes, 1);
    expect(client.searches, 0);
  });
}
