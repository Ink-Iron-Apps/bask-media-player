import 'dart:math' as math;

/// Where subtitles sit (mpv's `sub-pos`, 0 top to 100 bottom) so that controls
/// of [controlsHeight] do not cover them.
///
/// Never lower than the viewer's own choice, and never above the middle of a
/// very short window, where there is no good place left.
int subtitlePositionAboveControls({
  required int chosen,
  required bool controlsVisible,
  required double controlsHeight,
  required double windowHeight,
}) {
  if (!controlsVisible || windowHeight <= 0) return chosen;
  final clear = (100 - controlsHeight / windowHeight * 100).floor().clamp(50, 100);
  return math.min(chosen, clear);
}
