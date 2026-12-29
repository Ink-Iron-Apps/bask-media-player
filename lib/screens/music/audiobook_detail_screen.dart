import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focus_theme.dart';
import '../../focus/focusable_action_bar.dart';
import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../media/audiobook.dart';
import '../../media/ids.dart';
import '../../media/media_item.dart';
import '../../mixins/grid_focus_node_mixin.dart';
import '../../services/music/music_playback_service.dart';
import '../../services/plex_client.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/formatters.dart';
import '../../utils/media_image_helper.dart';
import '../../utils/music_navigation.dart';
import '../../utils/provider_extensions.dart';
import '../../utils/snackbar_helper.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/desktop_app_bar.dart';
import '../../widgets/media_context_menu.dart';
import '../../widgets/music/mini_player.dart';
import '../../widgets/music/music_actions.dart';
import '../../widgets/music/music_detail_header.dart';
import '../../widgets/optimized_media_image.dart';
import '../base_media_list_detail_screen.dart';
import '../focusable_detail_screen_mixin.dart';

/// The page of one audiobook: what it is, how far in the listener has got,
/// and its chapters. The book plays through the music session with its files
/// as the queue; the server turns the place in a file into one in the book.
class AudiobookDetailScreen extends StatefulWidget {
  /// The book as the album it is on the server.
  final MediaItem album;

  const AudiobookDetailScreen({super.key, required this.album});

  @override
  State<AudiobookDetailScreen> createState() => _AudiobookDetailScreenState();
}

