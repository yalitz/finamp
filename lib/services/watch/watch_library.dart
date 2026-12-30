part of '../watch_helper.dart';

ContentType _contentType(String type) {
  if (type == 'artists') {
    return _libraryArtistType() == ArtistType.albumArtist ? ContentType.albumArtists : ContentType.performingArtists;
  }
  return ContentType.values.byName(type);
}

// The library choices the watch keeps for itself ("Settings are the watch's own"): each tab's sort and order, the
// Favorites and Downloaded filters and the Artists tab's switch. Every request carries them (`library`) and the phone
// lists by them for that request (the request runs in a zone that holds them, `watch_helper.dart`), so Finamp's own settings are never read for the watch's
// lists nor written by it. A request without them lists by name, ascending, unfiltered, by album artists.
class _WatchLibrary {
  _WatchLibrary(this.tabs, {required this.favorites, required this.downloaded, required this.albumArtists});

  final Map<String, ({SortBy by, SortOrder order})> tabs;
  final bool favorites;
  final bool downloaded;
  final bool albumArtists;

  static _WatchLibrary? from(Object? sent) {
    if (sent is! Map) return null;
    final tabs = <String, ({SortBy by, SortOrder order})>{};
    for (final MapEntry(:key, :value) in (sent['tabs'] as Map? ?? const {}).entries) {
      if (key is! String || value is! Map) continue;
      final by = SortBy.values.firstWhereOrNull((sort) => sort.name == value['sortBy']);
      final order = SortOrder.values.firstWhereOrNull((sort) => sort.name == value['sortOrder']);
      if (by != null && order != null) tabs[key] = (by: by, order: order);
    }
    return _WatchLibrary(
      tabs,
      favorites: sent['favorites'] == true,
      downloaded: sent['downloaded'] == true,
      albumArtists: sent['albumArtists'] != false,
    );
  }
}

const _watchLibraryZoneKey = #watchLibrary;

_WatchLibrary? get _watchLibrary => Zone.current[_watchLibraryZoneKey] as _WatchLibrary?;

// The watch's tab for a Finamp tab: both artist tabs are its Artists tab.
String _watchTab(ContentType tab) => tab.isArtist ? 'artists' : tab.name;

// The watch's own choices (`library`, sent with every request); by name, ascending and unfiltered where it chose none.
SortBy _librarySortBy(ContentType tab) => _watchLibrary?.tabs[_watchTab(tab)]?.by ?? SortBy.sortName;

SortOrder _librarySortOrder(ContentType tab) => _watchLibrary?.tabs[_watchTab(tab)]?.order ?? SortOrder.ascending;

bool _libraryFavorites() => _watchLibrary?.favorites ?? false;

bool _libraryDownloaded() => _watchLibrary?.downloaded ?? false;

ArtistType _libraryArtistType() => switch (_watchLibrary?.albumArtists) {
  true => ArtistType.albumArtist,
  false => ArtistType.artist,
  // The watch's own default (`RemoteLibraryOptions`).
  null => ArtistType.albumArtist,
};

// Return a page of library items kept under [_replyBudget].
Future<Map<String, Object>> _list(Map<String, dynamic> arguments) async {
  final type = arguments['type'] as String;
  // Held to what the watch asks for: a page is never bigger than its own, however much is asked.
  final offset = max(0, arguments['offset'] as int? ?? 0);
  final limit = (arguments['limit'] as int? ?? _defaultPageSize).clamp(1, _defaultPageSize);
  final parentId = arguments['parentId'] as String?;
  // Read the options with the query. Asking for them first cost 0.5–0.6 s before the watch could even ask for rows.
  final libraryTab = parentId == null && _watchTabs.contains(type);
  final genre = libraryTab && arguments['genreId'] != null ? await _genreFilter(arguments) : null;
  final List<BaseItemDto> items;
  int? total;
  ({int count, List<int> positions})? serverPage;
  Map<String, Object>? header;
  Map<String, Map<String, Object>>? downloadInfos;
  var downloadsTotal = 0;
  if (type == 'downloads') {
    final letter = _letter(arguments);
    final search = _searchArg(arguments);
    final all = await _downloads();
    downloadsTotal = all.length;
    final matches = all
        .where(
          (item) => (letter == null || _underLetter(item, letter)) && (search == null || _matchesSearch(item, search)),
        )
        .toList();
    total = matches.length;
    items = matches.skip(offset).take(limit).toList();
    downloadInfos = await _downloadInfos(items);
  } else if (type == 'favorites' || type == 'favoriteAlbums' || type == 'favoriteArtists') {
    final tab = switch (type) {
      'favoriteAlbums' => ContentType.albums,
      'favoriteArtists' => _contentType('artists'),
      _ => ContentType.tracks,
    };
    final page = await _favorites(tab, offset: offset, limit: limit);
    items = page.items;
    total = page.total;
    // Jellyfin already counted the favourites. Asking again held the header back until after the rows.
    if (offset == 0) header = _favoritesHeader(total, tab);
  } else if (parentId == null) {
    final page = await _libraryPage(_contentType(type), arguments, offset, limit, genre);
    items = page.items;
    serverPage = page.serverPage;
  } else {
    final key = "$type:$parentId";
    var children = _childrenCache[key];
    if (offset == 0 || children == null) {
      final parent = await _itemById(parentId);
      if (offset == 0 && (type == 'albums' || type == 'playlists')) {
        final tracks = await _children(parent);
        children = tracks;
        header = {'total': tracks.length, 'performerIndex': ?_performerIndex(tracks, arguments['performerId'])};
      } else {
        children = await _parentList(type, parent);
      }
    }
    _cacheChildren(key, children);
    total = children.length;
    items = children.skip(offset).take(limit).toList();
  }
  final rows = _rows(items);
  return _watchListPage(
    downloadInfos == null
        ? rows
        : [
            for (final row in rows) {...row, ...?downloadInfos[row['id']]},
          ],
    offset: offset,
    limit: limit,
    total: total,
    serverPage: serverPage,
    header: header,
    // The Downloads tab's counts, with its first page.
    stats: type == 'downloads' && offset == 0 ? _downloadCounts(total: downloadsTotal) : null,
  );
}

