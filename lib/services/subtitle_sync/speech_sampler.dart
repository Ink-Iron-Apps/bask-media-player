import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../mpv/mpv.dart';
import '../../utils/app_logger.dart';
import 'speech_profile.dart';

/// Reads short stretches of a video's sound without playing them.
///
/// mpv can write its audio to a file instead of a sound device, and then runs
/// as fast as it can read: a few seconds for minutes of sound. This borrows the
/// audio-only core music uses, which is never alive while a video plays, so
/// the player on screen is not involved. Whoever needs that core for music
/// must wait for [cancel] first.
class SpeechSampler {
  SpeechSampler({this.createPlayer = Player.audio, this._directory = getTemporaryDirectory});

  final Player Function() createPlayer;
  final Future<Directory> Function() _directory;

  /// Away from both ends, where titles and credits run without dialogue.
  static const List<double> _places = [0.2, 0.5, 0.8];
  static const Duration longestStretch = Duration(seconds: 150);
  static const Duration shortestStretch = Duration(seconds: 60);
  static const Duration _stretchTimeout = Duration(seconds: 90);

  Completer<void>? _cancelled;
  Future<void>? _running;

  bool get isRunning => _running != null;

  /// Empty when it was cancelled, or nothing could be read.
  Future<List<SpeechProfile>> sample({
    required String url,
    required Map<String, String> headers,
    required Duration duration,
    required Duration stretch,
  }) async {
    await cancel();
    final cancelled = _cancelled = Completer<void>();
    final work = _sample(url, headers, duration, stretch, cancelled);
    final running = _running = work.then<void>((_) {}, onError: (_) {});
    try {
      return await work;
    } finally {
      if (identical(_running, running)) _running = null;
    }
  }

  /// Completes once the borrowed core is gone.
  Future<void> cancel() async {
    final cancelled = _cancelled;
    if (cancelled != null && !cancelled.isCompleted) cancelled.complete();
    await _running;
  }

  Future<List<SpeechProfile>> _sample(
    String url,
    Map<String, String> headers,
    Duration duration,
    Duration stretch,
    Completer<void> cancelled,
  ) async {
    final folder = await (await _directory()).createTemp('subtitle_sync');
    final files = <({File file, int startMs})>[];
    try {
      final player = createPlayer();
      try {
        for (final MapEntry(:key, :value) in {
          'ao': 'pcm',
          'ao-pcm-waveheader': 'no',
          // Each stretch goes to a file of its own.
          'gapless-audio': 'no',
          'audio-format': 's16',
          'audio-samplerate': '${SpeechProfile.sampleRate}',
          'audio-channels': 'mono',
          'length': '${stretch.inSeconds}',
          // Reading far ahead would fetch video nobody is going to use.
          'demuxer-max-bytes': '16MiB',
          'demuxer-readahead-secs': '10',
        }.entries) {
          await player.setProperty(key, value);
        }
        for (final (index, place) in _places.indexed) {
          if (cancelled.isCompleted) return const [];
          final start = duration * place;
          final file = File(p.join(folder.path, '$index.pcm'));
          await player.setProperty('ao-pcm-file', file.path);
          // The end of a stretch pauses the core, like the end of any file.
          await player.setProperty('pause', 'no');
          final ended = player.streams.completed.firstWhere((completed) => completed);
          final failed = player.streams.error.first;
          await player.open(Media(url, headers: headers, start: start));
          final finished = await Future.any([
            ended.then((_) => true, onError: (_) => false),
            failed.then((_) => false, onError: (_) => false),
            cancelled.future.then((_) => false),
          ]).timeout(_stretchTimeout, onTimeout: () => false);
          await player.stop();
          if (cancelled.isCompleted) return const [];
          if (finished) files.add((file: file, startMs: start.inMilliseconds));
        }
      } finally {
        // Also what flushes the last file.
        await player.dispose();
      }

      final profiles = <SpeechProfile>[];
      for (final (:file, :startMs) in files) {
        if (cancelled.isCompleted || !await file.exists()) continue;
        final bytes = await file.readAsBytes();
        final samples = bytes.buffer.asInt16List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 2);
        final profile = await _profile(samples, startMs);
        if (profile != null) profiles.add(profile);
      }
      return cancelled.isCompleted ? const [] : profiles;
    } finally {
      try {
        await folder.delete(recursive: true);
      } catch (e) {
        appLogger.d('Subtitle sync: could not remove the samples', error: e);
      }
    }
  }

  static Future<SpeechProfile?> _profile(Int16List samples, int startMs) =>
      Isolate.run(() => SpeechProfile.fromPcm(samples, startMs: startMs));
}
