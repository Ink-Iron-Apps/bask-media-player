part of '../../video_player_screen.dart';

/// Keeps subtitles readable while the seek bar and buttons are up.
extension _VideoPlayerSubtitleLiftMethods on VideoPlayerScreenState {
  /// Height the desktop controls take at the bottom of the window.
  static const double _controlsHeight = 120;

  /// Move subtitles above the controls while they show, and back afterwards.
  ///
  /// mpv only, on desktop only: there the controls come up with every move of
  /// the mouse, over whatever is being said.
  void _updateSubtitleLift() {
    final currentPlayer = player;
    final settings = SettingsService.instanceOrNull;
    if (currentPlayer == null || settings == null || !mounted || _shuttingDown) return;
    if (!PlatformDetector.isDesktopOS() || PlatformDetector.isTV()) return;

    final chosen = settings.read(SettingsService.subtitlePosition);
    final position = subtitlePositionAboveControls(
      chosen: chosen,
      controlsVisible: _chromeController.controlsVisible && !VideoMiniPlayerController.instance.isActive,
      controlsHeight: _controlsHeight,
      windowHeight: MediaQuery.sizeOf(context).height,
    );
    if (position == (_liftedSubtitlePosition ?? chosen)) return;
    _liftedSubtitlePosition = position == chosen ? null : position;
    unawaited(
      currentPlayer.setProperty('sub-pos', '$position').catchError((Object e) {
        appLogger.d('Could not move subtitles clear of the controls', error: e);
      }),
    );
  }
}