// A short reply can mean that another row would not fit. Use the full query page to decide whether to
// continue when Finamp's provider gives us no total (`lib/services/music_screen_provider.dart`,
// `loadHomeSectionItems`).
Map<String, Object> _watchListPage(
  List<Map<String, Object>> rows, {
  required int offset,
  required int limit,
  int? total,
  ({int count, List<int> positions})? serverPage,
  int replyBudget = _replyBudget,
  Map<String, Object>? header,
  Map<String, Object>? stats,
}) {
  final answer = <String, Object>{
    'items': const [],
    'hasMore': false,
    // Reserve the largest possible next offset before fitting the rows.
    if (serverPage != null) 'nextOffset': offset + serverPage.count,
    if (offset == 0) ...?header,
    'stats': ?stats,
  };
  // Reserve the header and the empty array before fitting rows, including a very large first row.
  final budget = replyBudget - _replyBytes(answer);
  final items = _withinReplyBudget(rows, budget: budget);
  answer['items'] = items;
  final cut = items.length < rows.length;
  if (serverPage != null) {
    // A letter page can have holes anywhere. Continue from the first unsent match if the
    // budget cut the reply, otherwise skip the entire server page, even when none of its rows matched.
    answer['hasMore'] = cut || serverPage.count == limit;
    if (cut) answer['nextOffset'] = offset + serverPage.positions[items.length];
  } else {
    answer['hasMore'] =
        cut || (items.isNotEmpty && (total == null ? rows.length == limit : offset + items.length < total));
  }
  return answer;
}

// List rows and download pages share the same reply budget.
int _replyBytes(Object value) => utf8.encode(jsonEncode(value, toEncodable: (other) => "$other")).length;

// A row too big for any reply fails today, and its page with it (WatchConnectivity refuses about 64 KB). Its
// longest text or list is halved until the row fits one; a row within the budget is returned as it is, and Finamp
// on the phone keeps the full values.
Map<String, Object> _fitRow(Map<String, Object> row, {int budget = _replyBudget}) {
  var fitted = row;
  while (_replyBytes(fitted) > budget) {
    final shrinkable = fitted.entries.where((entry) {
      final value = entry.value;
      return (value is String && value.runes.length > 1) || (value is List && value.length > 1);
    });
    if (shrinkable.isEmpty) break;
    final longest = maxBy(shrinkable, (entry) => _replyBytes(entry.value))!;
    final value = longest.value;
    fitted = {
      ...fitted,
      longest.key: value is String
          ? String.fromCharCodes(value.runes.take(value.runes.length ~/ 2))
          : (value as List).take(value.length ~/ 2).toList(),
    };
  }
  return fitted;
}

List<Map<String, Object>> _withinReplyBudget(List<Map<String, Object>> rows, {int? budget}) {
  var bytes = 0;
  for (final (index, row) in rows.indexed) {
    // A list page budgets its wrapper and the commas between rows. Queue replies keep their own row budget.
    bytes += _replyBytes(row);
    if (budget != null && index > 0) bytes++;
    if (bytes > (budget ?? _replyBudget)) {
      if (index > 0) return rows.sublist(0, index);
      if (budget != null) return [_fitRow(row, budget: budget)];
    }
  }
  return rows;
}

// Reuse controllers to avoid leaking cached sort state: the watch's choices by tab and choice (a few dozen at most),
// each resolved by Finamp as its tabs are (an offline sort Finamp can't do falls back to the name).
final _watchSortControllers = <String, SortAndFilterController>{};

SortAndFilterController _tabSortController(ContentType tab) {
  final (by, order, favorites, downloaded) = (
    _librarySortBy(tab),
    _librarySortOrder(tab),
    _libraryFavorites(),
    _libraryDownloaded(),
  );
  return _watchSortControllers.putIfAbsent(
    "${tab.name}:${by.name}:${order.name}:$favorites:$downloaded",
    () => SortAndFilterController(
      contentType: tab,
      startingConfig: SortAndFilterConfiguration(
        sortBy: by,
        sortOrder: order,
        filters: {
          if (favorites) ItemFilter(type: ItemFilterType.isFavorite),
          if (downloaded) ItemFilter(type: ItemFilterType.isFullyDownloaded),
        },
      ),
    ),
  );
}

// The watch's library tabs, in its one order of the kinds (`LibraryKind.order`, `LibraryPages.swift`).
const _watchTabs = ['albums', 'artists', 'playlists', 'tracks', 'genres'];

// Of Finamp's library settings the watch follows one, which decides which downloads Finamp itself has.
// Finamp: `lib/services/music_screen_provider.dart`, `_buildHomeSectionItemsOffline`
void _pushListOptions() {
  _pushIfChanged('listOptions', {
    'showDownloadsWithUnknownLibrary': FinampSettingsHelper.finampSettings.showDownloadsWithUnknownLibrary,
  });
}

