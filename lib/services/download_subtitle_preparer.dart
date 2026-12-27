import 'dart:ui' show PlatformDispatcher;

import '../media/media_item.dart';
import '../media/media_source_info.dart';
import '../utils/app_logger.dart';
import '../utils/language_codes.dart';
import 'exact_subtitle_fetcher.dart';
import 'plex_client.dart';
import 'settings_service.dart';
import 'track_manager.dart';
import 'viewer_subtitle_choices.dart';

/// Readies an item's server-side subtitles before its sidecars are downloaded,
/// so the copy on the device carries the subtitle that fits the file.
///
/// Offline playback has no server to ask. Whatever is selected when the
/// sidecars are written is what the copy will show, so the choice has to be
/// settled here rather than on the first play.
class DownloadSubtitlePreparer {
  DownloadSubtitlePreparer._();

  /// Whether the server's current choice should be taken as it stands.
  ///
  /// A subtitle fetched from a provider was put there by the viewer or by an
  /// earlier hash match: it is the one that last matched. An embedded track
  /// was cut with the file. Only a sidecar that merely sits beside the video
  /// is doubtful, along with having nothing selected at all.
  static bool isSettledChoice(MediaSubtitleTrack? selected) =>
      selected != null && (selected.fromProvider || !selected.isExternal);

  /// Refresh the cached stream list of [metadata], and with [searchForMatch]
  /// fetch the subtitle cut for this exact file when none is settled yet.
  ///
  /// The refresh is wanted even when nothing is fetched: offline playback
  /// labels and selects sidecars from the cached row, and a row older than the
  /// viewer's last choice would select the wrong one.
  ///
  /// Returns false when a requested subtitle has not arrived yet, so the
  /// caller keeps the work pending.
  static Future<bool> prepare({
    required MediaItem metadata,
    required PlexClient client,
    required int mediaIndex,
    String? mediaSourceId,
    bool searchForMatch = true,
    Duration pollInterval = const Duration(seconds: 2),
    int pollAttempts = 8,
  }) async {
    Future<MediaSourceInfo?> refresh() async {
      final data = await client.getVideoPlaybackData(
        metadata.id,
        mediaIndex: mediaIndex,
        selectedMediaSourceId: mediaSourceId,
        forceRefresh: true,
      );
      return data.mediaInfo;
    }

    final info = await refresh();
    if (info == null || !searchForMatch) return true;

    final selected = info.subtitleTracks.where((track) => track.selected).firstOrNull;
    if (isSettledChoice(selected) || (selected != null && ViewerSubtitleChoices.has(metadata))) return true;

    final settings = await SettingsService.getInstance();
    final outcome = await ExactSubtitleFetcher.fetchExactMatch(
      metadata: metadata,
      client: client,
      subtitleTracks: info.subtitleTracks,
      languageCode: _searchLanguage(selected, settings),
      settingsOverride: settings,
      oncePerSession: false,
    );

    int? matchId;
    switch (outcome.match) {
      case ExactSubtitleMatch.none:
        return true;
      case ExactSubtitleMatch.present:
        matchId = outcome.presentStreamId;
        if (matchId == null) return true;
      case ExactSubtitleMatch.requested:
        final existingIds = info.subtitleTracks.map((track) => track.id).toSet();
        for (var attempt = 0; attempt < pollAttempts && matchId == null; attempt++) {
          await Future<void>.delayed(pollInterval);
          final tracks = (await refresh())?.subtitleTracks ?? const <MediaSubtitleTrack>[];
          matchId = ExactSubtitleFetcher.newExternalTrack(tracks, existingIds)?.id;
        }
        if (matchId == null) {
          appLogger.i('The exact-match subtitle for ${metadata.displayTitle} did not arrive in time to download');
          return false;
        }
    }

    // Subtitles that are off stay off; the match is still downloaded and is
    // there to pick.
    final partId = info.partId;
    if (partId == null ||
        !ExactSubtitleFetcher.shouldSwitchTo(selectedSourceStreamId: selected?.id, exactStreamId: matchId) ||
        !await TrackManager.shouldPersistTrackSelections()) {
      return true;
    }
    if (!await client.selectStreams(partId, subtitleStreamID: matchId)) return false;
    await refresh();
    return true;
  }

  /// The language being read now, else the one subtitle searches use.
  static String _searchLanguage(MediaSubtitleTrack? selected, SettingsService settings) =>
      LanguageCodes.getIso6391Code(selected?.languageCode ?? '') ??
      LanguageCodes.getIso6391Code(settings.read(SettingsService.subtitleSearchLanguage) ?? '') ??
      LanguageCodes.getIso6391Code(PlatformDispatcher.instance.locale.languageCode) ??
      'en';
}
