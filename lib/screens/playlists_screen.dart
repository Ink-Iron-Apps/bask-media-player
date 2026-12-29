import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../focus/focusable_action_bar.dart';
import '../focus/input_mode_tracker.dart';
import '../i18n/strings.g.dart';
import '../media/ids.dart';
import '../media/library_query.dart';
import '../media/media_backend.dart';
import '../media/media_library.dart';
import '../media/media_playlist.dart';
import '../media/media_server_client.dart';
import '../media/timeline.dart';
import '../mixins/refreshable.dart';
import '../mixins/tab_navigation_mixin.dart';
import '../mixins/tab_visibility_aware.dart';
import '../providers/multi_server_provider.dart';
import '../services/plex_client.dart';
import '../utils/app_logger.dart';
import '../utils/dialogs.dart';
import '../utils/error_message_utils.dart';
import '../utils/library_refresh_notifier.dart';
import '../utils/media_navigation_helper.dart';
import '../utils/media_server_http_client.dart';
import '../utils/platform_detector.dart';
import '../utils/snackbar_helper.dart';
import '../widgets/desktop_app_bar.dart';
import '../widgets/focusable_tab_chip.dart';
import 'libraries/tabs/base_library_tab.dart';
import 'libraries/tabs/paginated_card_grid_tab.dart';

enum _PlaylistKind {
  video('video'),
  music('audio');

  const _PlaylistKind(this.playlistType);

  /// What the servers call this kind.
  final String playlistType;

  String get label => switch (this) {
    video => t.playlists.videoTab,
    music => t.playlists.musicTab,
  };
}

