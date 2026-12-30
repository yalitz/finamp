import 'dart:async';
import 'dart:async' as dart_async show AsyncError;
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:audio_service/audio_service.dart' show AudioProcessingState;
import 'package:chopper/chopper.dart' show Response;
import 'package:collection/collection.dart';
import 'package:file_sizes/file_sizes.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/color_schemes.g.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/components/MusicScreen/sort_and_filter_row.dart';
import 'package:finamp/models/music_models.dart';
import 'package:finamp/models/music_slices.dart';
import 'package:finamp/services/datetime_helper.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/extensions/color_extensions.dart';
import 'package:finamp/services/music_providers.dart';
import 'package:finamp/services/theme_provider.dart';
import 'package:finamp/services/widget_bindings_observer_provider.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart' show ColorScheme, ElevationOverlay;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, Locale, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_blurhash/flutter_blurhash.dart' show optimizedBlurHashDecode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce/hive.dart' show Hive;
import 'package:http/http.dart' show ClientException;
import 'package:isar/isar.dart' show Isar;
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    show CacheManager, Config, DefaultCacheManager, HttpExceptionWithStatus, HttpFileService;
import 'package:image/image.dart' as img;
import 'package:logging/logging.dart';
import 'package:palette_generator/palette_generator.dart' show EncodedImage, PaletteGenerator;

import 'artist_content_provider.dart';
import 'current_track_metadata_provider.dart';
import 'downloads_service.dart';
import 'favorite_provider.dart';
import 'item_by_id_provider.dart';
import 'music_player_background_task.dart';
import 'music_screen_provider.dart';
import 'output_route_provider.dart';
import 'queue_service.dart';

// Each feature's own imports (`watch/watch_<feature>.dart`): a feature taken out takes its lines here with it.
// Home
import 'quick_actions_service.dart';
// Radio
import 'radio_service_helper.dart' show currentRadioAvailabilityStatusProvider, toggleRadio;
// Downloads to the watch
import 'package:path/path.dart' as path;
import 'package:uuid/uuid.dart';
// Output
import 'package:audio_session/audio_session.dart';

part 'watch/watch_texts.dart';
part 'watch/watch_theme.dart';
part 'watch/watch_artwork.dart';
part 'watch/watch_menu.dart';
part 'watch/watch_playback.dart';
part 'watch/watch_library.dart';
part 'watch/watch_features.dart';
part 'watch/watch_search.dart';
part 'watch/watch_favorite.dart';
part 'watch/watch_home.dart';
part 'watch/watch_genres.dart';
part 'watch/watch_chips.dart';
part 'watch/watch_output.dart';
part 'watch/watch_fade.dart';
part 'watch/watch_radio.dart';
part 'watch/watch_watch_downloads.dart';
part 'watch/watch_queue_info.dart';
part 'watch/watch_accent.dart';
part 'watch/watch_downloads_info.dart';
part 'watch/watch_queue_edit.dart';
part 'watch/watch_add_to_queue.dart';

final _logger = Logger('WatchHandler');
// The watch's own log lines and the iOS bridge's, kept in Finamp's logs (Settings → Logs) for bug reports.
final _watchLogger = Logger('FinampWatch');

// Decode fallback only; the iOS relay requires an explicit size.
const _defaultWatchArtworkSize = 160;

const _defaultPageSize = 50;

const _queueLimit = 30;

const _upNextCoverCount = 2;

// Split pages early to stay under WatchConnectivity's ~64 KB reply limit.
const _replyBudget = 40 * 1024;

// The most log lines the watch sends at once (`WatchLog.batchSize` in the watch app); the iPhone's own lines come one
// at a time.
const _watchLogBatch = 50;

// A cover's file for the bridge to scale.
// Keep the real picture's identity, including for a playlist borrowing its first track's cover.
// Several sizes share the same analysis, with no second fetch for the colours.
typedef _Cover = ({String path, String picture, String? blurHash});

