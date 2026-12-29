import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../focus/dpad_navigator.dart';
import '../i18n/strings.g.dart';
import '../providers/media_selection.dart';
import '../theme/mono_tokens.dart';
import '../utils/platform_detector.dart';
import 'app_icon.dart';
import 'music/mini_player.dart';
import 'overlay_sheet.dart';
import '../utils/mini_player_navigation.dart';

/// Says how many titles are picked, what to do with them, and lets go of them.
///
/// Mounted above the profile navigator like the mini-player: the picked titles
/// may be on another screen or scrolled out of sight, and a selection nobody
/// can see is one that gets acted on by accident. Escape lets go too, while
/// the bar is up and nothing is open over the screen.
class MediaSelectionBar extends StatefulWidget {
  const MediaSelectionBar({super.key});

  @override
  State<MediaSelectionBar> createState() => _MediaSelectionBarState();
}

class _MediaSelectionBarState extends State<MediaSelectionBar> {
  late final MediaSelection _selection = context.read<MediaSelection>();
  late final MusicUiRouteObserver _routes = context.read<MusicUiRouteObserver>();

  bool get _visible =>
      _selection.isNotEmpty &&
      !_routes.suppress.value &&
      !_routes.popupOpen.value &&
      OverlaySheetController.openSheetCount.value == 0;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape || !_visible) return false;
    // A right-click menu opens above this navigator, so [_visible] cannot see
    // it. Escape closes the menu; the titles stay picked.
    final root = Navigator.maybeOf(context, rootNavigator: true);
    if (root != null && topRouteOf(root) is PopupRoute) return false;
    // The same press would also take the viewer back a screen on release.
    BackKeyUpSuppressor.suppressBackUntilKeyUp();
    _selection.clear();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _selection,
        _routes.suppress,
        _routes.popupOpen,
        OverlaySheetController.openSheetCount,
      ]),
      builder: (context, _) {
        if (!_visible) return const SizedBox.shrink();
        final insets = context.watch<MiniPlayerInsetController>();
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final base = insets.bottomInset > 0 ? insets.bottomInset : safeBottom;
        final theme = Theme.of(context);
        final tk = tokens(context);
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 0, 12, 16 + base + insets.overlayHeight),
            child: Material(
              color: tk.surface,
              elevation: 6,
              borderRadius: BorderRadius.circular(tk.radiusLg),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(t.selection.count(count: _selection.length), style: theme.textTheme.titleSmall),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        PlatformDetector.isDesktopOS() ? t.selection.hintPointer : t.selection.hintTouch,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: tk.textMuted),
                      ),
                    ),
                    // No tooltip: there is no Overlay above the navigator to
                    // show one in.
                    IconButton(
                      onPressed: _selection.clear,
                      icon: AppIcon(Symbols.close_rounded, semanticLabel: t.selection.clear),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
