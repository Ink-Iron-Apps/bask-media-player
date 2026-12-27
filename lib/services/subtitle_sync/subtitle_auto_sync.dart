import 'dart:async';
import 'dart:isolate';

import '../../media/media_item.dart';
import '../../utils/app_logger.dart';
import '../../utils/media_server_http_client.dart';
import '../settings_service.dart';
import '../subtitle_timing.dart';
import 'speech_sampler.dart';
import 'subtitle_speech_aligner.dart';

/// Where the sound of a video can be read, untouched by any conversion.
typedef SpeechSource = ({String url, Map<String, String> headers, Duration duration, int? bitrateKbps});

/// Times subtitle files against what is said in the video, and remembers the
/// answer for each file.
class SubtitleAutoSync {
  SubtitleAutoSync({SpeechSampler? sampler, this._fetch = _fetchSubtitle}) : _sampler = sampler ?? SpeechSampler();

  static final SubtitleAutoSync instance = SubtitleAutoSync();

  final SpeechSampler _sampler;
  final Future<String?> Function(String uri) _fetch;

  /// The most a check may read from the server. A film at a very high bitrate
  /// is left alone rather than competing with its own playback.
  static const int maxBytes = 300 * 1000 * 1000;
  static const int maxEntries = 1000;
  static const int _maxSubtitleBytes = 4 * 1024 * 1024;

  final Map<String, Future<SubtitleSyncMeasurement?>> _pending = {};

  /// Checks that came to nothing this session, by subtitle file.
  final Map<String, int> _failures = {};
  static const int _maxFailures = 2;

  /// Names one subtitle file of one item. The address a server is reached at
  /// and its token change between sessions, and say nothing about the file.
  static String keyFor(MediaItem item, String subtitleUri) =>
      '${item.globalKey}|${Uri.tryParse(subtitleUri)?.path ?? subtitleUri}';

  static SubtitleSyncMeasurement? saved(MediaItem item, String subtitleUri) => SubtitleSyncMeasurement.fromJson(
    SettingsService.instanceOrNull?.read(SettingsService.subtitleSyncMeasurements)[keyFor(item, subtitleUri)],
  );

  /// Null when no answer could be had this time. Asking again is worthwhile
  /// once; after that only [insist] tries, so that a file that cannot be
  /// measured is not read again at every seek.
  Future<SubtitleSyncMeasurement?> measure({
    required MediaItem item,
    required String subtitleUri,
    required SpeechSource source,
    bool insist = false,
  }) {
    final key = keyFor(item, subtitleUri);
    final known = saved(item, subtitleUri);
    if (known != null) return Future.value(known);
    if (!insist && (_failures[key] ?? 0) >= _maxFailures) return Future.value();
    return _pending[key] ??= _measure(key, subtitleUri, source)
        .then((result) {
          if (result == null) _failures[key] = (_failures[key] ?? 0) + 1;
          return result;
        })
        .whenComplete(() {
          _pending.remove(key);
        });
  }

  /// The viewer says the correction made for this file is wrong. It is not
  /// made again.
  static Future<void> reject(MediaItem item, String subtitleUri) =>
      _save(keyFor(item, subtitleUri), const SubtitleSyncMeasurement(SubtitleSyncVerdict.unsure));

  /// Completes once nothing of a running check is left.
  Future<void> cancel() => _sampler.cancel();

  Future<SubtitleSyncMeasurement?> _measure(String key, String subtitleUri, SpeechSource source) async {
    try {
      final stretch = stretchFor(source);
      if (stretch == null) return null;
      final content = await _fetch(subtitleUri);
      if (content == null) return null;
      final cues = parseSpokenCues(content);
      if (cues.length < 20) return null;

      final watch = Stopwatch()..start();
      final profiles = await _sampler.sample(
        url: source.url,
        headers: source.headers,
        duration: source.duration,
        stretch: stretch,
      );
      if (profiles.length < 2) return null;
      final result = await Isolate.run(() => SubtitleSpeechAligner.align(profiles, cues));
      appLogger.i(
        'Subtitle sync: ${result.verdict.name}, speed ${result.speed.toStringAsFixed(4)}, '
        'delay ${result.delayMs} ms, in ${watch.elapsedMilliseconds} ms',
      );
      await _save(key, result);
      return result;
    } catch (e, stackTrace) {
      appLogger.w('Subtitle sync: could not measure', error: e, stackTrace: stackTrace);
      return null;
    }
  }

  /// How long each stretch should be, or null when the video is too short to
  /// sample or too heavy to read twice.
  static Duration? stretchFor(SpeechSource source) {
    final byLength = source.duration ~/ 8;
    var stretch = byLength < SpeechSampler.longestStretch ? byLength : SpeechSampler.longestStretch;
    final bitrate = source.bitrateKbps;
    if (bitrate != null && bitrate > 0) {
      final affordable = Duration(milliseconds: maxBytes * 8 ~/ (bitrate * 3));
      if (affordable < stretch) stretch = affordable;
    }
    return stretch < SpeechSampler.shortestStretch ? null : stretch;
  }

  static Future<void> _save(String key, SubtitleSyncMeasurement result) async {
    final settings = await SettingsService.getInstance();
    final entries = Map<String, dynamic>.of(settings.read(SettingsService.subtitleSyncMeasurements))
      // Written last, so the oldest are the first to go.
      ..remove(key)
      ..[key] = result.toJson();
    while (entries.length > maxEntries) {
      entries.remove(entries.keys.first);
    }
    await settings.write(SettingsService.subtitleSyncMeasurements, entries);
  }

  static Future<String?> _fetchSubtitle(String uri) async {
    final response = await httpClient.get(uri);
    final data = response.data;
    return data is String && data.length <= _maxSubtitleBytes ? data : null;
  }
}
