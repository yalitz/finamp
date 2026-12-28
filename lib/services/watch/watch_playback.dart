part of '../watch_helper.dart';

Timer? _nowPlayingPushTimer;
Map<String, Object>? _lastPushed;
WatchDarkTheme? _coverColorSubscription;
BaseItemId? _coverColorSubscriptionItem;

// Every now playing built carries this Finamp launch and a number counting up, so the watch can put them in order
// whichever way they come (live update, the press answer, the stored context) and drop an older one; the number
// also tells two equal-looking states apart (playing, paused, playing again).
final _stateSession = '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}';
int _stateRev = 0;

// The watch's newest play-button press received here (when that watch app was launched, and its number in that
// launch), and the newest one settled (applied, refused or dropped), which now playing echoes so the watch knows
// which of its presses an update already shows. `_pressSettling` ends when the newest received one has settled.
double _watchPressLaunch = 0;
int _watchPressSeq = 0;
Map<String, Object>? _watchPressSettled;
Future<void> _pressSettling = Future.value();

// Where Finamp is heading: playing, unless paused or fading out (as its own button shows).
bool _heading() =>
    GetIt.instance<MusicPlayerBackgroundTask>().playbackState.value.playing &&
    GetIt.instance<MusicPlayerBackgroundTask>().fadeState.value.fadeDirection != FadeDirection.fadeOut;

// A press of the watch's play button, as the state it chose. Applied with Finamp's own toggle only when Finamp isn't
// already heading there, so a press sent twice changes nothing and a fade turns where it is. A press older than one
// already taken (an earlier number, or from an earlier launch of the watch app) is ignored.
//
// The phone follows the press: Finamp's fade loop can put back the direction a press during a fade turned (its next
// 50 ms step re-sends the state it read before the press), so while this is still the newest press and a fade runs
// the wrong way, the press is given again after each check, up to `_pressChecks` times. Without a fade running
// nothing is given again (the player's own playing flag can lag, and a second toggle would undo the first).
const _pressChecks = 5;
const _pressCheckAfter = Duration(milliseconds: 120);

//
// A press made for another track than the one playing (`entry`, its queue entry) is dropped, also between checks.
// The same press again (the watch re-sends it until answered) waits for the first one to settle, and is answered
// the same.
Future<void> _setPlaying(bool playing, double launch, int seq, String? entry) {
  if (launch == _watchPressLaunch && seq == _watchPressSeq) return _pressSettling;
  if (launch < _watchPressLaunch || (launch == _watchPressLaunch && seq < _watchPressSeq)) return Future.value();
  _watchPressLaunch = launch;
  _watchPressSeq = seq;
  return _pressSettling = _applyPress(playing, launch, seq, entry);
}

Future<void> _applyPress(bool playing, double launch, int seq, String? entry) async {
  final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
  bool newest() => launch == _watchPressLaunch && seq == _watchPressSeq;
  bool forThisTrack() => entry == null || GetIt.instance<QueueService>().getCurrentTrack()?.id == entry;
  if (forThisTrack()) {
    // As Finamp's own play buttons: play() completes only when playback stops again.
    if (_heading() != playing) unawaited(audioHandler.togglePlayback());
    for (var check = 0; check < _pressChecks; check++) {
      await Future<void>.delayed(_pressCheckAfter);
      if (!newest() || !forThisTrack()) break;
      final fading = audioHandler.fadeState.value.fadeDirection;
      if (fading == FadeDirection.none || (fading == FadeDirection.fadeIn) == playing) break;
      unawaited(audioHandler.togglePlayback());
    }
  }
  if (newest()) _watchPressSettled = {'launch': launch, 'seq': seq};
  _scheduleNowPlayingPush();
}

// Coalesce player events into one push 150 ms after the first. The watch's own timings, which this must stay well
// under, are all in `ios/FinampWatch Watch App/ConnectionPolicy.swift`.
void _scheduleNowPlayingPush() {
  if (_nowPlayingPushTimer?.isActive ?? false) return;
  _nowPlayingPushTimer = Timer(const Duration(milliseconds: 150), _pushNowPlaying);
}

