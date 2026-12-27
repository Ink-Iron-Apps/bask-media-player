import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../utils/app_logger.dart';
import 'cast_discovery.dart';
import 'cast_message.dart';

typedef CastConnector = Future<Socket> Function(CastDevice device);

enum CastPlayerState { loading, playing, paused, buffering, idle }

/// Why a receiver has nothing playing.
enum CastIdleReason { none, finished, stopped, failed }

/// What the receiver last said it is doing.
class CastPlayback {
  const CastPlayback({
    required this.state,
    this.idleReason = CastIdleReason.none,
    this.position = Duration.zero,
    this.duration,
  });

  final CastPlayerState state;
  final CastIdleReason idleReason;
  final Duration position;
  final Duration? duration;
}

class CastException implements Exception {
  const CastException(this.message);

  final String message;

  @override
  String toString() => 'CastException: $message';
}

/// What to play, as the receiver needs it described.
class CastMedia {
  const CastMedia({required this.url, required this.title, this.subtitle, this.imageUrl, this.duration});

  final String url;
  final String title;
  final String? subtitle;
  final String? imageUrl;
  final Duration? duration;

  Map<String, Object?> toJson() => {
    'contentId': url,
    'contentUrl': url,
    'contentType': 'application/x-mpegURL',
    'streamType': 'BUFFERED',
    'hlsSegmentFormat': 'ts',
    'hlsVideoSegmentFormat': 'mpeg2_ts',
    if (duration case final duration?) 'duration': duration.inMilliseconds / 1000,
    'metadata': {
      'metadataType': 0,
      'title': title,
      'subtitle': ?subtitle,
      if (imageUrl case final imageUrl?)
        'images': [
          {'url': imageUrl},
        ],
    },
  };
}

/// One connection to one receiver, running Google's stock media player.
///
/// Speaks the Cast protocol directly instead of going through Google's sender
/// library, which exists only for phones: this way a Windows or Linux desktop
/// casts exactly like an Android phone does.
class CastSession {
  CastSession._(this.device, this._socket);

  static const String _receiverApp = 'CC1AD845';
  static const String _sender = 'sender-0';
  static const String _platform = 'receiver-0';
  static const String _connectionNamespace = 'urn:x-cast:com.google.cast.tp.connection';
  static const String _heartbeatNamespace = 'urn:x-cast:com.google.cast.tp.heartbeat';
  static const String _receiverNamespace = 'urn:x-cast:com.google.cast.receiver';
  static const String _mediaNamespace = 'urn:x-cast:com.google.cast.media';
  static const Duration _heartbeat = Duration(seconds: 5);
  static const Duration _replyTimeout = Duration(seconds: 10);

  /// A television may have to wake up and start the player first.
  static const Duration _launchTimeout = Duration(seconds: 30);

  /// A conversion has to begin before the first picture can arrive.
  static const Duration _loadTimeout = Duration(seconds: 60);

  final CastDevice device;
  final Socket _socket;
  final CastFrameReader _reader = CastFrameReader();
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  final StreamController<CastPlayback> _playback = StreamController.broadcast();
  final StreamController<double> _volume = StreamController.broadcast();
  final Completer<void> _closed = Completer();

  Timer? _heartbeatTimer;
  bool _heardSinceBeat = true;
  int _requestId = 0;
  String? _transportId;
  String? _sessionId;
  int? _mediaSessionId;
  CastPlayback? _lastPlayback;

  /// Where the video was asked to begin, until its first picture is up. A
  /// receiver says 0 until then.
  Duration? _startingAt;

  Stream<CastPlayback> get playback => _playback.stream;
  Stream<double> get volume => _volume.stream;

  /// Completes when the connection is gone, whoever ended it.
  Future<void> get closed => _closed.future;
  bool get isClosed => _closed.isCompleted;

  /// Identifies the player on the receiver, to find it again after a drop.
  String? get sessionId => _sessionId;

  static Future<Socket> _connectTls(CastDevice device) => SecureSocket.connect(
    device.host,
    device.port,
    timeout: const Duration(seconds: 8),
    // A receiver signs its own certificate; there is no authority to check it
    // against. The channel stays on the viewer's own network.
    onBadCertificate: (_) => true,
  );

  /// Connects and starts the player, or with [rejoin] finds the one already
  /// running. Rejoining a player that has gone throws [CastException].
  static Future<CastSession> open(CastDevice device, {String? rejoin, CastConnector connect = _connectTls}) async {
    final session = CastSession._(device, await connect(device));
    try {
      session._listen();
      session._send(_connectionNamespace, _platform, {'type': 'CONNECT'});
      if (rejoin == null) {
        await session._launch();
      } else {
        await session._rejoin(rejoin);
      }
      return session;
    } catch (_) {
      session.close();
      rethrow;
    }
  }

