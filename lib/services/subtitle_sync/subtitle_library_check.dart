import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../media/media_library.dart';
import '../../media/media_source_info.dart';
import '../../utils/app_logger.dart';
import '../../utils/language_codes.dart';
import '../../utils/release_name_matcher.dart';
import '../exact_subtitle_fetcher.dart';
import '../plex_client.dart';
import 'subtitle_auto_sync.dart';
import 'subtitle_speech_aligner.dart';

enum SubtitleProblem {
  /// The video has subtitles to show, and none is selected.
  off,

  /// It has none in the viewer's language.
  missing,

  /// The one selected does not follow what is said.
  unrelated,
}

enum SubtitleCheckPhase { idle, scanning, listening, fixing }

/// One film or episode that needs something.
class SubtitleFinding {
  SubtitleFinding(this.client, this.overview, this.problem);

  final PlexClient client;
  final PlexSubtitleOverview overview;
  final SubtitleProblem problem;

  /// Null until a fix has been tried.
  bool? fixed;

  MediaItem get item => overview.item;
}

/// Goes through whole libraries for subtitles that would let a viewer down.
///
/// What is selected and what exists is known from the server at once. Whether
/// a file is in time takes listening, some seconds per video, so that is a
/// separate step which can be stopped and picked up again: every answer is
/// remembered, and playback uses the same ones.
class SubtitleLibraryCheck extends ChangeNotifier {
  SubtitleLibraryCheck({
    required this.languageCode,
    required this.mayListen,
    SubtitleAutoSync? autoSync,
    this.pollInterval = const Duration(seconds: 2),
    this.waitInterval = const Duration(seconds: 5),
  }) : _autoSync = autoSync ?? SubtitleAutoSync.instance;

  /// ISO 639-1.
  final String languageCode;

  /// False while something is playing. Listening borrows the music player's
  /// core and reads from the same server.
  final bool Function() mayListen;
  final SubtitleAutoSync _autoSync;
  final Duration pollInterval;
  final Duration waitInterval;

  static const int _pageSize = 50;
  static const int _pollAttempts = 8;

  /// Each leaves a file on the server.
  static const int _maxDownloads = 2;

  /// One title can fail on its own. This many in a row is the server or the
  /// subtitle provider refusing, and the rest would fare no better.
  static const int _maxFailuresInARow = 3;

  SubtitleCheckPhase phase = SubtitleCheckPhase.idle;
  int done = 0;
  int total = 0;
  MediaItem? current;
  int fine = 0;
  int corrected = 0;
  bool finishedScan = false;

  final List<SubtitleFinding> findings = [];
  final List<({PlexClient client, PlexSubtitleOverview overview})> _unheard = [];

  bool _stopped = false;
  bool _disposed = false;

  int get unheardCount => _unheard.length;
  int get openCount => findings.where((finding) => finding.fixed == null).length;
  bool get isBusy => phase != SubtitleCheckPhase.idle;

  Future<void> scan(List<({PlexClient client, MediaLibrary library})> libraries) => _run(() async {
    findings.clear();
    _unheard.clear();
    fine = corrected = 0;
    finishedScan = false;
    _enter(SubtitleCheckPhase.scanning, 0);
    for (final (:client, :library) in libraries) {
      final before = total;
      var start = 0;
      while (!_stopped) {
        final page = await client.fetchSubtitleOverviewPage(
          library.id,
          kind: library.kind == MediaKind.movie ? MediaKind.movie : MediaKind.episode,
          start: start,
          size: _pageSize,
        );
        if (_stopped) return;
        for (final row in page.rows) {
          _sort(client, row);
        }
        start += page.listed;
        done += page.listed;
        total = before + page.totalSize;
        _notify();
        if (page.listed == 0 || start >= page.totalSize) break;
      }
    }
    finishedScan = !_stopped;
  });

