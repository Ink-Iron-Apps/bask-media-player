import 'dart:convert';

import 'package:bask/exceptions/media_server_exceptions.dart';
import 'package:bask/services/bask_server_admin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  BaskServerAdmin adminThat(Future<http.Response> Function(http.Request request) answer) => BaskServerAdmin((
    serverId: 'bms',
    name: 'House',
    token: 'mine',
    addresses: ['https://public.example', 'https://home.example'],
  ), httpClientFactory: () => MockClient(answer));

  test('uses the address that has management on it, with the token it already holds', () async {
    final asked = <String>[];
    final admin = adminThat((request) async {
      expect(request.headers['X-Plex-Token'], 'mine');
      expect(request.headers['X-BMS-Admin'], '1');
      asked.add('${request.method} ${request.url}');
      if (request.url.host == 'public.example') return http.Response('404 page not found', 404);
      return _json({'username': 'admin'});
    });

    expect(await admin.connect(), BaskAdminAccess.allowed);
    expect(admin.webPage.toString(), 'https://home.example/web/#/manage/overview');
    asked.clear();
    await admin.patch('/users/2', {'active': true});
    expect(asked, ['PATCH https://home.example/admin/api/users/2']);
  });

  test('opens the web page signed in, or as it is on a server that cannot do that', () async {
    var passes = true;
    final admin = adminThat((request) async {
      if (request.url.path != '/web/api/pass') return _json({'username': 'admin'});
      expect(request.method, 'POST');
      expect(request.headers['X-Plex-Token'], 'mine');
      return passes ? _json({'path': '/web/open/abc'}) : _json({'error': 'no'}, 404);
    });
    expect(await admin.signedInWebPage(), isNull);
    await admin.connect();
    expect('${await admin.signedInWebPage()}', 'https://public.example/web/open/abc?view=manage/overview');
    passes = false;
    expect('${await admin.signedInWebPage()}', 'https://public.example/web/#/manage/overview');
  });

  test('says why a server cannot be managed from here', () async {
    Future<BaskAdminAccess> given(int public, int? home) => adminThat((request) async {
      if (request.url.host == 'public.example') return _json({}, public);
      if (home == null) throw http.ClientException('down');
      return _json({}, home);
    }).connect();

    expect(await given(404, null), BaskAdminAccess.awayFromHome);
    expect(await given(404, 403), BaskAdminAccess.notAdministrator);
    expect(await given(500, null), BaskAdminAccess.unreachable);
  });

  // A web server that answers everything with its front page is not a server
  // this can manage.
  test('is not taken in by a page that answers every address', () async {
    final admin = adminThat((_) async => http.Response('<html></html>', 200, headers: {'content-type': 'text/html'}));
    expect(await admin.connect(), BaskAdminAccess.unreachable);
  });

  test('passes on what the server said when it refuses', () async {
    final admin = adminThat(
      (request) async => request.method == 'POST'
          ? _json({'error': 'that pass is already running'}, 409)
          : _json({'username': 'admin'}),
    );
    await admin.connect();
    await expectLater(
      admin.post('/jobs', {'kind': 'scan'}),
      throwsA(isA<MediaServerHttpException>().having((e) => e.display, 'display', 'that pass is already running')),
    );
  });
}
