part of '../watch_helper.dart';

// Editing the queue from the watch's queue page, as Finamp's queue page does: moving a track by
// its drag handle, within Next Up or within the queue after it, and removing one with a swipe. The watch names the
// queue entry; the phone finds it by ID, since the queue may have moved since the watch listed it.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_NextUpTracksListState.build` (Next Up),
// `_QueueTracksListState.build` (the queue),
// `lib/components/AlbumScreen/track_list_tile.dart`, `QueueListTile.build` (a queue row's swipe)
final _queueEditFeature = _WatchFeature(requests: {'moveInQueue': _moveInQueue, 'removeFromQueue': _removeFromQueue});

// Where an entry is among the tracks still to play: in Next Up or in the queue after it, at which place.
({bool nextUp, int place})? _queuedEntry(FinampQueueInfo queue, String id) {
  final inNextUp = queue.nextUp.indexWhere((track) => track.id == id);
  if (inNextUp >= 0) return (nextUp: true, place: inNextUp);
  final inQueue = queue.queue.indexWhere((track) => track.id == id);
  return inQueue >= 0 ? (nextUp: false, place: inQueue) : null;
}

Never _goneFromQueue() =>
    throw PlatformException(code: "gone", message: GlobalSnackbar.requireL10n.trackNoLongerInQueue);

// `to`: the entry's place among its own section's tracks once moved.
Future<Object?> _moveInQueue(Map<String, dynamic> arguments) async {
  final queueService = GetIt.instance<QueueService>();
  final queue = queueService.getQueue();
  final entry = _queuedEntry(queue, arguments['id'] as String) ?? _goneFromQueue();
  // Offsets from the playing track, as Finamp's queue page counts them: Next Up's first is 1, the queue's first
  // follows Next Up.
  final (length, first) = entry.nextUp ? (queue.nextUp.length, 1) : (queue.queue.length, queue.nextUp.length + 1);
  final target = (arguments['to'] as int).clamp(0, length - 1);
  if (target != entry.place) await queueService.reorderByOffset(first + entry.place, first + target);
  return true;
}

// As a swipe on a row of Finamp's queue.
Future<Object?> _removeFromQueue(Map<String, dynamic> arguments) async {
  final queueService = GetIt.instance<QueueService>();
  final queue = queueService.getQueue();
  final entry = _queuedEntry(queue, arguments['id'] as String) ?? _goneFromQueue();
  await queueService.removeQueueItem((entry.nextUp ? queue.nextUp : queue.queue)[entry.place]);
  return true;
}
