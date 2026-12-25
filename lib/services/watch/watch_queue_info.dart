part of '../watch_helper.dart';

// The queue page's queue info, as Finamp's queue has it: "Playing from" the queue's source (a tap opens its page), the
// playing track's place and the time left, and Previous Tracks above the playing bar.
final _queueInfoFeature = _WatchFeature(
  requests: {
    'previousTracks': (_) async => _previous(),
    'clearNextUp': (_) async {
      // As the "Clear Next Up" button on Finamp's queue page.
      await GetIt.instance<QueueService>().clearNextUp();
      return true;
    },
  },
  nowPlaying: (current) => current == null ? const <String, Object>{} : _queueSummary(),
);

// The queue page's header, as Finamp's queue: where the queue plays from, the playing track's place in it, and the
// time of the tracks after it (Finamp's `remainingDuration`, not counting the playing one).
Map<String, Object> _queueSummary() {
  final queue = GetIt.instance<QueueService>().getQueue();
  return {
    'queueSource': _sourceName(queue.source.name),
    'queueIndex': queue.currentTrackIndex,
    'queueCount': queue.trackCount,
    'queueRemaining': queue.remainingDuration.inMilliseconds / 1000,
    // The previous tracks the `previousTracks` request lists, so an open Previous Tracks reloads when they change: a
    // drag among them on Finamp's queue changes neither the playing track's place nor the queue after it.
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_PreviousTracksListState.build`
    'previousEntryIds': [for (final track in _latestPrevious(queue)) track.id],
    ..._queueSourcePage(queue.source),
  };
}

// All Tracks opens a tab without an item. Its name and ID depend on how playback started.
// Finamp: `lib/components/PlayerScreen/queue_source_helper.dart`, `navigateToSource`
Map<String, Object> _queueSourcePage(QueueItemSource source) {
  if (source.type == QueueItemSourceType.allTracks) return const {'queueSourceType': 'allTracks'};
  final type = switch (source.type) {
    QueueItemSourceType.album || QueueItemSourceType.nextUpAlbum || QueueItemSourceType.albumMix => 'albums',
    QueueItemSourceType.playlist || QueueItemSourceType.nextUpPlaylist => 'playlists',
    QueueItemSourceType.artist || QueueItemSourceType.nextUpArtist || QueueItemSourceType.artistMix => 'artists',
    QueueItemSourceType.genre || QueueItemSourceType.nextUpGenre || QueueItemSourceType.genreMix => 'genres',
    _ => null,
  };
  final item = source.item;
  if (type == null || item == null) return const {};
  return {'queueSourceId': item.id.raw, 'queueSourceType': type};
}

// Finamp's name for a queue's source, without the song it started from: "All Tracks (from "…")" and "Your Likes
// (from "…")" lose their bracket. The name is built with a marker for the song, and only the bracket holding the
// marker goes, so a name with brackets of its own (an album "Abyss (Deluxe)") stays whole, in any language.
String _sourceName(QueueItemSourceName name) {
  final l10n = GlobalSnackbar.requireL10n;
  const marker = '\u0000';
  final String withMarker;
  switch (name.type) {
    case QueueItemSourceNameType.musicScreenTracks:
      withMarker = l10n.allTracks(marker);
    case QueueItemSourceNameType.yourLikes:
      withMarker = l10n.yourLikes(marker);
    default:
      return name.getLocalized(l10n);
  }
  return withMarker.replaceAll(RegExp(r'\s*[(（][^()（）]*' + marker + r'[^()（）]*[)）]'), '').replaceAll(marker, '').trim();
}

// Finamp's "Previous Tracks" for the watch's queue sheet, in the order Finamp lists them (the first one played at the
// top, the last one played next to the playing track): the latest ones, as many as the queue lists. A reply over the
// budget loses the oldest rows, not the latest.
List<Map<String, Object>> _previous() {
  final latest = _latestPrevious(GetIt.instance<QueueService>().getQueue()).map(_queueRow).toList();
  return _withinReplyBudget(latest.reversed.toList()).reversed.toList();
}

// The latest previous tracks, as many as the queue lists.
Iterable<FinampQueueItem> _latestPrevious(FinampQueueInfo queue) {
  final previous = queue.previousTracks;
  return previous.skip(max(0, previous.length - _queueLimit));
}
