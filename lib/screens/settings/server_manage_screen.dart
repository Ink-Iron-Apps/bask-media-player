import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../providers/multi_server_provider.dart';
import '../../services/bask_server_admin.dart';
import '../../utils/dialogs.dart';
import '../../utils/error_message_utils.dart';
import '../../utils/external_url.dart';
import '../../utils/platform_detector.dart';
import '../../utils/snackbar_helper.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/dialog_action_button.dart';
import '../../widgets/focusable_list_tile.dart';
import '../../widgets/settings_page.dart';
import '../../widgets/settings_section.dart';
import 'server_activity_screen.dart';

typedef _Row = Map<String, Object?>;

/// Runs the Bask Media Servers this profile administers: what they are doing,
/// their libraries, the people on them and the settings changed most.
///
/// The rest is on the server's own site, which the last row opens.
class ServerManageScreen extends StatefulWidget {
  const ServerManageScreen({super.key, @visibleForTesting this.adminFor = BaskServerAdmin.new});

  final BaskServerAdmin Function(BaskServerRef server) adminFor;

  @override
  State<ServerManageScreen> createState() => _ServerManageScreenState();
}

class _ServerManageScreenState extends State<ServerManageScreen> {
  late final List<BaskServerAdmin> _servers = [
    for (final server in context.read<MultiServerProvider>().serverManager.ownedBaskServers) widget.adminFor(server),
  ];

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: Text(t.serverManage.title),
    children: [
      if (_servers.isEmpty) SettingsGroup(children: [ListTile(title: Text(t.serverManage.noServer))]),
      for (final admin in _servers) _ServerPanel(key: ValueKey(admin.server.serverId), admin: admin),
      const SizedBox(height: 24),
    ],
  );
}

class _ServerPanel extends StatefulWidget {
  const _ServerPanel({super.key, required this.admin});

  final BaskServerAdmin admin;

  @override
  State<_ServerPanel> createState() => _ServerPanelState();
}

class _ServerPanelState extends State<_ServerPanel> {
  static const _pollInterval = Duration(seconds: 3);

  BaskServerAdmin get _admin => widget.admin;

