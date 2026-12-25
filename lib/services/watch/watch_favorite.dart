part of '../watch_helper.dart';

// The heart on Playback: the playing track's, following Finamp's own state (Finamp sets a heart before the server
// answers and puts it back if the server refuses; now playing carries that to the watch). And every heart the watch
// shows: each favourite Finamp changes, on the phone or from the watch, is pushed (`favorites`), so cards, Home's
// tiles and page headers update immediately when an item is liked on the phone.
final _favoriteFeature = _WatchFeature(
  requests: {'favorite': (arguments) => _setFavorite(arguments['id'] as String, arguments['favorite'] as bool)},
  follow: (_) {
    _keepFavoritesOf(_account());
    _pushFavorites();
    return [
      () {
        _favoriteSubscription?.close();
        _favoriteSubscription = null;
        _favoriteSubscriptionItem = null;
      },
    ];
  },
  stateChanged: _favoriteChanged,
  forgetAccount: () {
    _changedFavorites.clear();
    if (_pushing) _pushFavorites();
  },
  nowPlaying: (current) {
    final item = current?.baseItem;
    if (item == null) return const <String, Object>{};
    _watchFavorite(item);
    return {'favorite': GetIt.instance<ProviderContainer>().read(isFavoriteProvider(item))};
  },
);

Future<bool> _setFavorite(String id, bool favorite) async {
  final item = await _itemById(id);
  // Inform watch if offline; Finamp refuses favourite changes offline.
  if (FinampSettingsHelper.finampSettings.isOffline) {
    throw PlatformException(code: "offline", message: GlobalSnackbar.requireL10n.notAvailableInOfflineMode);
  }
  _stillSameAccount();
  return GetIt.instance<ProviderContainer>().read(isFavoriteProvider(item).notifier).updateFavorite(favorite);
}

ProviderSubscription<bool>? _favoriteSubscription;

BaseItemId? _favoriteSubscriptionItem;

// Keep current track's favourite provider alive and push changes.
void _watchFavorite(BaseItemDto item) {
  if (_favoriteSubscriptionItem == item.id) return;
  _favoriteSubscription?.close();
  _favoriteSubscriptionItem = item.id;
  _favoriteSubscription = GetIt.instance<ProviderContainer>().listen(
    isFavoriteProvider(item),
    (_, _) => _scheduleNowPlayingPush(),
  );
}

// The favourites Finamp changed lately, by item id, the newest last: what the rows sent before may say otherwise. Of
// the account they were changed in: another account's start without them, pushed or not (`_favoriteChanged`, `follow`).
final Map<String, bool> _changedFavorites = {};
String? _changedFavoritesAccount;

void _keepFavoritesOf(String account) {
  if (_changedFavoritesAccount == account) return;
  _changedFavorites.clear();
  _changedFavoritesAccount = account;
}

// Enough for every item a watch session shows; the oldest change goes first.
const _favoritesKept = 200;

void _favoriteChanged(ProviderBase<Object?> provider, Object? previous, Object? value) {
  if (provider is! IsFavoriteProvider || value is! bool || value == previous) return;
  final id = provider.item?.id.raw;
  if (id == null) return;
  _keepFavoritesOf(_account());
  _changedFavorites.remove(id);
  _changedFavorites[id] = value;
  while (_changedFavorites.length > _favoritesKept) {
    _changedFavorites.remove(_changedFavorites.keys.first);
  }
  if (_pushing) _pushFavorites();
}

void _pushFavorites() => _pushIfChanged('favorites', Map<String, Object>.of(_changedFavorites));
