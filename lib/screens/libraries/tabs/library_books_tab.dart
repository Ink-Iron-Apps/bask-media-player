import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../focus/focusable_wrapper.dart';
import '../../../i18n/strings.g.dart';
import '../../../media/audiobook.dart';
import '../../../media/ids.dart';
import '../../../media/media_backend.dart';
import '../../../media/media_item.dart';
import '../../../media/media_kind.dart';
import '../../../media/media_server_client.dart';
import '../../../mixins/grid_focus_node_mixin.dart';
import '../../../mixins/library_tab_focus_mixin.dart';
import '../../../services/plex_client.dart';
import '../../../theme/mono_tokens.dart';
import '../../../utils/media_image_helper.dart';
import '../../../utils/music_navigation.dart';
import '../../../utils/platform_detector.dart';
import '../../../utils/provider_extensions.dart';
import '../../../widgets/nested_tab_scrollbar.dart';
import '../../../widgets/optimized_media_image.dart';
import '../../main_screen.dart';
import 'base_library_tab.dart';

/// The books of an audiobook library: those part-way through first, then all
/// of them by author.
class LibraryBooksTab extends BaseLibraryTab<Audiobook> {
  const LibraryBooksTab({
    super.key,
    required super.library,
    super.onDataLoaded,
    super.isActive,
    super.suppressAutoFocus,
    super.onBack,
  });

  @override
  State<LibraryBooksTab> createState() => _LibraryBooksTabState();
}