/// Every playlist of every connected server, video and music apart.
class PlaylistsScreen extends StatefulWidget {
  const PlaylistsScreen({super.key});

  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen>
    with TickerProviderStateMixin, TabNavigationMixin
    implements FocusableTab, ManualRefreshable, TabVisibilityAware {
  final _chipFocusNodes = [for (final kind in _PlaylistKind.values) FocusNode(debugLabel: 'tab_chip_${kind.name}')];
  final _tabKeys = [for (final _ in _PlaylistKind.values) GlobalKey<_PlaylistsTabState>()];
  final _actionBarKey = GlobalKey<FocusableActionBarState>();
  final _outerScrollController = ScrollController();

  @override
  List<FocusNode> get tabChipFocusNodes => _chipFocusNodes;

  late final MultiServerProvider _servers = context.read<MultiServerProvider>();

  /// What the connected servers offer in one order. Only a Bask Media Server
  /// has any, and without them there is no button.
  List<({PlexClient client, Timeline timeline})> _timelines = const [];

  _PlaylistsTabState? get _currentTab => _tabKeys[tabController.index].currentState;

  @override
  void initState() {
    super.initState();
    initTabNavigation();
    _servers.addOnlineServersListener(_onServersChanged);
    unawaited(_loadTimelines());
  }

  @override
  void dispose() {
    _servers.removeOnlineServersListener(_onServersChanged);
    disposeTabNavigation();
    _outerScrollController.dispose();
    for (final node in _chipFocusNodes) {
      node.dispose();
    }
    super.dispose();
  }

  /// The header floats away with the grid, and the chips with it.
  void _revealHeader() {
    if (_outerScrollController.hasClients) _outerScrollController.jumpTo(0);
  }

  @override
  void focusTabBar() {
    _revealHeader();
    super.focusTabBar();
  }

  void _focusCurrentTab() {
    if (suppressAutoFocus) setState(() => suppressAutoFocus = false);
    _revealHeader();
    _currentTab?.focusContentOrChrome();
  }

  @override
  void focusActiveTabIfReady() {
    if (!InputModeTracker.isKeyboardMode(context)) return;
    final tab = _currentTab;
    // Still loading: wait on the chip, and the load moves focus to the grid.
    if (tab == null || tab.isLoading) {
      if (suppressAutoFocus) setState(() => suppressAutoFocus = false);
      getTabChipFocusNode(tabController.index).requestFocus();
      return;
    }
    _focusCurrentTab();
  }

  void _onServersChanged(Set<String> _) => unawaited(_loadTimelines());

  Future<void> _loadTimelines() async {
    Future<List<({PlexClient client, Timeline timeline})>> from(PlexClient client) async {
      try {
        return [for (final timeline in await client.fetchTimelines()) (client: client, timeline: timeline)];
      } catch (error) {
        appLogger.w('Could not list the timelines of ${client.serverId}', error: error);
        return const [];
      }
    }

    final lists = await Future.wait([
      for (final id in _servers.onlineServerIds)
        if (_servers.getClientForServer(ServerId(id)) case final PlexClient client) from(client),
    ]);
    if (mounted) setState(() => _timelines = [for (final list in lists) ...list]);
  }

  /// Offer the timelines, and open the chosen one as a playlist.
  Future<void> _chooseTimeline() async {
    final chosen = await showOptionPickerDialog<({PlexClient client, Timeline timeline})>(
      context,
      title: t.playlists.timelines,
      options: [
        for (final one in _timelines)
          (
            icon: one.timeline.taken ? Symbols.playlist_add_check_rounded : Symbols.playlist_add_rounded,
            label: (one.timeline.story ? t.playlists.timelineStory : t.playlists.timelineRelease)(
              title: one.timeline.title,
              count: one.timeline.held,
            ),
            value: one,
          ),
      ],
    );
    if (chosen == null || !mounted) return;
    try {
      final playlist = await chosen.client.takeTimeline(chosen.timeline.id);
      LibraryRefreshNotifier().notifyPlaylistsChanged();
      unawaited(_loadTimelines());
      if (playlist != null && mounted) await navigateToMediaItem(context, playlist);
    } catch (error, stackTrace) {
      appLogger.w('Could not take a timeline', error: error, stackTrace: stackTrace);
      if (mounted) showErrorSnackBar(context, '${t.playlists.errorCreating}: ${localizedErrorReason(error)}');
    }
  }

  @override
  void manualRefresh() {
    _currentTab?.refresh();
    unawaited(_loadTimelines());
  }

  /// Another device may have changed the playlists since this was last open.
  @override
  void onTabShown() {
    for (final key in _tabKeys) {
      unawaited(key.currentState?.performLiveLibraryRefresh());
    }
  }

  @override
  // ignore: no-empty-block - nothing runs while hidden
  void onTabHidden() {}

  Widget _buildChips() => TabChipStrip(
    children: [
      for (final kind in _PlaylistKind.values) ...[
        if (kind.index > 0) const SizedBox(width: 8),
        buildTabChip(
          kind.label,
          kind.index,
          onSelectWhenActive: _focusCurrentTab,
          onNavigateDown: _focusCurrentTab,
          onNavigateToActions: () => _actionBarKey.currentState?.requestFocusOnFirst(),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final useSideNavigation = PlatformDetector.shouldUseSideNavigation(context);
    final background = Theme.of(context).scaffoldBackgroundColor;
    return Scaffold(
      // Each tab draws its own scrollbar; one here would bind the inner
      // controller both tabs share.
      body: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: NestedScrollView(
          controller: _outerScrollController,
          floatHeaderSlivers: true,
          headerSliverBuilder: (context, _) => [
            SliverOverlapAbsorber(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              sliver: DesktopSliverAppBar(
                title: useSideNavigation ? _buildChips() : Text(t.playlists.title),
                floating: true,
                snap: true,
                backgroundColor: background,
                surfaceTintColor: Colors.transparent,
                shadowColor: Colors.transparent,
                scrolledUnderElevation: 0,
                actions: [
                  FocusableActionBar(
                    key: _actionBarKey,
                    onNavigateLeft: () => getTabChipFocusNode(tabCount - 1).requestFocus(),
                    onNavigateDown: _focusCurrentTab,
                    actions: [
                      if (_timelines.isNotEmpty)
                        FocusableAction(
                          icon: Symbols.timeline_rounded,
                          tooltip: t.playlists.timelines,
                          onPressed: () => unawaited(_chooseTimeline()),
                        ),
                      FocusableAction(
                        icon: Symbols.refresh_rounded,
                        tooltip: t.common.refresh,
                        onPressed: manualRefresh,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (!useSideNavigation)
              SliverToBoxAdapter(
                child: Container(
                  color: background,
                  alignment: AlignmentDirectional.centerStart,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: SafeArea(top: false, bottom: false, child: _buildChips()),
                ),
              ),
          ],
          body: TabBarView(
            controller: tabController,
            // A trackpad or remote scroll must not switch tabs by accident.
            physics: useSideNavigation ? const NeverScrollableScrollPhysics() : null,
            children: [
              for (final kind in _PlaylistKind.values)
                ClipRect(
                  child: _PlaylistsTab(
                    key: _tabKeys[kind.index],
                    kind: kind,
                    isActive: tabController.index == kind.index,
                    suppressAutoFocus: suppressAutoFocus,
                    onBack: focusTabBar,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The playlists of one kind, from all servers at once.
///
/// The library tabs' grid needs a library to stand for its content; playlists
/// belong to none, so this names one no server knows.
class _PlaylistsTab extends BaseLibraryTab<MediaPlaylist> {
  final _PlaylistKind kind;

  _PlaylistsTab({super.key, required this.kind, super.isActive, super.suppressAutoFocus, super.onBack})
    : super(
        library: MediaLibrary(id: 'playlists_${kind.name}', backend: MediaBackend.plex, title: ''),
      );

  @override
  State<_PlaylistsTab> createState() => _PlaylistsTabState();
}

class _PlaylistsTabState extends PaginatedCardGridTabState<MediaPlaylist, _PlaylistsTab> {
  late final MultiServerProvider _servers;

  /// What the last load found. Servers page separately and are listed
  /// together, so the pages of the grid are cut from here.
  List<MediaPlaylist> _all = const [];

  @override
  void initState() {
    _servers = context.read<MultiServerProvider>();
    super.initState();
    _servers.addOnlineServersListener(_onServersChanged);
  }

  @override
  void dispose() {
    _servers.removeOnlineServersListener(_onServersChanged);
    super.dispose();
  }

  void _onServersChanged(Set<String> _) {
    if (!mounted) return;
    // A load under way may have started without the server that just came up.
    unawaited(isLoading ? loadItems() : performLiveLibraryRefresh());
  }

  @override
  int get pageSize => 200;

  @override
  String get focusNodeDebugLabel => 'all_playlists_${widget.kind.name}_first_item';

  @override
  IconData get emptyIcon => Symbols.playlist_play_rounded;

  @override
  String get emptyMessage => t.playlists.noPlaylists;

  @override
  String get errorContext => t.playlists.title;

  @override
  Stream<void>? getRefreshStream() => LibraryRefreshNotifier().playlistsStream;

  @override
  bool get usesSquareCards => widget.kind == _PlaylistKind.music;

  /// Two servers can use the same id.
  @override
  String idOf(MediaPlaylist playlist) => playlist.globalKey;

  @override
  Future<LibraryPage<MediaPlaylist>> fetchPage(int start, int size, AbortController? abort) async {
    if (start == 0) {
      final all = await _fetchAll(abort);
      abort?.throwIfAborted();
      _all = all;
    }
    return LibraryPage(items: _all.skip(start).take(size).toList(), totalCount: _all.length, offset: start);
  }

  Future<List<MediaPlaylist>> _fetchAll(AbortController? abort) async {
    final clients = [for (final id in _servers.onlineServerIds) ?_servers.getClientForServer(ServerId(id))];
    Object? failure;
    StackTrace? failureTrace;

    Future<List<MediaPlaylist>?> fetchFrom(MediaServerClient client) async {
      try {
        return await drainPages<MediaPlaylist>(
          (start, size) =>
              client.fetchPlaylistsPage(playlistType: widget.kind.playlistType, start: start, size: size, abort: abort),
          pageSize: pageSize,
          abort: abort,
        );
      } catch (error, stackTrace) {
        abort?.throwIfAborted();
        appLogger.w('Could not list the playlists of ${client.serverId}', error: error, stackTrace: stackTrace);
        failure = error;
        failureTrace = stackTrace;
        return null;
      }
    }

    final lists = (await Future.wait(clients.map(fetchFrom))).nonNulls.toList();
    // One server that does not answer must not hide the playlists of the rest.
    if (lists.isEmpty && failure != null) Error.throwWithStackTrace(failure!, failureTrace!);
    if (lists.length < 2) return lists.firstOrNull ?? const [];
    return lists.expand((list) => list).toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  }
}
