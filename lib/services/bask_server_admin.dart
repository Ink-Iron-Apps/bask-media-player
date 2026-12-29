import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../exceptions/media_server_exceptions.dart';
import '../utils/log_redaction_manager.dart';
import '../utils/media_server_http_client.dart';
import '../utils/media_server_timeouts.dart';

/// A Bask Media Server this profile is connected to, and how to reach it.
typedef BaskServerRef = ({String serverId, String name, String token, List<String> addresses});

/// Whether a server can be managed from where this device is.
enum BaskAdminAccess {
  allowed,

  /// It answered, and this account does not administer it.
  notAdministrator,

  /// It answered only at an address with no administration on it, which is
  /// what a server gives the internet.
  awayFromHome,
  unreachable,
}

/// Manages a Bask Media Server with the token this device plays from it with.
class BaskServerAdmin {
  BaskServerAdmin(this.server, {@visibleForTesting this._httpClientFactory});

  final BaskServerRef server;
  final http.Client Function()? _httpClientFactory;

  /// The address that administration answered at.
  String? _address;

  /// The web page with everything this app has no screen for.
  Uri? get webPage => _address == null ? null : Uri.parse('$_address/web/#/manage/overview');

  /// [webPage] with a link that signs the browser in once, so it does not ask
  /// for what this app already knows. Servers before 0.15 have no such link,
  /// and there the page asks.
  Future<Uri?> signedInWebPage() async {
    final page = webPage;
    if (page == null) return null;
    try {
      final response = await _send('$_address/web/api', 'POST', '/pass');
      final data = response.data;
      final path = data is Map ? data['path'] : null;
      if (response.statusCode == 200 && path is String && path.startsWith('/web/open/')) {
        return Uri.parse('$_address$path?view=manage/overview');
      }
    } catch (_) {
      // The page still opens without it.
    }
    return page;
  }

  /// Find an address that administration answers at. All are asked together,
  /// because one that is not reachable from here takes its whole timeout.
  Future<BaskAdminAccess> connect() async {
    final answers = await Future.wait(server.addresses.map(_tryAddress));
    final allowed = answers.indexOf(BaskAdminAccess.allowed);
    if (allowed >= 0) {
      _address = server.addresses[allowed];
      return BaskAdminAccess.allowed;
    }
    for (final access in [BaskAdminAccess.notAdministrator, BaskAdminAccess.awayFromHome]) {
      if (answers.contains(access)) return access;
    }
    return BaskAdminAccess.unreachable;
  }

  Future<BaskAdminAccess> _tryAddress(String address) async {
    try {
      final response = await _send('$address/admin/api', 'GET', '/session', timeout: MediaServerTimeouts.plexProbe);
      return switch (response.statusCode) {
        200 when response.data is Map => BaskAdminAccess.allowed,
        401 || 403 => BaskAdminAccess.notAdministrator,
        404 => BaskAdminAccess.awayFromHome,
        _ => BaskAdminAccess.unreachable,
      };
    } catch (_) {
      return BaskAdminAccess.unreachable;
    }
  }

  Future<Object?> get(String path) => _call('GET', path);
  Future<Object?> post(String path, [Object? body]) => _call('POST', path, body);
  Future<Object?> put(String path, Object? body) => _call('PUT', path, body);
  Future<Object?> patch(String path, Object? body) => _call('PATCH', path, body);
  Future<Object?> delete(String path) => _call('DELETE', path);

  /// A list the server answered with. It says null for an empty one.
  Future<List<Map<String, Object?>>> list(String path) async {
    final data = await get(path);
    return [
      if (data is List)
        for (final row in data.whereType<Map>()) row.cast<String, Object?>(),
    ];
  }

  Future<Map<String, Object?>> read(String path) async {
    final data = await get(path);
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  Future<Object?> _call(String method, String path, [Object? body]) async {
    final address = _address;
    if (address == null) throw StateError('connect first');
    final response = await _send('$address/admin/api', method, path, body: body);
    if (response.statusCode >= 400) {
      final data = response.data;
      final said = data is Map ? data['error'] : null;
      // The server's own words: it knows why, and "HTTP 409" does not.
      throw MediaServerHttpException(
        type: MediaServerHttpErrorType.unknown,
        statusCode: response.statusCode,
        message: 'HTTP ${response.statusCode}',
        display: said is String && said.isNotEmpty ? said : null,
      );
    }
    return response.data;
  }

  Future<MediaServerResponse> _send(
    String baseUrl,
    String method,
    String path, {
    Object? body,
    Duration? timeout,
  }) async {
    LogRedactionManager.registerToken(server.token);
    final client = MediaServerHttpClient(
      baseUrl: baseUrl,
      client: _httpClientFactory?.call(),
      defaultHeaders: {'X-Plex-Token': server.token, 'X-BMS-Admin': '1', 'Accept': 'application/json'},
    );
    try {
      return await switch (method) {
        'GET' => client.get(path, timeout: timeout),
        'POST' => client.post(path, body: body),
        'PUT' => client.put(path, body: body),
        'PATCH' => client.patch(path, body: body),
        _ => client.delete(path),
      };
    } finally {
      client.close();
    }
  }
}
