import '../media/media_item.dart';
import '../media/media_source_info.dart';
import '../models/plex/plex_subtitle_search_result.dart';
import '../utils/language_codes.dart';
import '../utils/release_name_matcher.dart';

/// What the subtitles looked like before a step, so it can be taken back.
typedef SubtitleFixSnapshot = ({int streamId, int offsetMs, double speed, bool speedChosen, bool measured});

/// What one press of "Subtitles are wrong" did.
enum SubtitleFixStep {
  /// A timing change was in force, and has been taken off.
  clearedTiming,

  /// The lines have been moved to where the speech is.
  aligned,

  /// Another subtitle the video already has is on screen.
  switchedTrack,

  /// A subtitle was fetched from the provider and is on screen.
  downloaded,

  /// Everything worth trying without asking has been tried.
  exhausted,

  /// The step could not be carried out. The next press tries the one after.
  failed,

  /// The video changed, or another press is still working.
  ignored,
}

/// The player, as far as [SubtitleFixer] needs it.
abstract interface class SubtitleFixTarget {
  /// Null once the item being fixed is no longer the one playing.
  SubtitleFixSnapshot? get current;

  List<MediaSubtitleTrack> get tracks;

  Future<void> setTiming({required int offsetMs, required double speed, required bool speedChosen});

  /// Time the subtitle on screen against what is said. False when that
  /// changed nothing.
  Future<bool> align();

  Future<bool> switchTo(int streamId);

  /// Empty when the server has no subtitle provider.
  Future<List<PlexSubtitleSearchResult>> search(String languageCode);

  Future<bool> downloadAndSwitch(PlexSubtitleSearchResult result, String languageCode);
}

/// Works through the likely cures for bad subtitles, one press at a time.
///
/// The viewer knows the subtitles are wrong and should not have to know why.
/// Cheap and reversible comes first: a timing change left over from another
/// file, then timing the lines by the speech, then the other subtitles this video already has, and only then
/// something new from the provider, which adds a file to the library.
///
/// One instance per item, so a step that did not help is never offered twice.
class SubtitleFixer {
  SubtitleFixer({required this.item, required this.fallbackLanguageCode});

  final MediaItem item;

  /// Searched in when the subtitle on screen does not state its language.
  final String fallbackLanguageCode;

  /// Each download leaves a file on the server, so a viewer pressing on
  /// regardless stops here and is pointed at the manual tools instead.
  static const int maxDownloads = 3;

  final Set<int> _triedStreams = {};
  final Set<int> _alignedStreams = {};
  final Set<String> _triedReleases = {};
  final List<SubtitleFixSnapshot> _undo = [];
  int _downloads = 0;
  bool _busy = false;

  bool get canUndo => _undo.isNotEmpty && !_busy;

  Future<SubtitleFixStep> next(SubtitleFixTarget target) async {
    final before = target.current;
    if (_busy || before == null) return SubtitleFixStep.ignored;
    _busy = true;
    try {
      if (before.offsetMs != 0 || (before.speed - 1.0).abs() > 0.0005) {
        // Whether this timing was measured or set by hand, it was wrong.
        if (before.measured) _alignedStreams.add(before.streamId);
        await target.setTiming(offsetMs: 0, speed: 1.0, speedChosen: true);
        _undo.add(before);
        return SubtitleFixStep.clearedTiming;
      }

      if (_alignedStreams.add(before.streamId) && await target.align()) {
        if (target.current == null) return SubtitleFixStep.ignored;
        // Going back is a choice as well, or the measurement would return.
        _undo.add((
          streamId: before.streamId,
          offsetMs: before.offsetMs,
          speed: before.speed,
          speedChosen: true,
          measured: false,
        ));
        return SubtitleFixStep.aligned;
      }
      if (target.current == null) return SubtitleFixStep.ignored;

      _triedStreams.add(before.streamId);
      final showing = target.tracks.where((track) => track.id == before.streamId).firstOrNull;
      final title = _normalized(showing?.title);
      if (title != null) _triedReleases.add(title);

      final other = _nextTrack(target.tracks, showing);
      if (other != null) {
        _triedStreams.add(other.id);
        return await _finish(target, before, await target.switchTo(other.id), SubtitleFixStep.switchedTrack);
      }

      if (_downloads < maxDownloads) {
        final language = LanguageCodes.getIso6391Code(showing?.languageCode ?? '') ?? fallbackLanguageCode;
        final result = _nextResult(await target.search(language));
        if (target.current == null) return SubtitleFixStep.ignored;
        if (result != null) {
          _downloads++;
          _triedReleases.add(_normalized(result.title) ?? result.key);
          return await _finish(
            target,
            before,
            await target.downloadAndSwitch(result, language),
            SubtitleFixStep.downloaded,
          );
        }
      }
      return SubtitleFixStep.exhausted;
    } finally {
      _busy = false;
    }
  }

  /// Put back what was on screen before the last step. False when it could
  /// not be, in which case it stays on offer.
  Future<bool> undo(SubtitleFixTarget target) async {
    final now = target.current;
    if (!canUndo || now == null) return false;
    _busy = true;
    try {
      final previous = _undo.last;
      if (previous.streamId != now.streamId && !await target.switchTo(previous.streamId)) return false;
      await target.setTiming(offsetMs: previous.offsetMs, speed: previous.speed, speedChosen: previous.speedChosen);
      _undo.removeLast();
      return true;
    } finally {
      _busy = false;
    }
  }

  Future<SubtitleFixStep> _finish(
    SubtitleFixTarget target,
    SubtitleFixSnapshot before,
    bool applied,
    SubtitleFixStep step,
  ) async {
    if (target.current == null) return SubtitleFixStep.ignored;
    if (!applied) return SubtitleFixStep.failed;
    _undo.add(before);
    // "Normal" was forced on the file that was just left. The new one is free
    // to be measured.
    if (before.speedChosen) await target.setTiming(offsetMs: 0, speed: 1.0, speedChosen: false);
    return step;
  }

  /// Tracks inside the video first: they were muxed with this very picture,
  /// where a file beside it may have been made for any release.
  MediaSubtitleTrack? _nextTrack(List<MediaSubtitleTrack> tracks, MediaSubtitleTrack? showing) {
    final language = _language(showing) ?? fallbackLanguageCode;
    final untried = tracks.where(
      (track) =>
          !_triedStreams.contains(track.id) &&
          // Forced tracks only caption foreign lines and signs.
          !track.forced &&
          _language(track) == language,
    );
    return untried.where((track) => !track.isExternal).firstOrNull ?? untried.firstOrNull;
  }

  static String? _language(MediaSubtitleTrack? track) => LanguageCodes.getIso6391Code(track?.languageCode ?? '');

  PlexSubtitleSearchResult? _nextResult(List<PlexSubtitleSearchResult> results) => results
      .where(
        (result) =>
            // Already in the library, so already tried above.
            !result.downloaded &&
            !result.forced &&
            !_triedReleases.contains(_normalized(result.title) ?? result.key) &&
            releaseNamesItem(result.title, item),
      )
      .firstOrNull;

  static String? _normalized(String? title) {
    final trimmed = title?.trim().toLowerCase();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
