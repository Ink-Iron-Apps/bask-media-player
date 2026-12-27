part of '../video_controls.dart';

/// "Subtitles are wrong" and its way back.
extension _PlexVideoControlsSubtitleFixMethods on _PlexVideoControlsState {
  /// The fixer for the item playing now. A new item starts over.
  SubtitleFixer _subtitleFixerForItem() {
    final existing = _subtitleFixer;
    if (existing != null && existing.item.globalKey == widget.metadata.globalKey) return existing;
    return _subtitleFixer = SubtitleFixer(
      item: widget.metadata,
      fallbackLanguageCode: resolveSubtitleSearchLanguageCode(
        savedLanguageCode: SettingsService.instanceOrNull?.read(SettingsService.subtitleSearchLanguage),
        accountLanguageCode: context
            .read<AccountPreferencesController?>()
            ?.activePreferences
            ?.preferredSubtitleLanguageCode1,
        systemLocale: WidgetsBinding.instance.platformDispatcher.locale,
      ),
    );
  }

  /// Only with a subtitle on screen: with none there is nothing to be wrong.
  bool get _canFixSubtitles =>
      widget.canControl &&
      !widget.isLive &&
      widget.onPlaybackSourceChanged != null &&
      widget.selectedSubtitleChoice?.sourceStreamId != null;

  bool get _canUndoSubtitleFix =>
      _canFixSubtitles &&
      _subtitleFixer?.item.globalKey == widget.metadata.globalKey &&
      (_subtitleFixer?.canUndo ?? false);

  Future<void> _fixSubtitles() async {
    if (!_canFixSubtitles) return;
    final fixer = _subtitleFixerForItem();
    showAppSnackBar(context, t.videoControls.subtitleFixWorking);
    SubtitleFixStep step;
    try {
      step = await fixer.next(_ControlsSubtitleFixTarget(this));
    } catch (e, stackTrace) {
      appLogger.w('Subtitle fix step failed', error: e, stackTrace: stackTrace);
      step = SubtitleFixStep.failed;
    }
    appLogger.i('Subtitle fix for ${fixer.item.displayTitle}: ${step.name}');
    if (!mounted) return;
    switch (step) {
      case SubtitleFixStep.clearedTiming:
        showAppSnackBar(context, t.videoControls.subtitleFixClearedTiming);
      case SubtitleFixStep.aligned:
        showAppSnackBar(context, t.videoControls.subtitleFixAligned);
      case SubtitleFixStep.switchedTrack:
        showAppSnackBar(context, t.videoControls.subtitleFixSwitched);
      case SubtitleFixStep.downloaded:
        showAppSnackBar(context, t.videoControls.subtitleFixDownloaded);
      case SubtitleFixStep.exhausted:
        showAppSnackBar(context, t.videoControls.subtitleFixExhausted);
      case SubtitleFixStep.failed:
        showErrorSnackBar(context, t.videoControls.subtitleFixFailed);
      case SubtitleFixStep.ignored:
        break;
    }
  }

  Future<void> _undoSubtitleFix() async {
    final fixer = _subtitleFixer;
    if (fixer == null || !_canUndoSubtitleFix) return;
    var restored = false;
    try {
      restored = await fixer.undo(_ControlsSubtitleFixTarget(this));
    } catch (e, stackTrace) {
      appLogger.w('Could not undo the subtitle fix', error: e, stackTrace: stackTrace);
    }
    if (!mounted) return;
    if (restored) {
      showAppSnackBar(context, t.videoControls.subtitleFixUndone);
    } else {
      showErrorSnackBar(context, t.videoControls.subtitleFixFailed);
    }
  }
}

/// Bound to the item that was playing when the button was pressed.
class _ControlsSubtitleFixTarget implements SubtitleFixTarget {
  _ControlsSubtitleFixTarget(this._controls)
    : _itemKey = _controls.widget.metadata.globalKey,
      _player = _controls.widget.player;

  final _PlexVideoControlsState _controls;
  final String _itemKey;
  final Player _player;

  bool get _isCurrent =>
      _controls.mounted &&
      _controls.widget.metadata.globalKey == _itemKey &&
      identical(_controls.widget.player, _player);

