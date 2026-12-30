part of '../watch_helper.dart';

// How a watch feature plugs into Finamp: the core stays unchanged and each feature attaches in one place, so removing
// or adding one is just its own file plus one line in `_watchFeatures`. The core
// (playing, the queue, the library, menus, covers) never names a feature: it asks every listed feature for its part. One
// exception: `control` calls Finamp's own `toggleRadio` beside its other buttons' calls.
//
// A feature is one part file (`watch/watch_<feature>.dart`) holding one `_WatchFeature`.

typedef _WatchRequest = Future<Object?> Function(Map<String, dynamic> arguments);

class _WatchFeature {
  const _WatchFeature({
    this.requests = const {},
    this.follow,
    this.nowPlaying,
    this.play,
    this.forgetAccount,
    this.stateChanged,
  });

  // The requests it answers, by name (`watch_protocol.md`).
  final Map<String, _WatchRequest> requests;

  // While the watch is in reach (`_startPushing`): starts following what it pushes, sends it once, and returns how
  // to stop each part.
  final List<void Function()> Function(ProviderContainer container)? follow;

  // Its fields in now playing. `current` is null when nothing plays.
  final Map<String, Object> Function(FinampQueueItem? current)? nowPlaying;

  // Takes a `play` request the core doesn't know (its own kind of list), or one it plays its own way. Answers whether
  // it took it.
  final Future<bool> Function(Map<String, dynamic> arguments)? play;

  // Forgets what it keeps for the account, when the account changes (`_clearAccountCaches`).
  final void Function()? forgetAccount;

  // A state in Finamp's container was updated (`WatchHandler.stateObserver`): for state Finamp keeps per item, with no
  // one place to follow every item's (a favourite). Called on every update, so it returns at once for other providers,
  // before comparing the old and new value of its own (a deep compare for some of Finamp's states).
  final void Function(ProviderBase<Object?> provider, Object? previous, Object? value)? stateChanged;
}

// Every feature the watch app has. Taking one out: delete its part file and its line here (and its `part` line).
final List<_WatchFeature> _watchFeatures = [
  _searchFeature,
  _favoriteFeature,
  _homeFeature,
  _genresFeature,
  _chipsFeature,
  _outputFeature,
  _fadeFeature,
  _radioFeature,
  _watchDownloadsFeature,
  _queueInfoFeature,
  _accentFeature,
  _queueEditFeature,
  _addToQueueFeature,
];

// The core's requests and every feature's, by name. A name answered twice is a mistake caught here.
final Map<String, _WatchRequest> _watchRequests = () {
  final requests = <String, _WatchRequest>{..._coreRequests};
  for (final feature in _watchFeatures) {
    for (final MapEntry(:key, :value) in feature.requests.entries) {
      assert(!requests.containsKey(key), "Two watch features answer $key");
      requests[key] = value;
    }
  }
  return requests;
}();

List<void Function()> _followFeatures(ProviderContainer container) => [
  for (final feature in _watchFeatures) ...?feature.follow?.call(container),
];

Map<String, Object> _featuresNowPlaying(FinampQueueItem? current) => {
  for (final feature in _watchFeatures) ...?feature.nowPlaying?.call(current),
};

Future<bool> _featuresPlay(Map<String, dynamic> arguments) async {
  for (final feature in _watchFeatures) {
    if (await feature.play?.call(arguments) ?? false) return true;
  }
  return false;
}

void _featuresForgetAccount() {
  for (final feature in _watchFeatures) {
    feature.forgetAccount?.call();
  }
}

void _featuresStateChanged(ProviderBase<Object?> provider, Object? previous, Object? value) {
  for (final feature in _watchFeatures) {
    feature.stateChanged?.call(provider, previous, value);
  }
}
