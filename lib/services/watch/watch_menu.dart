part of '../watch_helper.dart';

// Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `getPlaybackActionPages`
bool _canShuffleAlbums(BaseItemDtoType type) => type == BaseItemDtoType.artist || type == BaseItemDtoType.genre;

Future<PlayableSlice> _menuSlice(BaseItemDto item, {required bool shuffle, required bool albumShuffle}) async {
  final type = BaseItemDtoType.fromItem(item);
  if (type == BaseItemDtoType.track &&
      FinampSettingsHelper.finampSettings.isOffline &&
      GetIt.instance<DownloadsService>().getTrackDownload(item: item)?.file == null) {
    throw PlatformException(code: "offline", message: GlobalSnackbar.requireL10n.notAvailableInOfflineMode);
  }
  final playable = switch (type) {
    // Finamp: `lib/menus/track_menu.dart`, `_TrackMenuState.playableItem`
    BaseItemDtoType.track => Track.fromItem(item),
    BaseItemDtoType.album => Album.fromItem(item),
    // Finamp: `lib/menus/artist_menu.dart`, `showModalArtistMenu`
    BaseItemDtoType.artist => Artist<Track>.fromItem(item),
    // Finamp: `lib/menus/genre_menu.dart`, `showModalGenreMenu`
    BaseItemDtoType.genre => Genre<Track>.fromItem(item),
    // Finamp: `lib/menus/playlist_menu.dart`, `showModalPlaylistMenu`
    BaseItemDtoType.playlist => Playlist.fromItem(item),
    _ => throw PlatformException(code: "unknown", message: GlobalSnackbar.requireL10n.unknownItem),
  };
  if ((shuffle && type == BaseItemDtoType.track) || (albumShuffle && !_canShuffleAlbums(type))) {
    throw PlatformException(code: "unsupported", message: GlobalSnackbar.requireL10n.notImplementedYet);
  }
  // Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `PlayPlaybackAction.build`
  final slice = albumShuffle
      ? await _readOnce(getAlbumShuffledPlayerSliceProvider(item: playable))
      : await _readOnce(getPlayableSliceProvider(item: playable, startingOffset: 0));
  if (slice is BasePlayableSlice && slice.items.isEmpty) {
    if (FinampSettingsHelper.finampSettings.isOffline) {
      throw PlatformException(code: "offline", message: GlobalSnackbar.requireL10n.notAvailableInOfflineMode);
    }
    throw PlatformException(code: "empty", message: GlobalSnackbar.requireL10n.nothingFoundToPlay);
  }
  // Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `ShufflePlaybackAction.build`
  return shuffle && !albumShuffle ? slice.shuffle() : slice;
}