enum _PlaybackMode { local, transcoding, direct }

class WatchHandler {
  static void setup() => _setup();

  // Listed with Finamp's own observer when Finamp makes its container (`main.dart`), so watch features can follow
  // state Finamp keeps per item (`_WatchFeature.stateChanged`).
  static final ProviderObserver stateObserver = _WatchStateObserver();

  @visibleForTesting
  static void watchRememberSentForTest(BaseItemDto item) => _watchRememberSentForTest(item);

  @visibleForTesting
  static void watchClearCachesForTest() => _watchClearCachesForTest();

  @visibleForTesting
  static Map<String, Object> watchFavoritesHeader(int? total, ContentType tab) => _favoritesHeader(total, tab);

  @visibleForTesting
  static int? watchPerformerIndex(List<BaseItemDto> tracks, Object? performerId) =>
      _performerIndex(tracks, performerId);

  @visibleForTesting
  static String watchSubtitle(BaseItemDto item) => _subtitle(item);

  @visibleForTesting
  static List<Map<String, Object>> watchRows(List<BaseItemDto> items) => _rows(items);

  @visibleForTesting
  static ({List<BaseItemDto> tracks, int? startingIndex}) watchPlaybackSelection(
    List<BaseItemDto> tracks, {
    required int limit,
    String? startId,
    String? playlistEntryId,
    int? shuffleSeed,
  }) => _watchPlaybackSelection(
    tracks,
    limit: limit,
    startId: startId,
    playlistEntryId: playlistEntryId,
    shuffleSeed: shuffleSeed,
  );

  @visibleForTesting
  static Map<String, Object> watchQueueRow(FinampQueueItem track) => _queueRow(track);

  @visibleForTesting
  static List<void Function()> followPlaybackSettingsForTest(ProviderContainer container) =>
      _followPlaybackSettings(container);

  // Whether a now-playing push is waiting; reading it cancels it, so it never runs without a phone behind it.
  @visibleForTesting
  static bool takeNowPlayingPushForTest() {
    final scheduled = _nowPlayingPushTimer?.isActive ?? false;
    _nowPlayingPushTimer?.cancel();
    return scheduled;
  }

  @visibleForTesting
  static void favoriteChangedForTest(ProviderBase<Object?> provider, Object? value, {Object? previous}) =>
      _favoriteChanged(provider, previous, value);

  @visibleForTesting
  static Map<String, bool> get changedFavoritesForTest => Map.of(_changedFavorites);

  @visibleForTesting
  static void logFromWatchForTest(List<Object?> lines) => _logFromWatch(lines);

  @visibleForTesting
  static Map<String, Object> watchRowCover(BaseItemDto item, {Map<String, Object>? playing}) =>
      _watchRowCover(item, playing: playing);

  @visibleForTesting
  static Map<String, Object> menuStateColors(BaseItemDto item, {Map<String, Object>? playing}) =>
      _menuStateColors(item, playing: playing);

  @visibleForTesting
  static Map<String, Object> watchListPage(
    List<Map<String, Object>> rows, {
    required int offset,
    required int limit,
    int? total,
    ({int count, List<int> positions})? serverPage,
    int replyBudget = _replyBudget,
    Map<String, Object>? header,
    Map<String, Object>? stats,
  }) => _watchListPage(
    rows,
    offset: offset,
    limit: limit,
    total: total,
    serverPage: serverPage,
    replyBudget: replyBudget,
    header: header,
    stats: stats,
  );

  @visibleForTesting
  static ({List<BaseItemDto> items, ({int count, List<int> positions})? serverPage}) watchLetterMatches(
    List<BaseItemDto> page,
    String letter,
    String? search,
  ) => _watchLetterMatches(page, letter, search);

  @visibleForTesting
  static List<Map<String, String>> watchGenreItems(BaseItemDto item) => _watchGenreItems(item);

