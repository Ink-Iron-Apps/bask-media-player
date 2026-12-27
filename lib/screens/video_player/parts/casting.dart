part of '../../video_player_screen.dart';

/// Hands what is playing here to a television.
extension _VideoPlayerCastingMethods on VideoPlayerScreenState {
  MediaServerClient? _castClient() {
    final serverId = serverIdOrNull(_currentMetadata.serverId);
    return mounted ? context.tryGetMediaClientForServer(serverId) : null;
  }

  /// Not from a television, which is where casting ends up; not for a live
  /// channel or a room, which are not this viewer's alone to move. iOS only
  /// lets an app search the network with a permission Apple grants by hand.
  bool get _canCast =>
      !PlatformDetector.isTV() &&
      !Platform.isIOS &&
      !widget.isLive &&
      _currentMetadata.isVideoContent &&
      _watchTogetherRoom() == null &&
      _castClient() != null;

  Future<void> _castToDevice() async {
    final client = _castClient();
    final currentPlayer = player;
    if (client == null || currentPlayer == null) return;
    _chromeController.cancelAutoHide();
    final device = await OverlaySheetController.showAdaptive<CastDevice>(
      _sheetContext,
      builder: (_) => const CastDeviceSheet(),
    );
    if (device == null || !mounted || player != currentPlayer) return;

    final item = _currentMetadata;
    final tracks = _sourceSubtitleTracksForControls();
    final subtitle = _selectedSourceSubtitleChoiceForControls(tracks);
    final subtitleId = subtitle?.sourceStreamId;
    final wasPlaying = currentPlayer.state.isActive;
    await currentPlayer.pause();
    if (!mounted) return;
    showAppSnackBar(context, t.cast.connecting(device: device.name));
    try {
      await CastController.instance.start(
        device,
        CastRequest(
          item: item,
          client: client,
          position: currentPlayer.state.position,
          mediaIndex: _effectiveSelectedMediaIndex,
          mediaSourceId: _requestedMediaSourceId,
          audioStreamId: _isTranscoding ? _selectedAudioStreamId : null,
          audioTrack: _isTranscoding ? null : currentPlayer.state.track.audio,
          subtitle: subtitleId == null
              ? const SubtitlePreference.off()
              : SubtitlePreference.trackOrNull(
                  PlaybackSubtitleResolver.preferredTrackForSource(_currentMediaInfo, subtitleId),
                ),
        ),
      );
    } catch (e, stackTrace) {
      appLogger.w('Casting did not start', error: e, stackTrace: stackTrace);
      if (!mounted) return;
      showErrorSnackBar(context, t.cast.failed(device: device.name));
      if (wasPlaying && player == currentPlayer) await currentPlayer.play();
      return;
    }
    if (!mounted) return;
    // The player reports its own stop on the way out, before the receiver's
    // next report replaces it.
    final navigator = Navigator.of(context);
    await _handleBackButton();
    if (navigator.mounted && CastController.instance.isCasting) await openCastScreen(navigator);
  }
}
