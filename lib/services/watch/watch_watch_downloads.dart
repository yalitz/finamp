part of '../watch_helper.dart';

// Downloads to the watch: albums, playlists, artists and genres sent to the watch to play without the iPhone.
final _watchDownloadsFeature = _WatchFeature(
  requests: {'watchDownload': _watchDownload},
  forgetAccount: _watchTracks.clear,
);

// Artists and genres too: their tracks in the current library, as Finamp downloads them.
const _watchDownloadTypes = {
  BaseItemDtoType.track,
  BaseItemDtoType.album,
  BaseItemDtoType.playlist,
  BaseItemDtoType.genre,
  BaseItemDtoType.artist,
};

const _watchCoverSide = 600;

// The order must stay the same between pages, including repeated playlist entries.
// Finamp: `lib/models/finamp_models.dart`, `FinampSettings.downloadTranscodingProfile`. Sync has no question, so
// snapshot its profile on page one.
// One per download by its offer token, kept after its last page (a lost reply is asked again), so starting another
// download doesn't fail one still on its way; the oldest goes past `_watchTracksLimit`.
final Map<String, ({BaseItemId id, List<BaseItemDto> tracks, DownloadProfile? profile})> _watchTracks = {};
const _watchTracksLimit = 8;

// Only fields the watch's saved items can read cross the link. Media paths stay on the phone.
Map<String, Object> _watchDownloadItem(BaseItemDto item) {
  const fields = {
    'Id',
    'Name',
    'Type',
    'Album',
    'AlbumId',
    'AlbumArtist',
    'AlbumArtists',
    'Artists',
    'ArtistItems',
    'RunTimeTicks',
    'ProductionYear',
    'PremiereDate',
    'DateCreated',
    'ChildCount',
    'ImageTags',
    'ImageBlurHashes',
    'AlbumPrimaryImageTag',
    'ParentPrimaryImageItemId',
    'ParentPrimaryImageTag',
    'IndexNumber',
    'ParentIndexNumber',
    'PlaylistItemId',
    // Its genres, so Watch Mode can list and filter genres from the downloads as Finamp's offline mode does.
    'GenreItems',
  };
  final json = item.toJson();
  final user = json['UserData'] as Map<String, dynamic>?;
  final row = <String, Object>{
    for (final key in fields) key: ?(json[key] as Object?),
    if (user != null)
      'UserData': {
        for (final key in ['IsFavorite', 'Played', 'PlayCount']) key: ?user[key],
      },
  };
  // Finamp's name to sort it by, including the clean name for tracks, so Watch Mode lists it where Finamp does.
  // Sent only when it differs from the name.
  // Finamp: `lib/models/jellyfin_models.dart`, `BaseItemDto.nameForSorting`
  final sortKey = item.nameForSorting;
  if (sortKey != null && sortKey != item.name) row['SortName'] = sortKey;
  // An artist can have an ID without a name. WatchConnectivity dictionaries cannot carry null values.
  for (final field in ['AlbumArtists', 'ArtistItems', 'GenreItems']) {
    if (row[field] case final List<dynamic> artists) {
      for (final artist in artists.cast<Map<String, dynamic>>()) {
        artist.removeWhere((_, value) => value == null);
      }
    }
  }
  return row;
}

// The codec for a bitrate chosen on the watch: Finamp's download codec when the watch can play it at that bitrate (AAC,
// MP3), else AAC: Original can't take a bitrate, and the watch can't play Opus.
FinampTranscodingCodec _watchCodec(FinampTranscodingCodec? finamp) =>
    finamp != null && finamp != FinampTranscodingCodec.original && finamp.iosCompatible
    ? finamp
    : FinampTranscodingCodec.aac;

// Finamp: `lib/services/downloads_service_backend.dart`, `DownloadsSyncService._downloadTrack`
String _watchExtension(BaseItemDto track, DownloadProfile? profile) {
  final source = track.mediaSources?.firstOrNull;
  final container = profile?.codec.container ?? source?.container?.split(',').first.trim().toLowerCase();
  if (container != null && container.isNotEmpty) return container;
  final suffix = path.extension(source?.path ?? '');
  return suffix.length > 1 ? suffix.substring(1).toLowerCase() : 'audio';
}

