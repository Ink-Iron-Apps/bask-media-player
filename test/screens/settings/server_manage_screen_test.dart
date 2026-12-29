import 'package:bask/focus/input_mode_tracker.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/screens/settings/server_manage_screen.dart';
import 'package:bask/services/bask_server_admin.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/multi_server_fixtures.dart';

class _OneServer extends MultiServerManager {
  @override
  List<BaskServerRef> get ownedBaskServers => const [
    (serverId: 'bms', name: 'House', token: 'mine', addresses: ['https://home.example']),
  ];
}

class _FakeAdmin extends BaskServerAdmin {
  _FakeAdmin(super.server, {this.access = BaskAdminAccess.allowed});

  BaskAdminAccess access;
  final changes = <(String, String, Object?)>[];
  bool scanning = false;

  @override
  Uri? get webPage => Uri.parse('https://home.example/web/#/manage/overview');

  @override
  Future<BaskAdminAccess> connect() async => access;

  @override
  Future<Object?> get(String path) async => switch (path) {
    '/overview' => {
      'version': '0.13.0',
      'playing': 2,
      'jobs': [
        if (scanning) {'id': 7, 'kind': 'scan', 'target': 'Movies', 'state': 'running', 'done': 1, 'total': 4},
        {'id': 6, 'kind': 'enrich', 'state': 'done'},
      ],
    },
    '/sections' => [
      {
        'id': 1,
        'title': 'Movies',
        'items': 2113,
        'episodes': 0,
        'scannedAt': '2026-12-29T17:37:45Z',
        'missing': [r'P:\Movies'],
      },
      {'id': 2, 'title': 'TV Shows', 'items': 49, 'episodes': 4413, 'scannedAt': '0001-01-01T00:00:00Z'},
    ],
    '/users' => [
      {'id': 1, 'username': 'admin', 'admin': true, 'active': true, 'self': true, 'sections': null},
      {'id': 2, 'username': 'Sam', 'admin': false, 'active': false, 'self': false, 'sections': null},
      {
        'id': 3,
        'username': 'Kim',
        'admin': false,
        'active': true,
        'self': false,
        'sections': [2],
      },
    ],
    '/settings' => {'name': 'The house', 'subtitleKeyStored': true, 'subtitleUser': '', 'sharedMetadata': false},
    '/cloud' => {'linked': true},
    _ => throw StateError(path),
  };

  Future<Object?> _change(String method, String path, Object? body) async {
    changes.add((method, path, body));
    if (path == '/jobs' || path.endsWith('/scan')) scanning = true;
    return path == '/cloud/invitations' ? {'link': 'https://account.example/invite/abc'} : null;
  }

  @override
  Future<Object?> post(String path, [Object? body]) => _change('POST', path, body);
  @override
  Future<Object?> patch(String path, Object? body) => _change('PATCH', path, body);
}

void main() {
  setUpAll(initializeDateFormatting);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<_FakeAdmin> open(WidgetTester tester, {BaskAdminAccess access = BaskAdminAccess.allowed}) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final manager = _OneServer();
    final provider = testMultiServerProvider(manager);
    addTearDown(manager.dispose);
    addTearDown(provider.dispose);
    late _FakeAdmin admin;
    await tester.pumpWidget(
      ChangeNotifierProvider<MultiServerProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: monoTheme(MonoPalette.dark),
          home: InputModeTracker(
            child: ServerManageScreen(adminFor: (server) => admin = _FakeAdmin(server, access: access)),
          ),
        ),
      ),
    );
    await settle(tester);
    return admin;
  }

  testWidgets('shows what the server holds, who is on it and what it is doing', (tester) async {
    await open(tester);
    expect(find.text('2 streams playing now'), findsOneWidget);
    expect(find.textContaining('2113 titles'), findsOneWidget);
    expect(find.textContaining(r'Not reachable: P:\Movies'), findsOneWidget);
    expect(find.textContaining('4413 episodes · not scanned yet'), findsOneWidget);
    expect(find.text('Waiting to be allowed'), findsOneWidget);
    expect(find.text('Viewer · TV Shows'), findsOneWidget);
    expect(find.text('The house'), findsWidgets);
  });

  testWidgets('scans a library and follows it', (tester) async {
    final admin = await open(tester);
    await tester.tap(find.text('Movies'));
    await settle(tester);
    await tester.tap(find.text('Scan'));
    await settle(tester);
    expect(admin.changes, [('POST', '/sections/1/scan', null)]);
    expect(find.text('Scanning Movies'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);

    admin.scanning = false;
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    expect(find.text('Scanning Movies'), findsNothing);
    // Nothing is running, so nothing goes on asking.
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('lets in somebody who is waiting', (tester) async {
    final admin = await open(tester);
    await tester.tap(find.text('Sam'));
    await settle(tester);
    await tester.tap(find.text('Allow'));
    await settle(tester);
    expect(admin.changes.single.$2, '/users/2');
    expect(admin.changes.single.$3, {'active': true});
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('invites somebody to the libraries that are ticked', (tester) async {
    final admin = await open(tester);
    await tester.tap(find.text('Invite somebody'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'kim@example.com');
    await tester.tap(find.text('Next'));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Movies')));
    await settle(tester);
    await tester.tap(find.text('Save'));
    await settle(tester);
    final (_, path, body) = admin.changes.single;
    expect(path, '/cloud/invitations');
    expect(body, {
      'email': 'kim@example.com',
      'sections': [2],
    });
    expect(find.text('https://account.example/invite/abc'), findsOneWidget);
  });

  testWidgets('says when management is only at home', (tester) async {
    await open(tester, access: BaskAdminAccess.awayFromHome);
    expect(find.textContaining('can only be managed from your own network'), findsOneWidget);
    expect(find.text('Libraries'), findsNothing);
  });
}
