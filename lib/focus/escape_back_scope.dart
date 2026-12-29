import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/video_mini_player.dart';
import '../utils/mini_player_navigation.dart';
import 'key_event_utils.dart';

/// Makes Escape and Alt+Left leave the current page when nothing on it took
/// the key.
///
/// Pages handle back on their focused control. Opened with a mouse, a page has
/// no focused control, so the key bubbled past every handler and did nothing.
/// This sits above [navigatorKey]'s navigator and sees what is left over.
class EscapeBackScope extends StatefulWidget {
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  const EscapeBackScope({super.key, required this.navigatorKey, required this.child});

  @override
  State<EscapeBackScope> createState() => _EscapeBackScopeState();
}

class _EscapeBackScopeState extends State<EscapeBackScope> {
  /// The key whose press started here. A release alone is not acted on: its
  /// press closed a dialog or a menu, and must not also leave the page.
  LogicalKeyboardKey? _pressed;

  bool _isBackChord(KeyEvent event) =>
      event.logicalKey == LogicalKeyboardKey.escape ||
      (event.logicalKey == LogicalKeyboardKey.arrowLeft && HardwareKeyboard.instance.isAltPressed);

  /// Dialogs, sheets and menus dismiss themselves, the root page has its own
  /// meaning for Escape, and a focused text field keeps its keys.
  bool get _canGoBack {
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null || isTextEditingFocused()) return false;
    if (isPlayerMinimizedOver(navigator)) return true;
    final top = topRouteOf(navigator);
    return top is PageRoute && !top.isFirst;
  }

  void _goBack() {
    final navigator = widget.navigatorKey.currentState!;
    if (isPlayerMinimizedOver(navigator)) {
      VideoMiniPlayerController.instance.expand();
      return;
    }
    // The page's own guard gets this as a system back would arrive, and must
    // not mistake it for a press already handled this frame.
    BackKeyCoordinator.clear();
    unawaited(navigator.maybePop().whenComplete(BackKeyCoordinator.markHandled));
  }

  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent) {
      _pressed = _isBackChord(event) && _canGoBack ? event.logicalKey : null;
      return _pressed == null ? KeyEventResult.ignored : KeyEventResult.handled;
    }
    if (_pressed != event.logicalKey) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      _pressed = null;
      if (_canGoBack) _goBack();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKeyEvent, child: widget.child);
}
