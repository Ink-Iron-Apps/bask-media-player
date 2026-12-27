import '../media/media_item.dart';
import '../media/media_source_info.dart';
import '../models/plex/plex_subtitle_search_result.dart';
import '../utils/app_logger.dart';
import '../utils/release_name_matcher.dart';
import 'plex_client.dart';
import 'settings_service.dart';

/// What the search found for an item, and what the caller should do with it.
enum ExactSubtitleMatch {
  /// No hash match on offer, or the search did not run. Nothing to apply.
  none,

  /// A download was requested. The server fetches asynchronously, so the new
  /// stream appears on a later metadata read, not in this reply.
  requested,

  /// The library already holds the hash match.
  present,
}

/// Fetches a subtitle timed to this exact file.
///
/// Only a hash match qualifies. OpenSubtitles' moviehash says the subtitle was
/// authored against a file with this file's hash, so it cannot drift; a merely
/// high-scoring subtitle for another release can be minutes out by the end of
/// a film, which is worse than showing nothing. When there is no hash match
/// this does nothing and leaves the choice to the user, who can still search
/// by hand and judge the results.
///
/// The hash is only as good as the upload it was filed with: OpenSubtitles
/// carries subtitles for one film registered against the hash of another. So
/// the release name has to name this title as well.
///
/// A file that already carries a subtitle is still worth searching. The common
/// library has a sidecar beside nearly every video, and a sidecar authored for
/// another release is exactly the case the viewer ends up correcting by hand:
/// it was there, so nothing offered to replace it. A hash match is objective
/// evidence that a better file exists, and it is the only evidence strong
/// enough to act on without asking.
class ExactSubtitleFetcher {
  ExactSubtitleFetcher._();

  /// Keys already attempted this session, so a title is searched once rather
  /// than on every replay.
  static final Set<String> _attempted = <String>{};

  static void resetForTesting() => _attempted.clear();

  /// Look for a subtitle cut for this exact file, and fetch it if it is not
  /// already in the library.
  ///
  /// [subtitleTracks] are the item's current source subtitles, used to find
  /// the local stream when the provider reports the hash match as already
  /// downloaded. Selecting it is the caller's job: this has no player.
  ///
  /// [oncePerSession] keeps replays from searching again. A download is asked
  /// for once and must not be refused because the title was played earlier.
  static Future<({ExactSubtitleMatch match, int? presentStreamId})> fetchExactMatch({
    required MediaItem metadata,
    required PlexClient client,
    required List<MediaSubtitleTrack> subtitleTracks,
    required String languageCode,
    SettingsService? settingsOverride,
    bool oncePerSession = true,
  }) async {
    const nothing = (match: ExactSubtitleMatch.none, presentStreamId: null);

    final settings = settingsOverride ?? SettingsService.instanceOrNull;
    if (settings == null || !settings.read(SettingsService.autoFetchExactSubtitles)) return nothing;

    final key = metadata.globalKey;
    if (!_attempted.add(key) && oncePerSession) return nothing;

    try {
      final results = await client.searchSubtitles(metadata.id, language: languageCode);
      final exact = exactMatchIn(results, metadata);
      if (exact == null) {
        appLogger.d('No exact-match subtitle for ${metadata.displayTitle}');
        return nothing;
      }

      // The provider says the library already has this one. Downloading it
      // again would leave two copies of the same subtitle on the item, so the
      // most that is wanted here is to point playback at the copy that exists.
      if (exact.downloaded) {
        final present = localTrackFor(exact, subtitleTracks);
        appLogger.i(
          present == null
              ? 'Exact-match subtitle for ${metadata.displayTitle} is already downloaded, but no local stream matches it'
              : 'Exact-match subtitle for ${metadata.displayTitle} is already in the library',
        );
        return (match: ExactSubtitleMatch.present, presentStreamId: present?.id);
      }

      final requested = await client.downloadSubtitle(
        metadata.id,
        key: exact.key,
        codec: exact.codec ?? 'srt',
        language: exact.languageCode ?? languageCode,
        hearingImpaired: exact.hearingImpaired,
        forced: exact.forced,
        providerTitle: exact.providerTitle ?? '',
      );
      if (!requested) return nothing;
      appLogger.i('Requested an exact-match subtitle for ${metadata.displayTitle}');
      return (match: ExactSubtitleMatch.requested, presentStreamId: null);
    } catch (e, stackTrace) {
      // Best-effort by design: the subtitle the viewer already has is the
      // state we were in, so a failure here costs nothing and must not touch
      // playback.
      appLogger.d('Exact-match subtitle fetch failed', error: e, stackTrace: stackTrace);
      return nothing;
    }
  }

  /// The first hash match in [results] whose release name is for [metadata].
  static PlexSubtitleSearchResult? exactMatchIn(List<PlexSubtitleSearchResult> results, MediaItem metadata) =>
      results.where((result) => result.perfectMatch && releaseNamesItem(result.title, metadata)).firstOrNull;

  /// Whether playback should be moved onto the hash match [exactStreamId].
  ///
  /// [selectedSourceStreamId] is the source subtitle on screen now, or null
  /// when subtitles are off. Off stays off: subtitles are off on purpose, and
  /// a hash match is not a reason to turn them on behind the viewer — the
  /// fetched file is in the library and is there to pick. Already showing it
  /// stays too, since a source switch restarts the stream and the viewer would
  /// pay a visible hiccup for no change.
  static bool shouldSwitchTo({required int? selectedSourceStreamId, required int exactStreamId}) =>
      selectedSourceStreamId != null && selectedSourceStreamId != exactStreamId;

  /// The first external track in [tracks] that is not in [existingSourceIds].
  ///
  /// A fetched subtitle is identified by being new: the request names a
  /// provider result whose id is minted per search and never appears in the
  /// library, so the only way to recognise what arrived is to compare against
  /// the streams that were there before asking.
  static MediaSubtitleTrack? newExternalTrack(List<MediaSubtitleTrack> tracks, Set<int> existingSourceIds) {
    for (final track in tracks) {
      if (track.isExternal && !existingSourceIds.contains(track.id)) return track;
    }
    return null;
  }

  /// The local stream holding [result], or null when none of [tracks] is it.
  ///
  /// Plex names a fetched subtitle's stream after the release it came from,
  /// which is the same string the search result carries, and that is the only
  /// link between the two: the search result's own id is minted per search and
  /// does not survive into the library.
  static MediaSubtitleTrack? localTrackFor(PlexSubtitleSearchResult result, List<MediaSubtitleTrack> tracks) {
    final wanted = result.title?.trim().toLowerCase();
    if (wanted == null || wanted.isEmpty) return null;
    for (final track in tracks) {
      if (!track.isExternal) continue;
      if (track.title?.trim().toLowerCase() == wanted) return track;
    }
    return null;
  }
}

/// Hash matches first, then by the provider's score.
///
/// `perfectMatch` is OpenSubtitles reporting that the subtitle was timed
/// against a file with this file's hash, so it cannot drift — which a
/// high-scoring subtitle for another release certainly can, by 4% if the two
/// releases differ in frame rate. The provider does not return them in that
/// order, so an exact match could sit below worse results with only a star to
/// distinguish it.
List<PlexSubtitleSearchResult> rankSubtitleResults(List<PlexSubtitleSearchResult> results) {
  final ranked = List<PlexSubtitleSearchResult>.of(results);
  ranked.sort((a, b) {
    if (a.perfectMatch != b.perfectMatch) return a.perfectMatch ? -1 : 1;
    return (b.score ?? 0).compareTo(a.score ?? 0);
  });
  return ranked;
}
