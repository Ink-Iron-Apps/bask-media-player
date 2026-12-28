import 'dart:async';

import 'package:bask/widgets/app_icon.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../connection/bask_server_setup.dart';
import '../../connection/connection.dart';
import '../../exceptions/media_server_exceptions.dart';
import '../../focus/focusable_button.dart';
import '../../i18n/strings.g.dart';
import '../../profiles/active_profile_provider.dart';
import '../../profiles/profile.dart';
import '../../profiles/profile_connection_registry.dart';
import '../../connection/connection_registry.dart';
import '../../services/bask_account_service.dart';
import '../../services/storage_service.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/device_identity.dart';
import '../../utils/platform_detector.dart';
import '../../widgets/focused_scroll_scaffold.dart';
import 'direct_connection_persistence.dart';

/// Sign in with a Bask account and connect every server it may use.
///
/// Shows a code and waits: the person approves it on their phone, where they
/// have a keyboard, and nothing is typed here. No address or token is asked
/// for, because the account knows the one and the server issues the other.
class AddBaskAccountScreen extends StatefulWidget {
  /// The profile to bind to, or null for the active one.
  final Profile? targetProfile;

  /// Test seam: the account service this talks to.
  final BaskAccountService Function()? serviceFactory;

  const AddBaskAccountScreen({super.key, this.targetProfile, @visibleForTesting this.serviceFactory});

  @override
  State<AddBaskAccountScreen> createState() => _AddBaskAccountScreenState();
}

class _AddBaskAccountScreenState extends State<AddBaskAccountScreen> {
  late final BaskAccountService _service = widget.serviceFactory?.call() ?? BaskAccountService();

  /// Bumped to abandon whatever attempt is running.
  int _attempt = 0;
  BaskLinkRequest? _link;

