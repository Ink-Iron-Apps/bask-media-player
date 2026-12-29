import 'package:flutter/widgets.dart';

/// Where keyboard navigation should start after the pointer scrolled away from
/// whatever is focused, or null when it can carry on from there.
///
/// Focus does not follow a mouse wheel. The first arrow key would then move on
/// from an item far above, and drag the page back to it; or, once that item
/// has scrolled out of the list altogether, start over at the first one.
FocusNode? focusTargetAfterPointerScroll() {
  final current = FocusManager.instance.primaryFocus;
  if (current == null) return null;
  final scope = current is FocusScopeNode ? current : current.enclosingScope;
  if (scope == null) return null;

  if (current is! FocusScopeNode) {
    final viewport = _verticalViewportOf(current);
    // Not in anything that scrolls, or still in sight.
    if (viewport == null || viewport.bounds.overlaps(current.rect)) return null;
  }

  FocusNode? best;
  _Viewport? bestViewport;
  for (final node in scope.traversalDescendants) {
    if (node is FocusScopeNode || !node.canRequestFocus) continue;
    final viewport = _verticalViewportOf(node);
    if (viewport == null || !viewport.scrolled) continue;
    final rect = node.rect;
    if (rect.isEmpty || !viewport.bounds.contains(rect.center)) continue;
    if (best == null || bestViewport == null) {
      (best, bestViewport) = (node, viewport);
      continue;
    }
    // The page itself, rather than a sidebar that also happens to scroll.
    if (viewport.area != bestViewport.area) {
      if (viewport.area > bestViewport.area) (best, bestViewport) = (node, viewport);
      continue;
    }
    final lower = rect.top - best.rect.top;
    if (lower < -1 || (lower.abs() <= 1 && rect.left < best.rect.left)) (best, bestViewport) = (node, viewport);
  }
  return best;
}

class _Viewport {
  const _Viewport(this.bounds, {required this.scrolled});

  final Rect bounds;
  final bool scrolled;

  double get area => bounds.width * bounds.height;
}

_Viewport? _verticalViewportOf(FocusNode node) {
  final context = node.context;
  if (context == null || !context.mounted) return null;
  final scrollable = Scrollable.maybeOf(context, axis: Axis.vertical);
  final box = scrollable?.context.findRenderObject();
  if (scrollable == null || box is! RenderBox || !box.hasSize) return null;
  final position = scrollable.position;
  return _Viewport(
    MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size),
    scrolled: position.hasPixels && position.pixels > position.minScrollExtent,
  );
}
