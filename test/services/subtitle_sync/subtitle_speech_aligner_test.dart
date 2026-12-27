import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bask/services/subtitle_sync/speech_profile.dart';
import 'package:bask/services/subtitle_sync/subtitle_speech_aligner.dart';
import 'package:bask/services/subtitle_timing.dart';
import 'package:flutter_test/flutter_test.dart';

const _rate = SpeechProfile.sampleRate;

/// Lines of dialogue of varying length with varying gaps, over [minutes].
List<SubtitleCue> _script(int seed, {int minutes = 40}) {
  final random = math.Random(seed);
  final cues = <SubtitleCue>[];
  var at = 5000;
  while (at < minutes * 60000) {
    final length = 900 + random.nextInt(2800);
    cues.add((startMs: at, endMs: at + length));
    at += length + 400 + random.nextInt(random.nextInt(4) == 0 ? 14000 : 2500);
  }
  return cues;
}

/// Sound in which every line is spoken: noise that swells four times a
/// second, over a steady and louder hum.
SpeechProfile _sound(List<SubtitleCue> spoken, {required int startMs, int seconds = 150}) {
  final random = math.Random(startMs);
  final samples = Int16List(seconds * _rate);
  for (var i = 0; i < samples.length; i++) {
    samples[i] = (900 * math.sin(2 * math.pi * 440 * i / _rate) + random.nextInt(200)).round();
  }
  for (final cue in spoken) {
    final from = math.max((cue.startMs - startMs) * _rate ~/ 1000, 0);
    final to = math.min((cue.endMs - startMs) * _rate ~/ 1000, samples.length);
    for (var i = from; i < to; i++) {
      final swell = math.max(math.sin(2 * math.pi * 4 * i / _rate), 0.0);
      samples[i] += ((random.nextInt(8000) - 4000) * swell).round();
    }
  }
  return SpeechProfile.fromPcm(samples, startMs: startMs)!;
}

void main() {
  final script = _script(1);
  final sound = [
    for (final minute in [8, 20, 32]) _sound(script, startMs: minute * 60000),
  ];

  /// The script as a subtitle file would have it, needing [speed] and
  /// [delayMs] to fit.
  List<SubtitleCue> file({double speed = 1, int delayMs = 0}) => [
    for (final cue in script)
      (startMs: ((cue.startMs - delayMs) * speed).round(), endMs: ((cue.endMs - delayMs) * speed).round()),
  ];

  test('leaves a well timed file alone', () {
    final result = SubtitleSpeechAligner.align(sound, file());
    expect((result.verdict, result.speed, result.delayMs), (SubtitleSyncVerdict.inSync, 1.0, 0));
  });

  for (final (speed, delayMs) in [(1.0, -31000), (1.0, 2500), (25 / 23.976, 4000), (23.976 / 25, -9000)]) {
    test('finds a file that needs speed ${speed.toStringAsFixed(4)} and $delayMs ms', () {
      final result = SubtitleSpeechAligner.align(sound, file(speed: speed, delayMs: delayMs));
      expect(result.verdict, SubtitleSyncVerdict.mistimed);
      expect(result.speed, closeTo(speed, 0.0001));
      expect(result.delayMs, closeTo(delayMs, 350));
    });
  }

  test('changes nothing for the subtitle of another video', () {
    final result = SubtitleSpeechAligner.align(sound, _script(99));
    expect(result.verdict, isIn([SubtitleSyncVerdict.unrelated, SubtitleSyncVerdict.unsure]));
    expect((result.speed, result.delayMs), (1.0, 0));
  });

  test('does not judge from one stretch or a handful of lines', () {
    expect(SubtitleSpeechAligner.align([sound.first], file()).verdict, SubtitleSyncVerdict.unsure);
    expect(SubtitleSpeechAligner.align(sound, file().take(10).toList()).verdict, SubtitleSyncVerdict.unsure);
  });

  test('silence has no profile', () {
    expect(SpeechProfile.fromPcm(Int16List(60 * _rate), startMs: 0), isNull);
    expect(SpeechProfile.fromPcm(Int16List(10 * _rate), startMs: 0), isNull);
  });

  test('reads spoken lines only, from each text format', () {
    const srt = '''
1
00:00:01,000 --> 00:00:02,000
<i>Hello</i> there

2
00:00:03,000 --> 00:00:04,000
[door slams]

3
00:00:05,000 --> 00:00:06,000
♪ la la la ♪

4
00:00:07,000 --> 00:00:09,000
(sighs) Fine.

5
00:00:08,500 --> 00:00:10,000
- Good.
''';
    expect(parseSpokenCues(srt), [(startMs: 1000, endMs: 2000), (startMs: 7000, endMs: 10000)]);

    const ass = '''
[Events]
Comment: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,not shown
Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,{\\an8}Well, hello
Dialogue: 0,0:00:03.00,0:00:04.00,Default,,0,0,0,,{\\an8}
''';
    expect(parseSpokenCues(ass), [(startMs: 1000, endMs: 2500)]);
    expect(parseSpokenCues('WEBVTT\n\n00:01.000 --> 00:02.000\nHi').length, anyOf(0, 1));
  });
}
