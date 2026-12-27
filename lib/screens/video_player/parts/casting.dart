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

  /// Whether another Bask can carry on with this: not a live channel or a room,
  /// and not something only this device can reach.
  bool get _canMoveToAnotherDevice =>
      !widget.isLive && _currentMetadata.isVideoContent && _watchTogetherRoom() == null && _castClient() != null;

  RemotePlayback? _playbackToMove() {
    final serverId = _currentMetadata.serverId;
    final currentPlayer = player;
    if (serverId == null || currentPlayer == null || !_canMoveToAnotherDevice) return null;
    return (serverId: serverId, ratingKey: _currentMetadata.id, position: currentPlayer.state.position);
  }

  /// The devices running Bask that answer. The one already connected comes
  /// first, and needs no search.
  Stream<List<BaskDevice>> _baskDevices(CompanionRemoteProvider remote) async* {
    final connected = remote.isRemote && remote.isConnected ? remote.connectedDevice?.name : null;
    final known = <BaskDevice>[if (connected != null) (name: connected, host: null)];
    yield known;
    try {
      if (!mounted || !await ensureCompanionRemoteCryptoFromContext(context)) return;
    } catch (e, stackTrace) {
      appLogger.w('Could not look for other devices', error: e, stackTrace: stackTrace);
      return;
    }
    final hosts = remote.discoverHosts();
    if (hosts == null) return;
    await for (final found in hosts) {
      yield [
        ...known,
        for (final host in found)
          if (host.name != connected) (name: host.name, host: host),
      ];
    }
  }

  Future<void> _moveToBask(BaskDevice device, CompanionRemoteProvider remote) async {
    final currentPlayer = player;
    if (currentPlayer == null) return;
    final wasPlaying = currentPlayer.state.isActive;
    await currentPlayer.pause();
    if (!mounted) return;
    showAppSnackBar(context, t.cast.connecting(device: device.name));
    var moved = false;
    try {
      if (device.host case final host?) await remote.connectToDiscoveredHost(host);
      final playing = _playbackToMove();
      moved = playing != null && await remote.handTo(playing);
    } catch (e, stackTrace) {
      appLogger.w('Could not move playback to another device', error: e, stackTrace: stackTrace);
    }
    if (!mounted) return;
    if (moved) {
      showAppSnackBar(context, t.cast.castingTo(device: device.name));
      await _handleBackButton();
    } else {
      showErrorSnackBar(context, t.cast.failed(device: device.name));
      if (wasPlaying && player == currentPlayer) await currentPlayer.play();
    }
  }

  Future<void> _castToDevice() async {
    final client = _castClient();
    final currentPlayer = player;
    if (client == null || currentPlayer == null) return;
    _chromeController.cancelAutoHide();
    // Only a phone or tablet drives another device; the rest are driven.
    final remote = PlatformDetector.shouldActAsRemoteHost(context) ? null : context.read<CompanionRemoteProvider?>();
    final picked = await OverlaySheetController.showAdaptive<Object>(
      _sheetContext,
      builder: (_) => CastDeviceSheet(baskDevices: remote == null ? null : () => _baskDevices(remote)),
    );
    remote?.stopDiscovery();
    if (!mounted || player != currentPlayer) return;
    if (picked is BaskDevice && remote != null) return _moveToBask(picked, remote);
    if (picked is! CastDevice) return;
    final device = picked;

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
