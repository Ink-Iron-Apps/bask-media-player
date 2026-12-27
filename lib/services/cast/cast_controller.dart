import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../../media/media_item.dart';
import '../../media/media_item_types.dart';
import '../../media/media_server_client.dart';
import '../../models/transcode_quality_preset.dart';
import '../../mpv/mpv.dart';
import '../../utils/app_logger.dart';
import '../../utils/watch_state_notifier.dart';
import '../playback_initialization_types.dart';
import '../playback_report_session.dart';
import '../plex_client.dart';
import '../subtitle_preference.dart';
import 'cast_discovery.dart';
import 'cast_session.dart';

typedef CastSessionOpener = Future<CastSession> Function(CastDevice device, {String? rejoin});

/// What the viewer was watching when they chose to cast it.
class CastRequest {
  const CastRequest({
    required this.item,
    required this.client,
    required this.position,
    this.mediaIndex = 0,
    this.mediaSourceId,
    this.audioStreamId,
    this.audioTrack,
    this.subtitle,
  });

  final MediaItem item;
  final MediaServerClient client;
  final Duration position;
  final int mediaIndex;
  final String? mediaSourceId;
  final int? audioStreamId;

  /// The sound being heard, for when only the player knows which that is.
  final AudioTrack? audioTrack;
  final SubtitlePreference? subtitle;
}

/// The one video being cast from this device, if any.
///
/// Outlives the player and every screen: the receiver plays on by itself, and
/// this keeps the media server told how far it has got.
class CastController extends ChangeNotifier with WidgetsBindingObserver {
  CastController({this._openSession = CastSession.open});

  static final CastController instance = CastController();

  static const Duration _reportInterval = Duration(seconds: 10);
  static const Duration _rejoinInterval = Duration(seconds: 5);

  /// How long to look for a receiver that dropped off before giving it up.
  static const int _rejoinAttempts = 24;

  /// Full HD, and light enough for a television's Wi-Fi.
  static const TranscodeQualityPreset _quality = TranscodeQualityPreset.p1080_12mbps;

  final CastSessionOpener _openSession;

  CastSession? _session;
  CastDevice? _device;
  CastRequest? _request;
  CastPlayback _playback = const CastPlayback(state: CastPlayerState.idle);
  DateTime _playbackAt = clock.now();
  double? _volume;
  PlaybackReportSession? _report;
  String? _transcodeSessionId;
  Timer? _reportTimer;
  Timer? _rejoinTimer;
  int _rejoinsLeft = 0;
  bool _rejoining = false;
  int _generation = 0;
  bool _starting = false;
  final List<StreamSubscription<Object?>> _subscriptions = [];

  bool get isCasting => _request != null;
  CastDevice? get device => _device;
  MediaItem? get item => _request?.item;
  CastPlayerState get state => _playback.state;
  double? get volume => _volume;
  bool get isReconnecting => isCasting && _session == null;
  bool get isPlaying => state == CastPlayerState.playing;
  Duration get duration => _playback.duration ?? Duration(milliseconds: item?.durationMs ?? 0);

  /// Where the picture is now. The receiver only speaks when something
  /// changes, so the time since it last did is added while it plays.
  Duration get position {
    final last = _playback.position;
    if (!isPlaying) return last;
    final now = last + clock.now().difference(_playbackAt);
    return duration > Duration.zero && now > duration ? duration : now;
  }

  /// Starts [request] on [device]. Throws when it cannot, leaving nothing
  /// casting.
  Future<void> start(CastDevice device, CastRequest request) async {
    if (_starting) throw const CastException('Already starting');
    _starting = true;
    try {
      await stop();
      await _start(device, request);
    } finally {
      _starting = false;
    }
  }