// Watch advances position locally; skip periodic progress pushes.
void _pushNowPlaying() {
  if (_account().isEmpty) return;
  final state = _nowPlaying();
  final last = _lastPushed;
  if (last != null) {
    // Same keys too: a key gone (the fade ending) is a change.
    final unchanged =
        state.length == last.length &&
        state.keys.every(
          // Compare artist list contents as lists are rebuilt each time.
          (key) =>
              key == 'position' ||
              key == 'updatedAt' ||
              key == 'rev' ||
              state[key] == last[key] ||
              const DeepCollectionEquality().equals(state[key], last[key]),
        );
    // At the player's speed, as the watch advances it.
    final expected =
        (last['position'] as double) +
        ((last['advancing'] as bool)
            ? ((state['updatedAt'] as double) - (last['updatedAt'] as double)) * (last['speed'] as double? ?? 1)
            : 0);
    if (unchanged && ((state['position'] as double) - expected).abs() < 2) return;
  }
  _lastPushed = state;
  unawaited(
    _watchChannel.invokeMethod('nowPlaying', state).catchError((Object error) {
      _logger.fine("Couldn't push now playing to the watch: $error");
    }),
  );
}

// Position and updatedAt are seconds; the watch extrapolates only while advancing.
Map<String, Object> _nowPlaying() {
  final current = GetIt.instance<QueueService>().getCurrentTrack() ?? _leavingTrack;
  final handler = GetIt.instance<MusicPlayerBackgroundTask>();
  final playbackState = handler.playbackState.value;
  final now = DateTime.now();
  final item = current?.baseItem;
  if (current == null || item == null) {
    return {
      'hasTrack': false,
      ..._featuresNowPlaying(null),
      'playing': false,
      'advancing': false,
      'position': 0.0,
      'updatedAt': now.millisecondsSinceEpoch / 1000,
      'phoneSession': _stateSession,
      'rev': ++_stateRev,
    };
  }

  _rememberSent(item);
  return _fitRow({
    'hasTrack': true,
    'id': item.id.raw,
    // The queue entry itself, unlike `id` different for each time a track is queued: a seek names it.
    'queueEntryId': current.id,
    'title': current.item.title,
    'artist': current.item.artist ?? item.artists?.join(", ") ?? "",
    'artworkKey': _artworkKey(item),
    'blurHash': _blurHash(item) ?? "",
    'artists': _artists(item.artistItems),
    'duration': (current.item.duration ?? item.runTimeTicksDuration() ?? Duration.zero).inMilliseconds / 1000,
    'position': playbackState.position.inMilliseconds / 1000,
    'updatedAt': now.millisecondsSinceEpoch / 1000,
    'phoneSession': _stateSession,
    'rev': ++_stateRev,
    // The player's speed (Finamp's playback speed setting), so the watch advances the position at the same rate.
    'speed': playbackState.speed,
    'playing': playbackState.playing,
    // Keep the watch clock still while loading or buffering.
    'advancing': playbackState.playing && playbackState.processingState == AudioProcessingState.ready,
    'loop': GetIt.instance<QueueService>().loopMode.name,
    'shuffled': GetIt.instance<QueueService>().playbackOrder == FinampPlaybackOrder.shuffled,
    // How many tracks the queue page's two sections hold: Finamp's Next Up, and the queue after it. The page lists
    // the first of each and says how many more there are.
    'queueNextUp': GetIt.instance<QueueService>().getQueue().nextUp.length,
    'queueRest': GetIt.instance<QueueService>().getQueue().queue.length,
    'upNext': _upNextCovers(),
    'queueEntryIds': [for (final track in _queueWindow()) track.id],
    'queueRevision': _queueRevision,
    'coverMenu': ?_coverMenuColors(item),
    'watchPress': ?_watchPressSettled,
    ..._featuresNowPlaying(current),
  });
}

