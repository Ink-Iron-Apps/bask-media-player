import 'package:bask/services/settings_service.dart';
import 'package:bask/services/subtitle_rate_guard.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

const Duration _film = Duration(minutes: 90);

String _stamp(int ms) {
  String pad(int value, [int width = 2]) => value.toString().padLeft(width, '0');
  return '${pad(ms ~/ 3600000)}:${pad(ms ~/ 60000 % 60)}:${pad(ms ~/ 1000 % 60)},${pad(ms % 1000, 3)}';
}

/// A subtitle file with a line every ten seconds up to [lastEndMs].
String _srt(int lastEndMs, {List<int> strayStarts = const []}) {
  final starts = [for (var ms = 5000; ms <= lastEndMs - 2000; ms += 10000) ms, lastEndMs - 2000, ...strayStarts];
  return [for (final (i, ms) in starts.indexed) '${i + 1}\n${_stamp(ms)} --> ${_stamp(ms + 2000)}\nLine\n'].join('\n');
}

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    SubtitleRateGuard.resetForTesting();
    await SettingsService.getInstance();
  });

  Future<double> measure(String content, {String uri = 'sub-1', void Function()? onFetch}) => SubtitleRateGuard.measure(
    metadata: testMediaItem(id: 'movie-1', serverId: 'server-a'),
    subtitleUri: uri,
    videoDuration: _film,
    fetchOverride: (_) async {
      onFetch?.call();
      return content;
    },
  );

  test('measures a file from another frame rate and stores nothing under the title', () async {
    final speed = await measure(_srt((_film.inMilliseconds * 25 / 23.976).round()));

    expect(speed, closeTo(25 / 23.976, 0.001));
    expect(SettingsService.instance.read(SettingsService.scopedPlayerPrefValues), isEmpty);
    expect(SettingsService.instance.read(SettingsService.subtitleSpeed), 1.0);
  });

  test('a stray advert long after the film does not change the rate', () async {
    final advert = (_film.inMilliseconds * 25 / 23.976).round() - 2000;
    expect(await measure(_srt(_film.inMilliseconds - 300000, strayStarts: [advert])), 1.0);
    expect(await measure(_srt(_film.inMilliseconds - 300000, strayStarts: [99 * 3600000]), uri: 'sub-2'), 1.0);
  });

  test('a subtitle for a longer cut is not stretched to fit', () async {
    expect(await measure(_srt(_film.inMilliseconds + 15 * 60000)), 1.0);
  });

  test('remembers each file separately and does not fetch it again', () async {
    var fetches = 0;
    final fast = _srt((_film.inMilliseconds * 25 / 23.976).round());
    expect(await measure(fast, onFetch: () => fetches++), greaterThan(1.04));
    expect(await measure(fast, onFetch: () => fetches++), greaterThan(1.04));
    expect(fetches, 1);
    expect(await measure(_srt(_film.inMilliseconds - 60000), uri: 'better'), 1.0);
  });
}
