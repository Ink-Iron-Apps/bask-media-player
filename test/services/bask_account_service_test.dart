import 'dart:convert';

import 'package:bask/connection/bask_server_setup.dart';
import 'package:bask/connection/connection.dart';
import 'package:bask/exceptions/media_server_exceptions.dart';
import 'package:bask/services/bask_account_service.dart';
import 'package:bask/services/credential_vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../test_helpers/prefs.dart';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  BaskAccountService serviceThat(Future<http.Response> Function(http.Request request) answer) =>
      BaskAccountService(origin: 'https://account.example', httpClientFactory: () => MockClient(answer));

  const house = (id: 'srv', name: 'The house', addresses: ['https://one.example', 'https://two.example:8443']);

  test('a code nobody has approved yet is not a failure', () async {
    final service = serviceThat((_) async => _json({'status': 'pending'}, 428));
    expect(await service.pollLink('secret'), isNull);
  });

  test('an expired code says so', () async {
    final service = serviceThat((_) async => _json({'error': 'expired'}, 410));
    await expectLater(service.pollLink('secret'), throwsA(isA<MediaServerAuthException>()));
  });

  test('never uses an address that would send the token in the clear', () {
    expect(BaskAccountService.usableAddresses(['http://192.168.1.10:32400', 'https://bms.example', 'nonsense', 7]), [
      'https://bms.example',
    ]);
  });

  test('tries the next address with an assertion of its own', () async {
    var issued = 0;
    final presented = <String>[];
    final service = serviceThat((request) async {
      if (request.url.host == 'account.example') {
        expect(request.headers['Authorization'], 'Bearer mine');
        return _json({'assertion': 'assertion-${++issued}'});
      }
      // The account's own token is for the account service alone.
      expect(request.headers.containsKey('Authorization'), isFalse);
      presented.add(request.headers['X-Bask-Assertion']!);
      if (request.url.host == 'one.example') throw http.ClientException('down');
      return _json({'token': 'device', 'machineIdentifier': 'bms-1', 'name': 'House'});
    });

    final session = await service.openSession(accountToken: 'mine', server: house, deviceName: 'TV');

    expect(session.address, 'https://two.example:8443');
    expect(session.token, 'device');
    expect(presented, ['assertion-1', 'assertion-2']);
  });

  test('a server that says no is not asked again at another address', () async {
    var asked = 0;
    final service = serviceThat((request) async {
      if (request.url.host == 'account.example') return _json({'assertion': 'assertion-token'});
      asked++;
      return _json({'error': 'waiting'}, 403);
    });
    await expectLater(
      service.openSession(accountToken: 'mine', server: house, deviceName: 'TV'),
      throwsA(isA<MediaServerAuthException>().having((e) => e.display, 'display', contains('has not let'))),
    );
    expect(asked, 1);
  });

  test('the connection survives being stored, with its tokens protected', () async {
    resetSharedPreferencesForTest();
    final made = BaskServerSetup.fromAccount(
      account: (token: 'account-token', accountId: 'acc', label: 'Rae'),
      server: house,
      session: (
        token: 'device',
        machineIdentifier: 'bms-1',
        name: 'House',
        address: 'https://two.example:8443',
        admin: false,
      ),
      clientIdentifier: 'this-device',
    );
    expect(made.id, 'bask.acc.bms-1');
    // Somebody else's server: nothing here may offer to administer it.
    expect(made.servers.single.owned, isFalse);
    expect(made.servers.single.connections.map((c) => c.uri), contains('https://one.example:443'));

    final stored = await CredentialVault.protectConnectionConfig('plex', made.toConfigJson());
    expect(jsonEncode(stored), isNot(contains('account-token')));
    final revealed = await CredentialVault.revealConnectionConfig(
      'plex',
      jsonDecode(jsonEncode(stored)) as Map<String, dynamic>,
    );
    expect(revealed.migrated, isFalse);
    final back = PlexAccountConnection.fromConfigJson(id: made.id, json: revealed.config, createdAt: made.createdAt);
    expect(back.direct, isTrue);
    expect(back.baskAccount, (token: 'account-token', serverId: 'srv'));
  });
}