  @visibleForTesting
  static Map<String, Object> sharedReplyBudget(
    Map<String, List<Map<String, Object>>> lists,
    Map<String, Object> rest,
  ) => _sharedReplyBudget(lists, rest);

  @visibleForTesting
  static Map<String, Object> watchArtistPage(
    Map<String, Object> info,
    List<Map<String, Object>> albums,
    List<Map<String, Object>> others,
    int othersTotal,
  ) => _watchArtistPage(info, albums, others, othersTotal);

  @visibleForTesting
  static Future<List<Map<String, Object>>> watchArtworks(
    Map<String, dynamic> arguments, {
    Future<String?> Function(String id, int size, String imageId, String imageTag, String? blurHash)? coverPath,
    Future<ColorScheme?> Function(BaseItemDto cover)? finampTheme,
  }) => _watchArtworks(arguments, coverPath: coverPath, finampTheme: finampTheme);

  @visibleForTesting
  static Future<Map<String, Object>> watchArtworkEntry(
    String picture,
    String path, {
    String? id,
    String? blurHash,
    required bool colorsOnly,
    bool wantFinal = false,
    BaseItemDto? follow,
    String? pushKey,
    Future<ColorScheme?> Function(BaseItemDto cover)? finampTheme,
  }) => _watchArtworkEntry(
    picture,
    path,
    id: id,
    blurHash: blurHash,
    colorsOnly: colorsOnly,
    wantFinal: wantFinal,
    follow: follow,
    pushKey: pushKey,
    finampTheme: finampTheme,
  );
}

const _watchChannel = MethodChannel('com.unicornsonlsd.finamp-ios/watch');

bool _isNetworkError(Object error) =>
    error is SocketException ||
    error is ClientException ||
    error is TimeoutException ||
    (error is Response && (error.error is SocketException || error.error is ClientException));

// The account a request was accepted for (above). A change waits on the server first (the item, a slice), and the
// phone may change account meanwhile: right before it acts, it checks it would still act for the same one.
const _watchAccountZoneKey = #watchAccount;
void _stillSameAccount() {
  // Signed out while the change waited on the server: said as such, not as another account.
  if (_account().isEmpty) throw _loggedOut;
  if (!_forCurrentAccount()) {
    throw PlatformException(code: "account", message: GlobalSnackbar.requireL10n.watchDifferentAccount);
  }
}

// Whether the request this runs for was accepted for the account Finamp is signed in to now (always outside one).
bool _forCurrentAccount() {
  final accepted = Zone.current[_watchAccountZoneKey] as String?;
  return accepted == null || accepted == _account();
}

// Several requests at once (a record's `.wait`) report their failures as one `ParallelWaitError`: the first of them
// as it was thrown, so a server that can't be reached still says so and a refusal keeps its code.
(Object, StackTrace) _firstFailure(Object error, StackTrace stack) {
  if (error is! ParallelWaitError) return (error, stack);
  final Object? first = switch (error.errors) {
    (Object? a, Object? b) => a ?? b,
    (Object? a, Object? b, Object? c) => a ?? b ?? c,
    _ => null,
  };
  // dart:async's (Riverpod's class of the same name shadows it in this library).
  return first is dart_async.AsyncError ? (first.error, first.stackTrace) : (error, stack);
}

// Refuse malformed IDs before sending a Jellyfin request.
final _jellyfinId = RegExp(r'^[0-9a-fA-F]{32}$');

// The full list retained while the watch pages through it, by "<type>:<parentId>".
// Keep both sections of the current artist together so paging one cannot evict the other.
Map<String, List<BaseItemDto>> _childrenCache = {};

// Cache recently sent items ONLY for non-cover item-ID requests (_itemById: menus, playback, downloads).
// Covers and palettes never read from here so partial item copies (e.g. queue sources) cannot hide pictures.
final Map<BaseItemId, BaseItemDto> _sentItems = {};
const _sentItemsLimit = 500;

