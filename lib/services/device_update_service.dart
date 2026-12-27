import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../models/account_device.dart';
import '../utils/app_logger.dart';
import '../utils/app_version.dart';
import '../utils/device_identity.dart';
import 'app_update_service.dart';
import 'multi_server_manager.dart';
import 'plex_client.dart';
import 'settings_service.dart';
import 'storage_service.dart';

/// Tells Bask Media Server what this device is and which version it runs, and
/// updates it when somebody asked for that from another device.
///
/// Installing ends the app, so it waits until nobody would notice: nothing is
/// playing, and the app is either out of sight or has been left alone for a
/// while. A version is tried once in [_retryAfter]. Without that, a device on
/// which it cannot work would close and reopen itself for ever.
class DeviceUpdateService with WidgetsBindingObserver {
  DeviceUpdateService({
    required this._servers,
    required this._isPlaying,
    AppUpdateService? updates,
    @visibleForTesting this._describe = describeDevice,
    @visibleForTesting bool? canUpdate,
  }) : _updates = updates ?? AppUpdateService(),
       _canUpdate = canUpdate ?? AppUpdateService.isSupportedPlatform;

  final MultiServerManager _servers;
  final bool Function() _isPlaying;
  final AppUpdateService _updates;
  final Future<({String id, String name, String platform, String version})?> Function() _describe;
  final bool _canUpdate;

  static const _checkInEvery = Duration(minutes: 10);
  static const _leftAloneAfter = Duration(minutes: 5);
  static const _retryAfter = Duration(hours: 6);

  final Set<String> _without = {};
  StreamSubscription<Map<String, bool>>? _status;
  Set<String> _online = const {};
  Timer? _timer;
  Timer? _soon;
  DateTime _touched = DateTime.now();
  bool _following = false;
  bool _disposed = false;

  /// What the list of devices says about this one's last attempt.
  String _note = '';

  /// A build that is downloaded and waiting for a quiet moment.
  ({String version, File file})? _ready;

