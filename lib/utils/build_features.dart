import 'package:flutter/foundation.dart';

/// What this build of the app offers, decided when it is compiled.
abstract final class BuildFeatures {
  /// A build for Google Play, which installs its own updates and does not
  /// allow the permissions behind self-updating and shared storage.
  static const bool playStore = bool.fromEnvironment('PLAY_STORE');

  /// Whether Bask Media Server and the Bask account can be used.
  ///
  /// Off while that server is paused. Nothing offers to add one, and a sign-in
  /// a device already has is ignored but kept.
  static bool get baskServer => debugBaskServerOverride ?? const bool.fromEnvironment('BASK_SERVER');

  @visibleForTesting
  static bool? debugBaskServerOverride;

  /// Whether Trakt, MyAnimeList, AniList, Simkl, MDBList and Discord can be
  /// used.
  ///
  /// Off until Bask has its own registration with each: the ones in the source
  /// belong to Plezy, whose TRADEMARKS.md keeps them from published forks.
  /// Accounts already linked are ignored but kept.
  static bool get trackers => debugTrackersOverride ?? const bool.fromEnvironment('TRACKERS');

  @visibleForTesting
  static bool? debugTrackersOverride;
}