  /// Measure the timing of every subtitle file that has not been yet.
  Future<void> listen() => _run(() async {
    _enter(SubtitleCheckPhase.listening, _unheard.length);
    for (final entry in List.of(_unheard)) {
      while (!_stopped && !mayListen()) {
        await Future<void>.delayed(waitInterval);
      }
      if (_stopped) return;
      current = entry.overview.item;
      _notify();
      final track = _selected(entry.overview.info);
      final measured = track == null ? null : await _measure(entry.client, entry.overview, track);
      if (_stopped) return;
      done++;
      // Without an answer it stays on the list for another time.
      if (measured != null) {
        _unheard.remove(entry);
        _file(entry.client, entry.overview, measured);
      }
      _notify();
    }
  });

  Future<void> fixAll() => _fix(findings.where((finding) => finding.fixed == null).toList());

  Future<void> fix(SubtitleFinding finding) => _fix([finding]);

  void stop() {
    if (!isBusy) return;
    _stopped = true;
    if (phase != SubtitleCheckPhase.scanning) unawaited(_autoSync.cancel());
  }

  @override
  void dispose() {
    stop();
    _disposed = true;
    super.dispose();
  }

  Future<void> _run(Future<void> Function() work) async {
    if (isBusy) return;
    _stopped = false;
    try {
      await work();
    } finally {
      phase = SubtitleCheckPhase.idle;
      current = null;
      _notify();
    }
  }