  void _listen() {
    _socket.listen(
      (chunk) {
        _heardSinceBeat = true;
        try {
          _reader.add(chunk).forEach(_onMessage);
        } on FormatException catch (e) {
          appLogger.w('Cast device sent something else', error: e);
          close();
        }
      },
      onError: (Object e) {
        appLogger.d('Cast connection failed', error: e);
        close();
      },
      onDone: close,
    );
    unawaited(_socket.done.then((_) {}, onError: (Object _) => close()));
    _heartbeatTimer = Timer.periodic(_heartbeat, (_) {
      if (!_heardSinceBeat) return close();
      _heardSinceBeat = false;
      _send(_heartbeatNamespace, _platform, {'type': 'PING'});
    });
  }

  Future<void> _launch() async {
    final reply = await _request(_receiverNamespace, _platform, {
      'type': 'LAUNCH',
      'appId': _receiverApp,
    }, timeout: _launchTimeout);
    if (!_adoptPlayer(reply)) throw const CastException('The receiver did not start its player');
  }

  Future<void> _rejoin(String sessionId) async {
    final reply = await _request(_receiverNamespace, _platform, {'type': 'GET_STATUS'});
    if (!_adoptPlayer(reply) || _sessionId != sessionId) throw const CastException('The player has gone');
    await _request(_mediaNamespace, _transportId!, {'type': 'GET_STATUS'});
  }

  bool _adoptPlayer(Map<String, dynamic> reply) {
    for (final application in _applications(reply)) {
      if (application['appId'] != _receiverApp) continue;
      final transportId = application['transportId'];
      final sessionId = application['sessionId'];
      if (transportId is! String || sessionId is! String) continue;
      _transportId = transportId;
      _sessionId = sessionId;
      _send(_connectionNamespace, transportId, {'type': 'CONNECT'});
      return true;
    }
    return false;
  }

  static Iterable<Map<String, dynamic>> _applications(Map<String, dynamic> message) {
    final status = message['status'];
    final applications = status is Map ? status['applications'] : null;
    return applications is List ? applications.whereType<Map<String, dynamic>>() : const [];
  }

  /// Starts [media] at [position]. Throws [CastException] when the receiver
  /// cannot play it, which includes not being able to reach its address.
  Future<void> load(CastMedia media, {Duration position = Duration.zero}) async {
    _startingAt = position;
    final reply = await _request(_mediaNamespace, _transportId!, {
      'type': 'LOAD',
      'sessionId': _sessionId,
      'media': media.toJson(),
      'autoplay': true,
      'currentTime': position.inMilliseconds / 1000,
    }, timeout: _loadTimeout);
    if (reply['type'] != 'MEDIA_STATUS') throw CastException('The receiver refused the video: ${reply['type']}');
  }

  Future<void> play() => _command('PLAY');
  Future<void> pause() => _command('PAUSE');
  Future<void> seek(Duration position) {
    if (_startingAt != null) _startingAt = position;
    return _command('SEEK', {'currentTime': position.inMilliseconds / 1000});
  }

  Future<void> _command(String type, [Map<String, Object?> extra = const {}]) async {
    final mediaSessionId = _mediaSessionId;
    if (mediaSessionId == null) return;
    await _request(_mediaNamespace, _transportId!, {'type': type, 'mediaSessionId': mediaSessionId, ...extra});
  }

  Future<void> setVolume(double level) => _request(_receiverNamespace, _platform, {
    'type': 'SET_VOLUME',
    'volume': {'level': level.clamp(0.0, 1.0)},
  });

  /// Ends the player on the receiver, which goes back to what it showed
  /// before, and closes the connection.
  Future<void> stop() async {
    try {
      if (!isClosed) await _request(_receiverNamespace, _platform, {'type': 'STOP', 'sessionId': _sessionId});
    } on CastException catch (e) {
      appLogger.d('Cast stop went unanswered', error: e);
    } finally {
      close();
    }
  }

  void close() {
    if (_closed.isCompleted) return;
    _closed.complete();
    _heartbeatTimer?.cancel();
    for (final pending in _pending.values) {
      pending.completeError(const CastException('The connection closed'));
    }
    _pending.clear();
    _socket.destroy();
    unawaited(_playback.close());
    unawaited(_volume.close());
  }

