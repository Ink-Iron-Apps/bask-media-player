import '../media/media_item.dart';
import '../utils/app_logger.dart';
import '../utils/media_server_http_client.dart';
import 'scoped_player_prefs.dart';
import 'settings_service.dart';
import 'subtitle_rate_detector.dart';
import 'subtitle_timing.dart';

/// Corrects a subtitle file timed for another frame rate, without being asked.
///
/// The Subtitle Rate control has existed for a while and works — but it asks
/// the viewer to notice the drift, work out which conversion it is, and set it
/// per file. The drift is measurable: a subtitle authored against a 25 fps
/// transfer of a 23.976 fps film covers 4.27% less time than the film does,
/// and that shows up in the file's own timestamps.
///
/// Only external text subtitles can be measured this way — the file has to be
/// readable. Embedded tracks are left alone.
class SubtitleRateGuard {
  SubtitleRateGuard._();

  /// Rates already measured this session, so a replay or a seek does not
  /// fetch the file again.
  static final Map<String, double> _measured = <String, double>{};

  static void resetForTesting() => _measured.clear();

  /// The rate [subtitleUri] has to run at to fit the video, 1.0 when it fits
  /// as it is.
  ///
  /// The answer is about this one file. It is deliberately not stored under
  /// the title: the next episode, or a better subtitle for the same one, has
  /// timings of its own.
  ///
  /// Never throws: a subtitle that cannot be fetched or parsed is left as
  /// authored, and measured again next time.
  static Future<double> measure({
    required MediaItem? metadata,
    required String subtitleUri,
    required Duration videoDuration,
    SettingsService? settingsOverride,
    Future<String?> Function(String uri)? fetchOverride,
  }) async {
    final settings = settingsOverride ?? SettingsService.instanceOrNull;
    if (settings == null) return 1.0;

    final mode = settings.read(SettingsService.subtitleRateCorrection);
    if (mode == SubtitleRateCorrection.off) return 1.0;

    final key = '${metadata?.globalKey ?? 'unknown'}|${mode.name}|$subtitleUri';
    final known = _measured[key];
    if (known != null) return known;

    try {
      final content = await (fetchOverride ?? _fetchSubtitle)(subtitleUri);
      final span = content == null ? null : parseSubtitleSpan(content);
      if (span == null) return 1.0;

      final suggestion = detectSubtitleRate(
        span: span,
        videoDurationMs: videoDuration.inMilliseconds,
        allowAmbiguous: mode == SubtitleRateCorrection.always,
      );
      if (suggestion == null) return _measured[key] = 1.0;

      final speed = clampSubtitleSpeed(
        suggestion.speed,
        min: ScopedPlayerPrefs.minimumSubtitleSpeed,
        max: ScopedPlayerPrefs.maximumSubtitleSpeed,
      );
      appLogger.i(
        'Subtitle rate: correcting to ${speed.toStringAsFixed(5)} '
        '(span ${suggestion.measuredRatio.toStringAsFixed(4)} of the video, '
        '${suggestion.certain ? 'past the end' : 'a known conversion'})',
      );
      return _measured[key] = speed;
    } catch (e, stackTrace) {
      appLogger.d('Subtitle rate: could not measure the subtitle file', error: e, stackTrace: stackTrace);
      return 1.0;
    }
  }

  /// Subtitle files are small; anything large enough to matter is not one.
  static const int _maxBytes = 4 * 1024 * 1024;

  static Future<String?> _fetchSubtitle(String uri) async {
    final response = await httpClient.get(uri);
    final data = response.data;
    if (data is! String || data.length > _maxBytes) return null;
    return data;
  }
}