// Find the item by ID: the queue may have moved since the watch listed it.
Future<void> _skipTo(String id) async {
  final queueService = GetIt.instance<QueueService>();
  // It became the playing track meanwhile: already there.
  if (queueService.getCurrentTrack()?.id == id) return;
  final queue = queueService.getQueue();
  final ahead = [...queue.nextUp, ...queue.queue].indexWhere((track) => track.id == id);
  if (ahead >= 0) return queueService.skipByOffset(ahead + 1);
  // One of the previous tracks: back to it, as a tap on it in Finamp's queue.
  final behind = queue.previousTracks.indexWhere((track) => track.id == id);
  if (behind < 0) throw PlatformException(code: "gone", message: GlobalSnackbar.requireL10n.trackNoLongerInQueue);
  await queueService.skipByOffset(behind - queue.previousTracks.length);
}

List<Map<String, Object>> _upNextCovers() {
  final queueService = GetIt.instance<QueueService>();
  final queue = queueService.getQueue();
  return CombinedIterableView([
    queue.nextUp,
    queue.queue,
    if (queueService.loopMode == FinampLoopMode.all) queue.previousTracks,
  ]).map((track) => track.baseItem).nonNulls.take(_upNextCoverCount).map((item) {
    return {'id': item.id.raw, ..._watchRowCover(item)};
  }).toList();
}

// What the watch's queue sheet lists: Next Up, then the queue, as Finamp's queue orders them.
List<FinampQueueItem> _queueWindow() => GetIt.instance<QueueService>().peekQueue(next: _queueLimit);

// Each row names its song (`id`, for its heart) and its queue entry (`entryId`, for a skip: the same song can be
// queued twice).
// `offset`: the queue page's Show More asks for the next 30 after the ones it lists.
List<Map<String, Object>> _upcoming(int offset) => _withinReplyBudget(
  GetIt.instance<QueueService>()
      .peekQueue(next: max(0, offset) + _queueLimit)
      .skip(max(0, offset))
      .map(_queueRow)
      .toList(),
);

Map<String, Object> _queueRow(FinampQueueItem track) {
  _rememberSent(track.baseItem);
  return _fitRow({
    'id': track.baseItem.id.raw,
    'entryId': track.id,
    'name': track.item.title,
    'subtitle': track.item.artist ?? "",
    ..._watchRowCover(track.baseItem),
    'duration': (track.item.duration ?? Duration.zero).inMilliseconds / 1000,
    // Finamp's SD-card mark, as its own queue shows it (`lib/components/AlbumScreen/track_list_tile.dart`,
    // `TrackListItemTile.build`).
    if (_onDevice(track.baseItem)) 'onDevice': true,
    if (_rowFavorite(track.baseItem)) 'favorite': true,
  });
}

// Only the playing track needs ongoing updates as the phone finishes analysing its cover.
void _followPlayingCover(BaseItemDto item) {
  if (_coverColorSubscriptionItem != item.id) {
    _coverColorSubscription?.close();
    _coverColorSubscriptionItem = item.id;
    _coverColorSubscription = WatchDarkTheme(ThemeInfo(item, useLargeImage: true), (_) => _scheduleNowPlayingPush());
  }
}

// Only full-quality player themes are stored (`lib/services/theme_provider.dart`, `FinampThemeFromImage.build`).
// A live scheme can still be the preview. Never let that mask a file analysis.
Map<String, Object>? _coverMenuColors(BaseItemDto item) {
  _followPlayingCover(item);
  final hash = _blurHash(item);
  final picture = _artworkKey(item);
  if (picture.isEmpty && hash == null) return null;
  final theme = _pair(picture, hash).theme;
  final scheme = _coverColorSubscription!.scheme;
  if (scheme != getGrayTheme(ui.Brightness.dark)) {
    theme.accept({..._menuColors(scheme), if (_coverColorSubscription!.fullQuality) 'final': true});
  }
  final colors = _menuStateColors(item);
  return colors.isEmpty ? null : colors;
}

