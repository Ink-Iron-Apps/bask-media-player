import '../media/media_item.dart';
import '../media/media_kind.dart';

final RegExp _separators = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _apostrophes = RegExp("['\u2019`]");
final RegExp _year = RegExp(r'^(?:19|20)\d{2}$');
final RegExp _episode = RegExp(r's(\d{1,2})[ ._-]?e(\d{1,3})(?:[ ._-]?e?(\d{1,3})(?!\d))?', caseSensitive: false);

/// Words too common to say which title a release belongs to.
const Set<String> _commonWords = {'a', 'an', 'and', 'at', 'for', 'in', 'of', 'on', 'the', 'to'};

const Map<String, String> _folded = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', //
  'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', //
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', //
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', //
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y', //
};

List<String> _words(String text) {
  final lower = text.toLowerCase().replaceAll(_apostrophes, '');
  final plain = lower.split('').map((char) => _folded[char] ?? char).join();
  return plain.split(_separators).where((word) => word.isNotEmpty).toList();
}

/// Whether [releaseName] (`The.Martian.2015.720p.BluRay.x264-SPARKS`) names
/// the film or episode [item].
///
/// Deliberately strict: a name that is missing or unrecognisable does not
/// match. It guards choices made without asking the viewer, where skipping a
/// good file costs nothing and taking one for another film does.
bool releaseNamesItem(String? releaseName, MediaItem item) {
  if (releaseName == null) return false;
  final release = _words(releaseName);
  final isEpisode = item.kind == MediaKind.episode;
  final titles = isEpisode ? [item.grandparentTitle] : [item.title, item.originalTitle];
  final named = titles.whereType<String>().where((title) => _namesTitle(release, title)).firstOrNull;
  if (named == null) return false;
  return isEpisode ? _episodeAgrees(releaseName, item) : _yearAgrees(release, named, item.year);
}

/// Three quarters of the telling words, so a shortened subtitle still counts while
/// a sequel or a namesake sharing some words does not.
bool _namesTitle(List<String> release, String title) {
  final all = _words(title);
  if (all.isEmpty) return false;
  final telling = all.where((word) => !_commonWords.contains(word)).toList();
  final wanted = telling.isEmpty ? all : telling;
  final present = release.toSet();
  return wanted.where(present.contains).length * 4 >= wanted.length * 3;
}

/// A year off by one is the usual festival-versus-release difference. A release
/// that states no year is not contradicted.
bool _yearAgrees(List<String> release, String title, int? year) {
  if (year == null) return true;
  final titleWords = _words(title).toSet();
  final years = release.where((word) => _year.hasMatch(word) && !titleWords.contains(word)).map(int.parse);
  return years.isEmpty || years.any((stated) => (stated - year).abs() <= 1);
}

bool _episodeAgrees(String releaseName, MediaItem item) {
  final stated = _episode.firstMatch(releaseName);
  final season = item.parentIndex;
  final episode = item.index;
  if (stated == null || season == null || episode == null) return true;
  if (int.parse(stated.group(1)!) != season) return false;
  final first = int.parse(stated.group(2)!);
  final last = int.tryParse(stated.group(3) ?? '') ?? first;
  return episode == first || (episode > first && episode <= last);
}