  Future<Map<String, dynamic>> _request(
    String namespace,
    String destination,
    Map<String, Object?> message, {
    Duration timeout = _replyTimeout,
  }) {
    if (isClosed) return Future.error(const CastException('The connection closed'));
    final id = ++_requestId;
    final completer = _pending[id] = Completer<Map<String, dynamic>>();
    _send(namespace, destination, {...message, 'requestId': id});
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw CastException('No answer to ${message['type']}');
      },
    );
  }

  void _send(String namespace, String destination, Map<String, Object?> message) {
    if (isClosed) return;
    _socket.add(
      CastMessage(
        sourceId: _sender,
        destinationId: destination,
        namespace: namespace,
        payload: jsonEncode(message),
      ).encode(),
    );
  }

  void _onMessage(CastMessage message) {
    if (isClosed) return;
    final json = message.json;
    if (json == null) return;
    switch (message.namespace) {
      case _heartbeatNamespace:
        if (json['type'] == 'PING') _send(_heartbeatNamespace, message.sourceId, {'type': 'PONG'});
        return;
      case _connectionNamespace:
        // Either end of the channel saying goodbye ends this session.
        if (json['type'] == 'CLOSE') close();
        return;
      case _receiverNamespace:
        _onReceiverStatus(json);
      case _mediaNamespace:
        _onMediaStatus(json);
    }
    final requestId = json['requestId'];
    if (requestId is int && requestId != 0) _pending.remove(requestId)?.complete(json);
  }

  void _onReceiverStatus(Map<String, dynamic> json) {
    if (json['type'] != 'RECEIVER_STATUS') return;
    final status = json['status'];
    final volume = status is Map ? status['volume'] : null;
    final level = volume is Map ? volume['level'] : null;
    if (level is num) _volume.add(level.toDouble());
    // Somebody stopped the player, or started another app over it.
    if (_sessionId != null && !_applications(json).any((app) => app['sessionId'] == _sessionId)) {
      _publish(
        CastPlayback(
          state: CastPlayerState.idle,
          idleReason: CastIdleReason.stopped,
          position: _lastPlayback?.position ?? Duration.zero,
          duration: _lastPlayback?.duration,
        ),
      );
      scheduleMicrotask(close);
    }
  }

  void _onMediaStatus(Map<String, dynamic> json) {
    if (json['type'] != 'MEDIA_STATUS') return;
    final list = json['status'];
    final status = list is List ? list.whereType<Map<String, dynamic>>().firstOrNull : null;
    if (status == null) return;
    final mediaSessionId = status['mediaSessionId'];
    if (mediaSessionId is int) _mediaSessionId = mediaSessionId;

    final media = status['media'];
    final state = switch (status['playerState']) {
      // Standing still while it fetches the picture, whatever it calls it.
      'PLAYING' when status['playbackRate'] == 0 => CastPlayerState.buffering,
      'PLAYING' => CastPlayerState.playing,
      'PAUSED' => CastPlayerState.paused,
      'BUFFERING' => CastPlayerState.buffering,
      'LOADING' => CastPlayerState.loading,
      // IDLE with a new item named is the gap before it loads.
      _ => status['extendedStatus'] == null ? CastPlayerState.idle : CastPlayerState.loading,
    };
    final previous = _lastPlayback;
    if (state == CastPlayerState.playing || state == CastPlayerState.paused) _startingAt = null;
    _publish(
      CastPlayback(
        state: state,
        idleReason: state != CastPlayerState.idle
            ? CastIdleReason.none
            : switch (status['idleReason']) {
                'FINISHED' => CastIdleReason.finished,
                'CANCELLED' || 'INTERRUPTED' => CastIdleReason.stopped,
                'ERROR' => CastIdleReason.failed,
                _ => CastIdleReason.none,
              },
        // An idle status says 0, which is not where the viewer stopped.
        position: _startingAt != null
            ? _startingAt!
            : state == CastPlayerState.idle
            ? previous?.position ?? Duration.zero
            : _seconds(status['currentTime']) ?? previous?.position ?? Duration.zero,
        duration: _seconds(media is Map ? media['duration'] : null) ?? previous?.duration,
      ),
    );
  }

  void _publish(CastPlayback playback) {
    _lastPlayback = playback;
    if (!_playback.isClosed) _playback.add(playback);
  }

  static Duration? _seconds(Object? value) =>
      value is num && value.isFinite && value >= 0 ? Duration(milliseconds: (value * 1000).round()) : null;
}
