import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../i18n/strings.g.dart';
import '../media/ids.dart';
import '../media/media_kind.dart';
import '../media/media_library.dart';
import '../providers/hidden_libraries_provider.dart';
import '../providers/libraries_provider.dart';
import '../providers/account_preferences_controller.dart';
import '../services/music/music_playback_service.dart';
import '../services/playback_coordinator.dart';
import '../services/plex_client.dart';
import '../services/settings_service.dart';
import '../services/subtitle_sync/subtitle_library_check.dart';
import '../theme/mono_tokens.dart';
import '../utils/error_message_utils.dart';
import '../utils/language_codes.dart';
import '../utils/provider_extensions.dart';
import '../widgets/app_icon.dart';
import '../widgets/focusable_filter_chip.dart';
import '../widgets/focusable_list_tile.dart';
import '../widgets/focusable_tab_chip.dart';
import '../widgets/focused_scroll_scaffold.dart';
import '../widgets/video_controls/sheets/subtitle_search_sheet.dart';

typedef _CheckLibrary = ({PlexClient client, MediaLibrary library});

/// Finds the videos whose subtitles would need attention, before anybody sits
/// down to watch them.
class SubtitleCheckScreen extends StatefulWidget {
  const SubtitleCheckScreen({super.key, this.check});

  final SubtitleLibraryCheck? check;

  @override
  State<SubtitleCheckScreen> createState() => _SubtitleCheckScreenState();
}

class _SubtitleCheckScreenState extends State<SubtitleCheckScreen> {
  late final SubtitleLibraryCheck _check = widget.check ?? _createCheck();
  final Set<String> _excluded = {};
  String? _error;

  SubtitleLibraryCheck _createCheck() {
    final music = context.read<MusicPlaybackService?>();
    return SubtitleLibraryCheck(
      languageCode: resolveSubtitleSearchLanguageCode(
        savedLanguageCode: SettingsService.instance.read(SettingsService.subtitleSearchLanguage),
        accountLanguageCode: context
            .read<AccountPreferencesController?>()
            ?.activePreferences
            ?.preferredSubtitleLanguageCode1,
        systemLocale: WidgetsBinding.instance.platformDispatcher.locale,
      ),
      mayListen: () => !PlaybackCoordinator.instance.hasVideoSession && music?.currentTrack == null,
    );
  }

  @override
  void dispose() {
    _check.dispose();
    super.dispose();
  }

  List<_CheckLibrary> _libraries(BuildContext context) {
    final hidden = context.watch<HiddenLibrariesProvider>().hiddenLibraryKeys;
    return [
      for (final library in context.watch<LibrariesProvider>().libraries)
        if (!library.hidden &&
            !library.isShared &&
            !hidden.contains(library.globalKey) &&
            (library.kind == MediaKind.movie || library.kind == MediaKind.show))
          if (context.tryGetPlexClientForServer(ServerId(library.serverId ?? '')) case final client?)
            (client: client, library: library),
    ];
  }