class _AudiobookDetailScreenState extends BaseMediaListDetailScreen<AudiobookDetailScreen>
    with
        GridFocusNodeMixin<AudiobookDetailScreen>,
        FocusableDetailScreenMixin<AudiobookDetailScreen>,
        StandardItemLoader<AudiobookDetailScreen> {
  final GlobalKey<MediaContextMenuState> _contextMenuKey = GlobalKey<MediaContextMenuState>();
  Audiobook? _book;

  @override
  Object get mediaItem => widget.album;

  @override
  String get title => widget.album.displayTitle;

  @override
  String get emptyMessage => t.audiobooks.noFiles;

  @override
  bool get hasItems => _chapters.isNotEmpty;

  /// The book's chapters, or its files where the server knows of none.
  List<AudiobookChapter> get _chapters {
    final book = _book;
    if (book == null || items.isEmpty) return const [];
    if (book.chapters.isNotEmpty) return book.chapters;
    final titles = {for (final track in items) track.id: track.displayTitle};
    return [
      for (final file in book.files)
        AudiobookChapter(title: titles[file.key] ?? '', start: file.start, end: file.start + file.duration),
    ];
  }

  @override
  Future<List<MediaItem>> fetchItems() async {
    final client = mediaClient as PlexClient;
    final (book, tracks) = await (
      client.fetchAudiobook(widget.album.id),
      client.fetchAlbumTracks(widget.album.id),
    ).wait;
    _book = book;
    return tracks;
  }

  @override
  void dispose() {
    disposeFocusResources();
    super.dispose();
  }

  /// Where this book is being played from right now, or null when it is not
  /// what the player holds.
  Duration? _playingPlace(MusicPlaybackService service) {
    final track = service.currentTrack;
    if (service.playContext?.kind != MusicPlayContextKind.audiobook || track == null) return null;
    if (track.serverId != widget.album.serverId) return null;
    for (final file in _book?.files ?? const <AudiobookFile>[]) {
      if (file.key == track.id) return file.start + service.position;
    }
    return null;
  }

  Future<void> _resume() async {
    final book = _book;
    if (book == null) return;
    final service = context.read<MusicPlaybackService>();
    if (_playingPlace(service) != null) {
      await service.play();
      if (mounted) await openNowPlaying(context);
      return;
    }
    await _playFrom(book.finished ? Duration.zero : book.place);
  }

  Future<void> _playFrom(Duration place) async {
    final at = _book?.locate(place);
    final track = at == null ? null : items.where((track) => track.id == at.file.key).firstOrNull;
    if (at == null || track == null) {
      showAppSnackBar(context, emptyMessage);
      return;
    }
    final service = context.read<MusicPlaybackService>();
    await playTracks(
      context,
      tracks: items,
      startTrack: track,
      playContext: MusicPlayContext(title: widget.album.displayTitle, kind: MusicPlayContextKind.audiobook),
      initialPosition: at.offset,
    );
    // Left on by an album, repeating would keep a book from ever ending.
    service.setRepeatMode(MusicRepeatMode.off);
  }

  Future<void> _setFinished(bool finished) async {
    try {
      await (mediaClient as PlexClient).setAudiobookFinished(widget.album.id, finished: finished);
      if (mounted) await loadItems();
    } catch (error, stackTrace) {
      appLogger.w('Failed to change audiobook ${widget.album.id}', error: error, stackTrace: stackTrace);
      if (mounted) showErrorSnackBar(context, t.audiobooks.changeFailed);
    }
  }

  FocusableAction _overflowAction() => FocusableAction(
    debugLabel: 'book_more',
    onPressed: () => _contextMenuKey.currentState?.showContextMenu(context),
    builder: (context, state) => MediaContextMenu(
      key: _contextMenuKey,
      item: widget.album,
      child: Container(
        decoration: FocusTheme.focusBackgroundDecoration(context, isFocused: state.showFocus, borderRadius: 20),
        child: Builder(
          builder: (buttonContext) => IconButton(
            icon: const AppIcon(Symbols.more_vert_rounded, fill: 1),
            onPressed: () {
              final box = buttonContext.findRenderObject() as RenderBox?;
              _contextMenuKey.currentState?.showContextMenu(
                buttonContext,
                position: box?.localToGlobal(box.size.center(Offset.zero)),
              );
            },
          ),
        ),
      ),
    ),
  );

  @override
  List<FocusableAction> getAppBarActions() {
    final book = _book;
    final started = book != null && (book.started || _playingPlace(context.read<MusicPlaybackService>()) != null);
    final finished = book?.finished ?? false;
    return buildMusicActions(
      onPlay: () => unawaited(_resume()),
      playLabel: started
          ? t.audiobooks.resume
          : finished
          ? t.audiobooks.again
          : t.audiobooks.start,
      extra: [
        if (book != null)
          FocusableAction(
            debugLabel: 'book_finished',
            icon: finished ? Symbols.restart_alt_rounded : Symbols.check_circle_rounded,
            tooltip: finished ? t.audiobooks.markNotFinished : t.audiobooks.markFinished,
            onPressed: () => unawaited(_setFinished(!finished)),
          ),
      ],
      trailing: _overflowAction(),
    );
  }

  Widget _buildHeader(Duration? playingPlace) {
    final tk = tokens(context);
    final textTheme = Theme.of(context).textTheme;
    final client = context.tryGetMediaClientWithFallback(serverIdOrNull(widget.album.serverId));
    final book = _book;
    final series = book?.series;
    final position = book?.seriesPosition;
    final remaining = book == null ? null : book.duration - (playingPlace ?? book.place);
    final lines = [
      if (series != null) position == null ? series : t.audiobooks.seriesPosition(series: series, position: position),
      if (book != null && book.narrators.isNotEmpty) t.audiobooks.narratedBy(names: book.narrators.join(', ')),
      if (book != null)
        toBulletedString([
          if (book.year != null) '${book.year}',
          formatDurationTextual(book.duration.inMilliseconds),
          if (book.finished && playingPlace == null)
            t.audiobooks.finished
          else if ((playingPlace != null || book.started) && !remaining!.isNegative)
            t.audiobooks.timeLeft(time: formatDurationTextual(remaining.inMilliseconds)),
        ]),
    ];

    return MusicDetailHeader(
      artworkBuilder: (size) => ClipRRect(
        borderRadius: BorderRadius.circular(tk.radiusLg),
        child: OptimizedMediaImage(
          client: client,
          imagePath: book?.thumbPath ?? widget.album.thumbPath,
          imageType: ImageType.square,
          width: size,
          height: size,
          fallbackIcon: Symbols.headphones_rounded,
        ),
      ),
      infoBuilder: ({required centered}) {
        final align = centered ? TextAlign.center : TextAlign.start;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            Text(widget.album.displayTitle, style: textTheme.titleLarge, textAlign: align),
            if (book?.subtitle case final subtitle?) Text(subtitle, style: textTheme.bodyLarge, textAlign: align),
            const SizedBox(height: 4),
            Text(
              book?.author ?? widget.album.parentTitle ?? '',
              style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
              textAlign: align,
            ),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  line,
                  style: textTheme.bodyMedium?.copyWith(color: tk.textMuted),
                  textAlign: align,
                ),
              ),
          ],
        );
      },
      actionBar: FocusableActionBar(
        key: actionBarKey,
        spacing: 4,
        actions: getAppBarActions(),
        onNavigateDown: navigateToGrid,
        onBack: () => Navigator.pop(context),
      ),
      compactArtworkSize: 200,
      compactArtworkSpacing: 16,
      wideAlignment: CrossAxisAlignment.end,
    );
  }

  Widget _buildChapters(Duration place) {
    final chapters = _chapters;
    final started = place > Duration.zero;
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      sliver: SliverList.builder(
        itemCount: chapters.length,
        itemBuilder: (context, index) {
          final chapter = chapters[index];
          return _ChapterRow(
            chapter: chapter,
            current: started && place >= chapter.start && place < chapter.end,
            focusNode: focusNodeForIndex(index, firstItemFocusNode, prefix: 'detail_grid_item'),
            onNavigateUp: index == 0 ? navigateToAppBar : null,
            onBack: handleBackFromContent,
            onFocusChange: (hasFocus) => trackGridItemFocus(index, hasFocus),
            onPlay: () => unawaited(_playFrom(chapter.start)),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final playingPlace = _playingPlace(context.watch<MusicPlaybackService>());
    final book = _book;
    final description = book?.description?.trim() ?? '';
    return buildDetailScaffold(
      slivers: [
        CustomAppBar(title: Text(widget.album.displayTitle), pinned: true, onBackPressed: popFromAppBar),
        SliverToBoxAdapter(child: _buildHeader(playingPlace)),
        if (description.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(description, style: Theme.of(context).textTheme.bodyMedium),
            ),
          ),
        ...buildStateSlivers(),
        if (hasItems) _buildChapters(playingPlace ?? (book!.finished ? Duration.zero : book.place)),
        // Keep the last rows reachable above the floating mini-player.
        SliverToBoxAdapter(child: SizedBox(height: context.watch<MiniPlayerInsetController?>()?.overlayHeight ?? 0)),
      ],
    );
  }
}

class _ChapterRow extends StatelessWidget {
  const _ChapterRow({
    required this.chapter,
    required this.current,
    required this.focusNode,
    required this.onNavigateUp,
    required this.onBack,
    required this.onFocusChange,
    required this.onPlay,
  });

  final AudiobookChapter chapter;

  /// Whether the listener's place is in this chapter.
  final bool current;
  final FocusNode focusNode;
  final VoidCallback? onNavigateUp;
  final VoidCallback onBack;
  final ValueChanged<bool> onFocusChange;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final tk = tokens(context);
    final textTheme = Theme.of(context).textTheme;
    final length = formatDurationTimestamp(chapter.end - chapter.start);
    return FocusableWrapper(
      focusNode: focusNode,
      semanticLabel: '${chapter.title}, $length',
      borderRadius: tk.radiusSm,
      onSelect: onPlay,
      onNavigateUp: onNavigateUp,
      onBack: onBack,
      onFocusChange: onFocusChange,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          excludeFromSemantics: true,
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(tk.radiusSm),
          onTap: onPlay,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            child: Row(
              children: [
                if (current) ...[
                  const AppIcon(Symbols.headphones_rounded, fill: 1, size: 20),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    chapter.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyLarge?.copyWith(fontWeight: current ? FontWeight.w700 : null),
                  ),
                ),
                const SizedBox(width: 12),
                Text(length, style: textTheme.bodySmall?.copyWith(color: tk.textMuted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
