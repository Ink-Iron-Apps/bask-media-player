import 'package:flutter/widgets.dart';

/// Scrolls the list being used to its first or last item and focuses it, for
/// the Home and End keys. False when nothing here scrolls.
///
/// That is the list holding the focus, or failing one the largest on the page,
/// so the keys also work from the row of tabs above it.
bool focusScrollEdge({required bool end}) {
  final current = FocusManager.instance.primaryFocus;
  final scope = current is FocusScopeNode ? current : current?.enclosingScope;
  if (current == null || scope == null) return false;

  final list = _listOf(current) ?? _largestListIn(scope);
  if (list == null) return false;
  _settleAtEdge(list, scope, end: end, framesLeft: 5);
  return true;
}

ScrollableState? _listOf(FocusNode node) {
  final context = node.context;
  if (context == null || !context.mounted) return null;
  final list = Scrollable.maybeOf(context, axis: Axis.vertical);
  if (list == null || !list.position.hasContentDimensions) return null;
  // Scrolling the outside of a nested view only moves the bar above the list.
  final nested = list.context.findAncestorStateOfType<NestedScrollViewState>();
  if (nested != null && nested.outerController.positions.contains(list.position)) return null;
  return list.position.maxScrollExtent > list.position.minScrollExtent ? list : null;
}

ScrollableState? _largestListIn(FocusScopeNode scope) {
  ScrollableState? best;
  var bestArea = 0.0;
  for (final node in scope.traversalDescendants) {
    final list = _listOf(node);
    // A tab kept while another is shown is not laid out, and has no place.
    if (list == null || identical(list, best) || !node.rect.isFinite) continue;
    final size = (list.context.findRenderObject() as RenderBox?)?.size ?? Size.zero;
    if (size.width * size.height > bestArea) (best, bestArea) = (list, size.width * size.height);
  }
  return best;
}

/// Items are built as they come into view, so the end of a list can move away
/// once it is reached, and there is nothing to focus until a frame later.
void _settleAtEdge(ScrollableState list, FocusScopeNode scope, {required bool end, required int framesLeft}) {
  double edge() => end ? list.position.maxScrollExtent : list.position.minScrollExtent;
  list.position.jumpTo(edge());
  WidgetsBinding.instance
    ..addPostFrameCallback((_) {
      if (!list.mounted || !list.position.hasContentDimensions) return;
      if (framesLeft > 0 && (list.position.pixels - edge()).abs() > 1) {
        _settleAtEdge(list, scope, end: end, framesLeft: framesLeft - 1);
        return;
      }
      _outermostIn(list, scope, end: end)?.requestFocus();
    })
    ..scheduleFrame();
}

FocusNode? _outermostIn(ScrollableState list, FocusScopeNode scope, {required bool end}) {
  FocusNode? best;
  for (final node in scope.traversalDescendants) {
    if (node is FocusScopeNode || !node.canRequestFocus) continue;
    // The row focus is leaving is kept without being laid out, and has no place.
    final rect = node.rect;
    if (rect.isEmpty || !rect.isFinite) continue;
    if (!identical(_listOf(node), list)) continue;
    if (best == null) {
      best = node;
      continue;
    }
    final down = node.rect.top - best.rect.top;
    final across = node.rect.left - best.rect.left;
    final further = down.abs() > 1 ? down : across;
    if (end ? further > 0 : further < 0) best = node;
  }
  return best;
}
