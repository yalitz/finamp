import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('genre chips keep every named genre in the item order', () {
    final item = BaseItemDto(id: BaseItemId('item'));
    expect(WatchHandler.watchGenreItems(item), isEmpty);
    item.genreItems = [
      NameLongIdPair(id: BaseItemId('rock'), name: 'Rock'),
      NameLongIdPair(id: BaseItemId('empty')),
      NameLongIdPair(id: BaseItemId('folk'), name: 'Folk'),
    ];
    expect(WatchHandler.watchGenreItems(item), [
      {'id': 'rock', 'name': 'Rock'},
      {'id': 'folk', 'name': 'Folk'},
    ]);
  });

  test("an album from Appears On starts at the artist's first track, found by ID", () {
    BaseItemDto track(String id, List<String>? artists) => BaseItemDto(
      id: BaseItemId(id),
      type: 'Audio',
      artistItems: artists?.map((artist) => NameIdPair(id: BaseItemId(artist), name: 'Same Name')).toList(),
    );
    final tracks = [
      track('1', ['host']),
      track('2', null),
      track('3', ['host', 'guest']),
      track('4', ['guest']),
    ];
    expect(WatchHandler.watchPerformerIndex(tracks, 'guest'), 2);
    expect(WatchHandler.watchPerformerIndex(tracks, 'host'), 0);
    expect(WatchHandler.watchPerformerIndex(tracks, 'other'), isNull);
    expect(WatchHandler.watchPerformerIndex(tracks, null), isNull);
  });

  test('album and track subtitles keep the item artist order', () {
    final album = BaseItemDto(
      id: const BaseItemId('album'),
      type: 'MusicAlbum',
      albumArtist: 'Other',
      albumArtists: [
        NameIdPair(id: BaseItemId('z'), name: 'Zed'),
        NameIdPair(id: BaseItemId('a'), name: 'Alpha'),
      ],
    );
    expect(WatchHandler.watchSubtitle(album), 'Zed, Alpha');
    album.albumArtists = [NameIdPair(id: BaseItemId('z'), name: 'Zed')];
    expect(WatchHandler.watchSubtitle(album), 'Zed');
    album.albumArtist = 'Zed';
    expect(WatchHandler.watchSubtitle(album), 'Zed');
    final track = BaseItemDto(id: const BaseItemId('track'), type: 'Audio', artists: ['Zed', 'Alpha']);
    expect(WatchHandler.watchSubtitle(track), 'Zed, Alpha');
  });
}