void _rememberSent(BaseItemDto item) {
  // A reply for the account before a switch, still on its way, must not fill the new account's cache.
  if (!_forCurrentAccount()) return;
  _sentItems.remove(item.id);
  _sentItems[item.id] = item;
  if (_sentItems.length > _sentItemsLimit) _sentItems.remove(_sentItems.keys.first);
}

void _watchRememberSentForTest(BaseItemDto item) => _rememberSent(item);

void _watchClearCachesForTest() {
  _sentItems.clear();
  _playlistFirstTracks.clear();
  _childrenCache.clear();
  _clearCoverColors();
  _pairs.clear();
}

// Each line keeps the time it happened (the watch can send its lines much later). What the watch sends is held to
// what it can legitimately send: at most one batch (`WatchLog.batchSize` in the watch app), each line on one line of
// the log (its messages have no line breaks), and a time that is missing or out of range becomes the time it arrived
// instead of stopping the rest of the batch.
void _logFromWatch(List<Object?> lines) {
  String oneLine(Object? text) => "$text".replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ');
  for (final line in lines.whereType<Map<Object?, Object?>>().take(_watchLogBatch)) {
    final level = switch (line['l']) {
      'warning' => Level.WARNING,
      'info' => Level.INFO,
      _ => Level.FINE,
    };
    // A line Finamp's log level drops (FINE without Verbose Logging) isn't formatted at all.
    if (!_watchLogger.isLoggable(level)) continue;
    final seconds = line['t'];
    DateTime time;
    try {
      time = DateTime.fromMillisecondsSinceEpoch(((seconds as num) * 1000).round());
    } catch (_) {
      time = DateTime.now();
    }
    _watchLogger.log(level, "${oneLine(line['s'] ?? 'Watch')} ${time.toIso8601String()} ${oneLine(line['m'])}");
  }
}

void _setup() {
  if (!Platform.isIOS) return;
  _setupWatchTexts();
  // The caches start out as this account's, so the first request after a launch doesn't take it for an account change
  // (which would empty the kept watch covers and push empty hearts). A switch later is caught by the next request, or
  // by the account listener while pushing.
  _cachesAccount = _account();

  _watchChannel.setMethodCallHandler((call) async {
    // The watch sends its arguments as a map or not at all. Anything else is answered like every request Finamp
    // can't carry out, where the failed cast used to send Dart's own error text to the watch.
    final sent = call.arguments;
    if (sent != null && sent is! Map) {
      throw PlatformException(code: "error", message: GlobalSnackbar.requireL10n.watchActionFailed);
    }
    final arguments = Map<String, dynamic>.from(sent as Map? ?? {});
    // The bridge's own call, not a request (`WatchBridge`): its lines are logged once each, as they were written.
    if (call.method == 'watchLog') {
      _logFromWatch(arguments['lines'] as List<Object?>? ?? const []);
      return null;
    }
    // The bridge's own call before it fetches a file for the watch (`WatchFileRelay`): the server's addresses and the
    // request headers, which never go to the watch. Null when signed out or signed in to another account.
    if (call.method == 'watchFileAccess') return _watchFileAccess(arguments['account']);
    // Not what was searched for (a search, or playing one of its results), so Finamp's log can be shared. Built only
    // when Finamp keeps it (Verbose Logging).
    if (_logger.isLoggable(Level.FINE)) {
      _logger.fine(
        "Watch request: ${call.method} ${call.method == 'search' ? '' : ({...arguments}
                ..remove('query')
                ..remove('search')
                ..remove('account'))}",
      );
    }
    if (call.method != 'watchState') _startPushing();
    try {
      if (call.method != 'watchState') _refuseWhenLoggedOut();
      // Asked for the account the watch knew: after a switch on the phone it would act for another (a heart, a play).
      final askedFor = arguments['account'];
      if (askedFor is String && askedFor.isNotEmpty && askedFor != _account()) {
        throw PlatformException(code: "account", message: GlobalSnackbar.requireL10n.watchDifferentAccount);
      }
      final request = _watchRequests[call.method];
      // Not MissingPluginException: iOS reports that as "Finamp is still starting"
      if (request == null) {
        throw PlatformException(code: "unsupported", message: GlobalSnackbar.requireL10n.watchUpdateFinamp);
      }
      // The watch's own library choices hold for everything this request lists (`_WatchLibrary`).
      return await runZoned(
        () => request(arguments),
        zoneValues: {_watchLibraryZoneKey: _WatchLibrary.from(arguments['library']), _watchAccountZoneKey: _account()},
      );
    } catch (thrown, thrownStack) {
      final (error, stack) = _firstFailure(thrown, thrownStack);
      // Send plain error message without exposing user/server details.
      if (_isNetworkError(error)) {
        throw PlatformException(code: "server", message: GlobalSnackbar.requireL10n.watchServerUnreachable);
      }
      if (error is PlatformException) throw error;
      _logger.warning("Watch request ${call.method} failed", error, stack);
      throw PlatformException(code: "error", message: GlobalSnackbar.requireL10n.watchActionFailed);
    }
  });

  // Avoid player subscriptions if watch app is not installed.
  unawaited(
    _watchChannel
        .invokeMethod<bool>('watchState')
        .then((available) {
          if (available ?? false) _startPushing();
        })
        .catchError((Object error) => _logger.fine("Couldn't ask for the watch state: $error")),
  );

  _logger.info("Watch handler set up");
}