// Finamp's own contrast target (`theme_provider.dart`): 5.5:1 (`_watchHighContrast` is off).
int _onBlack(Color color) => color.atContrast(5.5, const Color(0xFF000000), true).toARGB32();

// A menu's first frame precedes its request. Send the colours the phone already knows with the row
// that opens it, including queue rows. Never look up a playlist's first track just for decoration.
Map<String, Object> _watchRowCover(BaseItemDto item, {Map<String, Object>? playing}) {
  final colors = _menuStateColors(item, playing: playing);
  return {
    'artworkKey': _artworkKey(item),
    'blurHash': _blurHash(item) ?? "",
    if (colors.isNotEmpty) 'coverMenu': colors,
  };
}

// A player's full-quality theme can arrive after the row. Check again without fetching a picture or
// waiting for a worker. Two different items can share a cover, even when the server gives them different IDs.
Map<String, Object> _menuStateColors(BaseItemDto item, {Map<String, Object>? playing}) {
  final source = _knownCoverSource(item);
  final hash = _blurHash(source);
  final picture = _artworkKey(source);
  if (picture.isEmpty && (hash == null || hash.isEmpty)) return const {};
  final theme = _pair(picture, hash).theme;
  final menu = playing?['coverMenu'];
  if (menu is Map<String, Object> &&
      ((picture.isNotEmpty && playing?['artworkKey'] == picture) ||
          (hash != null && hash.isNotEmpty && playing?['blurHash'] == hash))) {
    theme.accept(menu);
  }
  final stored = _storedScheme(hash, theme);
  if (stored != null) theme.accept({..._menuColors(stored), 'final': true});
  if (theme.colors == null && hash != null && hash.isNotEmpty && theme.pending.isEmpty) {
    // Start on the first row. Later rows and page-priority asks join the same worker.
    // Only the quick stand-in: Finamp's full theme runs for covers the watch shows and menus it opens.
    unawaited(_watchArtworkEntry(picture, '', id: item.id.raw, blurHash: hash, colorsOnly: true));
  }
  return theme.colors ?? const {};
}

BaseItemDto _knownCoverSource(BaseItemDto item) =>
    item.imageId == null && BaseItemDtoType.fromItem(item) == BaseItemDtoType.playlist
    ? _playlistFirstTracks[item.id] ?? item
    : item;

// A track's row with its own artists, album and first genre (Finamp's track header and chips).
Map<String, Object> _trackRow(BaseItemDto item, Map<String, Object> row) => {
  ...row,
  'artists': _artists(item.artistItems),
  'album': item.album ?? "",
  'albumId': item.albumId?.raw ?? "",
  'genreItems': _watchGenreItems(item),
};

// The colours an item's menu is themed with (its cover's; Finamp's grey without one), ARGB: the primary, readable on
// black, and its on-primary; the sheet's own colour (`ThemedBottomSheet`'s Material), and a cover-less item's box in
// it (the theme's `cardColor`, its surface) with its album icon.
Map<String, Object> _menuColors(ColorScheme scheme) => {
  'coverPrimary': scheme.primary.toARGB32(),
  'coverSecondary': scheme.secondary.toARGB32(),
  'color': _onBlack(scheme.primary),
  'onPrimary': scheme.onPrimary.toARGB32(),
  // Sent but not read by the watch yet; kept for tinting menu backgrounds like Finamp.
  'background': ElevationOverlay.applySurfaceTint(scheme.surface, scheme.surfaceTint, 1).toARGB32(),
  'surface': scheme.surface.toARGB32(),
  'onSurface': scheme.onSurface.toARGB32(),
};