  void start() {
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    HardwareKeyboard.instance.addHandler(_onKey);
    _status = _servers.statusStream.listen((status) {
      final online = {
        for (final MapEntry(:key, :value) in status.entries)
          if (value) key,
      };
      final arrived = online.difference(_online).isNotEmpty;
      _online = online;
      if (arrived) _checkInSoon();
    });
    _timer = Timer.periodic(_checkInEvery, (_) => unawaited(checkIn()));
    _checkInSoon();
  }

  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    HardwareKeyboard.instance.removeHandler(_onKey);
    unawaited(_status?.cancel());
    _timer?.cancel();
    _soon?.cancel();
  }

  void _onPointer(PointerEvent _) => _touched = DateTime.now();

  bool _onKey(KeyEvent _) {
    _touched = DateTime.now();
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _touched = DateTime.now();
      _checkInSoon();
    } else if (state == AppLifecycleState.paused) {
      unawaited(_installIfQuiet());
    }
  }

  void _checkInSoon() {
    if (_disposed) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 5), () => unawaited(checkIn()));
  }

  /// The servers that may keep a list of devices.
  Iterable<PlexClient> get _clients => _servers.visibleOnlineClients.values.whereType<PlexClient>().where(
    (client) => !_without.contains(client.serverId),
  );

  /// Reports to every server that keeps a list, and starts on an update one
  /// of them passes on.
  Future<void> checkIn() async => _follow(await _report());

  /// Says what this device is, and answers with a newer version it is asked to
  /// move to. Empty for none, null when there was nobody to ask.
  Future<String?> _report() async {
    if (_disposed) return null;
    final me = await _describe();
    if (me == null) return null;
    String? wanted;
    for (final client in _clients.toList()) {
      try {
        final asked = await client.reportDevice(me.id, {
          'name': me.name,
          'platform': me.platform,
          'version': me.version,
          'updatable': _canUpdate,
          'note': _note,
        });
        if (asked == null) {
          _without.add(client.serverId);
        } else if (isNewerVersion(latest: asked, current: me.version)) {
          wanted = asked;
        } else {
          wanted ??= '';
        }
      } catch (error) {
        appLogger.d('Could not report this device', error: error);
      }
    }
    return wanted;
  }

  Future<void> _follow(String? wanted) async {
    if (wanted == null || _following) return;
    if (wanted.isEmpty) {
      _note = '';
      _ready = null;
      return;
    }
    if (!_canUpdate) return;
    _following = true;
    try {
      await _prepare(wanted);
    } finally {
      _following = false;
    }
  }

  Future<void> _prepare(String wanted) async {
    if (_ready == null) {
      if (_triedLately(wanted)) return;
      try {
        if (!await _updates.canRequestInstall()) {
          _note = 'Bask is not allowed to install apps on this device yet. Update it once from its own settings.';
          return;
        }
        final update = await _updates.checkForUpdate();
        if (update == null) return;
        _ready = (version: wanted, file: await _updates.download(update));
        _note = 'Downloaded. It installs when nobody is using this device.';
      } catch (error) {
        _note = error is AppUpdateException ? error.message : 'The update could not be downloaded.';
        appLogger.w('Could not download the update that was asked for', error: error);
        return;
      }
    }
    await _installIfQuiet();
  }

  bool get _isQuiet =>
      !_isPlaying() &&
      (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          DateTime.now().difference(_touched) >= _leftAloneAfter);

  Future<void> _installIfQuiet() async {
    final ready = _ready;
    if (_disposed || ready == null || !_isQuiet) return;
    _ready = null;
    // Before, because there is no after: the app ends when it works.
    await SettingsService.instance.write(
      SettingsService.unattendedUpdateAttempt,
      '${ready.version} ${DateTime.now().toUtc().toIso8601String()}',
    );
    _note = 'Tried to install ${ready.version}. It may be waiting for an answer on the device.';
    try {
      await _updates.install(ready.file, unattended: true);
    } catch (error) {
      _note = error is AppUpdateException ? error.message : 'The update could not be installed.';
      appLogger.w('Could not install the update that was asked for', error: error);
    }
  }

  bool _triedLately(String version) {
    final attempt = SettingsService.instance.read(SettingsService.unattendedUpdateAttempt)?.split(' ');
    if (attempt == null || attempt.length != 2 || attempt.first != version) return false;
    final at = DateTime.tryParse(attempt.last);
    final lately = at != null && DateTime.now().difference(at).abs() < _retryAfter;
    if (lately && _note.isEmpty) _note = 'Installing $version did not work.';
    return lately;
  }

  /// The servers that keep a list of devices, with what is on it.
  Future<List<({PlexClient client, List<AccountDevice> devices})>> lists() async {
    // A download it starts goes on behind the list rather than holding it up.
    unawaited(_follow(await _report()));
    final found = <({PlexClient client, List<AccountDevice> devices})>[];
    for (final client in _clients.toList()) {
      final devices = await client.fetchDevices();
      if (devices != null) found.add((client: client, devices: devices));
    }
    return found;
  }

  /// The id this device is listed under.
  Future<String?> myId() async => (await _describe())?.id;

  /// The newest version there is to ask for.
  Future<String> latestVersion() => _updates.latestVersion();

  /// Asks every device on [client]'s list to move to [version], this one too.
  Future<List<AccountDevice>> askAll(PlexClient client, String version) async {
    // Somebody asking again means again, whatever happened last time.
    await SettingsService.instance.reset(SettingsService.unattendedUpdateAttempt);
    return client.askDevicesToUpdate(version);
  }

  /// This install, as it is listed. Null while its version is unknown, since
  /// a device that cannot say what it runs cannot be told it is behind.
  static Future<({String id, String name, String platform, String version})?> describeDevice() async {
    final version = (await AppVersion.current()).version;
    if (version == null) return null;
    final identity = await DeviceIdentityService.resolve();
    return (
      id: await (await StorageService.getInstance()).getOrCreateClientIdentifier(),
      name: identity.deviceName ?? identity.deviceModel ?? identity.platform,
      platform: identity.isTv ? '${identity.platform} TV' : identity.platform,
      version: version,
    );
  }
}
