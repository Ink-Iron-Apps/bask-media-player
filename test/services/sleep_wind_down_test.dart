import 'package:bask/services/settings_service.dart';
import 'package:bask/services/sleep_wind_down.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

void main() {
  test('the sound falls without a jump from the last minute to silence', () {
    expect(sleepFadeLevel(remaining: null, promptSeconds: null), 1);
    expect(sleepFadeLevel(remaining: const Duration(minutes: 20), promptSeconds: null), 1);

    final levels = [
      for (var s = 60; s >= 0; s--) sleepFadeLevel(remaining: Duration(seconds: s), promptSeconds: null),
      for (var s = stillWatchingSeconds; s >= 0; s--) sleepFadeLevel(remaining: null, promptSeconds: s),
    ];
    for (var i = 1; i < levels.length; i++) {
      expect(levels[i], lessThanOrEqualTo(levels[i - 1]));
      expect(levels[i - 1] - levels[i], lessThan(0.02));
    }
    expect(levels.first, 1);
    expect(levels.last, 0);
  });

  group('SleepStopPoint', () {
    final now = DateTime(2026, 12, 26, 8);
    final film = testMediaItem(id: 'film', serverId: 's');
    SleepStopPoint stop({Duration awake = const Duration(minutes: 48)}) => SleepStopPoint(
      itemKey: film.globalKey,
      awakeAt: awake,
      stoppedAt: const Duration(minutes: 80),
      savedAtMs: now.subtract(const Duration(hours: 9)).millisecondsSinceEpoch,
    );

    test('matches picking the same video up where it stopped', () {
      expect(stop().matches(film, const Duration(minutes: 80), now: now), isTrue);
      expect(stop().matches(film, const Duration(minutes: 79, seconds: 40), now: now), isTrue);
    });

    test('does not match another video, another place, a short gap or an old stop', () {
      const at = Duration(minutes: 80);
      expect(
        stop().matches(
          testMediaItem(id: 'other', serverId: 's'),
          at,
          now: now,
        ),
        isFalse,
      );
      expect(stop().matches(film, const Duration(minutes: 10), now: now), isFalse);
      expect(stop(awake: const Duration(minutes: 79)).matches(film, at, now: now), isFalse);
      expect(stop().matches(film, at, now: now.add(const Duration(days: 4))), isFalse);
    });

    test('survives a restart, and is gone once cleared', () async {
      resetSharedPreferencesForTest();
      SettingsService.resetForTesting();
      final settings = await SettingsService.getInstance();
      expect(SleepStopPoint.read(settings), isNull);

      await stop().save(settings);
      expect(SleepStopPoint.read(settings)!.awakeAt, const Duration(minutes: 48));
      await SleepStopPoint.clear(settings);
      expect(SleepStopPoint.read(settings), isNull);
    });
  });
}
