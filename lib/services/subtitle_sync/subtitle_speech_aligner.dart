import 'dart:math' as math;
import 'dart:typed_data';

import '../subtitle_timing.dart';
import 'speech_profile.dart';

/// What listening to the video said about a subtitle file.
enum SubtitleSyncVerdict {
  /// The lines are where the speech is.
  inSync,

  /// The lines belong elsewhere, and it is clear where.
  mistimed,

  /// Nowhere do the lines follow the speech: most likely a subtitle for
  /// something else.
  unrelated,

  /// Not clear enough to act on.
  unsure,
}

/// A verdict, and the correction to apply as mpv's `sub-speed` and
/// `sub-delay`. The correction is none unless the verdict is
/// [SubtitleSyncVerdict.mistimed].
class SubtitleSyncMeasurement {
  const SubtitleSyncMeasurement(this.verdict, {this.speed = 1.0, this.delayMs = 0});

  final SubtitleSyncVerdict verdict;
  final double speed;
  final int delayMs;

  static SubtitleSyncMeasurement? fromJson(Object? json) {
    if (json is! Map) return null;
    final verdict = SubtitleSyncVerdict.values.asNameMap()[json['verdict']];
    final speed = json['speed'];
    final delay = json['delayMs'];
    if (verdict == null || speed is! num || delay is! num) return null;
    return SubtitleSyncMeasurement(verdict, speed: speed.toDouble(), delayMs: delay.toInt());
  }

  Map<String, Object> toJson() => {'verdict': verdict.name, 'speed': speed, 'delayMs': delayMs};
}

/// Finds the shift and speed at which subtitle lines fall on speech.
///
/// Every shift up to a minute either way is scored at every common frame-rate
/// conversion, over several separate stretches of the video. The thresholds
/// come from a trial on twenty real titles: subtitles that belonged to the
/// video scored 0.27 and up, with a clear lead over the next best place, while
/// the subtitles of another video never passed 0.16. Between the two nothing
/// is changed, because a wrong correction is worse than none.
abstract final class SubtitleSpeechAligner {
  static const int maxShiftMs = 60000;

  /// Below this a viewer does not notice, and the measurement cannot tell.
  static const int noticeableMs = 500;

  static const double _clearScore = 0.24;
  static const double _clearLead = 0.10;
  static const double _unrelatedScore = 0.18;
  static const double _unrelatedLead = 0.05;

  /// How far a stretch's own best place may sit from the shared one and still
  /// count as agreeing with it.
  static const int _agreementMs = 400;

  /// Captions come up slightly ahead of the voice. Well timed files measured
  /// this much early, so this much is not an error.
  static const int _customaryLeadMs = 200;

  /// Another speed has to be this much better than none, since neighbouring
  /// speeds score nearly alike on a short video.
  static const double _speedAdvantage = 0.04;

  static const List<double> _speeds = [1, 25 / 23.976, 23.976 / 25, 24 / 23.976, 23.976 / 24, 25 / 24, 24 / 25];

  static SubtitleSyncMeasurement align(List<SpeechProfile> stretches, List<SubtitleCue> cues) {
    if (stretches.length < 2 || cues.length < 20) return const SubtitleSyncMeasurement(SubtitleSyncVerdict.unsure);

    final asAuthored = _score(stretches, cues, 1);
    var best = asAuthored;
    for (final speed in _speeds.skip(1)) {
      final candidate = _score(stretches, cues, speed);
      if (candidate.score > best.score && candidate.score > asAuthored.score + _speedAdvantage) best = candidate;
    }

    if (best.score < _unrelatedScore && best.lead < _unrelatedLead) {
      return const SubtitleSyncMeasurement(SubtitleSyncVerdict.unrelated);
    }
    if (best.score < _clearScore || best.lead < _clearLead || best.agreeing < 2) {
      return const SubtitleSyncMeasurement(SubtitleSyncVerdict.unsure);
    }
    final delayMs = (best.shiftMs + _customaryLeadMs).clamp(-maxShiftMs, maxShiftMs);
    if (best.speed == 1 && delayMs.abs() < noticeableMs) {
      return const SubtitleSyncMeasurement(SubtitleSyncVerdict.inSync);
    }
    return SubtitleSyncMeasurement(SubtitleSyncVerdict.mistimed, speed: best.speed, delayMs: delayMs);
  }

  static ({double score, double lead, double speed, int shiftMs, int agreeing}) _score(
    List<SpeechProfile> stretches,
    List<SubtitleCue> cues,
    double speed,
  ) {
    const step = SpeechProfile.stepMs;
    const reach = maxShiftMs ~/ step;
    const shifts = 2 * reach + 1;
    final total = Float64List(shifts);
    final ownBest = <int>[];
    var weight = 0;

    for (final stretch in stretches) {
      final values = stretch.values;
      final length = values.length;
      final sums = Float64List(length + 1);
      var squares = 0.0;
      for (var i = 0; i < length; i++) {
        sums[i + 1] = sums[i] + values[i];
        squares += values[i] * values[i];
      }
      final mean = sums[length] / length;
      final deviation = math.sqrt(math.max(squares / length - mean * mean, 1e-12));

      final heard = Float64List(shifts);
      final shown = Int32List(shifts);
      for (final cue in cues) {
        final from = ((cue.startMs / speed - stretch.startMs) / step).round();
        final to = ((cue.endMs / speed - stretch.startMs) / step).round();
        // Only the shifts that bring this line into the stretch at all.
        final first = math.max(-reach, 1 - to);
        final last = math.min(reach, length - 1 - from);
        for (var shift = first; shift <= last; shift++) {
          final a = math.max(from + shift, 0);
          final b = math.min(to + shift, length);
          if (b <= a) continue;
          heard[shift + reach] += sums[b] - sums[a];
          shown[shift + reach] += b - a;
        }
      }

      var best = 0;
      var bestScore = double.negativeInfinity;
      for (var i = 0; i < shifts; i++) {
        final share = shown[i] / length;
        // Correlation of "a line is showing" with "somebody is speaking". The
        // floor keeps a shift that shows almost nothing from scoring on luck.
        final score =
            (heard[i] - sums[length] * share) / (length * deviation * math.sqrt(math.max(share * (1 - share), 0.02)));
        total[i] += score * length;
        if (score > bestScore) {
          bestScore = score;
          best = i;
        }
      }
      ownBest.add(best);
      weight += length;
    }

    var peak = 0;
    for (var i = 1; i < shifts; i++) {
      if (total[i] > total[peak]) peak = i;
    }
    var runnerUp = double.negativeInfinity;
    for (var i = 0; i < shifts; i++) {
      if ((i - peak).abs() > 2000 ~/ step) runnerUp = math.max(runnerUp, total[i]);
    }
    return (
      score: total[peak] / weight,
      lead: (total[peak] - runnerUp) / weight,
      speed: speed,
      shiftMs: (peak - reach) * step,
      agreeing: ownBest.where((own) => (own - peak).abs() * step <= _agreementMs).length,
    );
  }
}
