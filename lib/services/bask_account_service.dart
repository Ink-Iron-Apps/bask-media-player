import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../exceptions/media_server_exceptions.dart';
import '../i18n/strings.g.dart';
import '../utils/log_redaction_manager.dart';
import '../utils/media_server_http_client.dart';
import '../utils/media_server_timeouts.dart';
import 'plex_auth_service.dart';

/// A code to show, and the secret this device collects the answer with.
typedef BaskLinkRequest = ({String userCode, String deviceCode, Uri page, Duration interval, Duration expiresIn});

/// Who signed in, and the token that keeps this device signed in as them.
typedef BaskAccountSession = ({String token, String accountId, String label});

/// A server the account may use, and where it says it can be reached.
typedef BaskAccountServer = ({String id, String name, List<String> addresses});

/// What a server gave this device in exchange for an assertion.
/// [admin] is whether that account administers the server.
typedef BaskServerSession = ({String token, String machineIdentifier, String name, String address, bool admin});

/// The Bask account service: signing a device in, and getting it into the
/// servers that account has been invited to with nothing typed.
///
/// The service only vouches for who somebody is. Media never passes through
/// it, and a server decides for itself what that person may see.
class BaskAccountService {
  BaskAccountService({this.origin = defaultOrigin, @visibleForTesting this._httpClientFactory});

  static const defaultOrigin = 'https://account.baskmedia.app';

  final String origin;
  final http.Client Function()? _httpClientFactory;

  Future<MediaServerResponse> _ask(
    String baseUrl,
    Future<MediaServerResponse> Function(MediaServerHttpClient client) request,
  ) async {
    final client = MediaServerHttpClient(baseUrl: baseUrl, client: _httpClientFactory?.call());
    try {
      return await request(client);
    } finally {
      client.close();
    }
  }

  /// Ask for a code to show.
  Future<BaskLinkRequest> startLink({required String deviceName}) async {
    final response = await _ask(
      origin,
      (client) => client.post(
        '/link/start',
        body: {'client': 'Bask', 'device': deviceName},
        timeout: MediaServerTimeouts.plexProbe,
      ),
    );
    throwIfHttpError(response);
    final body = _map(response.data);
    final userCode = _text(body, 'user_code');
    final deviceCode = _text(body, 'device_code');
    LogRedactionManager.registerToken(deviceCode);
    return (
      userCode: userCode,
      deviceCode: deviceCode,
      page: Uri.parse('$origin/link').replace(queryParameters: {'code': userCode}),
      interval: Duration(seconds: _seconds(body, 'interval', 5)),
      expiresIn: Duration(seconds: _seconds(body, 'expires_in', 600)),
    );
  }

  /// Whether anybody has approved [deviceCode] yet; null while nobody has.
  ///
  /// Collecting the answer spends it, so a session returned here is the only
  /// copy there will be.
  Future<BaskAccountSession?> pollLink(String deviceCode) async {
    final response = await _ask(
      origin,
      (client) => client.post('/link/poll', body: {'device_code': deviceCode}, timeout: MediaServerTimeouts.plexProbe),
    );
    if (response.statusCode == 428) return null;
    if (response.statusCode == 404 || response.statusCode == 410) {
      throw MediaServerAuthException(
        'The link request is no longer waiting (${response.statusCode})',
        statusCode: response.statusCode,
        display: t.addServer.baskAccountCodeExpired,
      );
    }
    throwIfHttpError(response);
    final body = _map(response.data);
    final account = _map(body['account']);
    final token = _text(body, 'token');
    LogRedactionManager.registerToken(token);
    final name = (account['name'] as String?)?.trim() ?? '';
    return (
      token: token,
      accountId: _text(account, 'id'),
      label: name.isNotEmpty ? name : (account['email'] as String?) ?? '',
    );
  }

