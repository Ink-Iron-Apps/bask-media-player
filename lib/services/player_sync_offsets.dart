import 'package:flutter/foundation.dart';

import '../media/media_item.dart';
import '../mpv/mpv.dart';
import 'scoped_player_prefs.dart';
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

  int get audioMs => _audioMs;
  int get subtitleMs => _subtitleMs;
  double get subtitleSpeed => _subtitleSpeed;

  /// Whether the viewer picked [subtitleSpeed], including picking "normal".
  /// Automatic correction must leave it alone when they did.
  bool get subtitleSpeedChosen => _subtitleSpeedChosen;

  /// Make the player apply [item]'s scope-resolved offsets.
  ///
  /// Every item starts from its own resolved value, so a change made under
  /// "Don't save" stays with the item it was made on instead of following the
  /// player into the next episode (#2449). An offset the player already
  /// applies is not rewritten.
  Future<void> applyFor(MediaItem item) async {
    await _apply(audioProperty, ScopedPlayerPrefs.resolve(ScopedPlayerPrefs.audioSyncOffset, item));
    await _apply(subtitleProperty, ScopedPlayerPrefs.resolve(ScopedPlayerPrefs.subtitleSyncOffset, item));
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

  /// Run subtitles at the rate measured for the file on screen, 1.0 when it
  /// needs none. Returns whether anything changed.
  ///
  /// Not stored anywhere: the rate belongs to one subtitle file, and is
  /// measured again whenever that file is opened.
  Future<bool> applyMeasuredSubtitleSpeed(double speed) async {
    if (_subtitleSpeedChosen || sameSubtitleSpeed(speed, _subtitleSpeed)) return false;
    await _applySubtitleSpeed(speed);
    return true;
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
        if (_subtitleMs == offsetMs) return;
        _subtitleMs = offsetMs;
      default:
        throw ArgumentError.value(property, 'property', 'not a sync offset property');
    }
    notifyListeners();
  }
}