  BaskAdminAccess? _access;
  String? _error;
  _Row _overview = const {};
  _Row _settings = const {};
  bool _accountLinked = false;
  List<_Row> _sections = const [];
  List<_Row> _users = const [];
  Timer? _poll;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _access = null;
      _error = null;
    });
    final access = await _admin.connect();
    if (!mounted) return;
    if (access == BaskAdminAccess.allowed) await _load();
    if (mounted) setState(() => _access = access);
  }

  Future<void> _load() async {
    try {
      final (overview, sections, users, settings, cloud) = await (
        _admin.read('/overview'),
        _admin.list('/sections'),
        _admin.list('/users'),
        _admin.read('/settings'),
        _admin.read('/cloud'),
      ).wait;
      if (!mounted) return;
      setState(() {
        _error = null;
        _overview = overview;
        _sections = sections;
        _users = users;
        _settings = settings;
        _accountLinked = cloud['linked'] == true;
      });
      _followJobs();
    } catch (error) {
      final reason = error is ParallelWaitError ? _firstError(error) : error;
      if (mounted) setState(() => _error = t.serverManage.failed(error: localizedErrorReason(reason)));
    }
  }

  static Object _firstError(ParallelWaitError<dynamic, dynamic> failed) {
    final (a, b, c, d, e) = failed.errors as (AsyncError?, AsyncError?, AsyncError?, AsyncError?, AsyncError?);
    return (a ?? b ?? c ?? d ?? e)?.error ?? failed;
  }

  List<_Row> get _running => [
    if (_overview['jobs'] case final List<dynamic> jobs)
      for (final job in jobs.whereType<Map<dynamic, dynamic>>())
        if (job['state'] == 'running') job.cast<String, Object?>(),
  ];

  /// Watch a task until it ends. An idle server is not asked anything.
  void _followJobs() {
    if (_running.isEmpty) {
      _poll?.cancel();
      _poll = null;
      return;
    }
    _poll ??= Timer.periodic(_pollInterval, (_) async {
      if (_polling) return;
      _polling = true;
      try {
        final before = _running.length;
        final overview = await _admin.read('/overview');
        if (!mounted) return;
        setState(() => _overview = overview);
        // A task that ended may have changed what the rest of the page says.
        if (_running.length < before) {
          await _load();
        } else {
          _followJobs();
        }
      } catch (_) {
        // One lost answer; the next one is three seconds away.
      } finally {
        _polling = false;
      }
    });
  }

  /// Make a change, say so, and show the page as it is afterwards.
  Future<void> _change(Future<void> Function() work, {String? done}) async {
    try {
      await work();
      if (mounted && done != null) showSuccessSnackBar(context, done);
    } catch (error) {
      if (mounted) showErrorSnackBar(context, t.serverManage.failed(error: localizedErrorReason(error)));
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final strings = t.serverManage;
    final name = (_settings['name'] as String?)?.trim();
    final title = name == null || name.isEmpty ? _admin.server.name : name;
    final problem = switch (_access) {
      null => null,
      BaskAdminAccess.allowed => _error,
      BaskAdminAccess.notAdministrator => strings.notAdministrator(server: title),
      BaskAdminAccess.awayFromHome => strings.awayFromHome(server: title),
      BaskAdminAccess.unreachable => strings.unreachable(server: title),
    };
    if (_access == null || problem != null) {
      return SettingsGroup(
        title: title,
        children: [
          ListTile(
            leading: AppIcon(problem == null ? Symbols.hourglass_top_rounded : Symbols.error_rounded, fill: 1),
            title: Text(problem ?? t.common.loading),
          ),
          if (problem != null)
            FocusableListTile(
              leading: const AppIcon(Symbols.refresh_rounded, fill: 1),
              title: Text(t.common.retry),
              onTap: () => unawaited(_connect()),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: .start,
      children: [_activity(title), _libraries(), _people(), _serverSettings(title)],
    );
  }

  Widget _tile(IconData icon, String title, {String? subtitle, VoidCallback? onTap, Widget? trailing, Key? key}) =>
      FocusableListTile(
        key: key,
        leading: AppIcon(icon, fill: 1),
        title: Text(title),
        subtitle: subtitle == null || subtitle.isEmpty ? null : Text(subtitle),
        trailing: trailing,
        onTap: onTap,
      );

  // Activity

  static const _tasks = ['scan', 'enrich', 'markers', 'timing', 'subtitles', 'collections', 'backup'];

  String _taskName(_Row job) {
    final kind = job['kind'] as String? ?? '';
    final target = job['target'] as String? ?? '';
    if (kind == 'scan' && target.isNotEmpty) return t.serverManage.scanning(library: target);
    return _taskLabel(kind);
  }

  String _taskLabel(String kind) {
    final tasks = t.serverManage.tasks;
    return switch (kind) {
      'scan' => tasks.scan,
      'enrich' => tasks.enrich,
      'markers' => tasks.markers,
      'timing' => tasks.timing,
      'subtitles' => tasks.subtitles,
      'collections' => tasks.collections,
      'backup' => tasks.backup,
      'import' => tasks.import,
      _ => kind,
    };
  }

  Widget _activity(String title) {
    final strings = t.serverManage;
    final playing = _int(_overview['playing']);
    return SettingsGroup(
      title: title,
      children: [
        _tile(
          Symbols.play_circle_rounded,
          playing > 0 ? strings.playing(n: playing) : strings.nothingPlaying,
          subtitle: strings.version(version: '${_overview['version'] ?? ''}'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const ServerActivityScreen())),
        ),
        for (final job in _running)
          _tile(
            Symbols.progress_activity_rounded,
            _taskName(job),
            key: ValueKey('job-${job['id']}'),
            subtitle: [
              if (_int(job['total']) > 0) '${(_int(job['done']) * 100 / _int(job['total'])).round()}%',
              if ((job['note'] as String? ?? '').isNotEmpty) job['note']! as String,
            ].join(' · '),
            trailing: const AppIcon(Symbols.stop_circle_rounded, fill: 1),
            onTap: () => unawaited(_stopTask(job)),
          ),
        _tile(
          Symbols.playlist_play_rounded,
          strings.start,
          subtitle: _running.isEmpty ? strings.idle : strings.startSubtitle,
          onTap: () => unawaited(_startTask()),
        ),
      ],
    );
  }

  Future<void> _stopTask(_Row job) async {
    final strings = t.serverManage;
    final yes = await showConfirmDialog(
      context,
      title: strings.stopTask,
      message: strings.stopTaskBody,
      confirmText: strings.stop,
    );
    if (yes && mounted) await _change(() => _admin.post('/jobs/${job['id']}/cancel'));
  }

  Future<void> _startTask() async {
    final kind = await showOptionPickerDialog<String>(
      context,
      title: t.serverManage.start,
      options: [for (final kind in _tasks) (icon: null, label: _taskLabel(kind), value: kind)],
    );
    if (kind == null || !mounted) return;
    await _change(
      // Backups have a door of their own.
      () => kind == 'backup' ? _admin.post('/backups') : _admin.post('/jobs', {'kind': kind}),
      done: t.serverManage.started,
    );
  }

  // Libraries

  Widget _libraries() {
    final strings = t.serverManage;
    return SettingsGroup(
      title: strings.libraries,
      children: [
        if (_sections.isEmpty) ListTile(title: Text(t.libraries.noLibrariesFound)),
        for (final section in _sections)
          _tile(
            Symbols.video_library_rounded,
            '${section['title']}',
            key: ValueKey('section-${section['id']}'),
            subtitle: _librarySummary(section),
            onTap: () => unawaited(_scan(section)),
          ),
      ],
    );
  }

  String _librarySummary(_Row section) {
    final strings = t.serverManage;
    final episodes = _int(section['episodes']);
    // A time that was never set comes back as the year 1.
    final scanned = DateTime.tryParse('${section['scannedAt']}')?.toLocal();
    final when = scanned == null || scanned.year < 2000
        ? strings.neverScanned
        : strings.scanned(when: DateFormat.MMMd(LocaleSettings.currentLocale.intlLocaleName).add_jm().format(scanned));
    final counts = [
      strings.titles(n: _int(section['items'])),
      if (episodes > 0) strings.episodes(n: episodes),
      when,
    ].join(' · ');
    return [
      counts,
      if (section['missing'] case final List<dynamic> missing)
        for (final folder in missing) strings.missingFolder(folder: '$folder'),
    ].join('\n');
  }

  Future<void> _scan(_Row section) async {
    final strings = t.serverManage;
    final yes = await showConfirmDialog(
      context,
      title: strings.scan(library: '${section['title']}'),
      message: strings.scanBody,
      confirmText: strings.scanConfirm,
    );
    if (yes && mounted) {
      await _change(() => _admin.post('/sections/${section['id']}/scan'), done: strings.started);
    }
  }

  // People

  Widget _people() {
    final strings = t.serverManage;
    return SettingsGroup(
      title: strings.people,
      children: [
        for (final user in _users)
          _tile(
            Symbols.person_rounded,
            user['self'] == true ? strings.you(name: '${user['username']}') : '${user['username']}',
            key: ValueKey('user-${user['id']}'),
            subtitle: user['active'] == false
                ? strings.waiting
                : user['admin'] == true
                ? strings.administrator
                : '${strings.viewer} · ${_libraryNames(user['sections'])}',
            onTap: user['self'] == true || user['admin'] == true ? null : () => unawaited(_person(user)),
          ),
        if (_accountLinked)
          _tile(
            Symbols.person_add_rounded,
            strings.invite,
            subtitle: strings.inviteSubtitle,
            onTap: () => unawaited(_invite()),
          ),
      ],
    );
  }

  /// The libraries somebody may use. None listed means all of them.
  String _libraryNames(Object? ids) {
    final allowed = ids is List ? ids.toSet() : const <Object?>{};
    if (allowed.isEmpty) return t.serverManage.everyLibrary;
    return [
      for (final section in _sections)
        if (allowed.contains(section['id'])) section['title'],
    ].join(', ');
  }

  Future<void> _person(_Row user) async {
    final strings = t.serverManage;
    final name = '${user['username']}';
    final waiting = user['active'] == false;
    final choice = await showOptionPickerDialog<String>(
      context,
      title: name,
      options: [
        (icon: Symbols.video_library_rounded, label: strings.chooseLibraries, value: 'libraries'),
        waiting
            ? (icon: Symbols.check_circle_rounded, label: strings.allow, value: 'allow')
            : (icon: Symbols.block_rounded, label: strings.suspend, value: 'suspend'),
      ],
    );
    if (!mounted) return;
    final path = '/users/${user['id']}';
    switch (choice) {
      case 'libraries':
        final sections = await _chooseLibraries(user['sections']);
        if (sections != null && mounted) {
          await _change(() => _admin.patch(path, {'sections': sections}), done: strings.saved);
        }
      case 'allow':
        await _change(() => _admin.patch(path, {'active': true}), done: strings.saved);
      case 'suspend':
        final yes = await showConfirmDialog(
          context,
          title: strings.suspend,
          message: strings.suspendBody(name: name),
          confirmText: strings.suspend,
          isDestructive: true,
        );
        if (yes && mounted) await _change(() => _admin.patch(path, {'active': false}), done: strings.saved);
    }
  }

  Future<List<int>?> _chooseLibraries(Object? current) => showScopedDialog<List<int>>(
    context: context,
    builder: (_) => _LibraryChoice(
      sections: [for (final section in _sections) (id: _int(section['id']), title: '${section['title']}')],
      chosen: {
        if (current is List)
          for (final id in current) _int(id),
      },
    ),
  );

  Future<void> _invite() async {
    final strings = t.serverManage;
    final email = await showTextInputDialog(
      context,
      title: strings.invite,
      labelText: strings.inviteEmail,
      confirmText: t.serverManage.next,
      keyboardType: TextInputType.emailAddress,
      validator: (value) => value.contains('@') ? null : t.addServer.required,
    );
    if (email == null || !mounted) return;
    final sections = await _chooseLibraries(null);
    if (sections == null || !mounted) return;
    await _change(() async {
      final made = await _admin.post('/cloud/invitations', {'email': email.trim(), 'sections': sections});
      final link = made is Map ? made['link'] : null;
      if (link is String && mounted) await _showLink(email.trim(), link);
    });
  }

  Future<void> _showLink(String email, String link) => showScopedDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(t.serverManage.inviteLink(email: email)),
      content: Column(
        mainAxisSize: .min,
        crossAxisAlignment: .start,
        children: [Text(t.serverManage.inviteLinkBody), const SizedBox(height: 12), SelectableText(link)],
      ),
      actions: [
        DialogActionButton(onPressed: () => Navigator.pop(dialogContext), label: t.common.close),
        DialogActionButton(
          autofocus: true,
          isPrimary: true,
          label: t.serverManage.copy,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: link));
            if (dialogContext.mounted) showSuccessSnackBar(dialogContext, t.serverManage.copied);
          },
        ),
      ],
    ),
  );

  // Settings

  Widget _serverSettings(String title) {
    final strings = t.serverManage;
    final user = _settings['subtitleUser'] as String? ?? '';
    final shared = _settings['sharedMetadata'] == true;
    String stored(String key) => _settings[key] == true ? strings.keySaved : strings.keyMissing;
    return SettingsGroup(
      title: strings.settings,
      children: [
        _tile(
          Symbols.edit_rounded,
          strings.name,
          subtitle: title,
          onTap: () => unawaited(_ask('name', strings.name, initial: title)),
        ),
        FocusableSwitchListTile(
          secondary: const AppIcon(Symbols.image_rounded, fill: 1),
          title: Text(strings.sharedMetadata),
          subtitle: Text(strings.sharedMetadataSubtitle),
          value: shared,
          onChanged: (on) => unawaited(_change(() => _admin.patch('/settings', {'sharedMetadata': on}))),
        ),
        _tile(
          Symbols.key_rounded,
          strings.subtitleKey,
          subtitle: stored('subtitleKeyStored'),
          onTap: () => unawaited(_ask('subtitleKey', strings.subtitleKey, secret: true)),
        ),
        _tile(
          Symbols.subtitles_rounded,
          strings.subtitleAccount,
          subtitle: user.isEmpty ? strings.notSignedIn : strings.signedInAs(name: user),
          onTap: () => unawaited(_subtitleAccount(user)),
        ),
        _tile(
          Symbols.key_rounded,
          strings.traktKey,
          subtitle: stored('traktKeyStored'),
          onTap: () => unawaited(_ask('traktKey', strings.traktKey, secret: true)),
        ),
        if (_admin.webPage != null && !PlatformDetector.isTV() && !PlatformDetector.isAutomotive())
          _tile(
            Symbols.open_in_new_rounded,
            strings.everything,
            subtitle: strings.everythingSubtitle,
            onTap: () => unawaited(_openWebPage()),
          ),
      ],
    );
  }

  Future<void> _openWebPage() async {
    if (await _admin.signedInWebPage() case final page?) await openExternalUrl(page);
  }

  Future<void> _ask(String setting, String label, {String? initial, bool secret = false}) async {
    final value = await showTextInputDialog(
      context,
      title: label,
      labelText: label,
      initialValue: initial,
      obscureText: secret,
    );
    if (value == null || !mounted) return;
    await _change(() => _admin.patch('/settings', {setting: value.trim()}), done: t.serverManage.saved);
  }

  Future<void> _subtitleAccount(String signedInAs) async {
    final strings = t.serverManage;
    if (signedInAs.isNotEmpty) {
      final out = await showConfirmDialog(
        context,
        title: strings.subtitleAccount,
        message: strings.signedInAs(name: signedInAs),
        confirmText: strings.signOut,
      );
      if (out && mounted) await _change(() => _admin.delete('/subtitles/account'));
      return;
    }
    final username = await showTextInputDialog(
      context,
      title: strings.subtitleAccount,
      labelText: strings.subtitleUser,
      confirmText: t.serverManage.next,
    );
    if (username == null || !mounted) return;
    final password = await showTextInputDialog(
      context,
      title: strings.subtitleAccount,
      labelText: strings.subtitlePassword,
      obscureText: true,
    );
    if (password == null || !mounted) return;
    await _change(
      () => _admin.put('/subtitles/account', {'username': username.trim(), 'password': password}),
      done: strings.saved,
    );
  }

  static int _int(Object? value) => value is num ? value.toInt() : 0;
}

