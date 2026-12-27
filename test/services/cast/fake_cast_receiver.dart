import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bask/services/cast/cast_discovery.dart';
import 'package:bask/services/cast/cast_message.dart';
import 'package:bask/services/cast/cast_session.dart';

/// A receiver on the loopback interface, without the encryption.
class FakeCastReceiver {
  FakeCastReceiver._(this._server) {
    _server.listen((socket) {
      connections++;
      _sockets.add(socket);
      final reader = CastFrameReader();
      socket.listen(
        (chunk) {
          for (final message in reader.add(chunk)) {
            _onMessage(socket, message);
          }
        },
        onError: (Object _) {},
        onDone: () => _sockets.remove(socket),
      );
      unawaited(socket.done.then((_) {}, onError: (Object _) {}));
    });
  }

  static Future<FakeCastReceiver> start() async =>
      FakeCastReceiver._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  final ServerSocket _server;
  final List<Socket> _sockets = [];
  final List<Map<String, dynamic>> received = [];
  final Set<String> refusedHosts = {};
  bool appRunning = false;
  int connections = 0;
  double currentTime = 0;
  String playerState = 'PLAYING';
  num playbackRate = 1;

  /// Answers a LOAD the way a real one does: BUFFERING at 0 until it has a
  /// picture, however far in it was asked to begin.
  bool slowToStart = false;

  CastDevice get device => CastDevice(id: 'fake', name: 'Den TV', host: '127.0.0.1', port: _server.port);

  static Future<Socket> connect(CastDevice device) => Socket.connect(device.host, device.port);
  static Future<CastSession> open(CastDevice device, {String? rejoin}) =>
      CastSession.open(device, rejoin: rejoin, connect: connect);

  Iterable<Map<String, dynamic>> ofType(String type) => received.where((message) => message['type'] == type);

  void _onMessage(Socket socket, CastMessage message) {
    final json = message.json!;
    received.add(json);
    final id = json['requestId'] as int? ?? 0;
    void reply(Map<String, Object?> payload) => _send(socket, message.namespace, {...payload, 'requestId': id});
    switch (json['type']) {
      case 'LAUNCH':
        appRunning = true;
        reply(_receiverStatus);
      case 'STOP':
        appRunning = false;
        reply(_receiverStatus);
      case 'GET_STATUS':
        reply(message.namespace.endsWith('receiver') ? _receiverStatus : _mediaStatus);
      case 'SET_VOLUME':
        reply(_receiverStatus);
      case 'LOAD':
        final media = json['media'] as Map<String, dynamic>;
        if (refusedHosts.contains(Uri.parse(media['contentId'] as String).host)) return reply({'type': 'LOAD_FAILED'});
        currentTime = slowToStart ? 0 : (json['currentTime'] as num).toDouble();
        if (slowToStart) playerState = 'BUFFERING';
        reply(_mediaStatus);
      case 'PAUSE':
        playerState = 'PAUSED';
        reply(_mediaStatus);
      case 'PLAY':
        playerState = 'PLAYING';
        reply(_mediaStatus);
      case 'SEEK':
        currentTime = (json['currentTime'] as num).toDouble();
        reply(_mediaStatus);
    }
  }

  Map<String, Object?> get _receiverStatus => {
    'type': 'RECEIVER_STATUS',
    'status': {
      if (appRunning)
        'applications': [
          {'appId': 'CC1AD845', 'sessionId': 'app-1', 'transportId': 'transport-1'},
        ],
      'volume': {'level': 0.4},
    },
  };

  Map<String, Object?> get _mediaStatus => {
    'type': 'MEDIA_STATUS',
    'status': [
      {
        'mediaSessionId': 7,
        'playerState': playerState,
        'currentTime': currentTime,
        'playbackRate': playbackRate,
        'media': {'duration': 6000.0},
      },
    ],
  };

  void _send(Socket socket, String namespace, Map<String, Object?> payload) => socket.add(
    CastMessage(
      sourceId: 'receiver-0',
      destinationId: 'sender-0',
      namespace: namespace,
      payload: jsonEncode(payload),
    ).encode(),
  );

  /// Says unasked what it is doing now.
  void announce() {
    for (final socket in _sockets.toList()) {
      _send(socket, 'urn:x-cast:com.google.cast.media', {..._mediaStatus, 'requestId': 0});
    }
  }

  void finish() {
    for (final socket in _sockets.toList()) {
      _send(socket, 'urn:x-cast:com.google.cast.media', {
        'type': 'MEDIA_STATUS',
        'requestId': 0,
        'status': [
          {'mediaSessionId': 7, 'playerState': 'IDLE', 'idleReason': 'FINISHED', 'currentTime': 0},
        ],
      });
    }
  }

  void dropConnections() {
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    _sockets.clear();
  }

  Future<void> close() async {
    dropConnections();
    await _server.close();
  }
}

/// Lets the loopback sockets deliver until [ready] holds.
Future<void> waitFor(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) throw StateError('Gave up waiting');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
