import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../utils/app_logger.dart';
import 'multi_server_manager.dart';
import 'plex_client.dart';
import 'settings_service.dart';

/// How an attempt to share settings ended.
enum SettingsSyncOutcome {
  /// This device and the server agree.
  synced,

  /// No server that is reachable now keeps settings.
  unavailable,

  /// A server does, and it could not be read or written.
  failed,
}

/// Keeps [SettingsService.sharedPrefs] the same on every device of an account
/// whose server keeps settings, which is Bask Media Server.
///
/// Each setting is settled on its own against what this device and the server
/// last agreed. One changed here is sent; one changed only elsewhere is taken;
/// one changed in both places goes to the device in somebody's hands, which is
/// this one. A device joining for the first time has agreed nothing, so what
/// is already shared wins over what it had.
class SettingsSyncService {
  SettingsSyncService({
    required this._settings,
    required this._servers,
    @visibleForTesting this._debounce = const Duration(seconds: 3),
  });

  final SettingsService _settings;
  final MultiServerManager _servers;
  final Duration _debounce;

  /// Servers that have answered that they keep no settings, so a Plex server
  /// is asked once rather than after every change.
  final Set<String> _without = {};

  StreamSubscription<Map<String, bool>>? _status;
  Set<String> _online = const {};
  Timer? _pending;
  Future<SettingsSyncOutcome>? _running;
  bool _disposed = false;

  static final Map<String, Pref<Object?>> _shared = {for (final pref in SettingsService.sharedPrefs) pref.key: pref};

  void start() {
    _settings.storeRevision.addListener(syncSoon);
    _status = _servers.statusStream.listen((status) {
      final online = {
        for (final MapEntry(:key, :value) in status.entries)
          if (value) key,
      };
      final arrived = online.difference(_online).isNotEmpty;
      _online = online;
      if (arrived) syncSoon();
    });
    syncSoon();
  }

  void dispose() {
    _disposed = true;
    _settings.storeRevision.removeListener(syncSoon);
    unawaited(_status?.cancel());
    _pending?.cancel();
  }

  bool get _enabled => !_disposed && _settings.read(SettingsService.syncSettings);

  /// Syncs once things have been quiet for a moment, since settings change in
  /// bursts and servers come online in them.
  void syncSoon() {
    if (!_enabled) return;
    _pending?.cancel();
    _pending = Timer(_debounce, () => unawaited(sync()));
  }

  /// Settles every shared setting with the server now.
  Future<SettingsSyncOutcome> sync() async {
    // After the one in progress rather than instead of it: that one may have
    // read a setting before it was changed.
    while (_running != null) {
      await _running;
    }
    final run = _sync();
    _running = run;
    try {
      return await run;
    } finally {
      _running = null;
    }
  }

  Future<SettingsSyncOutcome> _sync() async {
    if (!_enabled) return SettingsSyncOutcome.unavailable;
    var outcome = SettingsSyncOutcome.unavailable;
    final state = _readState();
    // The server agreed with last time goes first and, while it is only out of
    // reach, alone: drifting to a second one would mix two accounts' choices.
    final clients = _servers.visibleOnlineClients.values.whereType<PlexClient>().where(
      (client) => !_without.contains(client.serverId) && (state == null || state.server == client.serverId),
    );
    for (final client in clients.toList()) {
      try {
        final remote = await client.fetchSharedSettings();
        if (remote == null) {
          _without.add(client.serverId);
          continue;
        }
        await _settle(client, remote, state?.agreed ?? const {});
        return SettingsSyncOutcome.synced;
      } catch (error, stackTrace) {
        appLogger.w('Could not sync settings', error: error, stackTrace: stackTrace);
        outcome = SettingsSyncOutcome.failed;
      }
    }
    return outcome;
  }

  Future<void> _settle(PlexClient client, Map<String, Object?> remote, Map<String, String> agreed) async {
    final settled = {...agreed};
    final outgoing = <String, Object?>{};
    final incoming = <String, ({Object? value, String before})>{};

    for (final MapEntry(:key, value: pref) in _shared.entries) {
      final here = _encoded(pref);
      final last = agreed[key];
      final shared = remote.containsKey(key);
      final there = shared ? jsonEncode(remote[key]) : null;

      if (here == there) {
        settled[key] = here;
      } else if (last != null ? here != last : !shared) {
        // Changed here, or never shared by anybody. A default that nobody has
        // touched is left unsaid, so that it can still improve in an update.
        if (last == null && here == jsonEncode(pref.toJson(pref.resolvedDefault))) {
          settled[key] = here;
        } else {
          outgoing[key] = jsonDecode(here);
        }
      } else if (shared) {
        incoming[key] = (value: remote[key], before: here);
      }
    }

    if (outgoing.isNotEmpty) {
      await client.saveSharedSettings(outgoing);
      for (final MapEntry(:key, :value) in outgoing.entries) {
        settled[key] = jsonEncode(value);
      }
    }
    for (final MapEntry(:key, :value) in incoming.entries) {
      if (!_enabled) return;
      final pref = _shared[key]!;
      // Changed by hand while the server was being asked. That is newer.
      if (_encoded(pref) != value.before) continue;
      if (await _take(pref, value.value)) settled[key] = jsonEncode(value.value);
    }
    if (_enabled) await _writeState(client.serverId, settled);
  }

  /// Stores a value another device chose, if this build can use it. A newer
  /// version may have offered a choice that this one does not know.
  Future<bool> _take(Pref<Object?> pref, Object? value) async {
    try {
      final decoded = pref.fromJson(value);
      SettingsService.validateEditableValue(pref, decoded);
      await _settings.write<Object?>(pref, decoded);
      return true;
    } catch (error) {
      appLogger.w('Left a shared setting alone: ${pref.key}', error: error);
      return false;
    }
  }

  String _encoded(Pref<Object?> pref) => jsonEncode(pref.toJson(_settings.read(pref)));

  ({String server, Map<String, String> agreed})? _readState() {
    final stored = _settings.read(SettingsService.settingsSyncState);
    if (stored == null) return null;
    try {
      final decoded = jsonDecode(stored) as Map<String, dynamic>;
      return (server: decoded['server'] as String, agreed: (decoded['agreed'] as Map).cast<String, String>());
    } catch (_) {
      return null;
    }
  }

  /// Written past [SettingsService.write], which would announce it as a change
  /// to a setting and start the next sync.
  Future<void> _writeState(String server, Map<String, String> agreed) =>
      _settings.writeString(SettingsService.settingsSyncState.key, jsonEncode({'server': server, 'agreed': agreed}));

  /// Turns sharing on or off. Off forgets what was agreed, so that turning it
  /// on again is joining afresh; on stays off when no server keeps settings.
  Future<SettingsSyncOutcome> setEnabled(bool enabled) async {
    await _settings.reset(SettingsService.settingsSyncState);
    await _settings.write(SettingsService.syncSettings, enabled);
    _pending?.cancel();
    if (!enabled) return SettingsSyncOutcome.synced;
    _without.clear();
    final outcome = await sync();
    if (outcome != SettingsSyncOutcome.synced) await _settings.write(SettingsService.syncSettings, false);
    return outcome;
  }
}
