import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:bask/media/ids.dart';
import 'package:bask/media/media_backend.dart';
import 'package:bask/media/media_kind.dart';
import 'package:bask/media/media_playlist.dart';
import 'package:bask/metadata_edit/metadata_edit_models.dart';
import 'package:bask/metadata_edit/plex_metadata_edit_adapter.dart';
import 'package:bask/database/app_database.dart';
import 'package:bask/services/plex_api_cache.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/http_fixtures.dart';
import '../test_helpers/media_items.dart';

void main() {
  late AppDatabase database;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    PlexApiCache.initialize(database);
    addTearDown(database.close);
  });

  test('a collection is edited as a collection', () async {
    final requests = <http.Request>[];
    final client = testPlexClient(
      serverId: ServerId('server-1'),
      handler: (request) async {
        requests.add(request);
        if (request.method == 'PUT') return http.Response('', 200);
        return jsonResponse({
          'MediaContainer': {
            'Metadata': [
              {
                'ratingKey': '900',
                'type': 'collection',
                'title': 'Thor',
                'librarySectionID': 8,
                'thumb': '/library/collections/900/composite/1',
              },
            ],
          },
        });
      },
    );
    addTearDown(client.close);
    final adapter = PlexMetadataEditAdapter(client);
    final item = testMediaItem(id: '900', backend: MediaBackend.plex, kind: MediaKind.collection, serverId: 'server-1');

    expect(adapter.supportsKind(MediaKind.collection), isTrue);
    final draft = await adapter.load(item);
    expect(adapter.buildSchema(draft).expand((s) => s.fields).map((f) => f.id), [
      'title',
      'titleSort',
      'contentRating',
      'summary',
      'artwork:posters',
      'artwork:arts',
      'artwork:clearLogos',
      'artwork:squareArts',
    ]);

    draft.values['summary'] = 'Every Thor film';
    expect(await adapter.save(draft), isTrue);

    final save = requests.singleWhere((r) => r.method == 'PUT').url;
    expect(save.path, '/library/sections/8/all');
    expect(save.queryParameters, containsPair('type', '18'));
    expect(save.queryParameters, containsPair('id', '900'));
    expect(save.queryParameters, containsPair('summary.value', 'Every Thor film'));
    expect(save.queryParameters, isNot(contains('title.value')));
  });

  test('a linked picture is imported, while an offered one is only selected', () async {
    final requests = <http.Request>[];
    final client = testPlexClient(
      serverId: ServerId('server-1'),
      handler: (request) async {
        requests.add(request);
        return http.Response('', 200);
      },
    );
    addTearDown(client.close);
    final adapter = PlexMetadataEditAdapter(client);
    final item = testMediaItem(id: '900', backend: MediaBackend.plex, kind: MediaKind.movie, serverId: 'server-1');
    final draft = MetadataEditDraft(sourceItem: item, currentItem: item, values: {});
    final field = metadataArtworkField('posters', 'Poster', 'Select Poster', 40, 60, 3, 2 / 3);

    await adapter.applyArtworkFromUrl(draft, field, 'https://example.com/a.jpg');
    await adapter.applyArtworkOption(
      draft,
      field,
      const MetadataArtworkOption(id: '1', thumbnailPath: '', sourceUrl: 'metadata://posters/one'),
    );

    expect(requests.map((r) => '${r.method} ${r.url.path} ${r.url.queryParameters['url']}'), [
      'POST /library/metadata/900/posters https://example.com/a.jpg',
      'PUT /library/metadata/900/poster metadata://posters/one',
    ]);
  });

  test('a playlist is saved at its own address, as it has no library', () async {
    final requests = <http.Request>[];
    final client = testPlexClient(
      serverId: ServerId('server-1'),
      handler: (request) async {
        requests.add(request);
        if (request.method == 'PUT') return http.Response('', 200);
        return jsonResponse({
          'MediaContainer': {
            'Metadata': [
              {'ratingKey': '77', 'type': 'playlist', 'title': 'Bedtime', 'summary': 'Old', 'smart': true},
            ],
          },
        });
      },
    );
    addTearDown(client.close);
    final adapter = PlexMetadataEditAdapter(client);
    const playlist = MediaPlaylist(
      id: '77',
      backend: MediaBackend.plex,
      title: 'Bedtime',
      playlistType: 'video',
      serverId: 'server-1',
    );

    final draft = await adapter.load(playlist.toEditableItem());
    expect(adapter.buildSchema(draft).expand((s) => s.fields).map((f) => f.id), [
      'title',
      'summary',
      'artwork:posters',
      'artwork:arts',
    ]);

    draft.values['summary'] = '';
    expect(await adapter.save(draft), isTrue);

    final save = requests.singleWhere((r) => r.method == 'PUT').url;
    expect(save.path, '/playlists/77');
    // Cleared, and the title it did not change is not sent.
    expect(save.queryParameters, containsPair('summary', ''));
    expect(save.queryParameters, isNot(contains('title')));
  });

  test('label suggestions come from the section label filter facet', () async {
    final client = testPlexClient(
      serverId: ServerId('server-1'),
      handler: (request) async {
        if (request.url.path == '/library/sections/1/filters') {
          return jsonResponse({
            'MediaContainer': {
              'Directory': [
                {'filter': 'genre', 'filterType': 'string', 'key': '/library/sections/1/genre', 'title': 'Genre'},
                {'filter': 'label', 'filterType': 'string', 'key': '/library/sections/1/label', 'title': 'Label'},
              ],
            },
          });
        }
        if (request.url.path == '/library/sections/1/label') {
          return jsonResponse({
            'MediaContainer': {
              'Directory': [
                {'key': '42', 'title': 'kids'},
                {'key': '43', 'title': 'horror'},
              ],
            },
          });
        }
        return http.Response('unexpected ${request.url}', 404);
      },
    );
    addTearDown(client.close);

    final adapter = PlexMetadataEditAdapter(client);
    final item = testMediaItem(
      id: 'movie-1',
      backend: MediaBackend.plex,
      kind: MediaKind.movie,
      libraryId: '1',
      serverId: 'server-1',
    );
    final draft = MetadataEditDraft(sourceItem: item, currentItem: item, values: {});
    final labelField = adapter.buildSchema(draft).expand((s) => s.fields).singleWhere((f) => f.id == 'label');

    expect(await adapter.fetchTagSuggestions(draft, labelField), ['kids', 'horror']);
  });

  test('a section without a label facet returns no suggestions', () async {
    final client = testPlexClient(
      serverId: ServerId('server-1'),
      handler: (request) async {
        if (request.url.path == '/library/sections/1/filters') {
          return jsonResponse({
            'MediaContainer': {
              'Directory': [
                {'filter': 'genre', 'filterType': 'string', 'key': '/library/sections/1/genre', 'title': 'Genre'},
              ],
            },
          });
        }
        return http.Response('unexpected ${request.url}', 404);
      },
    );
    addTearDown(client.close);

    final adapter = PlexMetadataEditAdapter(client);
    final item = testMediaItem(
      id: 'movie-1',
      backend: MediaBackend.plex,
      kind: MediaKind.movie,
      libraryId: '1',
      serverId: 'server-1',
    );
    final draft = MetadataEditDraft(sourceItem: item, currentItem: item, values: {});
    final labelField = adapter.buildSchema(draft).expand((s) => s.fields).singleWhere((f) => f.id == 'label');

    expect(await adapter.fetchTagSuggestions(draft, labelField), isEmpty);
  });

  test('an item without a library id skips the facet lookup', () async {
    var called = false;
    final client = testPlexClient(
      serverId: ServerId('server-1'),
      handler: (request) async {
        called = true;
        return http.Response('', 404);
      },
    );
    addTearDown(client.close);

    final adapter = PlexMetadataEditAdapter(client);
    final item = testMediaItem(id: 'movie-1', backend: MediaBackend.plex, kind: MediaKind.movie, serverId: 'server-1');
    final draft = MetadataEditDraft(sourceItem: item, currentItem: item, values: {});
    final labelField = adapter.buildSchema(draft).expand((s) => s.fields).singleWhere((f) => f.id == 'label');

    expect(await adapter.fetchTagSuggestions(draft, labelField), isEmpty);
    expect(called, isFalse);
  });
}
