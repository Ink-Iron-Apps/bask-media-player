import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../models/account_device.dart';
import '../../services/app_update_service.dart';
import '../../services/device_update_service.dart';
import '../../services/plex_client.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/dialogs.dart';
import '../../utils/error_message_utils.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/focusable_filter_chip.dart';
import '../../widgets/focusable_list_tile.dart';
import '../../widgets/focused_scroll_scaffold.dart';

/// The devices of an account, which version each runs, and one button that
/// has them all update.
class DeviceUpdatesScreen extends StatefulWidget {
  const DeviceUpdatesScreen({super.key});

  @override
  State<DeviceUpdatesScreen> createState() => _DeviceUpdatesScreenState();
}

class _DeviceUpdatesScreenState extends State<DeviceUpdatesScreen> {
  late final DeviceUpdateService _service = context.read<DeviceUpdateService>();
  List<({PlexClient client, List<AccountDevice> devices})>? _lists;
  String _latest = '';
  String? _me;
  String? _error;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _run(_load);
  }

  Future<void> _load() async {
    final (lists, me) = await (_service.lists(), _service.myId()).wait;
    if (!mounted) return;
    setState(() {
      _lists = lists;
      _me = me;
    });
    if (lists.isEmpty) return;
    final latest = await _service.latestVersion();
    if (mounted) setState(() => _latest = latest);
  }

  Future<void> _run(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } catch (e) {
      final reason = e is AppUpdateException ? e.message : localizedErrorReason(e);
      if (mounted) setState(() => _error = t.deviceUpdates.failed(error: reason));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _isBehind(AccountDevice device) => device.canUpdate && isNewerVersion(latest: _latest, current: device.version);

  Future<void> _forget(PlexClient client, AccountDevice device) async {
    final confirmed = await showConfirmDialog(
      context,
      title: t.deviceUpdates.forget,
      message: t.deviceUpdates.forgetConfirm(name: device.name),
      confirmText: t.deviceUpdates.forget,
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      await client.forgetDevice(device.id);
      await _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = t.deviceUpdates;
    final lists = _lists;
    final muted = Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted);
    const gap = SizedBox(height: 12);
    return FocusedScrollScaffold(
      title: Text(strings.title),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          sliver: SliverList.list(
            children: [
              Text(lists != null && lists.isEmpty ? strings.noServer : strings.description),
              if (_latest.isNotEmpty) Text(strings.newest(version: _latest), style: muted),
              gap,
              if (_busy) const LinearProgressIndicator(),
              if (_error case final error?) Text(error),
              for (final list in lists ?? const <({PlexClient client, List<AccountDevice> devices})>[]) ...[
                if (_latest.isNotEmpty) ...[_updateAll(list.client, list.devices), gap],
                for (final device in list.devices) _tile(list.client, device),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _updateAll(PlexClient client, List<AccountDevice> devices) {
    final behind = devices.where(_isBehind).length;
    if (behind == 0) return Text(t.deviceUpdates.allCurrent);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: FocusableFilterChip(
        icon: Symbols.system_update_rounded,
        label: t.deviceUpdates.updateAll(count: behind, version: _latest),
        onPressed: () {
          if (_busy) return;
          _run(() async {
            await _service.askAll(client, _latest);
            await _load();
          });
        },
      ),
    );
  }

  Widget _tile(PlexClient client, AccountDevice device) {
    final strings = t.deviceUpdates;
    final isThis = device.id == _me;
    final seen = DateFormat.yMMMd(LocaleSettings.currentLocale.intlLocaleName).add_jm().format(device.seenAt);
    final lines = [
      '${strings.version(version: device.version)} · ${isThis ? strings.thisDevice : strings.lastSeen(when: seen)}',
      if (device.wanted.isNotEmpty)
        strings.waiting(version: device.wanted)
      else if (!device.canUpdate && _latest.isNotEmpty && isNewerVersion(latest: _latest, current: device.version))
        strings.manual,
      if (device.note.isNotEmpty) device.note,
    ];
    return FocusableListTile(
      key: ValueKey('${client.serverId}:${device.id}'),
      leading: AppIcon(switch (device.platform) {
        final platform when platform.endsWith('TV') || platform == 'tvOS' => Symbols.tv_rounded,
        'Android' || 'iOS' => Symbols.smartphone_rounded,
        _ => Symbols.computer_rounded,
      }, fill: 1),
      title: Text(device.name.isEmpty ? device.platform : device.name),
      subtitle: Text(lines.join('\n')),
      trailing: _isBehind(device) ? const AppIcon(Symbols.system_update_rounded) : null,
      onTap: _busy || isThis ? null : () => _forget(client, device),
    );
  }
}
