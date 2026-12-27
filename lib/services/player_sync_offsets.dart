import 'package:flutter/foundation.dart';

import '../media/media_item.dart';
import '../media/media_item_types.dart';
import '../mpv/mpv.dart';
import '../models/player_setting_scope.dart';
import 'scoped_player_prefs.dart';
import 'settings_service.dart';
import 'subtitle_rate_detector.dart';

/// The audio and subtitle sync offsets one video [Player] is applying, in
/// milliseconds, and the rate it runs subtitles at.
///
/// Both backends keep these properties across an in-place item swap,
/// so the native value outlives the item it was tuned for — and under the
/// "Don't save" scope it is stored nowhere else. This record, not the stored
/// pref, is what the player UI shows and what an item change compares against.
///
/// Attached to the player instance: a new player starts with no delay, and
/// the record goes away with the player.
final class PlayerSyncOffsets extends ChangeNotifier {
  PlayerSyncOffsets._(this._player);

  factory PlayerSyncOffsets.of(Player player) => _byPlayer[player] ??= PlayerSyncOffsets._(player);

  static final Expando<PlayerSyncOffsets> _byPlayer = Expando<PlayerSyncOffsets>('PlayerSyncOffsets');

  static const audioProperty = 'audio-delay';
  static const subtitleProperty = 'sub-delay';
  static const subtitleSpeedProperty = 'sub-speed';

  final Player _player;
  int _audioMs = 0;
  int _subtitleMs = 0;
  double _subtitleSpeed = 1.0;
  bool _subtitleSpeedChosen = false;
  bool _subtitleOffsetChosen = false;

  /// The offset the stored settings give this item, which a measured one
  /// replaces while its subtitle file is on screen.
  int _storedSubtitleMs = 0;

  int get audioMs => _audioMs;
  int get subtitleMs => _subtitleMs;
  double get subtitleSpeed => _subtitleSpeed;

  /// Whether the viewer picked [subtitleSpeed], including picking "normal".
  /// Automatic correction must leave it alone when they did.
  bool get subtitleSpeedChosen => _subtitleSpeedChosen;

  /// Whether a measured timing may be applied: not once the viewer has set
  /// either value by hand for what is playing. An offset stored for a whole
  /// show does not count, since it was made for another episode's file.
  bool get acceptsMeasuredTiming => !_subtitleSpeedChosen && !_subtitleOffsetChosen;

  /// Make the player apply [item]'s scope-resolved offsets.
  ///
  /// Every item starts from its own resolved value, so a change made under
  /// "Don't save" stays with the item it was made on instead of following the
  /// player into the next episode (#2449). An offset the player already
  /// applies is not rewritten.
  Future<void> applyFor(MediaItem item) async {
    await _apply(audioProperty, ScopedPlayerPrefs.resolve(ScopedPlayerPrefs.audioSyncOffset, item));
    _storedSubtitleMs = ScopedPlayerPrefs.resolve(ScopedPlayerPrefs.subtitleSyncOffset, item);
    await _apply(subtitleProperty, _storedSubtitleMs);
    _subtitleOffsetChosen =
        _storedSubtitleMs != 0 &&
        !(item.isEpisode && SettingsService.instance.read(SettingsService.syncOffsetScope) == PlayerSettingScope.title);
    _subtitleSpeedChosen = ScopedPlayerPrefs.hasStored(ScopedPlayerPrefs.subtitleSpeed, item);
    await _applySubtitleSpeed(ScopedPlayerPrefs.resolve(ScopedPlayerPrefs.subtitleSpeed, item));
  }

  /// Run subtitles at a rate the viewer picked.
  ///
  /// [chosen] false hands the rate back to automatic correction.
  Future<void> chooseSubtitleSpeed(double speed, {bool chosen = true}) async {
    _subtitleSpeedChosen = chosen;
    await _applySubtitleSpeed(speed);
  }

  /// Show the file on screen with the timing measured for it, or with null
  /// go back to the stored offset.
  ///
  /// Not stored under the item: the timing belongs to one subtitle file.
  Future<void> applyMeasuredSubtitleTiming(({double speed, int delayMs})? timing) async {
    if (!acceptsMeasuredTiming) return;
    await _applySubtitleSpeed(timing?.speed ?? 1.0);
    await _apply(subtitleProperty, timing?.delayMs ?? _storedSubtitleMs);
    _subtitleOffsetChosen = false;
  }

  /// Let a measurement decide again, after a subtitle change made whatever
  /// the viewer had set belong to another file.
  void acceptMeasuredTiming() {
    _subtitleSpeedChosen = false;
    _subtitleOffsetChosen = false;
  }

  Future<void> _applySubtitleSpeed(double speed) async {
    if (sameSubtitleSpeed(speed, _subtitleSpeed)) return;
    final previous = _subtitleSpeed;
    // Recorded before the write so a second caller compares against the value
    // on its way to the player rather than the one it replaces.
    _subtitleSpeed = speed;
    try {
      await _player.setProperty(subtitleSpeedProperty, speed.toStringAsFixed(5));
    } catch (_) {
      _subtitleSpeed = previous;
      rethrow;
    }
    notifyListeners();
  }

  Future<void> _apply(String property, int offsetMs) async {
    final applied = property == audioProperty ? _audioMs : _subtitleMs;
    if (offsetMs == applied) return;
    await _player.setProperty(property, (offsetMs / 1000.0).toString());
    recordApplied(property, offsetMs);
  }

  /// Record an offset the caller has already written to the player.
  void recordApplied(String property, int offsetMs) {
    switch (property) {
      case audioProperty:
        if (_audioMs == offsetMs) return;
        _audioMs = offsetMs;
      case subtitleProperty:
        _subtitleOffsetChosen = true;
        if (_subtitleMs == offsetMs) return;
        _subtitleMs = offsetMs;
      default:
        throw ArgumentError.value(property, 'property', 'not a sync offset property');
    }
    notifyListeners();
  }
}
