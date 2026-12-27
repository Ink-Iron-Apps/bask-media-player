import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_source_info.dart';
import 'package:bask/models/plex/plex_subtitle_search_result.dart';
import 'package:bask/services/subtitle_fixer.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/media_items.dart';

void main() {
  final MediaItem movie = testMediaItem(
    id: 'm1',
    kind: MediaKind.movie,
    title: 'The Martian',
    year: 2015,
    serverId: 'server-a',
  );

  MediaSubtitleTrack track(
    int id, {
    String language = 'eng',
    bool external = false,
    bool forced = false,
    String? title,
  }) => MediaSubtitleTrack(
    id: id,
    languageCode: language,
    external: external,
    forced: forced,
    selected: false,
    title: title,
  );

  PlexSubtitleSearchResult result(
    String key, {
    String title = 'The.Martian.2015.1080p',
    bool downloaded = false,
    bool forced = false,
  }) => PlexSubtitleSearchResult(id: 0, key: key, title: '$title-$key', downloaded: downloaded, forced: forced);

  SubtitleFixer fixer() => SubtitleFixer(item: movie, fallbackLanguageCode: 'en');

  test('takes a leftover timing change off before changing the subtitle', () async {
    final target = _Target([track(1, external: true), track(2)], offsetMs: 2500, speed: 1.0427, speedChosen: true);
    final subject = fixer();

    expect(await subject.next(target), SubtitleFixStep.clearedTiming);
    expect((target.streamId, target.offsetMs, target.speed), (1, 0, 1.0));

    expect(await subject.undo(target), isTrue);
    expect((target.offsetMs, target.speed, target.speedChosen), (2500, 1.0427, true));
    expect(subject.canUndo, isFalse);
  });

  test('prefers a track inside the video, in the same language, that is not forced', () async {
    final target = _Target([
      track(1, external: true),
      track(2, external: true),
      track(3, language: 'spa'),
      track(4, forced: true),
      track(5),
    ]);
    final subject = fixer();

    expect(await subject.next(target), SubtitleFixStep.switchedTrack);
    expect(target.streamId, 5);
    expect(await subject.next(target), SubtitleFixStep.switchedTrack);
    expect(target.streamId, 2);
    expect(await subject.next(target), SubtitleFixStep.exhausted);
    expect(target.streamId, 2, reason: 'running out of ideas leaves the screen alone');
  });

  test('downloads only releases of this film, not twice, and stops at the limit', () async {
    final target = _Target(
      [track(1, external: true)],
      results: [
        result('other', title: 'Red.Planet.2000'),
        result('have', downloaded: true),
        result('signs', forced: true),
        for (final key in ['a', 'b', 'c', 'd']) result(key),
      ],
    );
    final subject = fixer();

    for (var i = 0; i < SubtitleFixer.maxDownloads; i++) {
      expect(await subject.next(target), SubtitleFixStep.downloaded);
    }
    expect(target.downloads, ['a', 'b', 'c']);
    expect(await subject.next(target), SubtitleFixStep.exhausted);
    expect(target.downloads, hasLength(3));
  });

  test('a failed step moves on to the next one and leaves nothing to undo', () async {
    final target = _Target([track(1, external: true), track(2), track(3)])..refuseSwitchTo.add(2);
    final subject = fixer();

    expect(await subject.next(target), SubtitleFixStep.failed);
    expect(subject.canUndo, isFalse);
    expect(await subject.next(target), SubtitleFixStep.switchedTrack);
    expect(target.streamId, 3);
    expect(await subject.undo(target), isTrue);
    expect(target.streamId, 1);
  });

  test('leaves the rate free to be measured for the file it moves to', () async {
    final target = _Target([track(1, external: true), track(2)], speed: 1.0427);
    final subject = fixer();

    await subject.next(target);
    expect(target.speedChosen, isTrue, reason: 'otherwise the measured rate would come straight back');
    await subject.next(target);
    expect(target.speedChosen, isFalse);
  });

  test('lines the subtitle up with the speech before trying another, and can go back', () async {
    final target = _Target([track(1, external: true), track(2)])..alignment[1] = -6100;
    final subject = fixer();

    expect(await subject.next(target), SubtitleFixStep.aligned);
    expect((target.streamId, target.offsetMs), (1, -6100));

    expect(await subject.undo(target), isTrue);
    expect(target.offsetMs, 0);
    expect(target.speedChosen, isTrue, reason: 'the measurement must not put itself back');

    expect(await subject.next(target), SubtitleFixStep.switchedTrack);
    expect(target.alignments, 1);
  });

  test('a measured timing the viewer calls wrong is not measured again', () async {
    final target = _Target([track(1, external: true), track(2)], offsetMs: -6100)
      ..measured = true
      ..alignment[1] = -6100;
    final subject = fixer();

    expect(await subject.next(target), SubtitleFixStep.clearedTiming);
    expect(await subject.next(target), SubtitleFixStep.switchedTrack);
    expect(target.alignments, 0);
  });

  test('does nothing once the video has changed', () async {
    final target = _Target([track(1), track(2)])..gone = true;
    expect(await fixer().next(target), SubtitleFixStep.ignored);
  });
}

class _Target implements SubtitleFixTarget {
  _Target(this.tracks, {this.offsetMs = 0, this.speed = 1.0, this.speedChosen = false, this.results = const []})
    : streamId = tracks.first.id;

  @override
  final List<MediaSubtitleTrack> tracks;
  final List<PlexSubtitleSearchResult> results;
  final Set<int> refuseSwitchTo = {};
  final List<String> downloads = [];
  int streamId;
  int offsetMs;
  double speed;
  bool speedChosen;
  bool gone = false;
  bool measured = false;

  /// What timing the lines by the speech comes to, by stream.
  final Map<int, int> alignment = {};
  int alignments = 0;

  @override
  SubtitleFixSnapshot? get current => gone
      ? null
      : (streamId: streamId, offsetMs: offsetMs, speed: speed, speedChosen: speedChosen, measured: measured);

  @override
  Future<void> setTiming({required int offsetMs, required double speed, required bool speedChosen}) async {
    this.offsetMs = offsetMs;
    this.speed = speed;
    this.speedChosen = speedChosen;
  }

  @override
  Future<bool> align() async {
    alignments++;
    final offset = alignment[streamId];
    if (offset == null) return false;
    offsetMs = offset;
    return true;
  }

  @override
  Future<bool> switchTo(int streamId) async {
    if (refuseSwitchTo.contains(streamId)) return false;
    this.streamId = streamId;
    return true;
  }

  @override
  Future<List<PlexSubtitleSearchResult>> search(String languageCode) async => results;

  @override
  Future<bool> downloadAndSwitch(PlexSubtitleSearchResult result, String languageCode) async {
    downloads.add(result.key);
    final id = 100 + downloads.length;
    tracks.add(
      MediaSubtitleTrack(
        id: id,
        languageCode: 'eng',
        external: true,
        forced: false,
        selected: true,
        title: result.title,
      ),
    );
    streamId = id;
    return true;
  }
}
