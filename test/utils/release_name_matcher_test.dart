import 'package:bask/media/media_kind.dart';
import 'package:bask/utils/release_name_matcher.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/media_items.dart';

void main() {
  bool movie(String title, int? year, String? release, {String? originalTitle}) =>
      releaseNamesItem(release, testMediaItem(title: title, year: year, originalTitle: originalTitle));

  bool episode(String release, {int season = 1, int number = 2}) => releaseNamesItem(
    release,
    testMediaItem(
      kind: MediaKind.episode,
      title: 'Part 2',
      grandparentTitle: "Schitt's Creek",
      parentIndex: season,
      index: number,
    ),
  );

  test('accepts the names real releases use', () {
    expect(movie('The Martian', 2015, 'The.Martian.2015.720p.BluRay.x264-SPARKS'), isTrue);
    expect(movie('The Hunt for Red October', 1990, 'The.Hunt.For.Red.October.1990.1080p.BluRay.x264.anoXmous'), isTrue);
    expect(movie('Uncharted', 2022, 'Uncharted.2022.1080p.Bluray.DTS-HD.MA.5.1.X264-EVO'), isTrue);
    expect(
      movie(
        'Willy Wonka & the Chocolate Factory',
        1971,
        'Willy.Wonka.&.the.Chocolate.Factory.1971.Blu-ray.Re.x264.1080p.DTS-HDS.ENG',
      ),
      isTrue,
    );
    expect(
      movie('Percy Jackson & the Olympians: The Lightning Thief', 2010, 'Percy Jackson The Lightning Thief (2010)'),
      isTrue,
    );
    expect(movie('Amélie', 2001, 'Amelie.2001.BluRay'), isTrue);
    expect(movie('Spirited Away', 2001, 'Le.Voyage.2002.DVDRip', originalTitle: 'Le Voyage'), isTrue);
  });

  test('rejects another film', () {
    expect(movie('The Day After Tomorrow', 2004, 'The.Mountain.Between.Us.2017.720p.BluRay.x264-DRONES'), isFalse);
    expect(movie('Jurassic World', 2015, 'Jurassic.Park.1993.1080p'), isFalse);
    expect(movie('Charlie and the Chocolate Factory', 2005, 'Willy.Wonka.and.the.Chocolate.Factory'), isFalse);
  });

  test('rejects a remake by its year, without tripping on a year in the title', () {
    expect(movie('Dune', 2021, 'Dune.1984.1080p'), isFalse);
    expect(movie('Dune', 2021, 'Dune.1080p.WEB'), isTrue);
    expect(movie('2012', 2009, '2012.1080p.BluRay'), isTrue);
    expect(movie('Blade Runner 2049', 2017, 'Blade.Runner.2049.2017.BluRay'), isTrue);
  });

  test('a missing name is no evidence', () {
    expect(movie('Clue', 1985, null), isFalse);
    expect(movie('Clue', 1985, ''), isFalse);
  });

  test('an episode needs its show, and its own number when one is stated', () {
    expect(episode('Schitts.Creek.S01E02.720p.HDTV'), isTrue);
    expect(episode("Schitt's Creek - Complete"), isTrue);
    expect(episode('Schitts.Creek.S01E01E02.720p'), isTrue);
    expect(episode('Schitts.Creek.S01E03.720p.HDTV'), isFalse);
    expect(episode('Schitts.Creek.S02E02.720p.HDTV'), isFalse);
    expect(episode('Other.Show.S01E02.720p.HDTV'), isFalse);
  });
}
