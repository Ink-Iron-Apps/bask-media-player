import '../media/media_item.dart';
import 'settings_service.dart';

/// How long before the sleep timer runs out the sound starts going down.
const Duration sleepFadeLead = Duration(minutes: 1);

/// Seconds the "Still watching?" prompt waits for an answer.
const int stillWatchingSeconds = 30;

/// Share of the volume left when the prompt comes up. Still audible, so
/// someone who is awake notices what is happening and can answer.
const double _volumeAtPrompt = 0.35;

/// Share of the volume to play at while the sleep timer winds down.
///
/// Falls gently until the prompt, then to silence over the prompt's own
/// countdown, so the end of the timer is not a sudden change in the room.
/// [promptSeconds] is what the prompt has left, or null while it is not up.
double sleepFadeLevel({required Duration? remaining, required int? promptSeconds}) {
  if (promptSeconds != null) {
    return _volumeAtPrompt * (promptSeconds / stillWatchingSeconds).clamp(0.0, 1.0);
  }
  if (remaining == null || remaining >= sleepFadeLead) return 1;
  final left = remaining.inMilliseconds / sleepFadeLead.inMilliseconds;
  return _volumeAtPrompt + (1 - _volumeAtPrompt) * left.clamp(0.0, 1.0);
}

/// Where the sleep timer stopped an item, and where the viewer last did
/// anything in it.
class SleepStopPoint {
  const SleepStopPoint({
    required this.itemKey,
    required this.awakeAt,
    required this.stoppedAt,
    required this.savedAtMs,
  });

  final String itemKey;

  /// The last sign of life, zero when that was in an earlier item.
  final Duration awakeAt;
  final Duration stoppedAt;
  final int savedAtMs;

  /// Less than this is quicker to sit through than to decide about.
  static const Duration minimumGap = Duration(minutes: 2);

  /// Resuming rewinds a little by itself, by as much as the viewer set.
  static const Duration _resumeWindow = Duration(seconds: 90);
  static const Duration _maximumAge = Duration(days: 3);

  /// Whether playing [item] on from [position] is picking up from this stop.
  bool matches(MediaItem item, Duration position, {DateTime? now}) {
    final age = (now ?? DateTime.now()).millisecondsSinceEpoch - savedAtMs;
    return item.globalKey == itemKey &&
        age <= _maximumAge.inMilliseconds &&
        (position - stoppedAt).abs() <= _resumeWindow &&
        position - awakeAt >= minimumGap;
  }

  static SleepStopPoint? read(SettingsService settings) {
    final raw = settings.read(SettingsService.sleepStopPoint);
    final item = raw['item'];
    final awake = raw['awake'];
    final stopped = raw['stopped'];
    final saved = raw['saved'];
    if (item is! String || awake is! int || stopped is! int || saved is! int) return null;
    return SleepStopPoint(
      itemKey: item,
      awakeAt: Duration(milliseconds: awake),
      stoppedAt: Duration(milliseconds: stopped),
      savedAtMs: saved,
    );
  }

  Future<void> save(SettingsService settings) => settings.write(SettingsService.sleepStopPoint, {
    'item': itemKey,
    'awake': awakeAt.inMilliseconds,
    'stopped': stoppedAt.inMilliseconds,
    'saved': savedAtMs,
  });

  static Future<void> clear(SettingsService settings) =>
      settings.write(SettingsService.sleepStopPoint, const <String, dynamic>{});
}