String? _searchArg(Map<String, dynamic> arguments) {
  final raw = arguments['search'];
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

bool _matchesSearch(BaseItemDto item, String query) {
  final lower = query.toLowerCase();
  final name = (item.name ?? "").toLowerCase();
  final sortName = (item.nameForSorting ?? "").toLowerCase();
  return name.contains(lower) || sortName.contains(lower);
}

// A tab narrowed to a letter: "A" to "Z" and "#" (names that sort before "A") as Finamp's own letter filter, and
// "*" for the names that sort after "Z" (another alphabet), which no filter of Finamp's or the server's lists.
String? _letter(Map<String, dynamic> arguments) {
  final letter = arguments['letter'];
  return letter is String && RegExp(r'^[A-Z#*]$').hasMatch(letter) ? letter : null;
}

// Each list pages independently in the current library, using Finamp's choice of artist type.
// Finamp: `lib/components/GenreScreen/genre_screen_content.dart`, `_GenreScreenContentState.openSeeAll`
// Finamp: `lib/services/genre_screen_provider.dart`, `fetchItems`
// Finamp: `lib/services/genre_screen_provider.dart`, `getCuratedItemsOnline`
Future<BaseItemDto?> _genreFilter(Map<String, dynamic> arguments) async {
  final id = arguments['genreId'] as String?;
  if (id == null) return null;
  final genre = await _itemById(id);
  if (BaseItemDtoType.fromItem(genre) != BaseItemDtoType.genre) {
    throw PlatformException(code: "unknown", message: GlobalSnackbar.requireL10n.unknownItem);
  }
  return genre;
}

// A tapped track uses the same window of the filtered tab that supplied its row.
Future<({List<BaseItemDto> items, ({int count, List<int> positions})? serverPage})> _libraryPage(
  ContentType tab,
  Map<String, dynamic> arguments,
  int offset,
  int limit,
  BaseItemDto? genre,
) async {
  final letter = _letter(arguments);
  final search = _searchArg(arguments);
  final unplayed = arguments['unplayed'] == true;
  if (letter != null && tab == ContentType.tracks && !_watchUsesDownloadedTracks(FinampSettingsHelper.finampSettings)) {
    final page = await _tracksOfLetter(letter, offset, limit, search: search, unplayed: unplayed, genre: genre);
    return _watchLetterMatches(page, letter, search);
  }
  if (letter == "*") {
    final items = await _afterLetters(tab, offset, limit, search: search, unplayed: unplayed, genre: genre);
    return (items: items, serverPage: null);
  }
  final items = await _tabPage(tab, offset, limit, search: search, letter: letter, unplayed: unplayed, genre: genre);
  return (items: items, serverPage: null);
}

// The names that sort after "Z": the tab by name from its end, and of each page only those names kept, so the
// pages end where the letters begin. They come last name first.
Future<List<BaseItemDto>> _afterLetters(
  ContentType tab,
  int offset,
  int limit, {
  String? search,
  bool unplayed = false,
  BaseItemDto? genre,
}) async {
  final page = await _tabPage(tab, offset, limit, search: search, fromEnd: true, unplayed: unplayed, genre: genre);
  return page.where((item) => _underLetter(item, "*")).toList();
}

// Whether an item is listed under a letter: Finamp's own bucket ("A" to "Z", "#" for the rest), and "*" for the
// names whose first character sorts after "z", which "#" then leaves out.
// Finamp: `lib/services/music_screen_provider.dart`, `letterBucketOf`
// Finamp: `lib/models/jellyfin_models.dart`, `BaseItemDto.nameForSorting`
bool _underLetter(BaseItemDto item, String letter) {
  final name = item.nameForSorting ?? item.name ?? "";
  final afterLetters = name.isNotEmpty && name.runes.first > 0x7A;
  return letter == "*" ? afterLetters : !afterLetters && letterBucketOf(item) == letter;
}

// Finamp: `lib/services/music_screen_provider.dart`, `_buildHomeSectionItemsOffline`. Both filters need the downloads
// query.
bool _watchUsesDownloadedTracks(FinampSettings settings) => settings.isOffline || _libraryDownloaded();

// The Tracks tab narrowed to a letter. The server's letter filter can't do it (a track's sort name starts with its
// disc and track number), so a letter is asked as a search, which lists the names starting with it first, "#" as
// the list by name, which starts with the names before "A", and "*" as the list by name from its end, which starts
// with the names after "z" (the sorting name can't: it starts with the numbers too); of each page only the tracks
// of the letter are kept (`_watchLetterMatches`).
// Offline, Finamp's own letter filter over the downloads.
Future<List<BaseItemDto>> _tracksOfLetter(
  String letter,
  int offset,
  int limit, {
  String? search,
  bool unplayed = false,
  BaseItemDto? genre,
}) async {
  return await GetIt.instance<JellyfinApiHelper>().getItems(
        parentItem: GetIt.instance<FinampUserHelper>().currentUser?.currentView,
        includeItemTypes: ContentType.tracks.itemType!.jellyfinName,
        // Finamp: `lib/services/music_screen_provider.dart`, `_fetchMusicScreenPageOnline`
        genreFilter: genre?.id,
        sortBy: "Name",
        sortOrder: letter == "*" ? "Descending" : "Ascending",
        searchTerm: letter == "#" || letter == "*" ? search : letter,
        // The tab's own filter, as its unnarrowed list has it.
        isFavorite: _libraryFavorites() ? true : null,
        filters: unplayed ? "IsUnplayed" : null,
        startIndex: offset,
        limit: limit,
      ) ??
      [];
}

// The rows of a server page under a letter, and where they fell in it, as a page can have holes: a server before
// Jellyfin 12 orders "(What's the Story)" among the symbols, while it is under W. A letter alone ends at the first page
// without a match, so it never reads on through the library. With a second search the last match can be many pages
// away, so only the server's last page ends it.
({List<BaseItemDto> items, ({int count, List<int> positions})? serverPage}) _watchLetterMatches(
  List<BaseItemDto> page,
  String letter,
  String? search,
) {
  final items = <BaseItemDto>[];
  final positions = <int>[];
  for (final (index, track) in page.indexed) {
    if (!_underLetter(track, letter)) continue;
    if (search != null && !_matchesSearch(track, search)) continue;
    items.add(track);
    positions.add(index);
  }
  final ended = search == null && items.isEmpty;
  return (items: items, serverPage: ended ? null : (count: page.length, positions: positions));
}

Future<List<BaseItemDto>> _tabPage(
  ContentType tab,
  int offset,
  int limit, {
  String? search,
  bool favorites = false,
  String? letter,
  bool fromEnd = false,
  bool unplayed = false,
  BaseItemDto? genre,
  ({SortBy by, SortOrder order})? ownSort,
}) async {
  // Every library list first looks up the library itself (`_fetchMusicScreenPageOnline`).
  final library = GetIt.instance<FinampUserHelper>().currentUser?.currentView?.id;
  return await _readOnce<List<BaseItemDto>?>(
        loadHomeSectionItemsProvider(
          request: _tabPlayable(
            tab,
            search: search,
            favorites: favorites,
            letter: letter,
            fromEnd: fromEnd,
            unplayed: unplayed,
            genre: genre,
            ownSort: ownSort,
          ),
          startIndex: offset,
          limit: limit,
        ),
        dependsOn: [if (library != null) itemByIdProvider(library)],
      ) ??
      [];
}

MusicScreenPlayable _tabPlayable(
  ContentType tab, {
  String? search,
  bool favorites = false,
  String? letter,
  bool fromEnd = false,
  bool unplayed = false,
  BaseItemDto? genre,
  ({SortBy by, SortOrder order})? ownSort,
}) {
  // `ownSort`: a list that isn't the tab (Home, Search, the favourites pages) has its own order and none of the
  // tab's filters, as its online request has.
  var sortConfig = ownSort == null
      ? _tabSortController(tab).resolveConfig()
      : ResolvedSortConfig.skipResolving(
          SortAndFilterConfiguration(sortBy: ownSort.by, sortOrder: ownSort.order, filters: const {}),
        );
  // Finamp's offline collection provider reads the same genre filter from the tab's sort configuration.
  // Finamp: `lib/services/music_screen_provider.dart`, `_buildHomeSectionItemsOffline`
  if (genre != null) sortConfig = sortConfig.copyWithGenre(genre);
  if (letter != null) sortConfig = sortConfig.copyWithLetter(letter);
  if (fromEnd) {
    sortConfig = ResolvedSortConfig.skipResolving(
      sortConfig.copyWith(sortBy: SortBy.sortName, sortOrder: SortOrder.descending),
    );
  }
  if (search != null) sortConfig = sortConfig.copyWithSearch(search);
  if (favorites) sortConfig = ResolvedSortConfig.skipResolving(sortConfig.copyWith(favoriteFilter: true));
  if (unplayed) {
    sortConfig = ResolvedSortConfig.skipResolving(
      sortConfig.copyWith(
        filters: {
          ...sortConfig.filters,
          ItemFilter(type: ItemFilterType.isUnplayed),
        },
      ),
    );
  }
  return MusicScreenPlayable(
    tab: tab,
    library: currentLibraryPlaceholder,
    source: QueueItemSource.rawId(
      type: QueueItemSourceType.allTracks,
      name: const QueueItemSourceName(type: QueueItemSourceNameType.musicScreenTracks),
      id: "allTracks",
    ),
    sortConfig: sortConfig,
  );
}

// A parent's list: for an artist, Finamp's artist screen sections (`albums`: where they're the album artist;
// `appearsOn`: albums they perform on, without those), else a collection's tracks.
Future<List<BaseItemDto>> _parentList(String type, BaseItemDto parent) async {
  if (BaseItemDtoType.fromItem(parent) != BaseItemDtoType.artist) return _children(parent);
  if (type != 'appearsOn') return _artistAlbums(parent);
  final (albums, performing) = await (_artistAlbums(parent), _performingAlbums(parent)).wait;
  return _appearsOnAlbums(albums, performing);
}

// As Finamp's artist screen (`artist_screen_content.dart`), in the current library.
Future<List<BaseItemDto>> _artistAlbums(BaseItemDto artist) =>
    _readOnce(getArtistAlbumsProvider(artist: artist, libraryFilter: currentLibraryPlaceholder));

// Finamp: `lib/services/artist_content_provider.dart`, `getPerformingArtistAlbums`
Future<List<BaseItemDto>> _performingAlbums(BaseItemDto artist) =>
    _readOnce(getPerformingArtistAlbumsProvider(artist: artist, libraryFilter: currentLibraryPlaceholder));

List<BaseItemDto> _appearsOnAlbums(List<BaseItemDto> albums, List<BaseItemDto> performing) {
  final own = {for (final album in albums) album.id};
  return performing.where((album) => !own.contains(album.id)).toList();
}

// Where an artist's first track is in an album opened from their Appears On, for the watch to scroll to. By ID, as
// Finamp's offline list finds a performer's tracks.
// Finamp: `lib/services/artist_content_provider.dart`, `getPerformingArtistTracks`
int? _performerIndex(List<BaseItemDto> tracks, Object? performerId) {
  if (performerId is! String) return null;
  final index = tracks.indexWhere((track) => track.artistItems?.any((artist) => artist.id.raw == performerId) ?? false);
  return index < 0 ? null : index;
}

Future<List<BaseItemDto>> _children(BaseItemDto parent) async {
  // An album's or a playlist's tracks; an artist's lists are `_parentList`'s.
  final FinampDisplayableOrPlayable playable = FinampPlayableDto.fromItem(parent);
  if (playable is! FinampUnpagedDisplayable) {
    throw PlatformException(code: "unsupported", message: GlobalSnackbar.requireL10n.notACollection);
  }
  final children = await _readOnce(getChildrenProvider(item: playable));
  return children.whereType<FinampPlayableDto>().map((child) => child.item).toList();
}

Future<({List<BaseItemDto> items, int? total})> _favorites(
  ContentType contentType, {
  int offset = 0,
  required int limit,
}) => _query(contentType, offset: offset, limit: limit, isFavorite: true, sortBy: "SortName");

// WatchConnectivity requires non-null property-list values.
// Finamp's own readers throw on a release date they can't parse and on an empty BlurHash list, and one such item made
// every reply holding it fail: search, Home and every list. The watch gets the item with the year alone, or without a
// BlurHash.
String _releaseDate(BaseItemDto item) {
  try {
    return ReleaseDateHelper.autoFormat(item) ?? "";
  } on FormatException {
    return item.productionYear?.toString() ?? "";
  }
}

String? _blurHash(BaseItemDto item) {
  try {
    return item.blurHash;
  } on StateError {
    return null;
  }
}

// The favourites' count: Jellyfin's, or offline the index's, as Finamp's Random Favorite counts downloaded favourites
// (audio_service_helper.dart). A missing favourites collection has no known count, and no total.
// Finamp: `lib/services/downloads_service.dart`, `DownloadsService.getFavoritesCount`
Map<String, Object> _favoritesHeader(int? total, ContentType tab) {
  final count = total ?? GetIt.instance<DownloadsService>().getFavoritesCount(baseItemType: tab.itemType);
  return {'total': ?count};
}

List<Map<String, Object>> _rows(List<BaseItemDto> items) {
  for (final item in items) {
    _rememberSent(item);
  }
  return items
      .map(
        (item) => _fitRow({
          'id': item.id.raw,
          'name': item.name ?? "",
          // Finamp: `lib/services/generate_subtitle.dart`, `generateSubtitle`. A genre has no subtitle.
          'subtitle': BaseItemDtoType.fromItem(item) == BaseItemDtoType.genre ? '' : _subtitle(item),
          'artistId': _mainArtist(item)?.id.raw ?? "",
          ..._watchRowCover(item),
          'duration': (item.runTimeTicksDuration() ?? Duration.zero).inMilliseconds / 1000,
          'year': item.productionYear ?? 0,
          'releaseDate': _releaseDate(item),
          'trackCount': item.childCount ?? 0,
          ..._downloadState(item),
          if (_rowFavorite(item)) 'favorite': true,
          'kind': _kind(item),
          // A playlist's own entry: the same track can be in it more than once.
          'playlistEntryId': ?item.playlistItemId,
          if (BaseItemDtoType.fromItem(item) == BaseItemDtoType.album) 'artists': _artists(item.albumArtists),
          if (BaseItemDtoType.fromItem(item) == BaseItemDtoType.album ||
              BaseItemDtoType.fromItem(item) == BaseItemDtoType.artist)
            'genreItems': _watchGenreItems(item),
        }),
      )
      .toList();
}

Future<({List<BaseItemDto> items, int? total})> _query(
  ContentType contentType, {
  int offset = 0,
  int limit = _defaultPageSize,
  required String sortBy,
  String? sortOrder,
  bool? isFavorite,
  String? searchTerm,
}) async {
  final settings = FinampSettingsHelper.finampSettings;
  if (settings.isOffline) {
    // Finamp's own offline list with its search and favourite filters: every download, and favourites from its
    // offline favourites index (an item's own flag is unreliable offline).
    final by =
        SortBy.values.firstWhereOrNull((sort) => sort.name.toLowerCase() == sortBy.toLowerCase()) ?? SortBy.sortName;
    // Without an order of its own, the tab's, as the online request below has it.
    final order = sortOrder == null
        ? _librarySortOrder(contentType)
        : (sortOrder.toLowerCase() == "descending" ? SortOrder.descending : SortOrder.ascending);
    final items = await _tabPage(
      contentType,
      offset,
      limit,
      search: searchTerm,
      favorites: isFavorite ?? false,
      ownSort: (by: by, order: order),
    );
    return (items: items, total: null);
  }

  // Keep Jellyfin's total so even a full last page of favourites needs no empty request.
  final result = await GetIt.instance<JellyfinApiHelper>().getItemsWithTotalRecordCount(
    parentItem: contentType == ContentType.playlists
        ? null
        : GetIt.instance<FinampUserHelper>().currentUser?.currentView,
    includeItemTypes: contentType.itemType!.jellyfinName,
    // Finamp: `lib/services/genre_screen_provider.dart`, `getCuratedItemsOnline`
    sortBy: sortBy,
    sortOrder: sortOrder ?? _librarySortOrder(contentType).toString(),
    // As Finamp's music screen: each artist tab asks for its own artist type.
    artistType: switch (contentType) {
      ContentType.albumArtists => ArtistType.albumArtist,
      ContentType.performingArtists => ArtistType.artist,
      _ => contentType.isArtist ? _libraryArtistType() : null,
    },
    isFavorite: isFavorite,
    searchTerm: searchTerm,
    startIndex: offset,
    limit: limit,
  );
  return (items: result.items ?? [], total: result.totalRecordCount);
}

// A row's subtitle by Finamp's rule for its list tiles, which needs a screen (`BuildContext`) and so can't be called
// here: an album's album artists in their own order when it has several or they differ from its album artist, else its
// album artist; anything else its artists. An unknown artist is left empty (Finamp writes "Unknown Artist").
// Finamp: `lib/services/generate_subtitle.dart`, `generateSubtitle`
String _subtitle(BaseItemDto item) {
  if (BaseItemDtoType.fromItem(item) != BaseItemDtoType.album) {
    return item.artists?.join(", ") ?? item.albumArtist ?? "";
  }
  final albumArtists = item.albumArtists ?? const <NameIdPair>[];
  if (albumArtists.isNotEmpty && (albumArtists.length > 1 || albumArtists.first.name != item.albumArtist)) {
    return albumArtists.map((artist) => artist.name ?? "").join(", ");
  }
  return item.albumArtist ?? item.artists?.join(", ") ?? "";
}

List<Map<String, String>> _artists(List<NameIdPair>? artists) =>
    (artists ?? const []).map((artist) => {'id': artist.id.raw, 'name': artist.name ?? ""}).toList();

// First genre of an album or track for its watch genre chip.
// Finamp: `lib/components/PlayerScreen/genre_chip.dart`, `GenreIconAndText.build`
// The rest follow the first in the order Finamp shows them.
// Finamp: `lib/components/PlayerScreen/genre_chip.dart`, `GenreChips.build`
List<Map<String, String>> _watchGenreItems(BaseItemDto item) => [
  for (final genre in item.genreItems ?? const <NameLongIdPair>[])
    if ((genre.name ?? '').isNotEmpty && genre.id.raw.isNotEmpty) {'id': genre.id.raw, 'name': genre.name!},
];

NameIdPair? _mainArtist(BaseItemDto item) => BaseItemDtoType.fromItem(item) == BaseItemDtoType.album
    ? item.albumArtists?.firstOrNull
    : item.artistItems?.firstOrNull;

// A transcoded file has its own format. The original's size, sample rate and bit depth do not describe it.
Map<String, Object> _watchDownloadFeatures(
  BaseItemDto item,
  DownloadProfile? profile,
  FinampFeatureChipsConfiguration configuration,
) {
  final source = profile == null ? item.mediaSources?.firstOrNull : null;
  final audio = source?.mediaStreams.firstWhereOrNull((stream) => stream.type == "Audio");
  return _features(
    configuration: configuration,
    item: item,
    mode: _PlaybackMode.local,
    hasMetadata: profile != null || source != null,
    codec: profile?.codec.name ?? audio?.codec,
    bitrate: profile?.stereoBitrate ?? audio?.bitRate ?? source?.bitrate,
    sampleRate: audio?.sampleRate,
    bitDepth: audio?.bitDepth,
    size: source?.size,
    people: item.people,
  );
}

// Both lists follow the user's order. Codec and bitrate share the first of their two positions.
// Finamp: `lib/components/PlayerScreen/feature_chips.dart`, `FeatureState.features`
Map<String, Object> _features({
  required FinampFeatureChipsConfiguration configuration,
  required BaseItemDto item,
  required _PlaybackMode mode,
  required bool hasMetadata,
  required String? codec,
  required int? bitrate,
  required int? sampleRate,
  required int? bitDepth,
  required int? size,
  required List<BaseItemPerson>? people,
  double speed = 1,
  double volume = 1,
  double? gain,
}) {
  final l10n = GlobalSnackbar.requireL10n;
  final enabled = configuration.features;
  final features = <String>[
    if (speed != 1.0) l10n.playbackSpeedFeatureText(speed),
    if (volume != 1.0) l10n.currentVolumeFeatureText((volume * 100).floor()),
  ];
  final short = <Map<String, Object>>[];
  final playCount = item.userData?.playCount;
  var formatAdded = false;
  for (final feature in enabled) {
    switch (feature) {
      case FinampFeatureChipType.explicit when item.isExplicit:
        features.add("E");
        short.add({'type': 'explicit'});
      case FinampFeatureChipType.playCount when playCount != null:
        final text = l10n.playCountValue(playCount);
        features.add(text);
        short.add({'type': 'plays', 'text': text});
      case FinampFeatureChipType.additionalPeople:
        for (final person in people ?? const <BaseItemPerson>[]) {
          final role = (person.role?.isNotEmpty ?? false) ? person.role : person.type;
          if (role?.isNotEmpty ?? false) features.add("$role: ${person.name}");
        }
      case FinampFeatureChipType.playbackMode:
        features.add(switch (mode) {
          _PlaybackMode.local => l10n.playbackModeLocal,
          _PlaybackMode.transcoding => l10n.playbackModeTranscoding,
          _PlaybackMode.direct => l10n.playbackModeDirectPlaying,
        });
        short.add({'type': 'mode', 'mode': mode.name});
      case FinampFeatureChipType.codec || FinampFeatureChipType.bitRate when hasMetadata && !formatAdded:
        formatAdded = true;
        final showCodec = enabled.contains(FinampFeatureChipType.codec);
        final showBitrate = enabled.contains(FinampFeatureChipType.bitRate) && bitrate != null;
        // Neither shown (the codec chip off, no bitrate known): no empty chip.
        if (showCodec || showBitrate) {
          features.add(
            "${showCodec ? (codec ?? l10n.unknown).toUpperCase() : ""}${showCodec && showBitrate ? " @ " : ""}"
            "${showBitrate ? l10n.kiloBitsPerSecondLabel(bitrate ~/ 1000) : ""}",
          );
        }
        // The short format omits an unknown codec, even when the long chip spells it out.
        final shortCodec = showCodec ? codec?.toUpperCase() : null;
        if (shortCodec != null || showBitrate) {
          short.add({'type': 'format', 'codec': ?shortCodec, if (showBitrate) 'kbps': bitrate ~/ 1000});
        }
      case FinampFeatureChipType.bitDepth when hasMetadata && bitDepth != null:
        features.add(l10n.numberAsBit(bitDepth));
      case FinampFeatureChipType.sampleRate when hasMetadata && sampleRate != null:
        features.add(l10n.numberAsKiloHertz(sampleRate / 1000.0));
      case FinampFeatureChipType.size when hasMetadata && size != null:
        features.add(FileSize.getSize(size));
      case FinampFeatureChipType.normalizationGain when gain != null:
        features.add(l10n.numberAsDecibel(double.parse(gain.toStringAsFixed(1))));
      default:
        break;
    }
  }
  return {'features': features, 'shortFeatures': short};
}

Future<List<BaseItemDto>> _downloads() async {
  final downloads = GetIt.instance<DownloadsService>();
  final container = GetIt.instance<ProviderContainer>();
  List<BaseItemDto> section(DownloadsScreenCategory category) => container
      .read(downloads.userDownloadedItemsProvider(category))
      .map((stub) => stub.finampCollection?.item ?? stub.baseItem)
      .nonNulls
      .toList();
  // The groups of Finamp's Downloads screen, in the watch's own order of the kinds.
  return [for (final tab in _watchTabs) ...section(DownloadsScreenCategory.values.byName(tab))];
}

// A card's heart, as Finamp's own state has it (a change made in Finamp shows before the server answers): every card
// shows it, tracks, albums, playlists, artists and genres alike.
bool _rowFavorite(BaseItemDto item) => GetIt.instance<ProviderContainer>().read(isFavoriteProvider(item));

String _kind(BaseItemDto item) => switch (BaseItemDtoType.fromItem(item)) {
  BaseItemDtoType.album => 'albums',
  BaseItemDtoType.playlist => 'playlists',
  BaseItemDtoType.artist => 'artists',
  BaseItemDtoType.genre => 'genres',
  BaseItemDtoType.track => 'tracks',
  _ => '',
};

// A list row's download marks, from one look at Finamp's download status (they may go stale; each page's own download
// button asks the downloads service):
// - `downloaded`: required as its own download;
// - `downloadLocked`: downloaded only as part of another download (an album of an artist's download);
// - `onDevice` (tracks): a file Finamp keeps on the iPhone, either way (`_onDevice`).
Map<String, Object> _downloadState(BaseItemDto item) {
  final stub = _downloadStub(item);
  final status = stub == null ? DownloadItemStatus.notNeeded : GetIt.instance<DownloadsService>().getStatus(stub, null);
  final kept = status != DownloadItemStatus.notNeeded;
  return {
    'downloaded': status.isRequired,
    if (kept && !status.isRequired) 'downloadLocked': true,
    if (kept && _onDevice(item)) 'onDevice': true,
  };
}

// A track whose file Finamp keeps on the iPhone, whether asked for or needed by a downloaded album or playlist:
// Finamp marks these with its SD card.
// Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`
// Finamp: `lib/components/AlbumScreen/downloaded_indicator.dart`, `DownloadedIndicator.build`
bool _onDevice(BaseItemDto item) {
  if (BaseItemDtoType.fromItem(item) != BaseItemDtoType.track) return false;
  final stub = _downloadStub(item);
  // Only a finished file: Finamp marks a queued, downloading or failed one with another icon. Its state as
  // `DownloadsService.stateProvider` reads it, which can't be read at once.
  return stub != null &&
      GetIt.instance<DownloadsService>().getStatus(stub, null) != DownloadItemStatus.notNeeded &&
      (GetIt.instance<Isar>().downloadItems.getSync(stub.isarId)?.state.isComplete ?? false);
}

DownloadStub? _downloadStub(BaseItemDto item) => switch (BaseItemDtoType.fromItem(item)) {
  BaseItemDtoType.album ||
  BaseItemDtoType.playlist => DownloadStub.fromItem(type: DownloadItemType.collection, item: item),
  // A single track, as Finamp's track menu downloads it.
  BaseItemDtoType.track => DownloadStub.fromItem(type: DownloadItemType.track, item: item),
  // Finamp: `lib/components/MusicScreen/item_collection_list_tile.dart`, `ItemCollectionListTile.build`
  BaseItemDtoType.artist || BaseItemDtoType.genre => DownloadStub.fromFinampCollection(
    FinampCollection(
      type: FinampCollectionType.collectionWithLibraryFilter,
      library: GetIt.instance<FinampUserHelper>().currentUser?.currentView,
      item: item,
    ),
  ),
  _ => null,
};

// The cover's image tag, which tells a changed picture from the one cached.
String _imageTag(BaseItemDto item) {
  final tag = item.hasOwnImage
      ? item.imageTags!["Primary"]
      : (item.parentPrimaryImageItemId != null ? item.parentPrimaryImageTag : item.albumPrimaryImageTag);
  return tag ?? "";
}

String _artworkKey(BaseItemDto item) {
  final imageId = item.imageId;
  if (imageId == null) {
    // Coverless playlists use their first track's album cover.
    return BaseItemDtoType.fromItem(item) == BaseItemDtoType.playlist ? "first-${item.id.raw}" : "";
  }
  return "$imageId-${_imageTag(item)}";
}

Future<Map<String, Object>> _artistPage(String id) async {
  final item = await _itemById(id);
  final artist = Artist<Track>.fromItem(item);
  // The header count and both sections need the same album list. Read it once alongside the other work.
  final (tracks, albums, performing) = await (
    _readOnce(getChildTracksProvider(item: artist)),
    _artistAlbums(item),
    _performingAlbums(item),
  ).wait;
  final info = <String, Object>{
    'tracks': tracks.length,
    'genreItems': _watchGenreItems(item),
    // The header's heart: a page opened from an artist chip has no row of its own to say it.
    if (_rowFavorite(item)) 'favorite': true,
    // As Finamp's artist header: the albums where they're the album artist.
    'albums': albums.length,
    // The order of the artist page's album sections, from Finamp's artist screen setting.
    'sections': [
      for (final section in FinampSettingsHelper.finampSettings.artistItemSectionsOrder)
        if (section != ArtistItemSections.tracks) section.name,
    ],
  };
  final others = _appearsOnAlbums(albums, performing);
  _cacheChildren('artists:$id', albums);
  _cacheChildren('appearsOn:$id', others);
  return _watchArtistPage(
    info,
    _rows(albums.take(_defaultPageSize).toList()),
    _rows(others.take(_defaultPageSize).toList()),
    others.length,
  );
}

const _childrenCacheLimit = 6;

void _cacheChildren(String key, List<BaseItemDto> children) {
  // A list for the account before a switch, still on its way, must not fill the new account's cache.
  if (!_forCurrentAccount()) return;
  _childrenCache.remove(key);
  _childrenCache[key] = children;
  while (_childrenCache.length > _childrenCacheLimit) {
    _childrenCache.remove(_childrenCache.keys.first);
  }
}

// A reply of several lists (Search, Home) under one reply's budget: what its other parts leave is shared equally
// by the lists that have rows, so a long one can't push the reply past what WatchConnectivity carries; a list cut short
// ends early.
Map<String, Object> _sharedReplyBudget(Map<String, List<Map<String, Object>>> lists, Map<String, Object> rest) {
  final answer = <String, Object>{...rest, for (final key in lists.keys) key: const <Object>[]};
  final filled = lists.values.where((rows) => rows.isNotEmpty).length;
  final share = (_replyBudget - _replyBytes(answer)) ~/ max(1, filled);
  for (final MapEntry(:key, :value) in lists.entries) {
    answer[key] = _withinReplyBudget(value, budget: share);
  }
  return answer;
}

// Reserve the header and the two nested keys first. Each section gets half the remaining bytes so even
// large album rows leave room for the other section. Each continues from its own number of rows sent.
Map<String, Object> _watchArtistPage(
  Map<String, Object> info,
  List<Map<String, Object>> albums,
  List<Map<String, Object>> others,
  int othersTotal,
) {
  final answer = _fitRow({
    ...info,
    'albumPage': <String, Object>{},
    'appearsOnPage': <String, Object>{},
  }, budget: _replyBudget ~/ 2);
  final share = (_replyBudget - _replyBytes(answer)) ~/ 2;
  answer['albumPage'] = _watchListPage(
    albums,
    offset: 0,
    limit: _defaultPageSize,
    total: info['albums'] as int,
    replyBudget: share,
  );
  answer['appearsOnPage'] = _watchListPage(
    others,
    offset: 0,
    limit: _defaultPageSize,
    total: othersTotal,
    replyBudget: share,
  );
  return answer;
}

// An item the watch was sent (in a row or the queue) needs no new fetch; any other goes through Finamp's item provider.
Future<BaseItemDto> _itemById(String id) async {
  if (!_jellyfinId.hasMatch(id)) throw PlatformException(code: "invalid", message: "Invalid item id");
  final known = _sentItems[BaseItemId(id)];
  if (known != null) {
    _rememberSent(known);
    return known;
  }
  final item = await _readOnce(itemByIdProvider(BaseItemId(id)));
  // Shown on the watch as it is (an item gone from the server, or a watch download the iPhone's server doesn't have).
  if (item == null) throw PlatformException(code: "unknown", message: GlobalSnackbar.requireL10n.itemNotFound);
  _rememberSent(item);
  return item;
}

// Reads one of Finamp's providers once, keeping an auto-disposed one alive until its value arrives. While one of
// Finamp's own screens listens to the same provider, it keeps its last result, a failed load included, and a read
// would get that error at once without a new request. So a provider held in a failed state is started again first,
// as Finamp's own pull-to-refresh does.
// `dependsOn`: providers the read depends on that can hold a failure the same way (the library lookup behind every
// library list, which Finamp's own Retry doesn't clear either).
Future<T> _readOnce<T>(
  AutoDisposeFutureProvider<T> provider, {
  List<AutoDisposeFutureProvider<Object?>> dependsOn = const [],
}) async {
  final container = GetIt.instance<ProviderContainer>();
  for (final held in [...dependsOn, provider]) {
    if (container.exists(held) && container.read(held).hasError) {
      _logger.info("Watch request: a failed load held by Finamp is started again");
      container.invalidate(held);
    }
  }
  final subscription = container.listen(provider.future, (_, _) {});
  try {
    return await subscription.read();
  } finally {
    subscription.close();
  }
}

// Loads the queue the same way as the watch's list, so the tapped track is where the watch showed it: the tapped
// track (`index`, `startId`) with a few before it, so Previous works, and Finamp's track shuffle count
// after it, like Finamp's own Tracks screen, instead of the whole list.
Future<List<BaseItemDto>> _trackWindow(
  Map<String, dynamic> arguments,
  Future<List<BaseItemDto>> Function(int offset, int limit) page,
) async {
  final index = arguments['index'] as int? ?? 0;
  final count = FinampSettingsHelper.finampSettings.trackShuffleItemCount;
  // Finamp: `lib/services/music_providers.dart`, `getPlayableSlice`
  final preTracks = min(20, (count / 10.0).ceil());
  final start = max(0, index - preTracks);
  var tracks = await page(start, index - start + count);
  final startId = arguments['startId'] as String?;
  // A changing list (e.g. a random sort) can move it out of this window: still start with the tapped track
  if (startId != null && !tracks.any((track) => track.id.raw == startId)) {
    tracks = [await _itemById(startId), ...tracks];
  }
  return tracks;
}
