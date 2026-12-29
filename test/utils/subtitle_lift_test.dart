import 'package:bask/utils/subtitle_lift.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  int position({int chosen = 100, bool visible = true, double window = 1080}) => subtitlePositionAboveControls(
    chosen: chosen,
    controlsVisible: visible,
    controlsHeight: 120,
    windowHeight: window,
  );

  test('subtitles rise above the controls and return when they hide', () {
    expect(position(), 88);
    expect(position(visible: false), 100);
    expect(position(visible: false, chosen: 120), 120);
  });

  test('a position the viewer already set higher is left alone', () {
    expect(position(chosen: 40), 40);
  });

  test('a short window never pushes them past the middle', () {
    expect(position(window: 200), 50);
  });
}
