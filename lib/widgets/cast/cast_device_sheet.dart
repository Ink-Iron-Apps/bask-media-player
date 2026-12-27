import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/strings.g.dart';
import '../../services/cast/cast_discovery.dart';
import '../../services/companion_remote/lan_discovery_service.dart';
import '../../services/settings_service.dart';
import '../../utils/dialogs.dart';
import '../app_icon.dart';
import '../bottom_sheet_page_scaffold.dart';
import '../focusable_list_tile.dart';
import '../loading_indicator_box.dart';
import '../overlay_sheet.dart';

typedef CastScan = Stream<List<CastDevice>> Function();

/// A device running Bask. [host] is null for the one already connected.
typedef BaskDevice = ({String name, DiscoveredHost? host});

/// Lists the devices running Bask, the televisions that answer, and those
/// added by address. Closes with the [BaskDevice] or [CastDevice] picked.
class CastDeviceSheet extends StatefulWidget {
  const CastDeviceSheet({super.key, this.scan = CastDiscovery.scan, this.baskDevices});

  final CastScan scan;

  /// Null where playback cannot be moved to another Bask.
  final Stream<List<BaskDevice>> Function()? baskDevices;

  @override
  State<CastDeviceSheet> createState() => _CastDeviceSheetState();
}

class _CastDeviceSheetState extends State<CastDeviceSheet> {
  StreamSubscription<List<CastDevice>>? _scan;
  StreamSubscription<List<BaskDevice>>? _baskScan;
  List<BaskDevice> _bask = const [];
  List<CastDevice> _found = const [];
  bool _searching = true;

  @override
  void initState() {
    super.initState();
    _scan = widget.scan().listen(
      (devices) => setState(() => _found = devices),
      onDone: () => setState(() => _searching = false),
    );
    _baskScan = widget.baskDevices?.call().listen((devices) => setState(() => _bask = devices));
  }

  @override
  void dispose() {
    unawaited(_scan?.cancel());
    unawaited(_baskScan?.cancel());
    super.dispose();
  }

  List<String> get _addresses => SettingsService.instance.read(SettingsService.castAddresses);

  Future<void> _add() async {
    final entered = await showTextInputDialog(
      context,
      title: t.cast.addAddress,
      labelText: t.cast.addressLabel,
      keyboardType: TextInputType.url,
    );
    final address = entered?.trim() ?? '';
    if (address.isEmpty) return;
    await SettingsService.instance.write(SettingsService.castAddresses, {..._addresses, address}.toList());
    if (mounted) setState(() {});
  }

  Future<void> _forget(String address) async {
    await SettingsService.instance.write(
      SettingsService.castAddresses,
      _addresses.where((known) => known != address).toList(),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final hosts = {for (final device in _found) device.host};
    final added = _addresses.where((address) => !hosts.contains(address)).toList();
    return BottomSheetPageScaffold(
      title: t.cast.chooseDevice,
      icon: Symbols.cast_rounded,
      showHeaderBorder: false,
      showHeaderDivider: true,
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final device in _bask)
            FocusableListTile(
              leading: const AppIcon(Symbols.devices_rounded),
              title: Text(device.name),
              subtitle: Text(t.cast.runsBask),
              onTap: () => OverlaySheetController.closeAdaptive(context, device),
            ),
          for (final device in _found) _tile(device, subtitle: device.model),
          for (final address in added)
            _tile(
              CastDevice.byAddress(address),
              trailing: IconButton(
                tooltip: t.cast.forgetAddress,
                onPressed: () => unawaited(_forget(address)),
                icon: const AppIcon(Symbols.close_rounded),
              ),
            ),
          if (_searching)
            ListTile(leading: const LoadingIndicatorBox(), title: Text(t.cast.searching))
          else if (_bask.isEmpty && _found.isEmpty && added.isEmpty)
            ListTile(title: Text(t.cast.noneFound)),
          FocusableListTile(
            leading: const AppIcon(Symbols.add_rounded),
            title: Text(t.cast.addAddress),
            onTap: () => unawaited(_add()),
          ),
        ],
      ),
    );
  }

  Widget _tile(CastDevice device, {String? subtitle, Widget? trailing}) => FocusableListTile(
    leading: const AppIcon(Symbols.tv_rounded),
    title: Text(device.name),
    subtitle: subtitle == null || subtitle == device.name ? null : Text(subtitle),
    trailing: trailing,
    onTap: () => OverlaySheetController.closeAdaptive(context, device),
  );
}
