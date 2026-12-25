part of '../watch_helper.dart';

// Search: the library searched from the watch, each kind under its own heading.
final _searchFeature = _WatchFeature(
  requests: {'search': (arguments) => _search(arguments['query'] as String)},
  play: (arguments) async {
    if (arguments['type'] != 'search') return false;
    final query = arguments['query'] as String;
    await _playTrackList(
      await _searchArtists(query).then((artists) => _searchTracks(query, [...artists.album, ...artists.performing])),
      arguments,
      QueueItemSource.rawId(
        type: QueueItemSourceType.filteredList,
        name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: query),
        id: "search",
      ),
    );
    return true;
  },
);

const _searchSectionSize = 5;

// Each kind under its own heading, as Finamp's tabs: album artists, then artists credited only on tracks (Finamp's
// Performing Artists tab, without the album artists already listed); genres too, as the Genres tab.
Future<Map<String, Object>> _search(String query) async {
  // The artists are found with the other kinds; only the artists' tracks wait for them.
  final (results, artists) = await (
    Future.wait([
      _searchFind(ContentType.albums, query),
      _searchFind(ContentType.playlists, query),
      _searchFind(ContentType.genres, query),
    ]),
    _searchArtists(query),
  ).wait;
  final tracks = await _searchTracks(query, [...artists.album, ...artists.performing]);
  return _sharedReplyBudget({
    'artists': _rows(artists.album),
    'performingArtists': _rows(artists.performing),
    'albums': _rows(results[0]),
    'playlists': _rows(results[1]),
    'genres': _rows(results[2]),
    'tracks': _rows(tracks),
  }, const {});
}

Future<List<BaseItemDto>> _searchFind(ContentType contentType, String query, {int limit = _searchSectionSize}) async =>
    (await _query(contentType, limit: limit, searchTerm: query, sortBy: "SortName")).items;

// The album artists the search finds, and the artists credited only on tracks (Finamp's Performing Artists tab,
// without the album artists already found).
Future<({List<BaseItemDto> album, List<BaseItemDto> performing})> _searchArtists(String query) async {
  final found = await Future.wait([
    _searchFind(ContentType.albumArtists, query),
    _searchFind(ContentType.performingArtists, query, limit: _searchSectionSize * 2),
  ]);
  final albumArtists = found[0].map((artist) => artist.id).toSet();
  final performing = found[1].where((artist) => !albumArtists.contains(artist.id)).take(_searchSectionSize).toList();
  return (album: found[0], performing: performing);
}

// Tracks whose name matches, then the found artists' tracks as Finamp plays an artist (their albums' tracks and the
// tracks they're credited on, so a track shows when any of its artists is named like the search), once each. The
// watch plays the same list (`play` with `search`).
Future<List<BaseItemDto>> _searchTracks(String query, List<BaseItemDto> artists) async {
  final (named, byArtist) = await (
    _searchFind(ContentType.tracks, query),
    Future.wait(
      artists.map(
        (artist) => _readOnce(getArtistTracksProvider(artist: artist, libraryFilter: currentLibraryPlaceholder)),
      ),
    ),
  ).wait;
  // Each part has its own share of the section: with one shared limit, tracks named like the search left no room
  // for the tracks of an artist named like it.
  final seen = <BaseItemId>{};
  final byName = named.where((track) => seen.add(track.id)).take(_searchSectionSize).toList();
  final byArtists = byArtist.expand((tracks) => tracks).where((track) => seen.add(track.id)).take(_searchSectionSize);
  return [...byName, ...byArtists];
}