  /// Kept once approved, so trying again after a server was unreachable does
  /// not ask for the code a second time.
  BaskAccountSession? _session;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _attempt++;
    super.dispose();
  }

  Future<void> _start() async {
    final attempt = ++_attempt;
    bool current() => mounted && attempt == _attempt;
    setState(() {
      _error = null;
      _link = null;
    });
    try {
      final session = _session ?? await _signIn(current);
      if (session == null || !current()) return;
      setState(() {
        _session = session;
        _link = null;
      });
      final connections = await _connect(session);
      if (!mounted || attempt != _attempt) return;
      final saved = await persistDirectConnections(context, connections, targetProfile: widget.targetProfile);
      if (!current()) return;
      if (!saved) {
        setState(() => _error = t.messages.noProfilesAvailable);
        return;
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      appLogger.w('Bask account sign-in failed', error: error);
      if (!current()) return;
      setState(() {
        _link = null;
        if (error is MediaServerAuthException && error.statusCode == 401) _session = null;
        _error = error is MediaServerException && error.display != null
            ? error.display
            : t.addServer.couldNotReachServer(error: error);
      });
    }
  }

  Future<BaskAccountSession?> _signIn(bool Function() current) async {
    final link = await _service.startLink(deviceName: (await DeviceIdentityService.resolve()).displayName);
    if (!current()) return null;
    setState(() => _link = link);

    final waited = Stopwatch()..start();
    while (waited.elapsed < link.expiresIn) {
      await Future<void>.delayed(link.interval);
      if (!current()) return null;
      try {
        final session = await _service.pollLink(link.deviceCode);
        if (session != null) return session;
      } on MediaServerAuthException {
        rethrow;
      } catch (error) {
        // One lost request while somebody is typing on their phone is not a
        // reason to take the code off the screen.
        appLogger.d('Could not check the Bask account code', error: error);
      }
    }
    throw MediaServerAuthException('Nobody approved the code', display: t.addServer.baskAccountCodeExpired);
  }

  /// A connection for every server that let this account in. Throws only when
  /// none did, with the reason the last one gave.
  Future<List<PlexAccountConnection>> _connect(BaskAccountSession account) async {
    final storage = context.read<StorageService>();
    final existing = await _serversAlreadyHere(account);
    final servers = await _service.servers(account.token);
    if (servers.isEmpty) {
      throw MediaServerUrlException('The account has no servers', display: t.addServer.baskAccountNoServers);
    }
    final deviceName = (await DeviceIdentityService.resolve()).displayName;
    final clientIdentifier = await storage.getOrCreateClientIdentifier();

    final connections = <PlexAccountConnection>[];
    Object? refusal;
    for (final server in servers) {
      try {
        final session = await _service.openSession(accountToken: account.token, server: server, deviceName: deviceName);
        if (existing.contains(session.machineIdentifier)) {
          throw MediaServerUrlException(
            'Already connected another way',
            display: t.addServer.baskAccountAlreadyAdded(server: session.name),
          );
        }
        connections.add(
          BaskServerSetup.fromAccount(
            account: account,
            server: server,
            session: session,
            clientIdentifier: clientIdentifier,
          ),
        );
      } catch (error) {
        appLogger.w('Could not connect a server from the Bask account', error: error);
        refusal = error;
      }
    }
    if (connections.isEmpty) throw refusal!;
    return connections;
  }

  /// Servers this profile already reaches some other way.
  ///
  /// One profile cannot hold two sign-ins to the same server: which of them
  /// won would change from launch to launch. Signing in to the same account
  /// again is not that, and refreshes the row it made.
  Future<Set<String>> _serversAlreadyHere(BaskAccountSession account) async {
    final profileConnections = context.read<ProfileConnectionRegistry>();
    final registry = context.read<ConnectionRegistry>();
    final active = context.read<ActiveProfileProvider>();
    await active.initialize();
    final profileId = widget.targetProfile?.id ?? active.activeId;
    if (profileId == null) return const {};
    final bound = {for (final row in await profileConnections.listForProfile(profileId)) row.connectionId};
    return {
      for (final connection in (await registry.list()).whereType<PlexAccountConnection>())
        if (bound.contains(connection.id) && !connection.id.startsWith('bask.${account.accountId}.'))
          for (final server in connection.servers) server.clientIdentifier,
    };
  }

  Future<void> _openPage(Uri page) => launchUrl(page, mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) => FocusedScrollScaffold(
    title: Text(t.addServer.baskAccountCard),
    slivers: [
      SliverPadding(
        padding: const EdgeInsets.all(24),
        sliver: SliverToBoxAdapter(child: _error != null ? _failed(_error!) : _waiting()),
      ),
    ],
  );

  Widget _failed(String message) => Column(
    children: [
      Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
      const SizedBox(height: 24),
      FocusableButton(
        autofocus: true,
        onPressed: _start,
        child: FilledButton(onPressed: _start, child: Text(t.common.retry)),
      ),
    ],
  );

  Widget _waiting() {
    final theme = Theme.of(context);
    final link = _link;
    if (link == null) {
      return Column(
        children: [
          const CircularProgressIndicator(),
          if (_session != null) ...[const SizedBox(height: 16), Text(t.addServer.baskAccountConnecting)],
        ],
      );
    }
    final page = link.page.replace(queryParameters: const {}).toString().replaceAll(RegExp(r'^https://|\?$'), '');
    final canOpen = !PlatformDetector.isTV() && !PlatformDetector.isAutomotive();
    return Column(
      children: [
        Text(t.addServer.baskAccountInstructions(page: page), textAlign: TextAlign.center),
        const SizedBox(height: 24),
        ClipRRect(
          borderRadius: BorderRadius.circular(tokens(context).radiusMd),
          child: QrImageView(data: link.page.toString(), size: 200, backgroundColor: Colors.white),
        ),
        const SizedBox(height: 24),
        SelectableText(link.userCode, style: theme.textTheme.displaySmall?.copyWith(letterSpacing: 4)),
        const SizedBox(height: 16),
        Text(t.addServer.baskAccountWaitingForApproval, style: theme.textTheme.bodySmall),
        if (canOpen) ...[
          const SizedBox(height: 24),
          FocusableButton(
            autofocus: true,
            onPressed: () => _openPage(link.page),
            child: FilledButton.icon(
              onPressed: () => _openPage(link.page),
              icon: const AppIcon(Symbols.open_in_new_rounded, fill: 1),
              label: Text(t.addServer.baskAccountOpenPage),
            ),
          ),
        ],
      ],
    );
  }
}