// Watch Mode asks the phone nothing afterwards, so a download always carries its cover's colours with every menu
// colour; never the BlurHash's stand-in or grey. A cover the watch downloads is a picture the phone can read too, so
// they're made as a menu's are: Finamp's own full-quality theme (the playing track's colours, `_watchArtworkEntry`),
// else, when Finamp gives none (its default) or stalls (`_followStallRetry`; in the background iOS gives it no GPU),
// the same theme made on the CPU (`_followCover`). No time limit, as a track or cover file has none. Only a picture
// that can't be read at all gets what Finamp shows then: its default theme.
// Finamp: `lib/services/theme_provider.dart`, `FinampThemeFromImage.build`
Future<Map<String, int>?> _watchCoverColors(
  BaseItemDto item, {
  Future<ColorScheme?> Function(BaseItemDto cover)? finampTheme,
}) async {
  final imageId = item.imageId;
  if (imageId == null) {
    _logger.warning("Watch download ${item.id.raw}: no palette — missing image id");
    return null;
  }
  final picture = "$imageId-${_imageTag(item)}";
  final blurHash = _blurHash(item);
  final clock = Stopwatch()..start();
  var source = "already known";
  final answer = await _watchArtworkEntry(
    picture,
    '',
    id: item.id.raw,
    blurHash: blurHash,
    colorsOnly: true,
    wantFinal: true,
    follow: finampTheme == null ? item : null,
    finampTheme: finampTheme,
  );
  var colors = answer['colors'] as Map<String, Object>?;
  // Not known yet: Finamp's theme of the followed cover (as Playback waits for its theme), else ours.
  if (colors?['final'] != true && finampTheme == null) {
    source = _isAppResumed() ? "Finamp's theme" : "the CPU theme (Finamp in the background)";
    colors = await _followCover(picture, blurHash, item).timeout(_followStallRetry, onTimeout: () => null);
    // An account change ends the wait with nothing: no new analysis of the old account's cover.
    _stillSameAccount();
    if (colors?['final'] != true) {
      source = "the CPU theme (Finamp's gave none in ${clock.elapsed.inSeconds} s)";
      colors = await _followCover(picture, blurHash, item, cpu: true);
    }
  }
  if (colors?['final'] != true) {
    _logger.warning("Watch download ${item.id.raw} (cover $imageId): the picture gave no colours; Finamp's default");
    source = "Finamp's default (the picture gave none)";
    colors = _menuColors(getDefaultTheme(ui.Brightness.dark));
  }
  _logger.info("Watch download (cover $imageId): colours from $source in ${clock.elapsedMilliseconds} ms");
  return {
    for (final MapEntry(:key, :value) in colors!.entries)
      if (value is int) key: value,
  };
}

