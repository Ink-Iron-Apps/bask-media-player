import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../media/media_item.dart';

/// The titles picked to be acted on together, in the order they were picked.
///
/// One per profile session rather than one per screen, so a selection can be
/// gathered from a library, a search and a show's episodes before it is used.
/// All of one server: a playlist or collection cannot hold titles of two.
class MediaSelection extends ChangeNotifier {
  final Map<String, MediaItem> _items = {};

  bool get isEmpty => _items.isEmpty;
  bool get isNotEmpty => _items.isNotEmpty;
  int get length => _items.length;
  List<MediaItem> get items => List.unmodifiable(_items.values);

  bool contains(MediaItem item) => _items.containsKey(item.globalKey);

  /// Adds [item], or takes it out again. Returns false, changing nothing, when
  /// it is on another server than the titles already picked.
  bool toggle(MediaItem item) {
    if (_items.remove(item.globalKey) == null) {
      if (_items.isNotEmpty && _items.values.first.serverId != item.serverId) return false;
      _items[item.globalKey] = item;
    }
    notifyListeners();
    return true;
  }

  void clear() {
    if (_items.isEmpty) return;
    _items.clear();
    notifyListeners();
  }
}

/// Whether the key that turns a click into a selection is held: Command on a
/// Mac, where Control and a click is a right-click, and Control elsewhere.
bool isSelectModifierPressed() => defaultTargetPlatform == TargetPlatform.macOS
    ? HardwareKeyboard.instance.isMetaPressed
    : HardwareKeyboard.instance.isControlPressed;
