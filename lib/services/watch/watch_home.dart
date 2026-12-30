part of '../watch_helper.dart';

// The Home page: Finamp's quick actions, Recently Played and Newly Added.
final _homeFeature = _WatchFeature(
  requests: {
    'home': (_) => _home(),
    'quickAction': (arguments) async {
      await _runQuickAction(arguments['index'] as int?, arguments['action'] as String);
      return true;
    },
  },
);

const _homeSectionSize = 8;
const _recentlyPlayedLimit = 6;

Future<Map<String, Object>> _home() async {
  final sections = await Future.wait([
    _recentlyPlayed(),
    _query(
      ContentType.albums,
      limit: _homeSectionSize,
      sortBy: "DateCreated",
      sortOrder: "Descending",
    ).then((page) => _rows(page.items)),
  ]);
  return _sharedReplyBudget({'recent': sections[0], 'newAlbums': sections[1]}, {'actions': _quickActions()});
}

const _watchQuickActions = {
  FinampQuickActions.shuffleTracks,
  FinampQuickActions.playRandomItem,
  FinampQuickActions.playRandomFavoriteItem,
  FinampQuickActions.playPreviousQueue,
  FinampQuickActions.surpriseMe,
  FinampQuickActions.playSpecificItem,
};

List<Map<String, Object>> _quickActions() {
  final actions = FinampSettingsHelper.finampSettings.homeScreenConfiguration.actions;
  return [
    for (final (index, action) in actions.indexed)
      if (_watchQuickActions.contains(action.action))
        {'index': index, 'title': action.getTitle(GlobalSnackbar.requireL10n), 'action': action.action.name},
  ];
}

// No `asked` index from the watch face, which knows an action by its name only.
Future<void> _runQuickAction(int? asked, String name) async {
  final actions = FinampSettingsHelper.finampSettings.homeScreenConfiguration.actions;
  final index = asked ?? actions.indexWhere((action) => action.action.name == name);
  final context = GlobalSnackbar.rawMaterialAppNavigatorKey.currentContext;
  // Also a stale index, when the actions were reordered: the name no longer matches.
  if (index < 0 ||
      index >= actions.length ||
      !_watchQuickActions.contains(actions[index].action) ||
      actions[index].action.name != name) {
    throw PlatformException(code: "changed", message: GlobalSnackbar.requireL10n.watchQuickActionsChanged);
  }
  if (context == null) {
    throw PlatformException(code: "unavailable", message: GlobalSnackbar.requireL10n.watchOpenFinampForAction);
  }
  await QuickActionsService.handleAction(actions[index], context);
}

// Use queue history so items appear before Jellyfin marks them played.
Future<List<Map<String, Object>>> _recentlyPlayed() async {
  final queueService = GetIt.instance<QueueService>();
  final sources = [
    queueService.getQueue().source,
    ...queueService.getRecentQueueHistory().map((queue) => queue.source),
  ];

  final seen = <String>{};
  final rows = <Map<String, Object>>[];
  for (final source in sources) {
    if (rows.length >= _recentlyPlayedLimit) break;
    final kind = switch (source.type) {
      QueueItemSourceType.album => 'albums',
      QueueItemSourceType.playlist => 'playlists',
      QueueItemSourceType.artist => 'artists',
      _ => null,
    };
    if (kind == null || !seen.add(source.id)) continue;
    final BaseItemDto item;
    try {
      item = source.item ?? await _itemById(source.id);
    } catch (_) {
      continue; // e.g. deleted from the server since
    }
    // Skip items with no downloaded tracks when offline. An artist by all its tracks, as its page plays them, not by
    // one of its album lists (which the Artists tab's switch picks).
    if (FinampSettingsHelper.finampSettings.isOffline &&
        (await (kind == 'artists'
                    ? _readOnce(getChildTracksProvider(item: Artist<Track>.fromItem(item)))
                    : _children(item))
                .catchError((Object _) => <BaseItemDto>[]))
            .isEmpty) {
      continue;
    }
    rows.add({
      ..._rows([item]).single,
      'kind': kind,
    });
  }
  return rows;
}
