import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bask/mpv/mpv.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/services/subtitle_sync/speech_sampler.dart';
import 'package:bask/services/subtitle_sync/subtitle_auto_sync.dart';
import 'package:bask/services/subtitle_sync/subtitle_speech_aligner.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_helpers/media_items.dart';
import '../../test_helpers/prefs.dart';

void main() {
  late Directory temp;
  final item = testMediaItem(id: 'film', serverId: 'server-a');
  const uri = 'http://server/library/streams/7?X-Plex-Token=one';
  const source = (
    url: 'http://server/film.mkv',
    headers: <String, String>{'X-Test': '1'},
    duration: Duration(minutes: 100),
    bitrateKbps: 4000,
  );
  final subtitle = [
    for (var i = 0; i < 40; i++)
      '${i + 1}\n00:${(i + 10).toString().padLeft(2, '0')}:01,000 --> 00:${(i + 10).toString().padLeft(2, '0')}:03,000\nLine\n',
  ].join('\n');

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
    temp = await Directory.systemTemp.createTemp('auto_sync_test');
  });
  tearDown(() => temp.delete(recursive: true));

  (SubtitleAutoSync, List<_FilePlayer>) subject({bool ends = true}) {
    final players = <_FilePlayer>[];
    final sampler = SpeechSampler(
      createPlayer: () {
        final player = _FilePlayer(ends: ends);
        players.add(player);
        return player;
      },
      directory: () async => temp,
    );
    return (SubtitleAutoSync(sampler: sampler, fetch: (_) async => subtitle), players);
  }

  test('reads three stretches to files, tidies up, and remembers the answer', () async {
    final (sync, players) = subject();
    final result = await sync.measure(item: item, subtitleUri: uri, source: source);

    expect(result, isNotNull);
    final player = players.single;
    expect(player.properties['ao'], 'pcm');
    expect(player.properties['length'], '150');
    expect(player.opened.map((media) => media.start), const [
      Duration(minutes: 20),
      Duration(minutes: 50),
      Duration(minutes: 80),
    ]);
    expect(player.opened.first.headers, source.headers);
    expect(player.disposed, isTrue);
    expect(temp.listSync(), isEmpty);

    // Another session, with another token.
    final again = await sync.measure(item: item, subtitleUri: uri.replaceAll('one', 'two'), source: source);
    expect(again?.verdict, result?.verdict);
    expect(players, hasLength(1));
  });

  test('cancelling waits for the borrowed player to be gone and saves nothing', () async {
    final (sync, players) = subject(ends: false);
    final measuring = sync.measure(item: item, subtitleUri: uri, source: source);
    while (players.isEmpty || players.single.opened.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    await sync.cancel();
    expect(players.single.disposed, isTrue);
    expect(await measuring, isNull);
    expect(SubtitleAutoSync.saved(item, uri), isNull);
  });

  test('gives up on a file that cannot be measured, unless asked to insist', () async {
    final (_, players) = subject();
    final sampler = SpeechSampler(
      createPlayer: () {
        final player = _FilePlayer(fails: true);
        players.add(player);
        return player;
      },
      directory: () async => temp,
    );
    final sync = SubtitleAutoSync(sampler: sampler, fetch: (_) async => subtitle);
    for (var i = 0; i < 4; i++) {
      expect(await sync.measure(item: item, subtitleUri: uri, source: source), isNull);
    }
    expect(players, hasLength(2));
    await sync.measure(item: item, subtitleUri: uri, source: source, insist: true);
    expect(players, hasLength(3));
  });

  test('a rejected correction stays rejected', () async {
    await SubtitleAutoSync.reject(item, uri);
    final (sync, players) = subject();
    final result = await sync.measure(item: item, subtitleUri: uri, source: source);
    expect(result?.verdict, SubtitleSyncVerdict.unsure);
    expect(players, isEmpty);
  });

  test('reads less of a heavy file, and nothing of a very heavy or very short one', () {
    Duration? stretch({int? kbps, Duration duration = const Duration(hours: 2)}) =>
        SubtitleAutoSync.stretchFor((url: '', headers: const {}, duration: duration, bitrateKbps: kbps));
    expect(stretch(), const Duration(seconds: 150));
    expect(stretch(kbps: 4000), const Duration(seconds: 150));
    expect(stretch(kbps: 10000), const Duration(seconds: 80));
    expect(stretch(kbps: 60000), isNull);
    expect(stretch(duration: const Duration(minutes: 5)), isNull);
  });
}

/// Writes a file where mpv would, and ends.
class _FilePlayer implements Player {
  _FilePlayer({this.ends = true, this.fails = false});

  final bool ends;
  final bool fails;
  final Map<String, String> properties = {};
  final List<Media> opened = [];
  final _completed = StreamController<bool>.broadcast();
  final _errors = StreamController<PlayerError>.broadcast();

  @override
  bool disposed = false;

  @override
  late final PlayerStreams streams = _Streams(_completed.stream, _errors.stream);

  @override
  Future<void> setProperty(String name, String value) async => properties[name] = value;

  @override
  Future<int?> open(
    Media media, {
    bool play = true,
    bool isLive = false,
    List<SubtitleTrack>? externalSubtitles,
    Duration? timelineDuration,
    Duration timelineOffset = Duration.zero,
    bool startLivePlaylistFromBeginning = false,
  }) async {
    opened.add(media);
    if (fails) {
      scheduleMicrotask(() => _errors.add(const PlayerError('no')));
      return 1;
    }
    final samples = Int16List(30 * 16000);
    for (var i = 0; i < samples.length; i++) {
      // Speech-like for five seconds out of every ten.
      samples[i] = (i ~/ 80000).isEven && (i ~/ 2000).isEven ? (i * 7919) % 6000 - 3000 : 0;
    }
    File(properties['ao-pcm-file']!).writeAsBytesSync(samples.buffer.asUint8List());
    if (ends) scheduleMicrotask(() => _completed.add(true));
    return 1;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose({bool preserveDisplayMode = false}) async {
    disposed = true;
    await _completed.close();
    await _errors.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Streams implements PlayerStreams {
  _Streams(this.completed, this.error);

  @override
  final Stream<bool> completed;
  @override
  final Stream<PlayerError> error;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
