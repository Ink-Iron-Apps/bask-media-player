import 'dart:math';

import '../media/library_genre.dart';
import '../media/library_query.dart';
import '../media/media_item.dart';
import '../media/media_kind.dart';
import '../media/media_library.dart';
import '../media/media_server_client.dart';
import '../utils/app_logger.dart';
import '../utils/content_utils.dart';

/// How long the viewer has. Films only: a show's runtime says little about
/// an evening.
enum PickLength {
  any(null, null),
  short(null, 95),
  medium(95, 125),
  long(125, null);

  const PickLength(this.minMinutes, this.maxMinutes);

  final int? minMinutes;
  final int? maxMinutes;

  bool accepts(int? durationMs) {
    if (this == any) return true;
    if (durationMs == null || durationMs <= 0) return false;
    final minutes = durationMs / 60000;
    return (minMinutes == null || minutes >= minMinutes!) && (maxMinutes == null || minutes < maxMinutes!);
  }
}

/// What the viewer is in the mood for, as the genres that serve it.
///
/// Matched on the words in a genre's own title, because servers disagree on
/// the exact name: "Science Fiction", "Sci-Fi" and "Sci-Fi & Fantasy" are one
/// mood. A library whose genres are in another language offers only "any".
enum PickMood {
  any({}),
  funny({'comedy', 'stand-up'}),
  exciting({'action', 'adventure', 'thriller'}),
  scary({'horror'}),
  heartfelt({'romance', 'drama'}),
  strange({'science fiction', 'sci-fi', 'fantasy', 'mystery'}),
  family({'family', 'animation', 'children', 'kids'}),
  real({'documentary', 'history', 'biography'});

  const PickMood(this.genres);

  final Set<String> genres;

  bool matches(LibraryGenre genre) {
    final title = genre.title.toLowerCase();
    return genres.any(title.contains);
  }
}

class PickRequest {
  const PickRequest({
    this.kind = MediaKind.movie,
    this.length = PickLength.any,
    this.mood = PickMood.any,
    this.unwatchedOnly = true,
  });

  final MediaKind kind;
  final PickLength length;
  final PickMood mood;
  final bool unwatchedOnly;

  PickRequest copyWith({MediaKind? kind, PickLength? length, PickMood? mood, bool? unwatchedOnly}) => PickRequest(
    kind: kind ?? this.kind,
    length: length ?? this.length,
    mood: mood ?? this.mood,
    unwatchedOnly: unwatchedOnly ?? this.unwatchedOnly,
  );

  bool accepts(MediaItem item) {
    if (item.kind != kind) return false;
    if (kind == MediaKind.movie && !length.accepts(item.durationMs)) return false;
    if (mood == PickMood.family && !_suitsFamily(item)) return false;
    // Something half finished is already on Continue Watching.
    if (unwatchedOnly && (item.isWatched || item.isPartiallyWatched || item.hasActiveProgress)) return false;
    return !_isVideoFeed(item);
  }

  /// Ratings that mean "for children, or for everyone", across the systems
  /// servers use. A country prefix ("gb/PG") is dropped first.
  static const _familyRatings = {
    'g', 'pg', 'tv-y', 'tv-y7', 'tv-y7-fv', 'tv-g', 'tv-pg', 'u', 'uc', 'approved', //
    'all', 'al', 'tp', 't', 'l', '0', '0+', '6', '6+', '7', '7+', '8', '8+', '9', '9+', '10', '10+',
  };

  /// The genre alone is not enough: plenty of animation is made for adults.
  /// A title without a rating anyone recognises has to be filed as family or
  /// children's viewing, not merely as animation.
  static bool _suitsFamily(MediaItem item) {
    final rating = formatContentRating(item.contentRating).trim().toLowerCase();
    if (_familyRatings.contains(rating)) return true;
    if (!_unrated.contains(rating)) return false;
    return (item.genres ?? const <String>[]).map((genre) => genre.toLowerCase()).any(_isFamilyGenre);
  }

