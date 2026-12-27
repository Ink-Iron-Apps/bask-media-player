import 'dart:typed_data';

import 'package:bask/services/cast/cast_message.dart';
import 'package:bask/services/cast/cast_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_cast_receiver.dart';

void main() {
  group('CastFrameReader', () {
    test('puts messages back together however the bytes arrive', () {
      final long = CastMessage(sourceId: 'a', destinationId: 'b', namespace: 'n', payload: '{"é":"${'x' * 300}"}');
      const short = CastMessage(sourceId: 's', destinationId: 'd', namespace: 'm', payload: '{}');
      final reader = CastFrameReader();
      final read = [
        for (final byte in [...long.encode(), ...short.encode()]) ...reader.add([byte]),
      ];
      expect(read.map((message) => message.payload), [long.payload, '{}']);
      expect(read.first.sourceId, 'a');
      expect(read.first.destinationId, 'b');
      expect(read.first.namespace, 'n');
      expect(CastFrameReader().add([...long.encode(), ...short.encode()]), hasLength(2));
    });

    test('refuses what is not Cast', () {
      expect(() => CastFrameReader().add('HTTP/1.1 400 Bad Request'.codeUnits), throwsFormatException);
      expect(() => CastMessage.decode(Uint8List.fromList([0x12, 0x20, 1])), throwsFormatException);
    });
  });

  group('CastSession', () {
    late FakeCastReceiver receiver;
    setUp(() async => receiver = await FakeCastReceiver.start());
    tearDown(() => receiver.close());

    test('starts the player, loads at the position and controls it', () async {
      final session = await FakeCastReceiver.open(receiver.device);
      final states = <CastPlayback>[];
      session.playback.listen(states.add);

      await session.load(
        const CastMedia(url: 'http://server/start.m3u8', title: 'Film'),
        position: const Duration(minutes: 10),
      );
      final load = receiver.ofType('LOAD').single;
      expect(load['currentTime'], 600);
      expect((load['media'] as Map)['hlsSegmentFormat'], 'ts');

      await session.pause();
      await session.seek(const Duration(minutes: 20));
      await waitFor(() => states.length >= 3);
      expect(states.last.state, CastPlayerState.paused);
      expect(states.last.position, const Duration(minutes: 20));
      expect(states.last.duration, const Duration(seconds: 6000));
      expect(receiver.ofType('SEEK').single['mediaSessionId'], 7);

      await session.stop();
      expect(receiver.appRunning, isFalse);
      expect(session.isClosed, isTrue);
    });

    test('says so when the receiver cannot play the video', () async {
      receiver.refusedHosts.add('server');
      final session = await FakeCastReceiver.open(receiver.device);
      addTearDown(session.close);
      await expectLater(
        session.load(const CastMedia(url: 'http://server/start.m3u8', title: 'Film')),
        throwsA(isA<CastException>()),
      );
    });

    test('rejoins its own player and nobody else\'s', () async {
      final first = await FakeCastReceiver.open(receiver.device);
      final id = first.sessionId!;
      first.close();
      final second = await FakeCastReceiver.open(receiver.device, rejoin: id);
      expect(receiver.ofType('LAUNCH'), hasLength(1));
      second.close();
      receiver.appRunning = false;
      await expectLater(FakeCastReceiver.open(receiver.device, rejoin: id), throwsA(isA<CastException>()));
    });

    test('a dropped connection ends waiting commands', () async {
      final session = await FakeCastReceiver.open(receiver.device);
      receiver.dropConnections();
      await session.closed;
      await expectLater(session.setVolume(0.5), throwsA(isA<CastException>()));
    });
  });
}
