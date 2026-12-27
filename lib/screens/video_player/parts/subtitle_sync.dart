part of '../../video_player_screen.dart';

/// Keeps the subtitle file on screen in time with the video, without asking.
extension _VideoPlayerSubtitleSyncMethods on VideoPlayerScreenState {
  /// Fix a subtitle file whose timing does not fit this video.
  ///
  /// Two measurements, for external text subtitles only — an embedded track
  /// has no file to read, and was timed with this very video. The file's own
  /// span against the video's duration gives away another frame rate at once,
  /// at no cost. Listening to the video takes a few seconds, and finds any
  /// shift as well.
  ///
  /// Runs again whenever the subtitle on screen changes, because timing
  /// belongs to the file: left in place, a correction made for one subtitle
  /// throws the next one out by exactly as much. Never over a timing the
  /// viewer set for this video.
  Future<void> _correctSubtitleTiming(Player currentPlayer) async {
    final offsets = PlayerSyncOffsets.of(currentPlayer);
    if (!offsets.acceptsMeasuredTiming) return;

    final item = _currentMetadata;
    final uri = _externalSubtitleUri(currentPlayer);
    bool stillShown() =>
        mounted &&
        player == currentPlayer &&
        _currentMetadata.globalKey == item.globalKey &&
        _externalSubtitleUri(currentPlayer) == uri;

    if (uri == null) return _applySubtitleTiming(offsets, null);
    final duration = currentPlayer.state.duration;
    if (duration <= Duration.zero) return;

    final automatic = SettingsService.instance.read(SettingsService.autoSyncSubtitles);
    final saved = automatic ? SubtitleAutoSync.saved(item, uri) : null;
    if (saved != null && _isConclusive(saved)) return _applySubtitleTiming(offsets, saved);

    final speed = await SubtitleRateGuard.measure(metadata: item, subtitleUri: uri, videoDuration: duration);
    if (!stillShown()) return;
    await _applySubtitleTiming(
      offsets,
      speed == 1.0 ? null : SubtitleSyncMeasurement(SubtitleSyncVerdict.mistimed, speed: speed),
    );

    if (!automatic || saved != null || await _isOnMeteredNetwork() || !stillShown()) return;
    final measured = await _listenForSubtitleTiming(currentPlayer, uri);
    if (measured != null && _isConclusive(measured) && stillShown()) await _applySubtitleTiming(offsets, measured);
  }

  /// The same measurement on request. True when it changed the timing.
  Future<bool> _alignSubtitlesNow() async {
    final currentPlayer = player;
    if (currentPlayer == null) return false;
    final uri = _externalSubtitleUri(currentPlayer);
    if (uri == null) return false;
    final item = _currentMetadata;
    final measured = await _listenForSubtitleTiming(currentPlayer, uri, insist: true);
    if (measured?.verdict != SubtitleSyncVerdict.mistimed) return false;
    if (!mounted || player != currentPlayer || _currentMetadata.globalKey != item.globalKey) return false;
    if (_externalSubtitleUri(currentPlayer) != uri) return false;
    final offsets = PlayerSyncOffsets.of(currentPlayer)..acceptMeasuredTiming();
    await _applySubtitleTiming(offsets, measured);
    return true;
  }

  Future<SubtitleSyncMeasurement?> _listenForSubtitleTiming(
    Player currentPlayer,
    String uri, {
    bool insist = false,
  }) async {
    final item = _currentMetadata;
    final source = await _speechSource(currentPlayer);
    if (source == null || !mounted || player != currentPlayer || _currentMetadata.globalKey != item.globalKey) {
      return null;
    }
    return SubtitleAutoSync.instance.measure(item: item, subtitleUri: uri, source: source, insist: insist);
  }

  /// The original file, even while a conversion of it is playing. Null for a
  /// video in several files, whose subtitles span all of them.
  Future<SpeechSource?> _speechSource(Player currentPlayer) async {
    final result = _playbackSession?.context.result;
    if (widget.isLive || result == null || result.mediaInfo?.partTimeline != null) return null;
    final client = _isOfflinePlayback ? null : _castClient();
    var url = result.videoUrl;
    if (_isTranscoding) {
      if (client == null) return null;
      final original = await client.resolveDownload(
        _currentMetadata,
        mediaIndex: _effectiveSelectedMediaIndex,
        mediaSourceId: _requestedMediaSourceId,
      );
      if (original.additionalParts.isNotEmpty) return null;
      url = original.videoUrl;
    }
    if (url == null) return null;
    return (
      url: url,
      headers: client?.streamHeaders ?? const <String, String>{},
      duration: currentPlayer.state.duration,
      // A local file costs nothing to read twice.
      bitrateKbps: client == null
          ? null
          : _currentMetadata.mediaVersions?.elementAtOrNull(_effectiveSelectedMediaIndex)?.bitrate,
    );
  }

  static String? _externalSubtitleUri(Player currentPlayer) {
    final track = currentPlayer.state.track.subtitle;
    final uri = track?.uri;
    return track == null || !track.isExternal || uri == null || uri.isEmpty ? null : uri;
  }

  static bool _isConclusive(SubtitleSyncMeasurement measurement) =>
      measurement.verdict == SubtitleSyncVerdict.inSync || measurement.verdict == SubtitleSyncVerdict.mistimed;

  Future<bool> _isOnMeteredNetwork() async {
    if (_isOfflinePlayback) return false;
    final state = await NetworkMeteredProbe.read();
    return state?.metered ?? (await ConnectivityProbe.check()).isCellularOnly;
  }

  Future<void> _applySubtitleTiming(PlayerSyncOffsets offsets, SubtitleSyncMeasurement? measured) async {
    try {
      await offsets.applyMeasuredSubtitleTiming(
        measured == null ? null : (speed: measured.speed, delayMs: measured.delayMs),
      );
    } catch (e) {
      appLogger.w('Could not apply the subtitle timing', error: e);
    }
  }
}