/// Ticks for the libraries somebody may use. With nothing chosen before, all
/// of them are ticked, which is what the server means by an empty list.
class _LibraryChoice extends StatefulWidget {
  const _LibraryChoice({required this.sections, required this.chosen});

  final List<({int id, String title})> sections;
  final Set<int> chosen;

  @override
  State<_LibraryChoice> createState() => _LibraryChoiceState();
}

class _LibraryChoiceState extends State<_LibraryChoice> {
  late final Set<int> _ticked = widget.chosen.isEmpty
      ? {for (final section in widget.sections) section.id}
      : {...widget.chosen};

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t.serverManage.chooseLibraries),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: .min,
        children: [
          for (final (index, section) in widget.sections.indexed)
            FocusableCheckboxListTile(
              autofocus: index == 0,
              title: Text(section.title),
              value: _ticked.contains(section.id),
              onChanged: (on) => setState(() => on == true ? _ticked.add(section.id) : _ticked.remove(section.id)),
            ),
          if (_ticked.isEmpty) Text(t.serverManage.chooseOne),
        ],
      ),
    ),
    actions: [
      DialogActionButton(onPressed: () => Navigator.pop(context), label: t.common.cancel),
      DialogActionButton(
        isPrimary: true,
        label: t.common.save,
        onPressed: () {
          if (_ticked.isEmpty) return;
          Navigator.pop(context, [
            for (final section in widget.sections)
              if (_ticked.contains(section.id)) section.id,
          ]);
        },
      ),
    ],
  );
}
