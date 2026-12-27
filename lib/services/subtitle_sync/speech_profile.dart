import 'dart:math' as math;
import 'dart:typed_data';

/// How much a stretch of sound moves the way speech does, over time.
///
/// Loudness alone does not find speech: music and effects are louder. What
/// sets speech apart is that its level rises and falls with every syllable,
/// several times a second, so the measure here is how restless the level of
/// the voice band is. Measured on real films and episodes it told the right
/// alignment from the wrong ones where loudness did not.
class SpeechProfile {
  SpeechProfile({required this.startMs, required this.values});

  /// Where in the video the stretch begins.
  final int startMs;

  /// One value every [stepMs], centred on zero.
  final Float64List values;

  static const int sampleRate = 16000;
  static const int stepMs = 20;
  static const int _samplesPerStep = sampleRate * stepMs ~/ 1000;

  /// From 16-bit mono samples at [sampleRate]. Null for a stretch too short
  /// or too silent to say anything.
  static SpeechProfile? fromPcm(Int16List samples, {required int startMs}) {
    final steps = samples.length ~/ _samplesPerStep;
    if (steps * stepMs < 20000) return null;

    final highPass = _Biquad.highPass(250);
    final lowPass = _Biquad.lowPass(3500);
    final level = Float64List(steps);
    for (var step = 0, i = 0; step < steps; step++) {
      var sum = 0.0;
      for (var n = 0; n < _samplesPerStep; n++, i++) {
        final value = lowPass.next(highPass.next(samples[i] / 32768));
        sum += value * value;
      }
      level[step] = 10 * math.log(sum / _samplesPerStep + 1e-9) / math.ln10;
    }

    final fast = movingAverage(level, 3);
    final slow = movingAverage(level, 25);
    final movement = Float64List(steps);
    for (var i = 0; i < steps; i++) {
      final difference = fast[i] - slow[i];
      movement[i] = difference * difference;
    }
    final restless = movingAverage(movement, 25);
    for (var i = 0; i < steps; i++) {
      restless[i] = math.min(math.sqrt(restless[i]) / 10, 1);
    }
    final smooth = movingAverage(restless, 11);
    // Against its own surroundings, so a loud scene does not outvote a quiet
    // conversation.
    final surroundings = movingAverage(smooth, 1501);
    var energy = 0.0;
    for (var i = 0; i < steps; i++) {
      smooth[i] -= surroundings[i];
      energy += smooth[i] * smooth[i];
    }
    if (energy / steps < 1e-6) return null;
    return SpeechProfile(startMs: startMs, values: smooth);
  }

  /// Centred, and shorter at the ends rather than padded.
  static Float64List movingAverage(Float64List values, int width) {
    final sums = Float64List(values.length + 1);
    for (var i = 0; i < values.length; i++) {
      sums[i + 1] = sums[i] + values[i];
    }
    final half = width ~/ 2;
    final result = Float64List(values.length);
    for (var i = 0; i < values.length; i++) {
      final from = math.max(i - half, 0);
      final to = math.min(i + half + 1, values.length);
      result[i] = (sums[to] - sums[from]) / (to - from);
    }
    return result;
  }
}

/// Second-order Butterworth filter.
class _Biquad {
  _Biquad._(this._b0, this._b1, this._b2, this._a1, this._a2);

  factory _Biquad.highPass(double hz) {
    final (:alpha, :cosine) = _design(hz);
    return _Biquad._normalized((1 + cosine) / 2, -(1 + cosine), (1 + cosine) / 2, alpha, cosine);
  }

  factory _Biquad.lowPass(double hz) {
    final (:alpha, :cosine) = _design(hz);
    return _Biquad._normalized((1 - cosine) / 2, 1 - cosine, (1 - cosine) / 2, alpha, cosine);
  }

  factory _Biquad._normalized(double b0, double b1, double b2, double alpha, double cosine) {
    final a0 = 1 + alpha;
    return _Biquad._(b0 / a0, b1 / a0, b2 / a0, -2 * cosine / a0, (1 - alpha) / a0);
  }

  static ({double alpha, double cosine}) _design(double hz) {
    final angle = 2 * math.pi * hz / SpeechProfile.sampleRate;
    return (alpha: math.sin(angle) / math.sqrt2, cosine: math.cos(angle));
  }

  final double _b0, _b1, _b2, _a1, _a2;
  double _z1 = 0, _z2 = 0;

  double next(double x) {
    final y = _b0 * x + _z1;
    _z1 = _b1 * x - _a1 * y + _z2;
    _z2 = _b2 * x - _a2 * y;
    return y;
  }
}