  /// The servers this account may use.
  Future<List<BaskAccountServer>> servers(String accountToken) async {
    final response = await _ask(
      origin,
      (client) => client.get('/me/servers', headers: _bearer(accountToken), timeout: MediaServerTimeouts.plexProbe),
    );
    _throwIfSignedOut(response);
    final listed = _map(response.data)['servers'];
    return [
      if (listed is List)
        for (final entry in listed.whereType<Map>())
          (
            id: _text(entry.cast<String, Object?>(), 'id'),
            name: (entry['name'] as String?) ?? '',
            addresses: usableAddresses(entry['addresses']),
          ),
    ];
  }

  /// The published addresses this device will use.
  ///
  /// Encrypted ones only. These come from the service rather than from the
  /// viewer, and a private `http://` address published for one home names some
  /// other machine in everybody else's, which would be handed the token.
  static List<String> usableAddresses(Object? published) => [
    if (published is List)
      for (final address in published.whereType<String>())
        if (Uri.tryParse(address.trim())?.scheme.toLowerCase() == 'https' && PlexServer.isValidCustomEndpoint(address))
          address.trim(),
  ];

  /// Get this device its own token on [server], trying each address in turn.
  ///
  /// An assertion works once, so each address gets a fresh one: the request
  /// that timed out may still have spent the last.
  Future<BaskServerSession> openSession({
    required String accountToken,
    required BaskAccountServer server,
    required String deviceName,
  }) async {
    Object? failure;
    for (final address in server.addresses) {
      final assertion = await _assertion(accountToken, server.id);
      final MediaServerResponse response;
      try {
        response = await _ask(
          address,
          (client) => client.post(
            '/bask/session',
            headers: {'X-Bask-Assertion': assertion, 'X-Plex-Device-Name': deviceName, 'Accept': 'application/json'},
            timeout: MediaServerTimeouts.plexProbe,
          ),
        );
        if (response.statusCode == 403) {
          throw MediaServerAuthException(
            '${server.name} has not let this account in',
            statusCode: 403,
            display: t.addServer.baskAccountWaiting(server: server.name),
          );
        }
        throwIfHttpError(response);
        final body = _map(response.data);
        final token = _text(body, 'token');
        LogRedactionManager.registerToken(token);
        return (
          token: token,
          machineIdentifier: _text(body, 'machineIdentifier'),
          name: (body['name'] as String?) ?? server.name,
          address: address,
          admin: body['admin'] == true,
        );
      } on MediaServerAuthException {
        // The server answered and said no; another address is the same server.
        rethrow;
      } catch (error) {
        failure = error;
      }
    }
    throw MediaServerUrlException(
      'No published address of ${server.name} answered: ${failure ?? 'none published'}',
      display: t.addServer.baskAccountUnreachable(server: server.name),
    );
  }

  Future<String> _assertion(String accountToken, String serverId) async {
    final response = await _ask(
      origin,
      (client) => client.post(
        '/servers/${Uri.encodeComponent(serverId)}/assertion',
        headers: _bearer(accountToken),
        timeout: MediaServerTimeouts.plexProbe,
      ),
    );
    _throwIfSignedOut(response);
    final assertion = _text(_map(response.data), 'assertion');
    LogRedactionManager.registerToken(assertion);
    return assertion;
  }

  static Map<String, String> _bearer(String token) => {'Authorization': 'Bearer $token', 'Accept': 'application/json'};

  static void _throwIfSignedOut(MediaServerResponse response) {
    if (response.statusCode == 401) {
      throw MediaServerAuthException(
        'The account service did not accept this device',
        statusCode: 401,
        display: t.addServer.baskAccountSignedOut,
      );
    }
    throwIfHttpError(response);
  }

  static Map<String, Object?> _map(Object? data) {
    if (data is Map) return data.cast<String, Object?>();
    throw MediaServerUrlException('Response was not JSON', display: t.addServer.responseNotJson);
  }

  static String _text(Map<String, Object?> body, String key) {
    final value = body[key];
    if (value is String && value.isNotEmpty) return value;
    throw MediaServerUrlException('Response had no $key', display: t.addServer.responseNotJson);
  }

  static int _seconds(Map<String, Object?> body, String key, int fallback) {
    final value = body[key];
    return value is num && value > 0 ? value.toInt() : fallback;
  }
}