  static const _unrated = {'', 'nr', 'not rated', 'unrated', 'none'};

  static bool _isFamilyGenre(String genre) =>
      genre.contains('family') || genre.contains('children') || genre.contains('kids');

  /// Home videos and channel archives sit in libraries of the same kind, and
  /// are not what anyone means by a film or a show.
  static bool _isVideoFeed(MediaItem item) {
    final guid = item.guid;
    return guid != null && (guid.contains('.agents.none://') || guid.contains('.agents.youtube://'));
  }
}

/// Draws a few titles that fit, from every library that might hold one.
class TitlePicker {
  TitlePicker({required this.clientFor, Random? random}) : _random = random ?? Random();

  final MediaServerClient? Function(MediaLibrary library) clientFor;
  final Random _random;

  static const int pickCount = 3;

  /// Drawn at random per library, then narrowed here. Large enough that a
  /// narrow request still finds something in one round trip.
  static const int _sampleSize = 200;

  final Set<String> _shown = {};
  final Map<String, List<LibraryGenre>> _genres = {};

  /// Up to [pickCount] titles for [request], preferring ones not offered yet.
  ///
  /// Throws only when every library failed; one unreachable server does not
  /// cost the picks from the others.
  Future<List<MediaItem>> pick(PickRequest request, List<MediaLibrary> libraries) async {
    final sources = libraries.where((library) => !library.isShared && library.kind == request.kind).toList();
    Object? failure;
    StackTrace? failureTrace;
    var answered = 0;
    final drawn = await Future.wait([
      for (final library in sources)
        () async {
          try {
            final items = await _sample(library, request);
            answered++;
            return items;
          } catch (e, stackTrace) {
            appLogger.w('Could not pick from ${library.title}', error: e, stackTrace: stackTrace);
            failure = e;
            failureTrace = stackTrace;
            return const <MediaItem>[];
          }
        }(),
    ]);
    if (answered == 0 && failure != null) Error.throwWithStackTrace(failure!, failureTrace!);

    // The same film can be in two libraries or on two servers.
    final byIdentity = <String, MediaItem>{};
    for (final item in drawn.expand((items) => items).where(request.accepts)) {
      byIdentity.putIfAbsent(_identity(item), () => item);
    }
    final fitting = byIdentity.entries.toList()..shuffle(_random);
    final fresh = fitting.where((entry) => !_shown.contains(entry.key)).toList();
    // Everything that fits has been offered: start over rather than run dry.
    if (fresh.isEmpty) _shown.removeAll(fitting.map((entry) => entry.key));
    final picks = (fresh.isEmpty ? fitting : fresh).take(pickCount).toList();
    _shown.addAll(picks.map((entry) => entry.key));
    return [for (final entry in picks) entry.value];
  }

  Future<List<MediaItem>> _sample(MediaLibrary library, PickRequest request) async {
    final client = clientFor(library);
    if (client == null) throw StateError('No client for ${library.globalKey}');

    var filters = const <LibraryFilter>[];
    if (request.mood != PickMood.any) {
      final genres = _genres[library.globalKey] ??= await client.fetchLibraryGenres(
        library.id,
        libraryKind: library.kind,
      );
      final wanted = genres.where(request.mood.matches).map((genre) => genre.filterValue).toList();
      if (wanted.isEmpty) return const [];
      filters = [LibraryFilter(field: 'genre', values: wanted)];
    }
    final page = await client.fetchLibraryPagedContent(
      library.id,
      libraryKind: library.kind,
      query: LibraryQuery(
        kind: request.kind,
        limit: _sampleSize,
        sort: const LibrarySort(field: 'random'),
        filters: filters,
      ),
    );
    return page.items;
  }

  static String _identity(MediaItem item) {
    final title = item.title?.trim().toLowerCase();
    return title == null || title.isEmpty ? item.globalKey : '$title|${item.year ?? ''}';
  }
}
