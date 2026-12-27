import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/models/companion_remote/remote_session.dart';
import 'package:bask/providers/companion_remote_provider.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/screens/companion_remote/mobile_remote_screen.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/multi_server_fixtures.dart';

/// Drives the screen through session states without a peer connection.
class _SessionStatusProvider extends CompanionRemoteProvider {
  RemoteSessionStatus _status = RemoteSessionStatus.connected;

  @override
  RemoteSessionStatus get status => _status;

  @override
  bool get isConnected => _status == RemoteSessionStatus.connected;

  set sessionStatus(RemoteSessionStatus value) {
    _status = value;
    notifyListeners();
  }
}

class _TakeOverProvider extends _SessionStatusProvider {
  RemotePlayback? given;
  final List<RemotePlayback> returned = [];

  @override
  bool get canTakeOver => true;

  @override
  Future<RemotePlayback?> takeOver({Duration timeout = Duration.zero}) async => given;

  @override
  Future<bool> handTo(RemotePlayback playing, {Duration timeout = Duration.zero}) async {
    returned.add(playing);
    return true;
  }
}

void main() {
  testWidgets('gives playback back when it cannot be opened here', (tester) async {
    final provider = _TakeOverProvider();
    addTearDown(provider.dispose);
    final servers = testMultiServerProvider(MultiServerManager());
    addTearDown(servers.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<CompanionRemoteProvider>.value(value: provider),
          ChangeNotifierProvider<MultiServerProvider>.value(value: servers),
        ],
        child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: const MobileRemoteScreen()),
      ),
    );

    // Nothing to give: nothing to return either.
    await tester.tap(find.text(t.companionRemote.continueHere));
    await tester.pump();
    expect(find.text(t.companionRemote.continueHereFailed), findsOneWidget);
    expect(provider.returned, isEmpty);

    const playing = (serverId: 'gone', ratingKey: '42', position: Duration(minutes: 7));
    provider.given = playing;
    await tester.tap(find.text(t.companionRemote.continueHere));
    await tester.pumpAndSettle();
    expect(provider.returned, [playing]);
  });

  testWidgets('keeps the selected tab and scroll offset across a reconnect', (tester) async {
    // Short enough that the remote controls scroll.
    tester.view.physicalSize = const Size(400, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final provider = _SessionStatusProvider();
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<CompanionRemoteProvider>.value(
        value: provider,
        child: MaterialApp(theme: monoTheme(MonoPalette.dark), home: const MobileRemoteScreen()),
      ),
    );

    await tester.tap(find.text(t.companionRemote.remote.tabPlay));
    await tester.pumpAndSettle();
    expect(find.text(t.companionRemote.remote.playPause), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, -150));
    await tester.pumpAndSettle();
    final scrolledTo = tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;
    expect(scrolledTo, greaterThan(0));

    provider.sessionStatus = RemoteSessionStatus.reconnecting;
    await tester.pump();
    expect(find.text(t.companionRemote.remote.reconnecting), findsOneWidget);
    expect(find.byType(ListView), findsNothing);

    provider.sessionStatus = RemoteSessionStatus.connected;
    await tester.pump();
    expect(find.text(t.companionRemote.remote.playPause), findsOneWidget);
    expect(tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels, scrolledTo);
  });
}