  Future<void> _start(CastDevice device, CastRequest request) async {
    final sessionId = const Uuid().v4();
    final options = PlaybackInitializationOptions(
      metadata: request.item,
      selectedMediaIndex: request.mediaIndex,
      selectedMediaSourceId: request.mediaSourceId,
      qualityPreset: _quality,
      selectedAudioStreamId: request.audioStreamId,
      preferredAudioTrack: request.audioTrack,
      preferredSubtitleTrack: request.subtitle,
      sessionIdentifier: sessionId,
      transcodeSessionId: sessionId,
      forCast: true,
    );
    // Together, because each can take seconds and neither needs the other.
    final opening = _openSession(device);
    final PlaybackInitializationResult source;
    final CastSession session;
    try {
      source = await request.client.getPlaybackInitialization(options);
      session = await opening;
    } catch (_) {
      unawaited(opening.then((session) => session.stop(), onError: (Object _) {}));
      rethrow;
    }

    try {
      final url = source.videoUrl;
      // One file of several would end the film at the first join.
      if (url == null || !source.isTranscoding || source.mediaInfo?.partTimeline != null) {
        throw const CastException('The server cannot convert this video for casting');
      }
      _attach(session);
      await _load(session, request, url);
    } catch (_) {
      _detach();
      await session.stop();
      rethrow;
    }
    if (session.isClosed) throw const CastException('The connection closed');

    _device = device;
    _request = request;
    _transcodeSessionId = sessionId;
    _report = PlaybackReportSession(
      client: request.client,
      itemId: request.item.id,
      playSessionId: source.playSessionId ?? sessionId,
      playMethod: source.playMethod,
    );
    _reportTimer = Timer.periodic(_reportInterval, (_) => _reportProgress());
    WidgetsBinding.instance.addObserver(this);
    _reportProgress();
    notifyListeners();
  }

  Future<void> _load(CastSession session, CastRequest request, String url) async {
    final client = request.client;
    final urls = client is PlexClient ? client.urlsOnEveryAddress(url) : [url];
    final item = request.item;
    final image = client.thumbnailUrl(item.grandparentThumbPath ?? item.thumbPath, width: 480, height: 720);
    CastException? refusal;
    for (final candidate in urls) {
      try {
        await session.load(
          CastMedia(
            url: candidate,
            title: item.displayTitle,
            subtitle: item.isEpisode ? item.title : null,
            imageUrl: image.isEmpty ? null : image,
            duration: item.durationMs == null ? null : Duration(milliseconds: item.durationMs!),
          ),
          position: request.position,
        );
        return;
      } on CastException catch (e) {
        appLogger.i('Cast device could not play from ${Uri.tryParse(candidate)?.host}', error: e);
        refusal = e;
        if (session.isClosed) break;
      }
    }
    throw refusal ?? const CastException('No address to play from');
  }

  void _attach(CastSession session) {
    _session = session;
    _subscriptions
      ..add(session.playback.listen(_onPlayback))
      ..add(
        session.volume.listen((level) {
          _volume = level;
          notifyListeners();
        }),
      );
    unawaited(session.closed.then((_) => _onClosed(session)));
  }