class _LibraryBooksTabState extends BaseLibraryTabState<Audiobook, LibraryBooksTab>
    with GridFocusNodeMixin, LibraryTabFocusMixin {
  static const double _gap = 12;
  static const double _inset = 16;
  static const double _maxTileWidth = 190;
  static const int _minColumns = 2;

  /// Room under a cover for two lines of title and one of author.
  static const double _captionHeight = 68;

  /// How many of [items], from the front, are the books being listened to.
  /// Each of them is there a second time among all the books.
  int _listening = 0;

  @override
  String get focusNodeDebugLabel => 'books_first_item';

  @override
  int get itemCount => items.length;

  @override
  IconData get emptyIcon => Symbols.headphones_rounded;

  @override
  String get emptyMessage => t.audiobooks.none;

  @override
  String get errorContext => t.libraries.tabs.books;

  @override
  Future<void> loadItems() => runLoadTransaction(() async {
    final client = getMediaClientForLibrary();
    if (client is! PlexClient) return const <Audiobook>[];
    final books = await client.fetchAudiobooks(widget.library.id);
    final listening = books.where((book) => book.started).toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _listening = listening.length;
    return [...listening, ...sortedByAuthor(books)];
  });

  @override
  void dispose() {
    disposeGridFocusNodes();
    super.dispose();
  }

  void _focusTile(int index) {
    final node = index == 0 ? firstItemFocusNode : getGridItemFocusNode(index, prefix: 'book');
    if (node.context != null) {
      node.requestFocus();
      return;
    }
    // Not built yet: the grid realizes the next row as focus scrolls to it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) node.requestFocus();
    });
  }

  Future<void> _open(Audiobook book) async {
    await navigateToAudiobook(
      context,
      MediaItem(
        id: book.key,
        backend: MediaBackend.plex,
        kind: MediaKind.album,
        title: book.title,
        parentId: book.authorKey,
        parentTitle: book.author,
        year: book.year,
        thumbPath: book.thumbPath,
        libraryId: widget.library.id,
        serverId: widget.library.serverId,
        serverName: widget.library.serverName,
      ),
    );
    // The place in it has most likely moved.
    if (mounted) await loadItems();
  }

  @override
  Widget buildContent(List<Audiobook> items) {
    final client = context.tryGetMediaClientForServer(serverIdOrNull(widget.library.serverId));
    final captionHeight = MediaQuery.textScalerOf(context).scale(_captionHeight);
    return NestedTabScrollbar(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth - _inset * 2;
          final columns = math.max(_minColumns, ((width + _gap) / (_maxTileWidth + _gap)).ceil());
          final tileWidth = (width - _gap * (columns - 1)) / columns;
          return CustomScrollView(
            // Let the focus border and scale draw past the scroll bounds.
            clipBehavior: Clip.none,
            slivers: [
              SliverOverlapInjector(handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context)),
              for (final (start, end, title) in [
                if (_listening > 0) (0, _listening, t.audiobooks.continueListening),
                (_listening, items.length, t.audiobooks.allBooks),
              ]) ...[
                if (_listening > 0)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(_inset, 12, _inset, 0),
                    sliver: SliverToBoxAdapter(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
                  ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(_inset, 8, _inset, 16),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisSpacing: _gap,
                      crossAxisSpacing: _gap,
                      mainAxisExtent: tileWidth + captionHeight,
                    ),
                    itemCount: end - start,
                    itemBuilder: (context, index) => _buildTile(items, start + index, columns: columns, client: client),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  /// Explicit D-pad moves, as the other library grids use: framework
  /// traversal scrolls through the NestedScrollView coordinator and can snap
  /// the inner list back to the top on UP.
  Widget _buildTile(List<Audiobook> items, int index, {required int columns, required MediaServerClient? client}) {
    final book = items[index];
    final inListening = index < _listening;
    final start = inListening ? 0 : _listening;
    final end = inListening ? _listening : items.length;
    final column = (index - start) % columns;

    int? above() {
      if (index - columns >= start) return index - columns;
      if (start == 0) return null;
      // Up out of all the books, to the last row of those being listened to.
      final lastRow = (_listening - 1) ~/ columns * columns;
      return math.min(lastRow + column, _listening - 1);
    }

    int? below() {
      final lastRow = (end - start - 1) ~/ columns;
      if ((index - start) ~/ columns < lastRow) return math.min(index + columns, end - 1);
      return end == items.length ? null : math.min(end + column, items.length - 1);
    }

    final up = above();
    final down = below();
    return _BookTile(
      key: ValueKey((inListening, book.key)),
      book: book,
      client: client,
      focusNode: focusNodeForIndex(index, firstItemFocusNode, prefix: 'book', itemIdentity: (inListening, book.key)),
      onOpen: () => _open(book),
      onNavigateUp: up == null ? widget.onBack : () => _focusTile(up),
      onNavigateDown: down == null ? _ignore : () => _focusTile(down),
      onNavigateLeft: column == 0 ? () => MainScreenFocusScope.focusSidebarOf(context) : () => _focusTile(index - 1),
      onNavigateRight: column == columns - 1 || index == end - 1 ? _ignore : () => _focusTile(index + 1),
      onBack: widget.onBack,
      onFocusChange: (hasFocus) => trackGridItemFocus(index, hasFocus),
    );
  }

  /// Keeps focus on a grid edge instead of letting traversal wander off it.
  static void _ignore() {}
}

class _BookTile extends StatelessWidget {
  const _BookTile({
    super.key,
    required this.book,
    required this.client,
    required this.focusNode,
    required this.onOpen,
    required this.onNavigateUp,
    required this.onNavigateDown,
    required this.onNavigateLeft,
    required this.onNavigateRight,
    required this.onBack,
    required this.onFocusChange,
  });

  final Audiobook book;
  final MediaServerClient? client;
  final FocusNode focusNode;
  final VoidCallback onOpen;
  final VoidCallback? onNavigateUp;
  final VoidCallback onNavigateDown;
  final VoidCallback onNavigateLeft;
  final VoidCallback onNavigateRight;
  final VoidCallback? onBack;
  final ValueChanged<bool> onFocusChange;

  @override
  Widget build(BuildContext context) {
    final tk = tokens(context);
    final textTheme = Theme.of(context).textTheme;
    return FocusableWrapper(
      focusNode: focusNode,
      semanticLabel: '${book.title}, ${book.author}',
      semanticValue: book.finished ? t.audiobooks.finished : null,
      includeFocusSemantics: !PlatformDetector.isTV() || MediaQuery.accessibleNavigationOf(context),
      borderRadius: tk.radiusSm,
      onSelect: onOpen,
      onNavigateUp: onNavigateUp,
      onNavigateDown: onNavigateDown,
      onNavigateLeft: onNavigateLeft,
      onNavigateRight: onNavigateRight,
      onBack: onBack,
      onFocusChange: onFocusChange,
      useComfortableZone: !PlatformDetector.isTV(), // Always center on TV
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          excludeFromSemantics: true,
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(tk.radiusSm),
          onTap: onOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 1,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(tk.radiusSm),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      OptimizedMediaImage(
                        client: client,
                        imagePath: book.thumbPath,
                        imageType: ImageType.square,
                        fallbackIcon: Symbols.headphones_rounded,
                      ),
                      if (book.started)
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: LinearProgressIndicator(value: book.fraction, minHeight: 4),
                        ),
                      if (book.finished)
                        const Align(
                          alignment: Alignment.topRight,
                          child: Padding(
                            padding: EdgeInsets.all(6),
                            child: Icon(Symbols.check_circle_rounded, fill: 1, color: Colors.white),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.2),
              ),
              Flexible(
                child: Text(
                  book.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(color: tk.textMuted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
