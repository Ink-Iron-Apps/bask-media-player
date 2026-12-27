import 'package:flutter_test/flutter_test.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/models/player_setting_scope.dart';
import 'package:bask/mpv/mpv.dart';
import 'package:bask/services/player_sync_offsets.dart';
import 'package:bask/services/scoped_player_prefs.dart';
import 'package:bask/services/settings_service.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

void main() {
  late SettingsService settings;
  late _RecordingPlayer player;
  late PlayerSyncOffsets offsets;

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    settings = await SettingsService.getInstance();
    player = _RecordingPlayer();
    offsets = PlayerSyncOffsets.of(player);
  });

  MediaItem episode(String id, {String series = 'show-1'}) =>
      testMediaItem(id: id, kind: MediaKind.episode, grandparentId: series, serverId: 'server-a');

  test('a "Don\'t save" offset stays with the episode it was set on (#2449)', () async {
    await settings.write(SettingsService.syncOffsetScope, PlayerSettingScope.off);
    await offsets.applyFor(episode('ep-1'));
    expect(player.writes, isEmpty, reason: 'a new player already applies no delay');

    // What SyncOffsetControl does when the viewer nudges the subtitles.
    await player.setProperty(PlayerSyncOffsets.subtitleProperty, '0.5');
    offsets.recordApplied(PlayerSyncOffsets.subtitleProperty, 500);

    // The next episode reuses the player, whose sub-delay survives the swap.
    await offsets.applyFor(episode('ep-2'));

    expect(player.writes.last, ('sub-delay', '0.0'));
    expect(offsets.subtitleMs, 0);
  });

  test('a per-show offset carries to the next episode without a rewrite and clears for another title', () async {
    await settings.write(SettingsService.syncOffsetScope, PlayerSettingScope.title);
    await ScopedPlayerPrefs.write(ScopedPlayerPrefs.subtitleSyncOffset, episode('ep-1'), -400);

    await offsets.applyFor(episode('ep-1'));
    expect(player.writes, [('sub-delay', '-0.4')]);

    await offsets.applyFor(episode('ep-2'));
    expect(player.writes, hasLength(1), reason: 'the player already applies this show\'s offset');
    expect(offsets.subtitleMs, -400);

    await offsets.applyFor(testMediaItem(id: 'movie-1', serverId: 'server-a'));
    expect(player.writes.last, ('sub-delay', '0.0'));
    expect(offsets.subtitleMs, 0);
  });

  test('a measured timing stays with its file and does not follow the player to the next item', () async {
    await offsets.applyFor(episode('ep-1'));
    await offsets.applyMeasuredSubtitleTiming((speed: 1.0427, delayMs: -6100));
    expect(player.writes, [('sub-speed', '1.04270'), ('sub-delay', '-6.1')]);

    await offsets.applyFor(episode('ep-2'));

    expect((offsets.subtitleSpeed, offsets.subtitleMs), (1.0, 0));
    expect(player.writes.skip(2), unorderedEquals([('sub-speed', '1.00000'), ('sub-delay', '0.0')]));
  });

  test('a rate the viewer picked is not overruled, including normal', () async {
    await offsets.applyFor(episode('ep-1'));
    await offsets.applyMeasuredSubtitleTiming((speed: 1.0427, delayMs: 0));
    await ScopedPlayerPrefs.write(ScopedPlayerPrefs.subtitleSpeed, episode('ep-1'), 1.0);
    await offsets.chooseSubtitleSpeed(1.0);

    await offsets.applyMeasuredSubtitleTiming((speed: 1.0427, delayMs: 0));
    expect(offsets.subtitleSpeed, 1.0);

    await offsets.applyFor(episode('ep-1'));
    expect(offsets.subtitleSpeedChosen, isTrue, reason: 'normal was stored for this title');
    await offsets.applyFor(episode('ep-9', series: 'show-2'));
    expect(offsets.subtitleSpeedChosen, isFalse);
  });

  test('an offset set by hand is not overruled until the subtitle changes', () async {
    await offsets.applyFor(episode('ep-1'));
    offsets.recordApplied(PlayerSyncOffsets.subtitleProperty, 500);

    await offsets.applyMeasuredSubtitleTiming((speed: 1.0, delayMs: -6100));
    expect(offsets.subtitleMs, 500);

    offsets.acceptMeasuredTiming();
    await offsets.applyMeasuredSubtitleTiming((speed: 1.0, delayMs: -6100));
    expect(offsets.subtitleMs, -6100);
  });

  test('an offset stored for a show gives way to one measured for the episode, and comes back without it', () async {
    await settings.write(SettingsService.syncOffsetScope, PlayerSettingScope.title);
    await ScopedPlayerPrefs.write(ScopedPlayerPrefs.subtitleSyncOffset, episode('ep-1'), 900);
    await offsets.applyFor(episode('ep-2'));
    expect(offsets.subtitleMs, 900);

    await offsets.applyMeasuredSubtitleTiming((speed: 1.0, delayMs: 0));
    expect(offsets.subtitleMs, 0);
    await offsets.applyMeasuredSubtitleTiming(null);
    expect(offsets.subtitleMs, 900);
  });

  test('an offset stored for a film stands', () async {
    await settings.write(SettingsService.syncOffsetScope, PlayerSettingScope.title);
    final film = testMediaItem(id: 'movie-1', serverId: 'server-a');
    await ScopedPlayerPrefs.write(ScopedPlayerPrefs.subtitleSyncOffset, film, 900);
    await offsets.applyFor(film);
    expect(offsets.acceptsMeasuredTiming, isFalse);
  });
}

class _RecordingPlayer implements Player {
  final List<(String, String)> writes = [];

  @override
  Future<void> setProperty(String name, String value) async => writes.add((name, value));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
