import 'package:bask/media/ids.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_server_client.dart';
import 'package:bask/media/playback_report_metadata.dart';
import 'package:bask/services/cast/cast_controller.dart';
import 'package:bask/services/cast/cast_session.dart';
import 'package:bask/services/playback_initialization_types.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_helpers/media_items.dart';
import 'fake_cast_receiver.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeCastReceiver receiver;
  late CastController controller;
  late _Client client;

  setUp(() async {
    receiver = await FakeCastReceiver.start();
    controller = CastController(openSession: FakeCastReceiver.open);
    client = _Client();
  });
  tearDown(() async {
    await controller.stop();
    await receiver.close();
  });

  CastRequest request() => CastRequest(
    item: testMediaItem(id: '42', title: 'Film', durationMs: 6000000, serverId: 'server_1'),
    client: client,
    position: const Duration(minutes: 5),
  );

  test('casts from where the viewer was, and tells the server', () async {
    await controller.start(receiver.device, request());

    expect(client.options.single.forCast, isTrue);
    expect(controller.isCasting, isTrue);
    expect(controller.position, greaterThanOrEqualTo(const Duration(minutes: 5)));
    expect(receiver.ofType('LOAD').single['currentTime'], 300);
    await waitFor(() => client.reports.isNotEmpty);
    expect(client.reports.first.$1, 'started');
  });

  test('keeps the place it was asked for until there is a picture', () async {
    receiver.slowToStart = true;
    await controller.start(receiver.device, request());

    expect(controller.state, CastPlayerState.buffering);
    expect(controller.position, const Duration(minutes: 5));
    await waitFor(() => client.reports.isNotEmpty);
    expect(client.reports.map((report) => report.$2), everyElement(const Duration(minutes: 5)));

    receiver
      ..playerState = 'PLAYING'
      ..currentTime = 301
      ..announce();
    await waitFor(() => controller.isPlaying);
    expect(controller.position, greaterThanOrEqualTo(const Duration(seconds: 301)));

    final back = await controller.stop();
    expect(back!.position, greaterThanOrEqualTo(const Duration(seconds: 301)));
  });

  test('the clock stands still while the receiver waits for the picture', () async {
    receiver.playbackRate = 0;
    await controller.start(receiver.device, request());
    await controller.seek(const Duration(minutes: 30));

    expect(controller.state, CastPlayerState.buffering);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(controller.position, const Duration(minutes: 30));

    receiver
      ..playbackRate = 1
      ..announce();
    await waitFor(() => controller.isPlaying);
  });

  test('stopping frees the receiver and hands the position back', () async {
    await controller.start(receiver.device, request());
    await controller.seek(const Duration(minutes: 30));

    final back = await controller.stop();
    expect(back!.position.inMinutes, 30);
    expect(controller.isCasting, isFalse);
    await waitFor(() => !receiver.appRunning);
    expect(client.reports.last.$1, 'stopped');
    expect(client.reports.last.$2.inMinutes, 30);
  });

  test('a finished film is reported as watched to the end', () async {
    await controller.start(receiver.device, request());
    receiver.finish();
    await waitFor(() => client.reports.isNotEmpty && client.reports.last.$1 == 'stopped');
    expect(client.reports.last.$2, const Duration(seconds: 6000));
    expect(controller.isCasting, isFalse);
  });

  test('finds the video again after the line drops', () async {
    await controller.start(receiver.device, request());
    receiver.dropConnections();
    await waitFor(() => receiver.connections == 2 && !controller.isReconnecting);
    expect(controller.isCasting, isTrue);
    expect(receiver.ofType('LAUNCH'), hasLength(1));
  });

  test('lets go when the video was ended while the line was down', () async {
    await controller.start(receiver.device, request());
    receiver
      ..appRunning = false
      ..dropConnections();
    await waitFor(() => !controller.isCasting);
  });

  test('a refused video leaves nothing casting', () async {
    receiver.refusedHosts.add('server');
    await expectLater(controller.start(receiver.device, request()), throwsA(isA<CastException>()));
    expect(controller.isCasting, isFalse);
    expect(client.reports, isEmpty);
    await waitFor(() => !receiver.appRunning);
  });
}

class _Client extends Fake implements MediaServerClient {
  final List<PlaybackInitializationOptions> options = [];
  final List<(String, Duration)> reports = [];

  @override
  MediaBackend get backend => MediaBackend.jellyfin;

  @override
  ServerId get serverId => ServerId('server_1');

  @override
  double get watchedThreshold => 0.9;

  @override
  String thumbnailUrl(String? path, {int? width, int? height, bool cover = true}) => '';

  @override
  Future<PlaybackInitializationResult> getPlaybackInitialization(PlaybackInitializationOptions options) async {
    this.options.add(options);
    return PlaybackInitializationResult(
      availableVersions: const [],
      videoUrl: 'http://server/start.m3u8',
      isOffline: false,
      isTranscoding: true,
      playMethod: 'Transcode',
    );
  }

  @override
  Future<void> reportPlaybackStarted({
    required String itemId,
    required Duration position,
    Duration? duration,
    String? playSessionId,
    String? playMethod,
    String? liveStreamId,
    String? mediaSourceId,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
  }) async => reports.add(('started', position));

  @override
  Future<void> reportPlaybackProgress({
    required String itemId,
    required Duration position,
    required Duration duration,
    bool isPaused = false,
    String? playSessionId,
    String? playMethod,
    String? liveStreamId,
    String? mediaSourceId,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
  }) async => reports.add((isPaused ? 'paused' : 'playing', position));

  @override
  Future<void> reportPlaybackStopped({
    required String itemId,
    required Duration position,
    Duration? duration,
    String? playSessionId,
    String? liveStreamId,
    String? mediaSourceId,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    PlaybackReportMetadata report = const PlaybackReportMetadata.live(),
  }) async => reports.add(('stopped', position));
}
