import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../i18n/strings.g.dart';
import '../media/media_item.dart';
import '../providers/media_selection.dart';
import '../theme/mono_tokens.dart';
import '../utils/snackbar_helper.dart';

/// Lets [item] be picked into the [MediaSelection], and marks it once it is.
///
/// A click with the modifier key held picks it. So does a tap once something
/// is picked, for a touch screen, which has no such key. Either wins over
/// everything inside [child], whose own links and buttons would otherwise
/// open the title instead. Scrolling and holding are left alone.
class MediaSelectionRegion extends StatelessWidget {
  const MediaSelectionRegion({super.key, required this.item, required this.child});

  final MediaItem item;
  final Widget child;

  static bool _picks(MediaSelection selection, PointerDownEvent event) => switch (event.kind) {
    PointerDeviceKind.touch || PointerDeviceKind.stylus => selection.isNotEmpty,
    _ => isSelectModifierPressed(),
  };

  @override
  Widget build(BuildContext context) {
    final selection = context.read<MediaSelection>();
    final selected = context.select<MediaSelection, bool>((selection) => selection.contains(item));
    final colors = Theme.of(context).colorScheme;
    return RawGestureDetector(
      excludeFromSemantics: true,
      gestures: {
        _PickRecognizer: GestureRecognizerFactoryWithHandlers<_PickRecognizer>(
          _PickRecognizer.new,
          (recognizer) => recognizer
            ..allows = ((event) => _picks(selection, event))
            ..onPick = () => toggleSelected(context, item),
        ),
      },
      child: Semantics(
        selected: selected ? true : null,
        child: CustomPaint(
          foregroundPainter: selected
              ? _SelectedPainter(color: colors.primary, onColor: colors.onPrimary, radius: tokens(context).radiusSm)
              : null,
          child: child,
        ),
      ),
    );
  }
}

/// Adds or removes [item], saying so when it cannot join the ones picked.
void toggleSelected(BuildContext context, MediaItem item) {
  if (!context.read<MediaSelection>().toggle(item)) showAppSnackBar(context, t.selection.oneServer);
}

/// A tap that outranks the ones inside it. It joins the arena after them, so
/// it has to claim the gesture on release instead of waiting to be given it.
class _PickRecognizer extends PrimaryPointerGestureRecognizer {
  bool Function(PointerDownEvent event)? allows;
  VoidCallback? onPick;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      event.buttons == kPrimaryButton && (allows?.call(event) ?? false) && super.isPointerAllowed(event);

  @override
  void handlePrimaryPointer(PointerEvent event) {
    if (event is PointerUpEvent) {
      resolve(GestureDisposition.accepted);
      final onPick = this.onPick;
      if (onPick != null) invokeCallback<void>('onPick', onPick);
    } else if (event is PointerCancelEvent) {
      resolve(GestureDisposition.rejected);
    }
  }

  @override
  String get debugDescription => 'pick';
}

class _SelectedPainter extends CustomPainter {
  const _SelectedPainter({required this.color, required this.onColor, required this.radius});

  final Color color;
  final Color onColor;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final shape = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    canvas
      ..drawRRect(shape, Paint()..color = color.withValues(alpha: 0.22))
      ..drawRRect(
        shape.deflate(1.5),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );

    const badge = Offset(18, 18);
    canvas
      ..drawCircle(badge, 11, Paint()..color = color)
      ..drawPath(
        Path()
          ..moveTo(badge.dx - 5, badge.dy)
          ..lineTo(badge.dx - 1.5, badge.dy + 3.5)
          ..lineTo(badge.dx + 5, badge.dy - 4),
        Paint()
          ..color = onColor
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 2.5,
      );
  }

  @override
  bool shouldRepaint(_SelectedPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.onColor != onColor || oldDelegate.radius != radius;
}