// The core's requests: playing, the queue, the library and its pages, an item's menu, covers. Each feature adds its
// own (`watch/watch_features.dart`).
final Map<String, _WatchRequest> _coreRequests = {
  'list': _list,
  'nowPlaying': (_) async => _nowPlaying(),
  'queue': (arguments) async => _upcoming(arguments['offset'] as int? ?? 0),
  'setVolume': (arguments) async {
    // `clamp` turns a NaN into 1.0 (full volume): a volume that isn't a number is refused like any request Finamp can't
    // carry out.
    final volume = (arguments['volume'] as num).toDouble();
    if (!volume.isFinite) throw PlatformException(code: "error", message: GlobalSnackbar.requireL10n.watchActionFailed);
    GetIt.instance<MusicPlayerBackgroundTask>().setVolume(volume.clamp(0.0, 1.0));
    return true;
  },
  'seek': (arguments) async {
    // Dropped when the track changed while the seek was on its way: it was meant for the one before.
    // The watch always names it; a seek that doesn't is dropped too.
    final entry = arguments['queueEntryId'];
    final track = GetIt.instance<QueueService>().getCurrentTrack();
    if (entry is! String || track?.id != entry) return false;
    // Within the track, whatever position was asked for.
    final asked = ((arguments['position'] as num).toDouble() * 1000).round();
    final length = track?.item.duration?.inMilliseconds ?? asked;
    await GetIt.instance<MusicPlayerBackgroundTask>().seek(Duration(milliseconds: max(0, min(asked, length))));
    return true;
  },
  'watchState': (arguments) async {
    arguments['available'] == true ? _startPushing() : _stopPushing();
    return true;
  },
  'artistPage': (arguments) => _artistPage(arguments['id'] as String),
  'item': (arguments) async {
    final item = await _itemById(arguments['id'] as String);
    final row = _rows([item]).single;
    // A track's own artists and album too (Finamp's track header, its album chip).
    return BaseItemDtoType.fromItem(item) == BaseItemDtoType.track ? _trackRow(item, row) : row;
  },
  'control': (arguments) async {
    if (arguments['action'] == 'skipTo') {
      await _skipTo(arguments['id'] as String);
    } else {
      await _control(arguments['action'] as String);
    }
    return true;
  },
  'play': (arguments) async {
    await _play(arguments);
    return true;
  },
  'setPlaying': (arguments) async {
    final playing = arguments['playing'] as bool;
    final seq = arguments['seq'] as int;
    final entry = arguments['queueEntryId'] as String?;
    // A launch that isn't a number would order every later press before it, so the phone would ignore them all.
    final launch = (arguments['launch'] as num).toDouble();
    if (!launch.isFinite) throw PlatformException(code: "error", message: GlobalSnackbar.requireL10n.watchActionFailed);
    await _setPlaying(playing, launch, seq, entry);
    // The answer carries now playing as the press left it, so the watch needn't wait for the live updates,
    // which go one at a time.
    return {'seq': seq, 'state': _nowPlaying()};
  },
  'artworks': _artworks,
};