Future<void> _control(String action) async {
  final audioHandler = GetIt.instance<MusicPlayerBackgroundTask>();
  switch (action) {
    // The iPhone's bridge pauses for a phone call taken on another device and plays again after it. play()
    // completes only when playback stops again, so awaiting it would leave the bridge without an answer.
    case 'pause':
      await audioHandler.pause();
    case 'play':
      unawaited(audioHandler.play());
    case 'next':
      await audioHandler.skipToNext();
    case 'previous':
      await audioHandler.skipToPrevious();
    // Looping waits while radio is on.
    case 'toggleLoop':
      if (!FinampSettingsHelper.finampSettings.radioEnabled) GetIt.instance<QueueService>().toggleLoopMode();
    case 'togglePlaybackOrder':
      await GetIt.instance<QueueService>().togglePlaybackOrder();
    case 'toggleRadio':
      toggleRadio();
    default:
      throw PlatformException(code: "unsupported", message: GlobalSnackbar.requireL10n.watchUpdateFinamp);
  }
}

// Start at startId within the collection, favourites or search results.
Future<void> _play(Map<String, dynamic> arguments) async {
  if (await _featuresPlay(arguments)) return;
  switch (arguments['type']) {
    case 'item':
      final item = await _itemById(arguments['id'] as String);
      final slice = await _menuSlice(
        item,
        shuffle: arguments['shuffle'] == true,
        albumShuffle: arguments['albumShuffle'] == true,
      );
      await _startQueue(() => GetIt.instance<QueueService>().startSlicePlayback(slice));
      return;
    case 'favorites':
      await _playTrackList(
        await _trackWindow(
          arguments,
          (offset, limit) async => (await _favorites(ContentType.tracks, offset: offset, limit: limit)).items,
        ),
        arguments,
        QueueItemSource.rawId(
          type: QueueItemSourceType.favorites,
          name: const QueueItemSourceName(type: QueueItemSourceNameType.yourLikes),
          id: "favorites",
        ),
      );
      return;
    case 'downloads':
      // The tracks downloaded on their own, as the Downloads page lists them.
      await _playTrackList(
        (await _downloads()).where((item) => BaseItemDtoType.fromItem(item) == BaseItemDtoType.track).toList(),
        arguments,
        QueueItemSource.rawId(
          type: QueueItemSourceType.downloads,
          name: QueueItemSourceName(
            type: QueueItemSourceNameType.preTranslated,
            pretranslatedName: GlobalSnackbar.requireL10n.downloads,
          ),
          id: "downloads",
        ),
      );
      return;
  }
  if (arguments['parentId'] == null) {
    await _playTracksPage(arguments);
    return;
  }
  final parentId = arguments['parentId'] as String;
  final parent = await _itemById(parentId);
  // Reuse cached list if available to save server round trip.
  final tracks = _childrenCache["${arguments['type']}:$parentId"] ?? await _children(parent);
  await _playTrackList(tracks, arguments, QueueItemSource.fromBaseItem(parent));
}

Future<void> _playTracksPage(Map<String, dynamic> arguments) async {
  final genre = await _genreFilter(arguments);
  await _playTrackList(
    await _trackWindow(
      arguments,
      (offset, limit) async => (await _libraryPage(ContentType.tracks, arguments, offset, limit, genre)).items,
    ),
    arguments,
    genre == null
        ? QueueItemSource.rawId(
            type: QueueItemSourceType.allTracks,
            name: const QueueItemSourceName(type: QueueItemSourceNameType.musicScreenTracks),
            id: "allTracks",
          )
        : QueueItemSource.fromBaseItem(genre),
  );
}