Future<Map<String, Object?>> _watchDownload(Map<String, dynamic> arguments) async {
  // Read before any wait: a page asked again (`WatchDownloadSync`) finds its tracks even if the first ask ends meanwhile.
  final token = arguments['offer'] as String?;
  final cached = token != null ? _watchTracks[token] : null;
  final item = await _itemById(arguments['id'] as String);
  final type = BaseItemDtoType.fromItem(item);
  if (!_watchDownloadTypes.contains(type)) {
    throw PlatformException(code: "unknown", message: GlobalSnackbar.requireL10n.unknownItem);
  }
  final settings = FinampSettingsHelper.finampSettings;
  if (settings.isOffline) {
    throw PlatformException(code: "offline", message: GlobalSnackbar.requireL10n.notAvailableInOfflineMode);
  }
  final user = GetIt.instance<FinampUserHelper>().currentUser;
  if (user != null && !_watchSafeAddresses(user.publicAddress, user.localAddress)) {
    throw PlatformException(code: "address", message: GlobalSnackbar.requireL10n.watchDownloadAddress);
  }
  final api = GetIt.instance<JellyfinApiHelper>();
  final offset = arguments['offset'] as int;
  // A displaced page must never silently restart with another download's quality.
  final DownloadProfile? profile;
  if (offset > 0) {
    if (cached == null || cached.id != item.id) {
      throw PlatformException(code: 'changed', message: GlobalSnackbar.requireL10n.downloadChanged);
    }
    profile = cached.profile;
  } else {
    // No transcoding question on this watch: the original, or Finamp's download profile when the watch asks for it.
    // The watch's choice (`kbps`: 320, 256, 128 or 64) in Finamp's download codec, or AAC (`_watchCodec`); without
    // one, Finamp's own profile when the watch asks to transcode (in AAC instead of Opus, which the watch can't
    // play), else the original files.
    final kbps = arguments['kbps'];
    if (kbps is int && kbps <= 0) {
      throw PlatformException(code: "error", message: GlobalSnackbar.requireL10n.watchActionFailed);
    }
    final finampProfile = settings.downloadTranscodingProfile;
    profile = kbps is int
        ? DownloadProfile(transcodeCodec: _watchCodec(settings.downloadTranscodingCodec), bitrate: kbps * 1000)
        : arguments['transcode'] == true
        ? (finampProfile.codec.iosCompatible
              ? finampProfile
              : DownloadProfile(transcodeCodec: FinampTranscodingCodec.aac, bitrate: finampProfile.stereoBitrate))
        : null;
  }
  final pageToken = token ?? const Uuid().v4();
  final List<BaseItemDto> tracks;
  if (type == BaseItemDtoType.track) {
    tracks = [(item.mediaSources?.isNotEmpty ?? false) ? item : await api.getItemById(item.id)];
  } else if (offset > 0 && cached != null) {
    tracks = cached.tracks;
  } else if (type == BaseItemDtoType.artist) {
    // Finamp: `lib/services/downloads_service_backend.dart`, `DownloadsSyncService._getFinampCollectionChildren`
    // Every album where the artist is an album artist in the current library, plus tracks where they only perform.
    final libraryId = GetIt.instance<FinampUserHelper>().currentUser?.currentView?.id;
    final fields = "${api.defaultFields},MediaSources,SortName,People";
    const sortBy = "Album,ParentIndexNumber,IndexNumber,SortName";
    // The two queries at once (as `_parentList`); a failure is reported as the first of them (`_firstFailure`).
    final (albumTracks, performingTracks) = await (
      api.getItems(
        parentItem: item,
        libraryFilter: libraryId,
        includeItemTypes: BaseItemDtoType.track.jellyfinName,
        sortBy: sortBy,
        fields: fields,
      ),
      api.getItems(
        parentItem: item,
        libraryFilter: libraryId,
        includeItemTypes: BaseItemDtoType.track.jellyfinName,
        filters: item.name != null ? "Artist=${item.name}" : null,
        artistType: ArtistType.artist,
        sortBy: sortBy,
        fields: fields,
      ),
    ).wait;
    tracks = _mergeArtistTracks(albumTracks ?? [], performingTracks ?? []);
  } else {
    // Finamp: `lib/services/downloads_service_backend.dart`, `DownloadsSyncService._getCollectionChildren`
    // A genre isn't a parent of its tracks: they are the current library's tracks with that genre, as Finamp
    // downloads a genre (`lib/services/downloads_service_backend.dart`,
    // `DownloadsSyncService._getFinampCollectionChildren`).
    final genre = type == BaseItemDtoType.genre;
    tracks =
        await api.getItems(
          parentItem: genre ? GetIt.instance<FinampUserHelper>().currentUser?.currentView : item,
          genreFilter: genre ? item.id : null,
          recursive: genre ? true : null,
          includeItemTypes: BaseItemDtoType.track.jellyfinName,
          // A genre's tracks album by album, each album in its own order.
          sortBy: genre ? "Album,ParentIndexNumber,IndexNumber,SortName" : "ParentIndexNumber,IndexNumber,SortName",
          fields: "${api.defaultFields},MediaSources,SortName,People",
        ) ??
        [];
  }
  if (offset < 0 || offset > tracks.length) {
    throw PlatformException(code: "unknown", message: GlobalSnackbar.requireL10n.unknownItem);
  }
  _stillSameAccount();
  // An empty playlist has nothing to download; on the watch it would stay on "Downloading".
  if (tracks.isEmpty) throw PlatformException(code: "empty", message: GlobalSnackbar.requireL10n.nothingToDownload);
  final page = {
    ...await _watchDownloadPage(
      item,
      tracks: tracks,
      offset: offset,
      offer: pageToken,
      profile: profile,
      requireWifiForDownloads: settings.requireWifiForDownloads,
      featureChipsConfiguration: settings.featureChipsConfiguration,
      imageUrl: (imageItem, {maxWidth, maxHeight}) =>
          api.getImageUrl(item: imageItem, maxWidth: maxWidth, maxHeight: maxHeight),
      trackDownloadUrl: (track, {transcodingProfile}) =>
          api.getTrackDownloadUrl(item: track, transcodingProfile: transcodingProfile),
    ),
  };
  _stillSameAccount();
  // Kept after the last page too: a reply that is lost or late is asked again (`WatchDownloadSync`) and must find the
  // same tracks. Re-inserted, so the newest stays; the oldest goes past the limit.
  _watchTracks.remove(pageToken);
  _watchTracks[pageToken] = (id: item.id, tracks: tracks, profile: profile);
  while (_watchTracks.length > _watchTracksLimit) {
    _watchTracks.remove(_watchTracks.keys.first);
  }
  return page;
}