bool _pushing = false;

final List<void Function()> _stopListening = [];

// Counts Finamp's queue changes while the watch is followed (`queueRevision` in now playing).
int _queueRevision = 0;

void _startPushing() {
  if (_pushing) return;
  _pushing = true;
  final container = GetIt.instance<ProviderContainer>();
  _stopListening.addAll([
    GetIt.instance<QueueService>().getCurrentTrackStream().listen((_) => _scheduleNowPlayingPush()).cancel,
    // Queue edits (reorder, remove, add) change `queueRevision` (and `queueEntryIds` when within the first entries), so
    // the watch's queue sheet reloads, Show More's later entries too.
    GetIt.instance<QueueService>().getQueueStream().listen((_) {
      _queueRevision++;
      _scheduleNowPlayingPush();
    }).cancel,
    GetIt.instance<MusicPlayerBackgroundTask>().playbackState.listen((_) => _scheduleNowPlayingPush()).cancel,
    // Metadata arrives after the track; this also keeps the provider alive.
    container.listen(currentTrackMetadataProvider, (_, _) => _scheduleNowPlayingPush()).close,
    GetIt.instance<QueueService>().getLoopModeStream().listen((_) => _scheduleNowPlayingPush()).cancel,
    GetIt.instance<QueueService>().getPlaybackOrderStream().listen((_) => _scheduleNowPlayingPush()).cancel,
    ..._followPlaybackSettings(container),
    container.listen(finampSettingsProvider.showDownloadsWithUnknownLibrary, (_, _) => _pushListOptions()).close,
    // Address changes also fire user provider; only account change clears cache.
    container.listen(FinampUserHelper.finampCurrentUserProvider, (_, _) {
      final account = _account();
      if (account != _lastPushedValues['account']) {
        _clearAccountCaches();
      }
      _pushIfChanged('account', account);
    }).close,
    container.listen(finampSettingsProvider.isOffline, (_, offline) {
      _childrenCache.clear(); // may list tracks that can't play in the new mode
      _pushIfChanged('offline', offline);
    }).close,
    container.listen(finampSettingsProvider.currentVolume, (_, volume) => _pushIfChanged('volume', volume)).close,
    // Finamp volume has no effect during AirPlay; disable the watch slider too.
    container
        .listen(
          airPlayActiveProvider,
          (_, airPlay) => _pushIfChanged('airPlay', airPlay.valueOrNull ?? false),
          fireImmediately: true,
        )
        .close,
    ..._followFeatures(container),
  ]);
  _pushIfChanged('account', _account());
  _pushIfChanged('volume', FinampSettingsHelper.finampSettings.currentVolume);
  _pushIfChanged('offline', FinampSettingsHelper.finampSettings.isOffline);
  _pushListOptions();
}

// Finamp's settings Playback shows (the volume, the gain chip): a change pushes now playing.
// Finamp: `lib/services/music_player_background_task.dart`, `MusicPlayerBackgroundTask`. The mode changes the gain chip
// too.
List<void Function()> _followPlaybackSettings(ProviderContainer container) => [
  container.listen(finampSettingsProvider.currentVolume, (_, _) => _scheduleNowPlayingPush()).close,
  container.listen(finampSettingsProvider.volumeNormalizationActive, (_, _) => _scheduleNowPlayingPush()).close,
  container.listen(finampSettingsProvider.volumeNormalizationMode, (_, _) => _scheduleNowPlayingPush()).close,
];

