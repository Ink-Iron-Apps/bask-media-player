/// One file of an audiobook and where in the book it starts.
class AudiobookFile {
  /// The track this file is on the server.
  final String key;
  final Duration start;
  final Duration duration;

  const AudiobookFile({required this.key, required this.start, required this.duration});
}

class AudiobookChapter {
  final String title;
  final Duration start;
  final Duration end;

  const AudiobookChapter({required this.title, required this.start, required this.end});
}

/// A whole audiobook as Bask Media Server describes one: a single place in it
/// however many files it is in, counted from its beginning.
class Audiobook {
  final String key;
  final String title;
  final String? subtitle;
  final String author;
  final String? authorKey;
  final List<String> narrators;
  final String? series;
  final String? seriesPosition;
  final int? year;
  final String? thumbPath;
  final Duration duration;
  final Duration place;
  final bool finished;

  /// When the place last moved, in seconds, and zero for a book never opened.
  final int updatedAt;
  final String? description;

  /// Only on a book read by itself; a listing leaves both empty.
  final List<AudiobookFile> files;
  final List<AudiobookChapter> chapters;

  const Audiobook({
    required this.key,
    required this.title,
    required this.author,
    required this.duration,
    this.subtitle,
    this.authorKey,
    this.narrators = const [],
    this.series,
    this.seriesPosition,
    this.year,
    this.thumbPath,
    this.place = Duration.zero,
    this.finished = false,
    this.updatedAt = 0,
    this.description,
    this.files = const [],
    this.chapters = const [],
  });

  factory Audiobook.fromJson(Map<String, dynamic> json) {
    Duration ms(Map<String, dynamic> from, String key) => Duration(milliseconds: (from[key] as num?)?.toInt() ?? 0);
    List<Map<String, dynamic>> list(String key) => [
      for (final one in json[key] as List? ?? const []) (one as Map).cast<String, dynamic>(),
    ];
    return Audiobook(
      key: json['key'] as String,
      title: json['title'] as String? ?? '',
      subtitle: json['subtitle'] as String?,
      author: json['author'] as String? ?? '',
      authorKey: json['authorKey'] as String?,
      narrators: [for (final name in json['narrators'] as List? ?? const []) name as String],
      series: json['series'] as String?,
      seriesPosition: json['seriesPosition'] as String?,
      year: (json['year'] as num?)?.toInt(),
      thumbPath: json['thumb'] as String?,
      duration: ms(json, 'durationMs'),
      place: ms(json, 'placeMs'),
      finished: json['finished'] as bool? ?? false,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      description: json['description'] as String?,
      files: [
        for (final file in list('files'))
          AudiobookFile(key: file['key'] as String, start: ms(file, 'startMs'), duration: ms(file, 'durationMs')),
      ],
      chapters: [
        for (final chapter in list('chapters'))
          AudiobookChapter(
            title: chapter['title'] as String? ?? '',
            start: ms(chapter, 'startMs'),
            end: ms(chapter, 'endMs'),
          ),
      ],
    );
  }

  bool get started => !finished && place > Duration.zero;

  Duration get remaining => place >= duration ? Duration.zero : duration - place;

  double get fraction => duration <= Duration.zero ? 0 : (place.inMilliseconds / duration.inMilliseconds).clamp(0, 1);

  /// Which file holds a place in the book, and how far into that file it is.
  /// Null for a book with no files.
  ({AudiobookFile file, Duration offset})? locate(Duration place) {
    if (files.isEmpty) return null;
    final file = files.lastWhere((file) => file.start <= place, orElse: () => files.first);
    final offset = place - file.start;
    return (file: file, offset: offset.isNegative ? Duration.zero : offset);
  }
}

/// Where a book comes in its series, as something to sort by: the first number
/// of "3", "0.5" or "1-3". A book with none goes last.
double seriesOrder(String? position) {
  final match = RegExp(r'^\d+(\.\d+)?').firstMatch(position?.trim() ?? '');
  return match == null ? double.infinity : double.parse(match[0]!);
}

/// Books by author, each author's series together and in order.
List<Audiobook> sortedByAuthor(List<Audiobook> books) {
  int compareText(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
  return [...books]..sort((a, b) {
    final author = compareText(a.author, b.author);
    if (author != 0) return author;
    // A book in no series files among them by its title.
    final series = compareText(a.series ?? a.title, b.series ?? b.title);
    if (series != 0) return series;
    final order = seriesOrder(a.seriesPosition).compareTo(seriesOrder(b.seriesPosition));
    return order != 0 ? order : compareText(a.title, b.title);
  });
}