  @override
  SubtitleFixSnapshot? get current {
    if (!_isCurrent) return null;
    final streamId = _controls.widget.selectedSubtitleChoice?.sourceStreamId;
    if (streamId == null) return null;
    final offsets = PlayerSyncOffsets.of(_player);
    return (
      streamId: streamId,
      offsetMs: offsets.subtitleMs,
      speed: offsets.subtitleSpeed,
      speedChosen: offsets.subtitleSpeedChosen,
      measured: offsets.acceptsMeasuredTiming,
    );
  }

  @override
  List<MediaSubtitleTrack> get tracks => _controls.widget.sourceSubtitleTracks;

  @override
  Future<void> setTiming({required int offsetMs, required double speed, required bool speedChosen}) async {
    if (!_isCurrent) return;
    final item = _controls.widget.metadata;
    final offsets = PlayerSyncOffsets.of(_player);
    final uri = _player.state.track.subtitle?.uri;
    if (speedChosen && offsets.acceptsMeasuredTiming && uri != null && SubtitleAutoSync.saved(item, uri) != null) {
      await SubtitleAutoSync.reject(item, uri);
    }
    if (offsets.subtitleMs != offsetMs) {
      await _player.setProperty(PlayerSyncOffsets.subtitleProperty, (offsetMs / 1000.0).toString());
      offsets.recordApplied(PlayerSyncOffsets.subtitleProperty, offsetMs);
      // As with the rate below: only a stored offset would come back.
      if (ScopedPlayerPrefs.hasStored(ScopedPlayerPrefs.subtitleSyncOffset, item)) {
        await ScopedPlayerPrefs.write(ScopedPlayerPrefs.subtitleSyncOffset, item, offsetMs);
      }
    }
    // A stored rate is what would bring the old one back on the next play.
    // Without one the rate was measured, and there is nothing to overwrite.
    if (ScopedPlayerPrefs.hasStored(ScopedPlayerPrefs.subtitleSpeed, item)) {
      await ScopedPlayerPrefs.write(ScopedPlayerPrefs.subtitleSpeed, item, speed);
    }
    await offsets.chooseSubtitleSpeed(speed, chosen: speedChosen);
    if (!speedChosen && offsetMs == 0) offsets.acceptMeasuredTiming();
  }

  @override
  Future<bool> align() async => _isCurrent && (await _controls.widget.onAlignSubtitles?.call() ?? false);

  @override
  Future<bool> switchTo(int streamId) async {
    final switchSource = _controls.widget.onPlaybackSourceChanged;
    if (!_isCurrent || switchSource == null) return false;
    final outcome = await switchSource(newSubtitleChoice: PlaybackSourceSubtitleChoice.source(streamId));
    return outcome == PlaybackSourceChangeOutcome.applied || outcome == PlaybackSourceChangeOutcome.unchanged;
  }

  PlexClient? get _client {
    final serverId = _controls.widget.metadata.serverId;
    if (!_isCurrent || serverId == null || _controls.widget.isOfflinePlayback || !_controls._isPlexBackedMetadata()) {
      return null;
    }
    return _controls.context.tryGetPlexClientForServer(ServerId(serverId));
  }

  @override
  Future<List<PlexSubtitleSearchResult>> search(String languageCode) async {
    final client = _client;
    if (client == null) return const [];
    return rankSubtitleResults(await client.searchSubtitles(_controls.widget.metadata.id, language: languageCode));
  }

  @override
  Future<bool> downloadAndSwitch(PlexSubtitleSearchResult result, String languageCode) async {
    final client = _client;
    final item = _controls.widget.metadata;
    final serverId = item.serverId;
    if (client == null || serverId == null) return false;
    final requested = await client.downloadSubtitle(
      item.id,
      key: result.key,
      codec: result.codec ?? 'srt',
      language: result.languageCode ?? languageCode,
      hearingImpaired: result.hearingImpaired,
      forced: result.forced,
      providerTitle: result.providerTitle ?? '',
    );
    if (!requested || !_isCurrent) return false;
    final outcome = await _controls._onSubtitleDownloaded(serverId: serverId, ratingKey: item.id);
    return outcome == SubtitleDownloadApplyOutcome.applied;
  }
}