void _stopPushing() {
  if (!_pushing) return;
  _pushing = false;
  for (final stop in _stopListening) {
    stop();
  }
  _stopListening.clear();
  _nowPlayingPushTimer?.cancel();
  _coverColorSubscription?.close();
  _coverColorSubscription = null;
  _coverColorSubscriptionItem = null;
  _lastPushed = null;
  _lastPushedValues.clear();
}

// Hands every change in Finamp's container to the watch features (`_featuresStateChanged`).
class _WatchStateObserver extends ProviderObserver {
  @override
  void didUpdateProvider(
    ProviderBase<Object?> provider,
    Object? previousValue,
    Object? newValue,
    ProviderContainer container,
  ) {
    // Watch work runs only on iOS, where a watch can be paired, so other platforms skip every update.
    if (!Platform.isIOS) return;
    // Each feature compares the two values only for its own providers.
    _featuresStateChanged(provider, previousValue, newValue);
  }
}

final Map<String, Object> _lastPushedValues = {};

void _pushIfChanged(String key, Object value) {
  if (const DeepCollectionEquality().equals(_lastPushedValues[key], value)) return;
  _lastPushedValues[key] = value;
  unawaited(
    _watchChannel.invokeMethod(key, value).catchError((Object error) {
      // Forget it so the next push tries again
      if (identical(_lastPushedValues[key], value)) _lastPushedValues.remove(key);
      _logger.warning("Couldn't push the $key to the watch: $error");
    }),
  );
}

// Signed out on the phone, the watch shows its login screen. Nothing the last account left behind (downloads, the
// paused queue, items remembered for the watch) may be read or changed from the watch, and no setting changed.
// Every request after an account change also starts from empty caches: the account listener clears them only
// while the watch is in reach (`_startPushing`), and a cover still being fetched for the old account would
// otherwise answer the new one.
void _refuseWhenLoggedOut() {
  final account = _account();
  if (account.isEmpty) {
    throw _loggedOut;
  }
  if (account != _cachesAccount) _clearAccountCaches();
}

// Signed out on the phone: the same words as the watch's login screen (`ContentView`) and the bridge's own refusal.
PlatformException get _loggedOut =>
    PlatformException(code: "loggedOut", message: GlobalSnackbar.requireL10n.watchLogIn);

// The account whose items the caches below hold.
String _cachesAccount = "";

void _clearAccountCaches() {
  _sentItems.clear();
  _playlistFirstTracks.clear();
  _childrenCache.clear();
  _clearCoverColors();
  _pairs.clear();
  _watchCoverCache.emptyCache().ignore();
  _featuresForgetAccount();
  _cachesAccount = _account();
}

// The addresses the bridge may fetch a watch's file from, and the headers it adds itself. The local address counts only
// when Finamp is set to use it: a page built on one of the two still downloads after Finamp switches to the other.
// Finamp: `lib/services/finamp_user_helper.dart`, `FinampUserHelper.buildHeaders`
Map<String, Object>? _watchFileAccess(Object? account) {
  final user = GetIt.instance<FinampUserHelper>().currentUser;
  if (user == null || account is! String || account.isEmpty || account != _account()) return null;
  return {
    'bases': [user.publicAddress, if (user.preferLocalNetwork && user.localAddress.isNotEmpty) user.localAddress],
    'headers': GetIt.instance<FinampUserHelper>().authorizationHeaders,
  };
}

// Server IDs survive local/public address changes. None before Finamp's user helper exists (it does from Finamp's
// start; the Dart tests run without it).
String _account() {
  if (!GetIt.instance.isRegistered<FinampUserHelper>()) return "";
  final user = GetIt.instance<FinampUserHelper>().currentUser;
  return user == null ? "" : "${user.id}@${user.serverId}";
}