  void _enter(SubtitleCheckPhase next, int count) {
    phase = next;
    done = 0;
    total = count;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _sort(PlexClient client, PlexSubtitleOverview overview) {
    final selected = _selected(overview.info);
    if (selected == null) {
      findings.add(
        SubtitleFinding(
          client,
          overview,
          _candidates(overview).isEmpty ? SubtitleProblem.missing : SubtitleProblem.off,
        ),
      );
      return;
    }
    final uri = client.buildExternalSubtitleUrl(selected);
    // A track inside the video was timed with it, and a video in several files
    // cannot be sampled as one.
    if (uri == null || overview.info.partTimeline != null || !_isText(selected)) {
      fine++;
      return;
    }
    final saved = SubtitleAutoSync.saved(overview.item, uri);
    if (saved == null) {
      fine++;
      if (_canListen(client, overview)) _unheard.add((client: client, overview: overview));
    } else {
      _file(client, overview, saved, counted: false);
    }
  }

  /// [counted] when the video was provisionally among the fine ones.
  void _file(
    PlexClient client,
    PlexSubtitleOverview overview,
    SubtitleSyncMeasurement measured, {
    bool counted = true,
  }) {
    if (counted) fine--;
    switch (measured.verdict) {
      case SubtitleSyncVerdict.inSync || SubtitleSyncVerdict.unsure:
        fine++;
      case SubtitleSyncVerdict.mistimed:
        corrected++;
      case SubtitleSyncVerdict.unrelated:
        findings.add(SubtitleFinding(client, overview, SubtitleProblem.unrelated));
    }
  }

  Future<void> _fix(List<SubtitleFinding> chosen) => _run(() async {
    _enter(SubtitleCheckPhase.fixing, chosen.length);
    var failures = 0;
    for (final finding in chosen) {
      if (_stopped) return;
      current = finding.item;
      _notify();
      bool? fixed;
      try {
        fixed = await _fixOne(finding);
        failures = 0;
      } catch (e, stackTrace) {
        appLogger.w('Could not fix the subtitles of ${finding.item.displayTitle}', error: e, stackTrace: stackTrace);
        // Not an answer either way, so it stays open for another try.
        if (++failures == _maxFailuresInARow || chosen.length == 1) rethrow;
      }
      // Stopped halfway is not an answer.
      if (_stopped && fixed != true) return;
      finding.fixed = fixed;
      done++;
      _notify();
    }
  });

  /// Turn on what the video already has, and only then fetch something.
  Future<bool> _fixOne(SubtitleFinding finding) async {
    final client = finding.client;
    // As it is now: the check may be hours old, and streams are renumbered
    // when a file is replaced.
    var overview = (await client.fetchSubtitleOverview([finding.item.id])).firstOrNull;
    if (overview == null) return false;

    final before = _selected(overview.info);
    for (final track in _candidates(overview)) {
      if (_stopped) return false;
      if (track.id == before?.id) {
        // Somebody turned it on since.
        if (finding.problem != SubtitleProblem.unrelated) return true;
        continue;
      }
      if (await _fits(client, overview, track)) return _select(client, overview, track);
    }

    final results = [
      for (final result in rankSubtitleResults(await client.searchSubtitles(finding.item.id, language: languageCode)))
        if (!result.downloaded && !result.forced && releaseNamesItem(result.title, finding.item)) result,
    ];
    for (final result in results.take(_maxDownloads)) {
      if (_stopped) return false;
      final known = overview!.info.subtitleTracks.map((track) => track.id).toSet();
      final requested = await client.downloadSubtitle(
        finding.item.id,
        key: result.key,
        codec: result.codec ?? 'srt',
        language: result.languageCode ?? languageCode,
        hearingImpaired: result.hearingImpaired,
        forced: result.forced,
        providerTitle: result.providerTitle ?? '',
      );
      if (!requested) continue;
      MediaSubtitleTrack? arrived;
      for (var attempt = 0; attempt < _pollAttempts && arrived == null; attempt++) {
        await Future<void>.delayed(pollInterval);
        overview = (await client.fetchSubtitleOverview([finding.item.id])).firstOrNull ?? overview;
        arrived = ExactSubtitleFetcher.newExternalTrack(overview!.info.subtitleTracks, known);
      }
      if (arrived == null) continue;
      if (await _fits(client, overview!, arrived)) return _select(client, overview, arrived);
      // The server selects what it fetches. This one is known to be wrong.
      final partId = overview.info.partId;
      if (partId != null) await client.selectStreams(partId, subtitleStreamID: before?.id ?? 0);
    }
    return false;
  }

  Future<bool> _select(PlexClient client, PlexSubtitleOverview overview, MediaSubtitleTrack track) async {
    final partId = overview.info.partId;
    return partId != null && await client.selectStreams(partId, subtitleStreamID: track.id);
  }

  /// Whether [track] may be shown: anything but a file known to belong to
  /// another video. One that cannot be measured gets the benefit of the doubt.
  Future<bool> _fits(PlexClient client, PlexSubtitleOverview overview, MediaSubtitleTrack track) async {
    final uri = client.buildExternalSubtitleUrl(track);
    if (uri == null) return true;
    final measured =
        SubtitleAutoSync.saved(overview.item, uri) ??
        (mayListen() && _isText(track) && _canListen(client, overview)
            ? await _measure(client, overview, track)
            : null);
    return measured?.verdict != SubtitleSyncVerdict.unrelated;
  }

  Future<SubtitleSyncMeasurement?> _measure(
    PlexClient client,
    PlexSubtitleOverview overview,
    MediaSubtitleTrack track,
  ) async {
    final uri = client.buildExternalSubtitleUrl(track);
    final source = _source(client, overview);
    if (uri == null || source == null) return null;
    return _autoSync.measure(item: overview.item, subtitleUri: uri, source: source);
  }

  static SpeechSource? _source(PlexClient client, PlexSubtitleOverview overview) {
    final durationMs = overview.item.durationMs;
    if (durationMs == null || durationMs <= 0 || overview.info.partTimeline != null) return null;
    return (
      url: overview.videoUrl,
      headers: client.streamHeaders,
      duration: Duration(milliseconds: durationMs),
      bitrateKbps: overview.bitrateKbps,
    );
  }

  static bool _canListen(PlexClient client, PlexSubtitleOverview overview) {
    final source = _source(client, overview);
    return source != null && SubtitleAutoSync.stretchFor(source) != null;
  }

  static bool _isText(MediaSubtitleTrack track) =>
      const {'srt', 'subrip', 'ass', 'ssa', 'vtt', 'webvtt'}.contains(track.codec?.toLowerCase());

  static MediaSubtitleTrack? _selected(MediaSourceInfo info) =>
      info.subtitleTracks.where((track) => track.selected).firstOrNull;

  /// Full subtitles in the viewer's language, those inside the video first.
  List<MediaSubtitleTrack> _candidates(PlexSubtitleOverview overview) {
    final full = overview.info.subtitleTracks.where(
      (track) => !track.forced && LanguageCodes.getIso6391Code(track.languageCode ?? '') == languageCode,
    );
    return [...full.where((track) => !track.isExternal), ...full.where((track) => track.isExternal)];
  }
}