List<BaseItemDto> _mergeArtistTracks(List<BaseItemDto> albumTracks, List<BaseItemDto> performingTracks) {
  final seen = <BaseItemId>{};
  return [
    for (final track in [...albumTracks, ...performingTracks])
      if (seen.add(track.id)) track,
  ];
}

Future<Map<String, Object?>> _watchDownloadPage(
  BaseItemDto item, {
  required List<BaseItemDto> tracks,
  int offset = 0,
  String offer = '',
  DownloadProfile? profile,
  bool requireWifiForDownloads = true,
  required FinampFeatureChipsConfiguration featureChipsConfiguration,
  required Uri? Function(BaseItemDto item, {int? maxWidth, int? maxHeight}) imageUrl,
  required Uri Function(BaseItemDto item, {DownloadProfile? transcodingProfile}) trackDownloadUrl,
  Future<ColorScheme?> Function(BaseItemDto cover)? coverTheme,
  // The page's size after each track: the running count (`counted`) unless a test measures it again in full.
  int Function(Map<String, Object?> page, int counted)? pageBytes,
}) async {
  final rows = <Map<String, Object>>[];
  final covers = <String, String>{};
  final pictures = <String, BaseItemDto>{};
  final colors = <String, Map<String, int>>{};

  void includePictures(BaseItemDto entry) {
    final image = entry.imageId;
    if (image != null) pictures.putIfAbsent(image, () => entry);
    for (final id in [
      ?image,
      for (final artist in [...?entry.albumArtists, ...?entry.artistItems]) artist.id.raw,
    ]) {
      if (covers.containsKey(id)) continue;
      // getImageUrl resolves Primary from the item's ID, including for artists known only by ID.
      final imageItem = BaseItemDto(id: BaseItemId(id), imageTags: {'Primary': ''});
      final url = imageUrl(imageItem, maxWidth: _watchCoverSide, maxHeight: _watchCoverSide);
      if (url != null) covers[id] = url.toString();
    }
  }

  includePictures(item);
  final page = <String, Object?>{
    // Finamp: `lib/services/downloads_service.dart`, `DownloadsService`. Sync also needs the current network policy.
    'requireWifiForDownloads': requireWifiForDownloads,
    'offer': offer,
    'collection': _watchDownloadItem(item),
    'tracks': rows,
    'covers': covers,
    'colors': colors,
    'total': tracks.length,
    'next': null,
  };
  // The largest ARGB values reserve room for every cover's full palette. A null next offset covers up to 3 digits.
  const largest = {
    'coverPrimary': 0xffffffff,
    'coverSecondary': 0xffffffff,
    'color': 0xffffffff,
    'onPrimary': 0xffffffff,
    'background': 0xffffffff,
    'surface': 0xffffffff,
    'onSurface': 0xffffffff,
  };
  // Encoded once. JSON only joins its parts, so each track then adds the exact size of what it adds: its row, its new
  // covers and palettes, and a comma before each that isn't first in its list or map. The cut falls at the same track
  // as encoding the whole page again after each would put it, at a fraction of the work.
  var bytes = _replyBytes(page);
  final largestBytes = _replyBytes(largest);
  int entryBytes(String key, int valueBytes, int entriesBefore) =>
      (entriesBefore > 0 ? 1 : 0) + _replyBytes(key) + 1 + valueBytes;
  for (final track in tracks.skip(offset)) {
    final oldCovers = covers.length;
    final oldPictures = pictures.length;
    includePictures(track);
    var entriesBefore = oldCovers;
    for (final MapEntry(:key, :value) in covers.entries.skip(oldCovers)) {
      bytes += entryBytes(key, _replyBytes(value), entriesBefore++);
    }
    for (final id in pictures.keys.skip(colors.length)) {
      bytes += entryBytes(id, largestBytes, colors.length);
      colors[id] = largest;
    }
    final row = {
      'item': _watchDownloadItem(track),
      'url': trackDownloadUrl(track, transcodingProfile: profile).toString(),
      'extension': _watchExtension(track, profile),
      ..._watchDownloadFeatures(track, profile, featureChipsConfiguration),
    };
    bytes += (rows.isEmpty ? 0 : 1) + _replyBytes(row);
    rows.add(row);
    final size = pageBytes?.call(page, bytes) ?? bytes;
    // One track alone too large for a reply (its metadata) can't be sent at all: refused with the reason, rather than a
    // reply WatchConnectivity would never deliver.
    if (size > _replyBudget && rows.length == 1) {
      throw PlatformException(code: "error", message: GlobalSnackbar.requireL10n.watchItemDetailsTooLarge);
    }
    if (size > _replyBudget && rows.length > 1) {
      rows.removeLast();
      for (final id in covers.keys.skip(oldCovers).toList()) {
        covers.remove(id);
      }
      for (final id in pictures.keys.skip(oldPictures).toList()) {
        pictures.remove(id);
      }
      break;
    }
  }
  colors.clear();
  // Two covers' themes at a time: each loads a full-size picture.
  final pending = pictures.entries.iterator;
  Future<void> worker() async {
    while (pending.moveNext()) {
      final entry = pending.current;
      final palette = await _watchCoverColors(entry.value, finampTheme: coverTheme);
      if (palette != null) colors[entry.key] = palette;
    }
  }

  await Future.wait([for (var i = 0; i < min(2, pictures.length); i++) worker()]);
  final next = offset + rows.length;
  page['next'] = next < tracks.length ? next : null;
  return page;
}

