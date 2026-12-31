import 'package:flutter/foundation.dart';

/// What this build of the app offers, decided when it is compiled.
abstract final class BuildFeatures {
  /// A build for Google Play, which installs its own updates and does not
  /// allow the permissions behind self-updating and shared storage.
  static const bool playStore = bool.fromEnvironment('PLAY_STORE');

  /// Whether Bask Media Server and the Bask account can be added.
  ///
  /// Off while that server is paused. A device already connected to one stays
  /// connected: this only decides what is offered.
  static bool get baskServer => debugBaskServerOverride ?? const bool.fromEnvironment('BASK_SERVER');

  @visibleForTesting
  static bool? debugBaskServerOverride;
}
