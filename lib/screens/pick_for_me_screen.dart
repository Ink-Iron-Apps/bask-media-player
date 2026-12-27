import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../focus/focusable_wrapper.dart';
import '../i18n/strings.g.dart';
import '../media/ids.dart';
import '../media/media_item.dart';
import '../media/media_kind.dart';
import '../media/media_library.dart';
import '../providers/hidden_libraries_provider.dart';
import '../providers/libraries_provider.dart';
import '../services/title_picker.dart';
import '../theme/mono_tokens.dart';
import '../utils/error_message_utils.dart';
import '../utils/formatters.dart';
import '../utils/media_navigation_helper.dart';
import '../utils/provider_extensions.dart';
import '../widgets/app_icon.dart';
import '../widgets/focusable_filter_chip.dart';
import '../widgets/focusable_tab_chip.dart';
import '../widgets/focused_scroll_scaffold.dart';
import '../widgets/loading_indicator_box.dart';
import '../widgets/optimized_media_image.dart';

/// Offers three titles that fit the evening, so choosing means choosing from
/// three rather than from the whole library.
class PickForMeScreen extends StatefulWidget {
  const PickForMeScreen({super.key});

  @override
  State<PickForMeScreen> createState() => _PickForMeScreenState();
}

class _PickForMeScreenState extends State<PickForMeScreen> {
  late final TitlePicker _picker = TitlePicker(
    clientFor: (library) => mounted ? context.tryGetMediaClientForServer(serverIdOrNull(library.serverId)) : null,
  );
  PickRequest _request = const PickRequest();
  List<MediaItem>? _picks;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_pick()));
  }

  Future<List<MediaLibrary>> _libraries() async {
    final hiddenLibraries = context.read<HiddenLibrariesProvider>();
    final libraries = context.read<LibrariesProvider>().libraries;
    await hiddenLibraries.ensureInitialized();
    final hidden = hiddenLibraries.hiddenLibraryKeys;
    return [
      for (final library in libraries)
        if (!library.hidden && !hidden.contains(library.globalKey)) library,
    ];
  }

  void _change(PickRequest request) {
    setState(() => _request = request);
    unawaited(_pick());
  }

  Future<void> _pick() async {
    if (!mounted) return;
    final generation = ++_generation;
    setState(() {
      _picks = null;
      _error = null;
    });
    try {
      final libraries = await _libraries();
      if (!mounted || generation != _generation) return;
      final picks = await _picker.pick(_request, libraries);
      if (!mounted || generation != _generation) return;
      setState(() => _picks = picks);
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() => _error = t.errors.searchFailed(error: localizedErrorReason(e)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    return FocusedScrollScaffold(
      title: Text(t.pickForMe.title),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          sliver: SliverList.list(
            children: [
              _choices<MediaKind>(
                values: const [MediaKind.movie, MediaKind.show],
                selected: request.kind,
                label: (kind) => kind == MediaKind.movie ? t.pickForMe.movie : t.pickForMe.show,
                onSelected: (kind) => _change(request.copyWith(kind: kind)),
              ),
              if (request.kind == MediaKind.movie)
                _choices<PickLength>(
                  values: PickLength.values,
                  selected: request.length,
                  label: (length) => switch (length) {
                    PickLength.any => t.pickForMe.lengthAny,
                    PickLength.short => t.pickForMe.lengthShort,
                    PickLength.medium => t.pickForMe.lengthMedium,
                    PickLength.long => t.pickForMe.lengthLong,
                  },
                  onSelected: (length) => _change(request.copyWith(length: length)),
                ),
              _choices<PickMood>(
                values: PickMood.values,
                selected: request.mood,
                label: (mood) => switch (mood) {
                  PickMood.any => t.pickForMe.moodAny,
                  PickMood.funny => t.pickForMe.moodFunny,
                  PickMood.exciting => t.pickForMe.moodExciting,
                  PickMood.scary => t.pickForMe.moodScary,
                  PickMood.heartfelt => t.pickForMe.moodHeartfelt,
                  PickMood.strange => t.pickForMe.moodStrange,
                  PickMood.family => t.pickForMe.moodFamily,
                  PickMood.real => t.pickForMe.moodReal,
                },
                onSelected: (mood) => _change(request.copyWith(mood: mood)),
              ),
              _choices<bool>(
                values: const [true, false],
                selected: request.unwatchedOnly,
                label: (unwatched) => unwatched ? t.pickForMe.unwatchedOnly : t.pickForMe.includeWatched,
                onSelected: (unwatched) => _change(request.copyWith(unwatchedOnly: unwatched)),
              ),
              const SizedBox(height: 16),
              ..._results(context),
              const SizedBox(height: 16),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FocusableFilterChip(
                  icon: Symbols.casino_rounded,
                  label: _error == null ? t.pickForMe.again : t.common.retry,
                  onPressed: () => unawaited(_pick()),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _choices<T>({
    required List<T> values,
    required T selected,
    required String Function(T value) label,
    required ValueChanged<T> onSelected,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: TabChipStrip(
        children: [
          for (final value in values)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: FocusableTabChip(
                label: label(value),
                isSelected: value == selected,
                onSelect: () {
                  if (value != selected) onSelected(value);
                },
              ),
            ),
        ],
      ),
    ),
  );

  List<Widget> _results(BuildContext context) {
    final error = _error;
    if (error != null) return [Text(error)];
    final picks = _picks;
    if (picks == null) {
      return const [SizedBox(height: 160, child: Center(child: LoadingIndicatorBox()))];
    }
    if (picks.isEmpty) return [Text(t.pickForMe.nothing)];
    return [for (final item in picks) _PickTile(key: ValueKey(item.globalKey), item: item)];
  }
}

class _PickTile extends StatelessWidget {
  const _PickTile({super.key, required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    void open() => unawaited(navigateToMediaItemDetails(context, item));
    final theme = Theme.of(context);
    final duration = item.durationMs;
    final facts = [
      if (item.year != null) '${item.year}',
      if (item.kind == MediaKind.movie && duration != null && duration > 0) formatDurationTextual(duration),
      ?item.contentRating,
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: FocusableWrapper(
        onSelect: open,
        semanticLabel: [item.displayTitle, ...facts].join(', '),
        disableScale: true,
        useBackgroundFocus: true,
        child: InkWell(
          canRequestFocus: false,
          onTap: open,
          borderRadius: BorderRadius.circular(tokens(context).radiusSm),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              crossAxisAlignment: .start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(tokens(context).radiusSm),
                  child: SizedBox(
                    width: 96,
                    height: 144,
                    child: OptimizedMediaImage.poster(
                      client: context.tryGetMediaClientForServer(serverIdOrNull(item.serverId)),
                      imagePath: item.thumbPath,
                      width: 96,
                      height: 144,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Text(item.displayTitle, style: theme.textTheme.titleMedium),
                      if (facts.isNotEmpty)
                        Text(
                          facts.join('  '),
                          style: theme.textTheme.bodySmall?.copyWith(color: tokens(context).textMuted),
                        ),
                      const SizedBox(height: 8),
                      if (item.summary case final summary? when summary.isNotEmpty)
                        Text(summary, maxLines: 4, overflow: .ellipsis, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
                const AppIcon(Symbols.chevron_right_rounded),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
