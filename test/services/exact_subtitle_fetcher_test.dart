import 'package:flutter_test/flutter_test.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_source_info.dart';
import 'package:bask/services/exact_subtitle_fetcher.dart';
import 'package:bask/services/plex_client.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/models/plex/plex_subtitle_search_result.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

class _StubPlexClient implements PlexClient {
  _StubPlexClient(this.results);

  final List<PlexSubtitleSearchResult> results;

  int searches = 0;
  final List<({String key, String codec, String language, String providerTitle})> downloads = [];

  @override
  Future<List<PlexSubtitleSearchResult>> searchSubtitles(
    String ratingKey, {
    required String language,
    String? title,
    int hearingImpaired = 0,
    int forced = 0,
  }) async {
    searches++;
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
    downloads.add((key: key, codec: codec, language: language, providerTitle: providerTitle));
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SettingsService settings;

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    settings = await SettingsService.getInstance();
    ExactSubtitleFetcher.resetForTesting();
  });

  PlexSubtitleSearchResult result(
    String key, {
    bool perfect = false,
    double? score,
    String? title,
    bool downloaded = false,
  }) => PlexSubtitleSearchResult(
    id: 0,
    key: key,
    perfectMatch: perfect,
    score: score,
    title: title,
    downloaded: downloaded,
    codec: 'srt',
    languageCode: 'eng',
    providerTitle: 'OpenSubtitles',
  );

  MediaSubtitleTrack track(int id, {bool external = false, String? title}) =>
      MediaSubtitleTrack(id: id, external: external, title: title, selected: false, forced: false);

  final MediaItem movie = testMediaItem(
    id: 'movie-1',
    title: 'Film',
    year: 2001,
    libraryId: 'lib-1',
    serverId: 'server-a',
  );

  group('exactMatchIn', () {
    test('takes only a hash match, whatever the scores say', () {
      // Anchor: a high-scoring subtitle for another release can be minutes out
      // by the end of a film. Only the moviehash match is timed to this file,
      // so "best available" is the wrong rule here — it is hash or nothing.
      expect(
        ExactSubtitleFetcher.exactMatchIn([
          result('a', score: 99, title: 'Film.2001'),
          result('b', perfect: true, title: 'Film.2001'),
        ], movie)?.key,
        'b',
      );
      expect(ExactSubtitleFetcher.exactMatchIn([result('a', score: 99), result('c', score: 80)], movie), isNull);
      expect(ExactSubtitleFetcher.exactMatchIn(const [], movie), isNull);
    });

    test('passes over a hash match filed under the wrong film', () {
      // Seen live: the hash of The Day After Tomorrow is registered on
      // OpenSubtitles against a subtitle for The Mountain Between Us.
      final wrong = result('wrong', perfect: true, title: 'The.Mountain.Between.Us.2017.720p.BluRay.x264-DRONES');
      final right = result('right', perfect: true, title: 'Film.2001.720p.BluRay');

      expect(ExactSubtitleFetcher.exactMatchIn([wrong], movie), isNull);
      expect(ExactSubtitleFetcher.exactMatchIn([wrong, right], movie)?.key, 'right');
    });
  });

  group('newExternalTrack', () {
    test('ignores embedded and existing source rows', () {
      final embedded = track(1);
      final existing = track(2, external: true);
      final downloaded = track(3, external: true);

      expect(ExactSubtitleFetcher.newExternalTrack([embedded, existing, downloaded], {1, 2}), downloaded);
    });
  });

  group('shouldSwitchTo', () {
    test('subtitles that are off stay off', () {
      // Off is a choice the viewer made. A hash match is a better subtitle,
      // not a reason to start showing subtitles nobody asked for.
      expect(ExactSubtitleFetcher.shouldSwitchTo(selectedSourceStreamId: null, exactStreamId: 7), isFalse);
    });

    test('the track already on screen is left alone', () {
      // A source switch restarts the stream; paying that for no change would
      // be a visible hiccup every time a matched file is replayed.
      expect(ExactSubtitleFetcher.shouldSwitchTo(selectedSourceStreamId: 7, exactStreamId: 7), isFalse);
    });

    test('a different subtitle is replaced', () {
      expect(ExactSubtitleFetcher.shouldSwitchTo(selectedSourceStreamId: 4, exactStreamId: 7), isTrue);
    });
  });

  group('localTrackFor', () {
    test('finds the external stream Plex named after the release', () {
      final match = result('k', perfect: true, title: 'Film.2001.1080p.BluRay-GRP');
      final tracks = [
        track(1, title: 'Film.2001.1080p.BluRay-GRP'), // embedded: not a fetched sidecar
        track(2, external: true, title: 'Something.Else'),
        track(3, external: true, title: ' film.2001.1080p.bluray-grp '),
      ];

      expect(ExactSubtitleFetcher.localTrackFor(match, tracks)?.id, 3);
    });

    test('a result with no title matches nothing, rather than the first sidecar', () {
      expect(ExactSubtitleFetcher.localTrackFor(result('k', perfect: true), [track(2, external: true)]), isNull);
    });
  });

  group('fetchExactMatch', () {
    test('fetches a hash match for a video that already has a subtitle', () async {
      // The reason this exists: nearly every file in a real library ships a
      // sidecar, and a sidecar cut for another release is precisely what the
      // viewer corrects by hand. Having *a* subtitle is no reason to keep a
      // mistimed one when the provider states it has the matching file.
      final client = _StubPlexClient([
        result('score-only', score: 4000),
        result('hash', perfect: true, title: 'Film.2001.1080p.BluRay-GRP'),
      ]);

      final outcome = await ExactSubtitleFetcher.fetchExactMatch(
        metadata: movie,
        client: client,
        subtitleTracks: [track(9, external: true, title: 'Film.2001.720p.WEB-OTHER')],
        languageCode: 'en',
      );

      expect(outcome.match, ExactSubtitleMatch.requested);
      expect(outcome.presentStreamId, isNull);
      expect(client.downloads.single.key, 'hash');
      expect(client.downloads.single.codec, 'srt');
      expect(client.downloads.single.language, 'eng');
    });

    test('reports the local stream instead of downloading a hash match twice', () async {
      // Plex marks a result it already holds. Asking again would leave two
      // copies of the same subtitle on the item; the most that is wanted is to
      // point playback at the copy that is there.
      final client = _StubPlexClient([
        result('hash', perfect: true, title: 'Film.2001.1080p.BluRay-GRP', downloaded: true),
      ]);

      final outcome = await ExactSubtitleFetcher.fetchExactMatch(
        metadata: movie,
        client: client,
        subtitleTracks: [
          track(9, external: true, title: 'Film.2001.720p.WEB-OTHER'),
          track(11, external: true, title: 'Film.2001.1080p.BluRay-GRP'),
        ],
        languageCode: 'en',
      );

      expect(outcome.match, ExactSubtitleMatch.present);
      expect(outcome.presentStreamId, 11);
      expect(client.downloads, isEmpty);
    });

    test('leaves a video alone when no result is a hash match', () async {
      final client = _StubPlexClient([result('a', score: 9000), result('b', score: 8000)]);

      final outcome = await ExactSubtitleFetcher.fetchExactMatch(
        metadata: movie,
        client: client,
        subtitleTracks: const [],
        languageCode: 'en',
      );

      expect(outcome.match, ExactSubtitleMatch.none);
      expect(client.downloads, isEmpty);
    });

    test('searches one title once a session, however often it is replayed', () async {
      final client = _StubPlexClient([result('hash', perfect: true, title: 'Film.2001')]);

      for (var i = 0; i < 3; i++) {
        await ExactSubtitleFetcher.fetchExactMatch(
          metadata: movie,
          client: client,
          subtitleTracks: const [],
          languageCode: 'en',
        );
      }

      expect(client.searches, 1);
      expect(client.downloads, hasLength(1));
    });

    test('does nothing at all when the setting is off', () async {
      await settings.write(SettingsService.autoFetchExactSubtitles, false);
      final client = _StubPlexClient([result('hash', perfect: true, title: 'Film.2001')]);

      final outcome = await ExactSubtitleFetcher.fetchExactMatch(
        metadata: movie,
        client: client,
        subtitleTracks: const [],
        languageCode: 'en',
      );

      expect(outcome.match, ExactSubtitleMatch.none);
      expect(client.searches, 0);
    });

    test('is on by default, so the fix needs no setting found first', () {
      expect(settings.read(SettingsService.autoFetchExactSubtitles), isTrue);
    });
  });
}
