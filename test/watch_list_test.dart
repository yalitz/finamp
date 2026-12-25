import 'dart:convert';

import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const rows = <Map<String, Object>>[
    {'id': 'a'},
    {'id': 'b'},
  ];

  test('a full page continues when more rows exist or the provider gives no total', () {
    expect(WatchHandler.watchListPage(rows, offset: 0, limit: 2, total: 3)['hasMore'], isTrue);
    expect(WatchHandler.watchListPage(rows, offset: 0, limit: 2)['hasMore'], isTrue);
  });

  test('a known last page stops even when full, and a short page needs no total', () {
    expect(WatchHandler.watchListPage(rows, offset: 2, limit: 2, total: 4), {'items': rows, 'hasMore': false});
    expect(WatchHandler.watchListPage(rows, offset: 0, limit: 3)['hasMore'], isFalse);
  });

  test('an empty page ends the list', () {
    expect(WatchHandler.watchListPage(<Map<String, Object>>[], offset: 0, limit: 2), {
      'items': <Object>[],
      'hasMore': false,
    });
  });

  test('a search within a letter advances by the server page even with one or no matches', () {
    final tracks = [
      BaseItemDto(id: BaseItemId('a'), name: 'Slow Road'),
      BaseItemDto(id: BaseItemId('b'), name: 'Song'),
      BaseItemDto(id: BaseItemId('c'), name: 'Across the Road'),
    ];
    Map<String, Object> answer(String? search, int limit) {
      final page = WatchHandler.watchLetterMatches(tracks, 'S', search);
      return WatchHandler.watchListPage(
        [
          for (final item in page.items) {'id': item.id.raw},
        ],
        offset: 6,
        limit: limit,
        serverPage: page.serverPage,
      );
    }

    final page = answer('road', 3);
    expect(page['items'], [rows.first]);
    expect(page['hasMore'], isTrue);
    expect(page['nextOffset'], 9);
    expect(answer('missing', 3), {'items': <Object>[], 'hasMore': true, 'nextOffset': 9});
    expect(answer('road', 4)['hasMore'], isFalse);
    expect(answer(null, 3), {'items': rows, 'hasMore': false});
  });

  test('a cut reply resumes at the first unsent match within the server page', () {
    final row = <String, Object>{'name': 'é' * 10240};
    final page = WatchHandler.watchListPage(
      [row, row],
      offset: 10,
      limit: 5,
      serverPage: (count: 4, positions: [1, 3]),
    );
    expect(page, {
      'items': [row],
      'hasMore': true,
      'nextOffset': 13,
    });
  });

  test('one oversized row still fits beside the Downloads stats', () {
    const stats = {'total': 1};
    final page = WatchHandler.watchListPage(
      [
        {'id': 'a', 'name': 'é' * 24000},
      ],
      offset: 0,
      limit: 2,
      stats: stats,
    );
    final items = page['items'] as List<Map<String, Object>>;
    expect(items.single['id'], 'a');
    expect(items.single['name'], isNotEmpty);
    expect(page['stats'], stats);
    expect(page['hasMore'], isFalse);
    expect(utf8.encode(jsonEncode(page)).length, lessThanOrEqualTo(40 * 1024));
  });

  test('the reply budget includes the controls and leaves unsent rows for the next page', () {
    const header = <String, Object>{'total': 2};
    const stats = {'total': 2};
    final row = <String, Object>{'name': 'é' * 10240};
    final page = WatchHandler.watchListPage([row, row], offset: 0, limit: 3, total: 2, header: header, stats: stats);
    expect(page, {
      ...header,
      'items': [row],
      'hasMore': true,
      'stats': stats,
    });
    expect(utf8.encode(jsonEncode(page)).length, lessThanOrEqualTo(40 * 1024));
  });

  test('collection controls and totals travel only with the first page', () {
    const header = <String, Object>{'total': 4};
    final first = WatchHandler.watchListPage(rows, offset: 0, limit: 2, total: 4, header: header);
    expect(first, {...header, 'items': rows, 'hasMore': true});
    final last = WatchHandler.watchListPage(rows, offset: 2, limit: 2, total: 4, header: header);
    expect(last, {'items': rows, 'hasMore': false});
  });

  const info = <String, Object>{
    'tracks': 12,
    'albums': 2,
    'sections': ['appearsOn', 'albums'],
    'favorite': true,
    'genreItems': [
      {'id': 'rock', 'name': 'Rock'},
    ],
  };

  test('each artist section can finish before the other and the header keeps the full counts', () {
    final page = WatchHandler.watchArtistPage(info, rows, rows, 3);
    expect(page, {
      ...info,
      'albumPage': {'items': rows, 'hasMore': false},
      'appearsOnPage': {'items': rows, 'hasMore': true},
    });
    final other = WatchHandler.watchArtistPage({...info, 'albums': 3}, rows, rows, 2);
    expect(other['albumPage'], {'items': rows, 'hasMore': true});
    expect(other['appearsOnPage'], {'items': rows, 'hasMore': false});
  });

  test('a reply of several lists (Search, Home) stays within one reply and keeps a row of each', () {
    final large = <String, Object>{'name': 'é' * 3000};
    final lists = {
      for (final key in ['artists', 'albums', 'playlists', 'tracks']) key: List.filled(8, large),
    };
    final answer = WatchHandler.sharedReplyBudget(lists, {'actions': <Object>[]});
    expect(utf8.encode(jsonEncode(answer)).length, lessThanOrEqualTo(40 * 1024));
    for (final key in lists.keys) {
      expect((answer[key] as List).length, greaterThanOrEqualTo(1));
    }
    expect(answer['actions'], <Object>[]);
  });

  test('large artist sections share the budget and both keep a first row', () {
    final large = <String, Object>{'name': 'é' * 6000};
    final albums = [large, large];
    final page = WatchHandler.watchArtistPage(info, albums, albums, albums.length);
    for (final key in ['albumPage', 'appearsOnPage']) {
      expect(page[key], {
        'items': [large],
        'hasMore': true,
      });
    }
    expect(utf8.encode(jsonEncode(page)).length, lessThanOrEqualTo(40 * 1024));
  });
}