  Future<void> _run(Future<void> Function() work) async {
    setState(() => _error = null);
    try {
      await work();
    } catch (e) {
      if (mounted) setState(() => _error = t.subtitleCheck.failed(error: localizedErrorReason(e)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final libraries = _libraries(context);
    return FocusedScrollScaffold(
      title: Text(t.subtitleCheck.title),
      slivers: [
        ListenableBuilder(
          listenable: _check,
          builder: (context, _) => SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            sliver: SliverMainAxisGroup(
              slivers: [
                SliverList.list(children: _header(context, libraries)),
                for (final problem in SubtitleProblem.values) ..._section(context, problem),
              ],
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _header(BuildContext context, List<_CheckLibrary> libraries) {
    final strings = t.subtitleCheck;
    if (libraries.isEmpty) return [Text(strings.noLibraries)];
    final muted = Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted);
    final chosen = libraries.where((entry) => !_excluded.contains(entry.library.globalKey)).toList();
    final language = LanguageCodes.getLanguageName(_check.languageCode) ?? _check.languageCode;
    const gap = SizedBox(height: 12);
    return [
      Text(strings.description),
      Text(strings.language(language: language), style: muted),
      gap,
      TabChipStrip(
        children: [
          for (final (:client, :library) in libraries)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: FocusableTabChip(
                label: library.title,
                isSelected: chosen.contains((client: client, library: library)),
                onSelect: () {
                  if (_check.isBusy) return;
                  setState(() {
                    if (!_excluded.remove(library.globalKey)) _excluded.add(library.globalKey);
                  });
                },
              ),
            ),
        ],
      ),
      gap,
      if (_check.isBusy) ...[
        LinearProgressIndicator(value: _check.total == 0 ? null : (_check.done / _check.total).clamp(0.0, 1.0)),
        const SizedBox(height: 8),
        Text(_progress()),
        gap,
        _action(Symbols.stop_rounded, strings.stop, _check.stop),
      ] else ...[
        if (_error case final error?) ...[Text(error), gap],
        if (chosen.isNotEmpty) _action(Symbols.search_rounded, strings.start, () => _run(() => _check.scan(chosen))),
        if (_check.openCount > 0) ...[
          gap,
          _action(Symbols.auto_fix_high_rounded, strings.fixAll(count: _check.openCount), () => _run(_check.fixAll)),
        ],
        if (_check.unheardCount > 0) ...[
          gap,
          _action(Symbols.hearing_rounded, strings.listen(count: _check.unheardCount), () => _run(_check.listen)),
          Text(strings.listenDescription, style: muted),
        ],
      ],
      if (_check.finishedScan) ...[
        gap,
        if (_check.findings.isEmpty) Text(strings.allGood),
        Text(strings.fine(count: _check.fine), style: muted),
        if (_check.corrected > 0) Text(strings.corrected(count: _check.corrected), style: muted),
      ],
    ];
  }

  Widget _action(IconData icon, String label, VoidCallback onPressed) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: FocusableFilterChip(icon: icon, label: label, onPressed: onPressed),
  );

  String _progress() {
    final strings = t.subtitleCheck;
    final title = _check.current?.displayTitle ?? '';
    return switch (_check.phase) {
      SubtitleCheckPhase.listening => strings.listening(title: title, done: _check.done, total: _check.total),
      SubtitleCheckPhase.fixing => strings.fixing(title: title, done: _check.done, total: _check.total),
      _ => strings.scanning(done: _check.done, total: _check.total),
    };
  }

  List<Widget> _section(BuildContext context, SubtitleProblem problem) {
    final findings = _check.findings.where((finding) => finding.problem == problem).toList();
    if (findings.isEmpty) return const [];
    final strings = t.subtitleCheck;
    final title = switch (problem) {
      SubtitleProblem.off => strings.off,
      SubtitleProblem.missing => strings.missing,
      SubtitleProblem.unrelated => strings.unrelated,
    };
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 4),
          child: Text('$title (${findings.length})', style: Theme.of(context).textTheme.titleMedium),
        ),
      ),
      SliverList.builder(itemCount: findings.length, itemBuilder: (context, index) => _tile(findings[index])),
    ];
  }

  Widget _tile(SubtitleFinding finding) {
    final item = finding.item;
    final season = item.parentIndex;
    final episode = item.index;
    final details = [
      if (item.kind == MediaKind.episode) ...[
        if (season != null && episode != null) 'S${season}E$episode',
        ?item.title,
      ] else if (item.year != null)
        '${item.year}',
    ].join(' ');
    return FocusableListTile(
      key: ValueKey(item.globalKey),
      title: Text(item.displayTitle),
      subtitle: details.isEmpty ? null : Text(details),
      trailing: switch (finding.fixed) {
        null => const AppIcon(Symbols.auto_fix_high_rounded),
        true => AppIcon(Symbols.check_circle_rounded, semanticLabel: t.subtitleCheck.fixed),
        false => Text(t.subtitleCheck.notFixed),
      },
      onTap: _check.isBusy || finding.fixed == true ? null : () => _run(() => _check.fix(finding)),
    );
  }
}
