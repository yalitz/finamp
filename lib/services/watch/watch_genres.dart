part of '../watch_helper.dart';

// The genre page's header (its counts). Genres elsewhere (the tab, chips, the filter) are part of the library.
final _genresFeature = _WatchFeature(requests: {'genreInfo': (arguments) => _genreInfo(arguments['id'] as String)});

// Finamp: `lib/components/GenreScreen/genre_screen_content.dart`, `_GenreScreenContentState.build`
Future<Map<String, Object>> _genreInfo(String id) async {
  final item = await _itemById(id);
  final (albums, tracks, artists) = await (
    _genreCount(item, BaseItemDtoType.album),
    _genreCount(item, BaseItemDtoType.track),
    _genreCount(item, BaseItemDtoType.artist),
  ).wait;
  return {'tracks': tracks, 'albums': albums, 'artists': artists};
}

// Finamp: `lib/services/genre_screen_provider.dart`, `getCuratedItemsOnline`, `getCuratedItemsOffline`
Future<int> _genreCount(BaseItemDto genre, BaseItemDtoType type) async {
  final settings = FinampSettingsHelper.finampSettings;
  final library = GetIt.instance<FinampUserHelper>().currentUser?.currentView;
  final artistType = type == BaseItemDtoType.artist ? _libraryArtistType() : null;
  if (settings.isOffline) {
    final downloads = GetIt.instance<DownloadsService>();
    final stubs = type == BaseItemDtoType.track
        ? await downloads.getAllTracks(
            viewFilter: library?.id,
            nullableViewFilters: settings.showDownloadsWithUnknownLibrary,
            genreFilter: genre.id,
          )
        : await downloads.getAllCollections(
            includeItemTypes: [type],
            fullyDownloaded: _libraryDownloaded(),
            viewFilter: type == BaseItemDtoType.album ? library?.id : null,
            childViewFilter: type != BaseItemDtoType.album ? library?.id : null,
            nullableViewFilters: type == BaseItemDtoType.album && settings.showDownloadsWithUnknownLibrary,
            infoForType: artistType == null
                ? null
                : (artistType == ArtistType.albumArtist ? BaseItemDtoType.album : BaseItemDtoType.track),
            genreFilter: genre.id,
          );
    return stubs.length;
  }
  final result = await GetIt.instance<JellyfinApiHelper>().getItemsWithTotalRecordCount(
    parentItem: library,
    genreFilter: genre.id,
    limit: 1,
    includeItemTypes: type.jellyfinName,
    artistType: artistType,
  );
  return result.totalRecordCount;
}
