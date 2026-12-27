import 'package:bask/services/settings_service.dart';
import 'package:bask/services/viewer_subtitle_choices.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
  });

  test('remembers a pick for that item alone', () async {
    final picked = testMediaItem(id: 'a', serverId: 's');
    await ViewerSubtitleChoices.record(picked);

    expect(ViewerSubtitleChoices.has(picked), isTrue);
    expect(ViewerSubtitleChoices.has(testMediaItem(id: 'b', serverId: 's')), isFalse);
  });

  test('forgets the oldest picks past the limit', () async {
    await SettingsService.instance.write(SettingsService.viewerSubtitleChoices, {
      for (var i = 0; i < ViewerSubtitleChoices.maxEntries; i++) 's:old-$i': i,
    });
    final picked = testMediaItem(id: 'new', serverId: 's');
    await ViewerSubtitleChoices.record(picked);

    final stored = SettingsService.instance.read(SettingsService.viewerSubtitleChoices);
    expect(stored, hasLength(ViewerSubtitleChoices.maxEntries));
    expect(stored.containsKey('s:old-0'), isFalse);
    expect(ViewerSubtitleChoices.has(picked), isTrue);
  });
}