// Keep a tapped entry within Finamp's queue limit before QueueService truncates the list.
// Finamp: `lib/services/queue_service.dart`, `QueueService.startPlayback`
// A seed makes the shuffled choice independent of playback state.
({List<BaseItemDto> tracks, int? startingIndex}) _watchPlaybackSelection(
  List<BaseItemDto> tracks, {
  required int limit,
  String? startId,
  String? playlistEntryId,
  int? shuffleSeed,
}) {
  // A playlist entry names its own place: the same track can appear more than once.
  final byEntry = playlistEntryId == null ? -1 : tracks.indexWhere((track) => track.playlistItemId == playlistEntryId);
  final index = byEntry >= 0 ? byEntry : tracks.indexWhere((track) => track.id.raw == startId);
  if (index < 0 || tracks.length <= limit) return (tracks: tracks, startingIndex: index < 0 ? null : index);
  if (shuffleSeed != null) {
    final rest = [...tracks.take(index), ...tracks.skip(index + 1)]..shuffle(Random(shuffleSeed));
    return (tracks: [tracks[index], ...rest.take(limit - 1)], startingIndex: 0);
  }
  // Finamp: `lib/services/music_providers.dart`, `getPlayableSlice`
  final before = min(limit - 1, min(20, (limit / 10.0).ceil()));
  final start = min(max(0, index - before), tracks.length - limit);
  return (tracks: tracks.sublist(start, start + limit), startingIndex: index - start);
}

Future<void> _playTrackList(List<BaseItemDto> tracks, Map<String, dynamic> arguments, QueueItemSource source) async {
  if (tracks.isEmpty) throw PlatformException(code: "empty", message: GlobalSnackbar.requireL10n.nothingFoundToPlay);
  final startId = arguments['startId'] as String?;
  final shuffle = arguments['shuffle'] as bool? ?? false;
  final selection = _watchPlaybackSelection(
    tracks,
    limit: FinampSettingsHelper.finampSettings.playerQueueLimit ?? DefaultSettings.playerQueueLimit,
    startId: startId,
    playlistEntryId: arguments['playlistEntryId'] as String?,
    shuffleSeed: shuffle ? Random().nextInt(1 << 32) : null,
  );
  // Never start another track in its place.
  if (startId != null && selection.startingIndex == null) {
    throw PlatformException(code: "changed", message: GlobalSnackbar.requireL10n.watchTrackNotFound);
  }
  await _startQueue(
    () => GetIt.instance<QueueService>().startPlayback(
      items: selection.tracks,
      source: source,
      order: shuffle ? FinampPlaybackOrder.shuffled : FinampPlaybackOrder.linear,
      startingIndex: selection.startingIndex,
    ),
  );
}

// The track playing when the watch started a new queue, until that queue is in (`_startQueue`).
FinampQueueItem? _leavingTrack;
int _queuesStarting = 0;

// On iOS a new queue first fades the old track out (Finamp's `_replaceWholeQueue` pauses with its fade) and starts
// only after that, but Finamp empties its queue before the fade. Until the new queue is in, now playing describes
// the old track (`_leavingTrack`), its fade and play state live, instead of "nothing playing". The watch's answer
// goes as soon as the fade begins, so the watch opens Playback and shows the fade instead of a spinner for the
// fade's length. With no fade it waits for the queue as before.
Future<void> _startQueue(Future<void> Function() start) async {
  _stillSameAccount();
  final fadeBegun = Completer<void>();
  final subscription = GetIt.instance<MusicPlayerBackgroundTask>().fadeState.skip(1).listen((fade) {
    if (fade.fadeDirection == FadeDirection.fadeOut && !fadeBegun.isCompleted) fadeBegun.complete();
  });
  try {
    _leavingTrack = GetIt.instance<QueueService>().getCurrentTrack() ?? _leavingTrack;
    _queuesStarting++;
    final started = Future.sync(start).whenComplete(() {
      if (--_queuesStarting == 0) _leavingTrack = null;
      _scheduleNowPlayingPush();
    });
    await Future.any([started, fadeBegun.future]);
    // If the fade won, still log a later queue-start failure instead of letting Future.any drop it.
    unawaited(
      started.catchError((Object error, StackTrace stack) {
        _logger.warning("Watch playback failed after fade began", error, stack);
      }),
    );
  } finally {
    await subscription.cancel();
  }
}
