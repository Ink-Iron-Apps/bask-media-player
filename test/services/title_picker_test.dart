import 'dart:math';

import 'package:bask/media/ids.dart';
import 'package:bask/media/library_genre.dart';
import 'package:bask/media/library_query.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_library.dart';
import 'package:bask/media/media_server_client.dart';
import 'package:bask/services/title_picker.dart';
import 'package:bask/utils/media_server_http_client.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_helpers/media_items.dart';

const _minute = 60000;

MediaLibrary _library(String id, {MediaKind kind = MediaKind.movie, bool isShared = false}) => MediaLibrary(
  id: id,
  backend: MediaBackend.plex,
  title: 'Library $id',
  kind: kind,
  isShared: isShared,
  serverId: 'server_1',
);

MediaItem _film(String title, {int minutes = 100, int? viewCount, int? viewOffsetMs, int? year, String? guid}) =>
    testMediaItem(
      id: title,
      title: title,
      year: year,
      guid: guid,
      durationMs: minutes * _minute,
      viewCount: viewCount,
      viewOffsetMs: viewOffsetMs,
      serverId: 'server_1',
    );

void main() {
  TitlePicker pickerFor(Map<String, _Client> clients) =>
      TitlePicker(clientFor: (library) => clients[library.id], random: Random(1));

  Future<Set<String?>> titles(TitlePicker picker, PickRequest request, List<MediaLibrary> libraries) async => {
    for (final item in await picker.pick(request, libraries)) item.title,
  };

  test('only offers films that fit the evening', () async {
    final client = _Client([_film('Short', minutes: 80), _film('Middle', minutes: 110), _film('Long', minutes: 180)]);
    final picker = pickerFor({'1': client});
    final libraries = [_library('1')];

    expect(await titles(picker, const PickRequest(length: PickLength.short), libraries), {'Short'});
    expect(await titles(picker, const PickRequest(length: PickLength.medium), libraries), {'Middle'});
    expect(await titles(picker, const PickRequest(length: PickLength.long), libraries), {'Long'});
  });

  test('a film with no known length is not promised to be short', () {
    final unknown = testMediaItem(title: 'Unknown');
    expect(const PickRequest(length: PickLength.short).accepts(unknown), isFalse);
    expect(const PickRequest().accepts(unknown), isTrue);
  });

  test('leaves out what was watched or started, unless asked', () async {
    final client = _Client([_film('New'), _film('Seen', viewCount: 1), _film('Halfway', viewOffsetMs: 20 * _minute)]);
    final libraries = [_library('1')];

    expect(await titles(pickerFor({'1': client}), const PickRequest(), libraries), {'New'});
    expect(await titles(pickerFor({'1': client}), const PickRequest(unwatchedOnly: false), libraries), {
      'New',
      'Seen',
      'Halfway',
    });
  });

  test('a mood asks for the genres that serve it, by the ids the server uses', () async {
    final client = _Client(
      [_film('Alien')],
      genres: const [
        LibraryGenre(title: 'Comedy', filterValue: '5'),
        LibraryGenre(title: 'Science Fiction', filterValue: '9'),
        LibraryGenre(title: 'Fantasy', filterValue: '12'),
      ],
    );
    await pickerFor({'1': client}).pick(const PickRequest(mood: PickMood.strange), [_library('1')]);

    expect(client.queries.single.filters, [
      const LibraryFilter(field: 'genre', values: ['9', '12']),
    ]);
    expect(client.queries.single.sort?.field, 'random');
  });

  test('Family leaves out what is animated but not for children', () async {
    MediaItem cartoon(String title, {String? rating, List<String>? genres}) => MediaItem(
      id: title,
      backend: MediaBackend.plex,
      kind: MediaKind.movie,
      title: title,
      contentRating: rating,
      genres: genres,
    );
    final client = _Client(
      [
        cartoon('Adult cartoon', rating: 'TV-MA', genres: const ['Animation', 'Family']),
        cartoon('Unrated cartoon', genres: const ['Animation']),
        cartoon('Unrated family film', genres: const ['Family']),
        cartoon('Rated PG', rating: 'gb/PG'),
      ],
      genres: const [LibraryGenre(title: 'Animation', filterValue: '1')],
    );
    final picks = await pickerFor({'1': client}).pick(const PickRequest(mood: PickMood.family), [_library('1')]);
    expect(picks.map((item) => item.title), unorderedEquals(['Unrated family film', 'Rated PG']));
  });

  test('a library without the mood offers nothing rather than anything', () async {
    final client = _Client(
      [_film('Alien')],
      genres: const [LibraryGenre(title: 'Western', filterValue: '1')],
    );
    expect(await pickerFor({'1': client}).pick(const PickRequest(mood: PickMood.funny), [_library('1')]), isEmpty);
    expect(client.queries, isEmpty);
  });

  test('asks again without repeating, until everything has been offered', () async {
    final client = _Client([for (var i = 0; i < 6; i++) _film('Film $i')]);
    final picker = pickerFor({'1': client});
    final libraries = [_library('1')];

    final first = await titles(picker, const PickRequest(), libraries);
    final second = await titles(picker, const PickRequest(), libraries);
    expect(first, hasLength(3));
    expect(second, hasLength(3));
    expect(first.intersection(second), isEmpty);
    expect(await titles(picker, const PickRequest(), libraries), hasLength(3));
  });

  test('the same film in two libraries is offered once', () async {
    final clients = {
      '1': _Client([_film('Alien', year: 1979)]),
      '2': _Client([_film('Alien', year: 1979)]),
    };
    expect(await pickerFor(clients).pick(const PickRequest(), [_library('1'), _library('2')]), hasLength(1));
  });

  test('video channels and shared items are not films or shows', () async {
    final client = _Client([_film('Clip', guid: 'com.plexapp.agents.none://1'), _film('Film', guid: 'plex://movie/1')]);
    final shared = _Client([_film('Shared')]);
    expect(
      await titles(pickerFor({'1': client, '2': shared}), const PickRequest(), [
        _library('1'),
        _library('2', isShared: true),
      ]),
      {'Film'},
    );
  });

  test('one server failing does not cost the picks from another', () async {
    final broken = _Client(const [], error: StateError('offline'));
    final working = _Client([_film('Alien')]);
    expect(await titles(pickerFor({'1': broken, '2': working}), const PickRequest(), [_library('1'), _library('2')]), {
      'Alien',
    });
    await expectLater(pickerFor({'1': broken}).pick(const PickRequest(), [_library('1')]), throwsStateError);
  });
}

class _Client extends Fake implements MediaServerClient {
  _Client(this.items, {this.genres = const [], this.error});

  final List<MediaItem> items;
  final List<LibraryGenre> genres;
  final Error? error;
  final List<LibraryQuery> queries = [];

  @override
  ServerId get serverId => ServerId('server_1');

  @override
  Future<List<LibraryGenre>> fetchLibraryGenres(String libraryId, {required MediaKind libraryKind}) async => genres;

  @override
  Future<LibraryPage<MediaItem>> fetchLibraryPagedContent(
    String libraryId, {
    required LibraryQuery query,
    MediaKind? libraryKind,
    AbortController? abort,
  }) async {
    queries.add(query);
    if (error case final error?) throw error;
    return LibraryPage(items: items, totalCount: items.length);
  }
}
