import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../connection/connection.dart';
import '../../profiles/active_profile_binder.dart';
import '../../profiles/active_profile_provider.dart';
import '../../profiles/profile.dart';
import '../../profiles/profile_connection.dart';
import '../profile/profile_switch_screen.dart';
import 'connection_persistence.dart';

/// Save servers that issue their own tokens and connect them, answering false
/// when there is no profile to save them to.
///
/// The profile rules are the MediaBrowser ones, for the same reasons: a server
/// binds to one profile, a first run has no profile to bind to yet, and an
/// install with several needs the person to say which.
Future<bool> persistDirectConnections(
  BuildContext context,
  List<PlexAccountConnection> connections, {
  Profile? targetProfile,
}) async {
  final activeProvider = context.read<ActiveProfileProvider>();
  final binder = context.read<ActiveProfileBinder>();
  await activeProvider.initialize();
  if (!context.mounted) return false;

  var bindProfile = targetProfile ?? activeProvider.active;
  if (bindProfile == null && activeProvider.profiles.isNotEmpty) {
    await Navigator.of(
      context,
      rootNavigator: true,
    ).push<bool>(MaterialPageRoute(builder: (_) => const ProfileSwitchScreen(requireSelection: true)));
    if (!context.mounted) return false;
    bindProfile = activeProvider.active;
    if (bindProfile == null) return false;
  }

  Profile? firstRunProfile;
  if (bindProfile == null) {
    final now = DateTime.now();
    firstRunProfile = Profile.local(
      id: 'local-${const Uuid().v4()}',
      displayName: connections.first.accountLabel,
      sortOrder: now.millisecondsSinceEpoch,
      createdAt: now,
    );
    bindProfile = firstRunProfile;
  }

  for (final (index, connection) in connections.indexed) {
    if (!context.mounted) return false;
    await persistAndBindConnection(
      context: context,
      connection: connection,
      bindToProfile: ProfileConnection(
        profileId: bindProfile.id,
        connectionId: connection.id,
        // The server's own token is the credential, and there is no plex.tv
        // `/switch` that could mint a replacement, so it is stored here rather
        // than left as the lazy-fetch sentinel a Plex account uses.
        userToken: connection.accountToken,
        userIdentifier: connection.servers.first.clientIdentifier,
        tokenAcquiredAt: DateTime.now(),
      ),
      firstRunProfile: index == 0 ? firstRunProfile : null,
    );
  }

  if (bindProfile.id == activeProvider.activeId) await binder.rebindIfActive(bindProfile.id);
  return true;
}
