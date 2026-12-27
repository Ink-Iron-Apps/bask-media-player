part of '../../video_player_screen.dart';

/// The quiet end of the sleep timer, and the way back the next morning.
extension _VideoPlayerSleepWindDownMethods on VideoPlayerScreenState {
  /// Follow the timer and the prompt with the volume and the picture.
  void _updateSleepFade() {
    if (!mounted || _shuttingDown) return;
    final settings = SettingsService.instanceOrNull;
    if (settings == null || !settings.read(SettingsService.sleepTimerFade)) return _endSleepFade();
    final timer = SleepTimerService();
    // The timer lets go of its deadline a moment before the prompt is up, and
    // the volume must not jump back in between.
    if (!_showStillWatchingPrompt && timer.remainingTime == null && timer.originalDuration != null) return;
    _volumeController?.setAttenuation(
      sleepFadeLevel(
        remaining: timer.remainingTime,
        promptSeconds: _showStillWatchingPrompt ? _stillWatchingCountdown.value : null,
      ),
    );
  }

  void _endSleepFade() => _volumeController?.setAttenuation(1);

  /// Bring the volume back only once nothing is playing to be heard at it.
  void _pauseForSleep(Player currentPlayer) {
    final pause = _pauseWithPlaybackIntent(currentPlayer);
    _dispatchPlaybackIntent(pause.whenComplete(_endSleepFade), source: 'Still watching');
  }

  void _noteViewerAwake() {
    if (!_chromeController.controlsVisible) return;
    _awakeItemKey = _currentMetadata.globalKey;
    _awakePosition = player?.state.position ?? Duration.zero;
  }

  void _rememberSleepStop(Player currentPlayer) {
    final settings = SettingsService.instanceOrNull;
    if (settings == null || widget.isLive) return;
    final key = _currentMetadata.globalKey;
    final stop = SleepStopPoint(
      itemKey: key,
      awakeAt: _awakeItemKey == key ? _awakePosition : Duration.zero,
      stoppedAt: currentPlayer.state.position,
      savedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _sleepStopPoint = stop;
    unawaited(
      stop.save(settings).catchError((Object e, StackTrace st) {
        appLogger.w('Could not remember where the sleep timer stopped', error: e, stackTrace: st);
      }),
    );
  }

  /// Offer the way back once, on the first moment this item plays again.
  void _offerReturnFromSleep(Player currentPlayer, Duration position) {
    final stop = _sleepStopPoint;
    if (stop == null || stop.itemKey != _currentMetadata.globalKey) return;
    if (!currentPlayer.state.playing || !_firstFrame.rendered || _showStillWatchingPrompt) return;
    _sleepStopPoint = null;
    final settings = SettingsService.instanceOrNull;
    if (settings != null) {
      unawaited(
        SleepStopPoint.clear(settings).catchError((Object e, StackTrace st) {
          appLogger.w('Could not clear the sleep stop point', error: e, stackTrace: st);
        }),
      );
    }
    // In a room the position is everyone's.
    if (_followedRoom() != null || !stop.matches(_currentMetadata, position)) return;

    final isKeyboardMode = PlatformDetector.isTV() && InputModeTracker.isKeyboardMode(context, listen: false);
    _setPlayerState(() => _returnFromSleepTo = stop.awakeAt);
    if (isKeyboardMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _returnFromSleepFocusNode.requestFocus();
      });
    }
    _returnFromSleepTimer?.cancel();
    _returnFromSleepTimer = Timer(const Duration(seconds: 20), _dismissReturnFromSleep);
  }

  void _dismissReturnFromSleep() {
    _returnFromSleepTimer?.cancel();
    if (!mounted || _returnFromSleepTo == null) return;
    _keepPlayingFocusNode.unfocus();
    _returnFromSleepFocusNode.unfocus();
    _setPlayerState(() => _returnFromSleepTo = null);
  }

  void _returnFromSleep() {
    final target = _returnFromSleepTo;
    _dismissReturnFromSleep();
    if (target != null) unawaited(_seekPlayback(target));
  }
}
