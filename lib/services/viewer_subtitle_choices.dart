import '../media/media_item.dart';
import '../utils/app_logger.dart';
import 'settings_service.dart';

/// Items whose subtitle the viewer picked themselves.
///
/// The exact-match pass replaces the subtitle on screen without asking, which
/// is only welcome while nobody has expressed an opinion. Without a record of
/// the opinion it came back on every replay and put its own choice back over
/// the one made by hand.
abstract final class ViewerSubtitleChoices {
  static const int maxEntries = 500;

  static bool has(MediaItem item) =>
      SettingsService.instanceOrNull?.read(SettingsService.viewerSubtitleChoices).containsKey(item.globalKey) ?? false;

  /// Best-effort: failing to remember a pick must not fail the pick.
  static Future<void> record(MediaItem item) async {
    try {
      final settings = await SettingsService.getInstance();
      final entries = Map<String, int>.of(settings.read(SettingsService.viewerSubtitleChoices))
        ..[item.globalKey] = DateTime.now().millisecondsSinceEpoch;
      if (entries.length > maxEntries) {
        final oldestFirst = entries.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
        for (final entry in oldestFirst.take(entries.length - maxEntries)) {
          entries.remove(entry.key);
        }
      }
      await settings.write(SettingsService.viewerSubtitleChoices, entries);
    } catch (e) {
      appLogger.w('Could not remember the subtitle choice', error: e);
    }
  }
}
