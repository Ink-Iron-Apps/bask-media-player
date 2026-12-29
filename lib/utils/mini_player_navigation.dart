import 'package:flutter/material.dart';

import '../services/video_mini_player.dart';
import 'video_player_navigation.dart';

/// The topmost route of [navigator], without popping anything.
Route<dynamic>? topRouteOf(NavigatorState navigator) {
  Route<dynamic>? top;
  navigator.popUntil((route) {
    top = route;
    return true;
  });
  return top;
}

/// Whether the player is still the top route but only shows in the corner, so
/// the page the viewer sees is the one beneath it.
bool isPlayerMinimizedOver(NavigatorState navigator) =>
    VideoMiniPlayerController.instance.isActive && topRouteOf(navigator)?.settings.name == kVideoPlayerRouteName;

/// Leave the page of [context] while the minimised player's route sits above
/// it. A pop would take the player instead, and end the film the viewer put
/// aside. Returns false when that is not the situation.
bool leavePageUnderMiniPlayer(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive || route.isFirst || route.isCurrent) return false;
  final navigator = Navigator.of(context);
  if (!isPlayerMinimizedOver(navigator)) return false;
  navigator.removeRoute(route);
  return true;
}
