part of '../watch_helper.dart';

// Finamp's Add to Queue for one track from the watch: the track menu's button.
// Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `AddToQueuePlaybackAction.build`
final _addToQueueFeature = _WatchFeature(requests: {'addToQueue': _addToQueue});

Future<Object?> _addToQueue(Map<String, dynamic> arguments) async {
  final item = await _itemById(arguments['id'] as String);
  final slice = await _menuSlice(item, shuffle: false, albumShuffle: false);
  _stillSameAccount();
  await GetIt.instance<QueueService>().addToQueue(slice);
  return true;
}