  void _detach() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    _session = null;
  }

  void _onPlayback(CastPlayback playback) {
    final wasPlaying = isPlaying;
    _playback = playback;
    _playbackAt = clock.now();
    if (!isCasting) return;
    if (playback.state == CastPlayerState.idle && playback.idleReason != CastIdleReason.none) {
      final finished = playback.idleReason == CastIdleReason.finished;
      unawaited(
        _finish(
          at: finished ? duration : playback.position,
          // Only a player somebody else already ended needs no ending.
          stopReceiver: playback.idleReason != CastIdleReason.stopped,
        ),
      );
      return;
    }
    if (wasPlaying != isPlaying) _reportProgress();
    notifyListeners();
  }

  /// The line dropped but nobody ended the video: a phone that slept, or a
  /// moment without Wi-Fi. The receiver is still playing, so go and find it.
  void _onClosed(CastSession session) {
    if (!identical(session, _session)) return;
    _detach();
    if (!isCasting) return;
    _rejoinsLeft = _rejoinAttempts;
    final sessionId = session.sessionId;
    _rejoinTimer?.cancel();
    _rejoinTimer = Timer.periodic(_rejoinInterval, (_) => unawaited(_rejoin(sessionId)));
    unawaited(_rejoin(sessionId));
    notifyListeners();
  }

  Future<void> _rejoin(String? sessionId) async {
    final device = _device;
    if (_rejoining || _session != null || device == null || sessionId == null) return;
    _rejoining = true;
    final generation = _generation;
    try {
      final session = await _openSession(device, rejoin: sessionId);
      if (generation != _generation || !isCasting) return session.close();
      _rejoinTimer?.cancel();
      _attach(session);
      notifyListeners();
    } catch (e) {
      if (generation != _generation) return;
      // The receiver answered, and what we started is no longer there.
      final gone = e is CastException && e.message == 'The player has gone';
      if (gone || --_rejoinsLeft <= 0) await _finish(at: position);
    } finally {
      _rejoining = false;
    }
  }

  Future<void> togglePlayback() async {
    final session = _session;
    if (session == null) return;
    await _try(() => isPlaying ? session.pause() : session.play());
  }

  Future<void> seek(Duration target) async {
    final session = _session;
    if (session == null) return;
    final end = duration;
    final clamped = target < Duration.zero
        ? Duration.zero
        : end > Duration.zero && target > end
        ? end
        : target;
    await _try(() => session.seek(clamped));
  }

  Future<void> setVolume(double level) async {
    final session = _session;
    if (session == null) return;
    await _try(() => session.setVolume(level));
  }

  Future<void> _try(Future<void> Function() command) async {
    try {
      await command();
    } on CastException catch (e) {
      appLogger.w('Cast command failed', error: e);
    }
  }

  /// Stops the receiver. Returns what was playing and where it had got to, so
  /// it can go on here.
  Future<CastRequest?> stop() async {
    final request = _request;
    if (request == null) return null;
    final at = position;
    await _finish(at: at, stopReceiver: true);
    return CastRequest(
      item: request.item,
      client: request.client,
      position: at,
      mediaIndex: request.mediaIndex,
      mediaSourceId: request.mediaSourceId,
      audioStreamId: request.audioStreamId,
      audioTrack: request.audioTrack,
      subtitle: request.subtitle,
    );
  }

  Future<void> _finish({required Duration at, bool stopReceiver = false}) async {
    final request = _request;
    final report = _report;
    if (request == null) return;
    _generation++;
    final length = duration;
    _reportTimer?.cancel();
    _rejoinTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    final session = _session;
    _detach();
    _request = null;
    _device = null;
    _report = null;
    _transcodeSessionId = null;
    _volume = null;
    _playback = const CastPlayback(state: CastPlayerState.idle);
    notifyListeners();
    if (session != null) unawaited(stopReceiver ? session.stop() : Future.sync(session.close));
    try {
      await report?.report(PlaybackReportSnapshot(state: 'stopped', position: at, duration: length));
      WatchStateNotifier().notifyProgress(
        item: request.item,
        viewOffset: at.inMilliseconds,
        duration: length.inMilliseconds,
        cacheServerId: request.client.cacheServerId,
        watchedThreshold: request.client.watchedThreshold,
        serverAcknowledged: true,
      );
    } catch (e, stackTrace) {
      appLogger.w('Could not save where casting stopped', error: e, stackTrace: stackTrace);
    }
  }

  void _reportProgress() {
    final report = _report;
    final request = _request;
    if (report == null || request == null || state == CastPlayerState.loading) return;
    final playing = isPlaying || state == CastPlayerState.buffering;
    unawaited(
      report
          .report(PlaybackReportSnapshot(state: playing ? 'playing' : 'paused', position: position, duration: duration))
          .then<void>((_) {}, onError: (Object e) => appLogger.d('Cast progress report failed', error: e)),
    );
    final client = request.client;
    final transcode = _transcodeSessionId;
    if (!playing && client is PlexClient && transcode != null) unawaited(client.pingTranscodeSession(transcode));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !isCasting) return;
    // Timers stood still while the app was suspended.
    _reportProgress();
    notifyListeners();
  }
}