// Its parts the tests reach.
// Finamp builds every file's address from the server's (`JellyfinApiHelper.getTrackDownloadUrl`, `getImageUrl`), user
// name, password and query included. A page carries those addresses to the watch, which keeps them with its downloads,
// so a server address with any of them can't download to the watch (the iPhone's fetch refuses them anyway,
// `WatchFileAccess` in WatchBridge.swift).
bool _watchSafeAddresses(String publicAddress, String localAddress) => [publicAddress, localAddress].every((address) {
  if (address.isEmpty) return true;
  final uri = Uri.tryParse(address);
  return uri != null && uri.userInfo.isEmpty && !uri.hasQuery && !uri.hasFragment;
});

abstract final class WatchDownloadsToWatchTesting {
  @visibleForTesting
  static bool watchSafeAddresses(String publicAddress, String localAddress) =>
      _watchSafeAddresses(publicAddress, localAddress);

  @visibleForTesting
  static Map<String, Object> watchDownloadItem(BaseItemDto item) => _watchDownloadItem(item);

  @visibleForTesting
  static Set<BaseItemDtoType> get watchDownloadTypes => _watchDownloadTypes;

  @visibleForTesting
  static Map<String, Object> watchDownloadFeatures(
    BaseItemDto item,
    DownloadProfile? profile,
    FinampFeatureChipsConfiguration configuration,
  ) => _watchDownloadFeatures(item, profile, configuration);

  @visibleForTesting
  static List<BaseItemDto> watchMergeArtistTracks(List<BaseItemDto> albumTracks, List<BaseItemDto> performingTracks) =>
      _mergeArtistTracks(albumTracks, performingTracks);

  @visibleForTesting
  static Future<Map<String, Object?>> watchDownloadPage(
    BaseItemDto item, {
    required List<BaseItemDto> tracks,
    int offset = 0,
    String offer = '',
    DownloadProfile? profile,
    bool requireWifiForDownloads = true,
    required FinampFeatureChipsConfiguration featureChipsConfiguration,
    required Uri? Function(BaseItemDto item, {int? maxWidth, int? maxHeight}) imageUrl,
    required Uri Function(BaseItemDto item, {DownloadProfile? transcodingProfile}) trackDownloadUrl,
    Future<ColorScheme?> Function(BaseItemDto cover)? coverTheme,
    int Function(Map<String, Object?> page, int counted)? pageBytes,
  }) => _watchDownloadPage(
    item,
    tracks: tracks,
    offset: offset,
    offer: offer,
    profile: profile,
    requireWifiForDownloads: requireWifiForDownloads,
    featureChipsConfiguration: featureChipsConfiguration,
    imageUrl: imageUrl,
    trackDownloadUrl: trackDownloadUrl,
    coverTheme: coverTheme,
    pageBytes: pageBytes,
  );

  // The full encode the running count must equal: the whole page, as WatchConnectivity is sent it.
  @visibleForTesting
  static int replyBytes(Object value) => _replyBytes(value);
}
