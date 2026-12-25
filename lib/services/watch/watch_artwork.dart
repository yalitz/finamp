part of '../watch_helper.dart';

// Batch results stay in request order so iOS can pair them with IDs and sizes. The answer goes once every cover is
// settled, or after `_watchCoverAnswerAfter` with the ones settled by then: the others are marked `later`, which the
// watch asks for again, joining the fetch still running here (the pair’s file lease). So a ready cover never waits for a
// slow one.
Future<List<Map<String, Object>>> _artworks(Map<String, dynamic> arguments) => _watchArtworks(arguments);

Future<List<Map<String, Object>>> _watchArtworks(
  Map<String, dynamic> arguments, {
  Future<String?> Function(String id, int size, String imageId, String imageTag, String? blurHash)? coverPath,
  Future<BaseItemDto?> Function(String playlistId)? findFirstTrack,
  Future<ColorScheme?> Function(BaseItemDto cover)? finampTheme,
}) async {
  final requests = (arguments['items'] as List)
      .take(_watchCoverBatch)
      .map((request) => Map<String, dynamic>.from(request as Map))
      .toList();
  final settled = List<Map<String, Object>?>.filled(requests.length, null);
  final all = Future.wait([
    for (final (index, request) in requests.indexed)
      _artworkEntry(request, coverPath: coverPath, findFirstTrack: findFirstTrack, finampTheme: finampTheme).then(
        (entry) {
          settled[index] = entry;
        },
        onError: (Object error, StackTrace stack) {
          final identity = request['artworkKey'] ?? request['imageId'] ?? request['blurHash'] ?? 'none';
          _logger.warning("Watch artwork for ${request['id']} ($identity): request failed", error, stack);
          settled[index] = const {};
        },
      ),
  ]);
  // The watch sends the colours lane separately. It can join pending analyses without
  // holding up a single picture, even when the decode queue takes longer than the picture batch limit.
  if (requests.every((item) => item['colorsOnly'] == true)) {
    await all;
  } else {
    await Future.any([all, Future<void>.delayed(_watchCoverAnswerAfter)]);
  }
  return [
    for (final entry in settled) entry ?? {'later': true},
  ];
}

// Extract the picture's own identity (imageId + imageTag + blurHash, or coverless playlist ID) from the request
// instead of looking up a cached item copy in `_sentItems` that another push/row path could overwrite.
({String? imageId, String imageTag, String? playlistId, String? blurHash}) _coverIdentity(
  Map<String, dynamic> request,
) {
  final rawHash = request['blurHash'] as String?;
  final blurHash = rawHash != null && rawHash.isNotEmpty ? rawHash : null;
  final explicitId = request['imageId'] as String?;
  final explicitTag = request['imageTag'] as String?;
  if (explicitId != null && explicitId.isNotEmpty) {
    return (imageId: explicitId, imageTag: explicitTag ?? '', playlistId: null, blurHash: blurHash);
  }
  final artworkKey = request['artworkKey'] as String? ?? '';
  if (artworkKey.startsWith('first-')) {
    final playlistId = artworkKey.substring('first-'.length);
    return (imageId: null, imageTag: '', playlistId: playlistId.isEmpty ? null : playlistId, blurHash: blurHash);
  }
  if (artworkKey.startsWith('artist-')) {
    final artistId = artworkKey.substring('artist-'.length);
    return (imageId: artistId.isEmpty ? null : artistId, imageTag: '', playlistId: null, blurHash: blurHash);
  }
  if (artworkKey.isEmpty) return (imageId: null, imageTag: '', playlistId: null, blurHash: blurHash);
  final dash = artworkKey.indexOf('-');
  final imageId = dash >= 0 ? artworkKey.substring(0, dash) : artworkKey;
  final imageTag = dash >= 0 ? artworkKey.substring(dash + 1) : '';
  return (imageId: imageId.isEmpty ? null : imageId, imageTag: imageTag, playlistId: null, blurHash: blurHash);
}

Future<_Cover?> _coverFromHook(
  Future<String?> Function(String id, int size, String imageId, String imageTag, String? blurHash) coverPath,
  String id,
  int size,
  String imageId,
  String imageTag,
  String? blurHash,
) async {
  final path = await coverPath(id, size, imageId, imageTag, blurHash);
  if (path == null) {
    _logger.warning("Watch artwork for $id (image $imageId/$imageTag): no picture");
    return null;
  }
  return (path: path, picture: "$imageId-$imageTag", blurHash: blurHash);
}

Future<Map<String, Object>> _artworkEntry(
  Map<String, dynamic> request, {
  Future<String?> Function(String id, int size, String imageId, String imageTag, String? blurHash)? coverPath,
  Future<BaseItemDto?> Function(String playlistId)? findFirstTrack,
  Future<ColorScheme?> Function(BaseItemDto cover)? finampTheme,
}) async {
  final id = request['id'] as String? ?? '';
  final size = (request['size'] as int? ?? _defaultWatchArtworkSize).clamp(16, 1200);
  final colorsOnly = request['colorsOnly'] == true;
  final account = _cachesAccount;
  final identity = _coverIdentity(request);
  var imageId = identity.imageId;
  var imageTag = identity.imageTag;
  var blurHash = identity.blurHash;

  BaseItemDto? firstTrack;
  if (identity.playlistId != null) {
    final playlistId = identity.playlistId!;
    final BaseItemDto? track;
    try {
      track = await (findFirstTrack?.call(playlistId) ?? _firstTrackById(playlistId)).timeout(_watchCoverLimit);
    } catch (e) {
      _logger.warning("Watch artwork for $id (image none/none): playlist $playlistId first track lookup failed", e);
      return const {};
    }
    if (account != _cachesAccount) return const {};
    if (track == null || track.imageId == null) {
      _logger.warning(
        "Watch artwork for $id (image ${track?.imageId ?? "none"}/${track == null ? "none" : _imageTag(track)}): "
        "playlist $playlistId has no first track picture (first track ${track?.id.raw ?? "none"})",
      );
      return const {};
    }
    imageId = track.imageId;
    imageTag = _imageTag(track);
    blurHash = _blurHash(track);
    firstTrack = track;
  }

  final picture = imageId != null ? "$imageId-$imageTag" : "";
  if (colorsOnly) {
    // The ask gets the best colours known at once (Finamp's own, else the BlurHash's stand-in), and the phone starts
    // following the cover: Finamp's own theme follows by push. `upgrade`: the watch holds only the stand-in (logged;
    // only the tests' stand-in theme, `finampTheme`, is waited for).
    if (picture.isEmpty && blurHash == null) {
      _logger.warning("Watch colours for $id: no picture identity");
      return const {};
    }
    final upgrade = request['upgrade'] == true;
    final requestKey = request['artworkKey'] as String?;
    // Follow the real item's cover, as Playback follows the playing track's; with its final colours known already,
    // nothing to follow (no item lookup).
    final follow = finampTheme == null && !_knowsFinalColors(picture, blurHash)
        ? firstTrack ?? await _realCoverItem(id)
        : null;
    if (account != _cachesAccount) return const {};
    final answer = await _watchArtworkEntry(
      picture,
      '',
      id: id,
      blurHash: blurHash,
      colorsOnly: true,
      wantFinal: upgrade,
      follow: follow,
      pushKey: requestKey != null && requestKey.isNotEmpty ? requestKey : null,
      finampTheme: finampTheme,
    );
    if (account != _cachesAccount) return const {};
    if (upgrade && (answer['colors'] as Map?)?['final'] != true) {
      _logger.fine("Watch colours for $id (image $picture): Finamp's own theme follows by push");
    }
    return answer;
  }

  if (imageId == null) {
    _logger.warning(
      "Watch artwork for $id (image none/${imageTag.isEmpty ? "none" : imageTag}): "
      "missing picture identity (blurHash: ${blurHash != null})",
    );
    return const {};
  }
  final cover = await _coverJoined(id, size, imageId, imageTag, blurHash, coverPath);
  if (cover == null || account != _cachesAccount) return const {};
  return _watchArtworkEntry(
    cover.picture,
    cover.path,
    id: id,
    blurHash: cover.blurHash,
    colorsOnly: false,
    finampTheme: finampTheme,
  );
}

final _pairs = <String, _ArtworkPair>{};

_ArtworkPair _pair(String picture, String? hash) {
  final key = picture.isEmpty ? 'hash-$hash' : picture;
  final pair = _pairs.remove(key) ?? _ArtworkPair();
  if (hash != null && hash.isNotEmpty && pair.blurHash != hash) {
    pair.blurHash = hash;
    final shared = _pairs.values.where((other) => other.blurHash == hash).firstOrNull;
    if (shared != null) {
      final previous = pair.theme.colors;
      pair.theme = shared.theme;
      if (previous != null) pair.theme.accept(previous);
    }
  }
  _pairs[key] = pair;
  // Don't evict a lease while the bridge or a joining request can still use it.
  while (_pairs.length > 120) {
    final idle = _pairs.entries.where((e) => e.value.files.isEmpty && e.value.theme.pending.isEmpty).firstOrNull;
    if (idle == null || idle.key == key) break;
    _pairs.remove(idle.key);
  }
  return pair;
}

void _clearCoverColors() {
  _lastPushed = null;
  for (final followed in _followedCovers.values) {
    followed.theme?.close();
  }
  _followedCovers.clear();
  for (final waiter in _followWaiters.values) {
    waiter.complete(null);
  }
  _followWaiters.clear();
  _pushedCoverColors.clear();
  if (_pushing) _pushIfChanged('coverColors', Map<String, Object>.of(_pushedCoverColors));
  for (final pair in _pairs.values) {
    pair.theme.pending.clear();
    pair.theme.colors = null;
    pair.theme.stored = null;
    pair.theme.storedKey = null;
  }
}

// A cover's colours: the only final answer is Finamp's own full-quality theme of the cover, got
// exactly as the playing track's (`_followPlayingCover`): the real item, Finamp's subscription kept open until it
// delivers, the colours pushed to the watch the moment they come (`_followCover`, `coverColors`). Until then the
// BlurHash's palette stands in (no mark), like the blurred picture. Final colours are never replaced by a stand-in.
// `follow`: the real item whose cover to follow (an ask from the watch); list rows pass none and get the stand-in.
// `pushKey`: the watch's own `artworkKey` when it differs from `picture` (e.g. `first-<id>`, `artist-<id>`).
// `finampTheme`: tests stand in for Finamp's theme; `wantFinal` then waits for it.
Future<Map<String, Object>> _watchArtworkEntry(
  String picture,
  String path, {
  String? id,
  String? blurHash,
  required bool colorsOnly,
  bool wantFinal = false,
  BaseItemDto? follow,
  String? pushKey,
  Future<ColorScheme?> Function(BaseItemDto cover)? finampTheme,
}) async {
  final theme = _pair(picture, blurHash).theme;
  final label = "Watch colours for ${id ?? picture} (image $picture, hash $blurHash)";

  if (!_knowsFinalColors(picture, blurHash)) {
    final cover = finampTheme == null ? null : _testCover(picture, blurHash);
    if (cover != null) {
      theme.pending.putIfAbsent(true, () async {
        final scheme = await finampTheme!(cover);
        if (scheme != null) theme.accept({..._menuColors(scheme), 'final': true});
        unawaited(theme.pending.remove(true));
        return theme.colors;
      });
    } else if (follow != null) {
      unawaited(_followCover(picture, blurHash, follow, pushKey: pushKey));
    }
  }
  // The stand-in: the BlurHash's palette, quick, while nothing is known.
  if (theme.colors == null && blurHash != null && blurHash.isNotEmpty) {
    theme.pending.putIfAbsent(false, () {
      late final Future<Map<String, Object>?> work;
      work = Future<Map<String, Object>?>(() async {
        try {
          final scheme = await _hashScheme(blurHash, label);
          if (theme.pending[false] != work) return null;
          if (scheme != null) theme.accept(_menuColors(scheme));
          return theme.colors;
        } finally {
          if (theme.pending[false] == work) unawaited(theme.pending.remove(false));
        }
      });
      return work;
    });
  }

  final ready = theme.colors;
  // A picture goes now with the best colours known; Finamp's own follow by push (the watch knows them by `final`).
  if (!colorsOnly) return {'path': path, 'colors': ?ready};
  if (ready?['final'] == true) return {'colors': ready!};
  final testRun = theme.pending[true];
  if (wantFinal && testRun != null) return {'colors': ?((await testRun) ?? theme.colors)};
  return {'colors': ?(ready ?? await (theme.pending[false] ?? Future<Map<String, Object>?>.value()))};
}

// Finamp's own colours of the cover are known: from this run, or kept by Finamp (`_storedScheme`, taken in here).
bool _knowsFinalColors(String picture, String? blurHash) {
  final theme = _pair(picture, blurHash).theme;
  final stored = _storedScheme(blurHash, theme);
  if (stored != null) theme.accept({..._menuColors(stored), 'final': true});
  return theme.colors?['final'] == true;
}

// Tests only: the cover as an item, from its key.
BaseItemDto? _testCover(String picture, String? blurHash) {
  final dash = picture.indexOf('-');
  if (dash <= 0) return null;
  final tag = picture.substring(dash + 1);
  return BaseItemDto(
    id: BaseItemId(picture.substring(0, dash)),
    imageTags: {'Primary': tag},
    imageBlurHashes: blurHash == null || blurHash.isEmpty ? null : ImageBlurHashes(primary: {tag: blurHash}),
  );
}

// Covers followed as the playing track's is (`_followPlayingCover`): in the foreground, Finamp's own theme request
// (`WatchDarkTheme`) at full quality; when iOS has Finamp in the background (`app != resumed`), pure-Dart CPU decode
// of the exact same full-quality cover file (`_fullCoverFile` + `_fileScheme`) so colours arrive without waiting for
// the suspended GPU. Failed or stalled runs are released so the next watch ask retries cleanly.
final _followedCovers = <String, ({WatchDarkTheme? theme, DateTime since, Set<String> pushKeys})>{};
final _followWaiters = <String, Completer<Map<String, Object>?>>{};
final _pushedCoverColors = <String, Map<String, Object>>{};
const _pushedCoverLimit = 40;
const _followStallRetry = Duration(seconds: 15);
// One at a time: iOS gives a backgrounded Finamp little memory and CPU.
final _bgDecodeSlots = _WorkerSlots(1);

// At most `max` jobs at once; a job waiting for a slot gets the next one freed, newest ask first (most likely the menu
// currently on screen).
class _WorkerSlots {
  _WorkerSlots(this.max);
  final int max;
  var _running = 0;
  final _waiting = <Completer<void>>[];

  Future<T> run<T>(Future<T> Function() job) async {
    // A slot handed over by a finishing job is already counted (`finally` doesn't free it then): only a newly taken
    // slot is counted, or the count would climb and every later job would wait forever.
    if (_running >= max) {
      final slot = Completer<void>();
      _waiting.add(slot);
      await slot.future;
    } else {
      _running++;
    }
    try {
      return await job();
    } finally {
      if (_waiting.isEmpty) {
        _running--;
      } else {
        _waiting.removeLast().complete();
      }
    }
  }
}

String _appLifecycleName() {
  try {
    return WidgetsBinding.instance.lifecycleState?.name ?? 'unknown';
  } catch (_) {
    return 'unbound';
  }
}

bool _isAppResumed() {
  try {
    return WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  } catch (_) {
    return false;
  }
}

// A downloaded cover, by the key Finamp gives it: its blurhash, else its image ID. Asked with an item that has no
// blurhash, Finamp also takes the server for misconfigured and warns on its Downloads screen ("not calculating
// blurhashes"); a watch request often carries none, so the bridge asks by the key itself.
// Finamp: `lib/services/downloads_service.dart`, `DownloadsService.getImageDownload`
DownloadItem? _imageDownload(BaseItemDto item) {
  final key = _blurHash(item) ?? item.imageId;
  return key == null ? null : GetIt.instance<DownloadsService>().getImageDownload(blurHash: key);
}

Future<File?> _fullCoverFile(BaseItemDto item, String label) async {
  final downloaded = _imageDownload(item)?.file;
  if (downloaded != null && await downloaded.exists()) return downloaded;
  final key = "${_blurHash(item) ?? item.imageId}nullnull";
  final cached = await DefaultCacheManager().getFileFromCache(key);
  if (cached != null && await cached.file.exists()) return cached.file;
  if (FinampSettingsHelper.finampSettings.isOffline) return null;
  final url = GetIt.instance<JellyfinApiHelper>().getImageUrl(item: item, quality: null, format: null);
  if (url == null) return null;
  try {
    final info = await DefaultCacheManager().downloadFile(url.toString(), key: key);
    return info.file;
  } catch (e) {
    _logger.warning("$label: full cover download failed", e);
    return null;
  }
}

void _deliverFollowedColors(
  String picture,
  String? blurHash,
  BaseItemDto item,
  Set<String> pushKeys,
  ColorScheme scheme,
) {
  final colors = {..._menuColors(scheme), 'final': true};
  final hash = blurHash != null && blurHash.isNotEmpty ? blurHash : _blurHash(item);
  _pair(picture, hash).theme.accept(colors);
  final payload = {...colors, if (hash != null && hash.isNotEmpty) 'blurHash': hash};
  for (final key in pushKeys) {
    _pushedCoverColors.remove(key);
    _pushedCoverColors[key] = payload;
  }
  while (_pushedCoverColors.length > _pushedCoverLimit) {
    _pushedCoverColors.remove(_pushedCoverColors.keys.first);
  }
  _pushIfChanged('coverColors', Map<String, Object>.of(_pushedCoverColors));
  _logger.info(
    "Watch colours for $picture: pushed coverColors "
    "(keys=${pushKeys.join(',')}, app=${_appLifecycleName()})",
  );
  _followWaiters.remove(picture)?.complete(colors);
}

Future<Map<String, Object>?> _followCover(
  String picture,
  String? blurHash,
  BaseItemDto item, {
  String? pushKey,
  // Our CPU theme even with Finamp in front: Finamp's gave none or stalled (a watch download, `_watchCoverColors`).
  bool cpu = false,
}) {
  final keys = <String>{if (picture.isNotEmpty) picture, if (pushKey != null && pushKey.isNotEmpty) pushKey};
  final existing = _followedCovers[picture];
  if (existing != null) {
    existing.pushKeys.addAll(keys);
    final elapsed = DateTime.now().difference(existing.since);
    // A background decode (no theme) that is queued or running is never started again: it ends by itself, with
    // colours or a release. Only Finamp's foreground theme can stall (the app went to the background, or 15 s passed).
    final stalledForeground = existing.theme != null && (cpu || !_isAppResumed() || elapsed >= _followStallRetry);
    if (!stalledForeground) {
      return _followWaiters.putIfAbsent(picture, Completer.new).future;
    }
    _logger.warning(
      "Watch colours for $picture: retrying stalled Finamp theme after ${elapsed.inSeconds} s "
      "(fullQuality=${existing.theme?.fullQuality}, app=${_appLifecycleName()})",
    );
    _followedCovers.remove(picture);
    if (existing.theme != null) scheduleMicrotask(existing.theme!.close);
    keys.addAll(existing.pushKeys);
  }
  final waiter = _followWaiters.putIfAbsent(picture, Completer.new);

  if (cpu || !_isAppResumed()) {
    final entry = (theme: null, since: DateTime.now(), pushKeys: keys);
    _followedCovers[picture] = entry;
    final label = "Watch colours for $picture";
    _logger.info(
      "$label: background CPU theme "
      "(id=${item.id.raw}, type=${item.type}, imageId=${item.imageId}, keys=${keys.join(',')}, "
      "app=${_appLifecycleName()})",
    );
    unawaited(
      _bgDecodeSlots.run(() async {
        try {
          if (_followedCovers[picture] != entry) return;
          final file = await _fullCoverFile(item, label);
          if (file == null || _followedCovers[picture] != entry) {
            if (_followedCovers[picture] == entry) {
              _logger.warning(
                "$label: no full cover file (id=${item.id.raw}, imageId=${item.imageId}); asked again later",
              );
              _followedCovers.remove(picture);
              _followWaiters.remove(picture)?.complete(null);
            }
            return;
          }
          final scheme = await _fileScheme(file, label);
          if (_followedCovers[picture] != entry) return;
          _followedCovers.remove(picture);
          if (scheme == null) {
            _logger.warning("$label: no colours from the full cover ${file.path}; asked again later");
            _followWaiters.remove(picture)?.complete(null);
            return;
          }
          _deliverFollowedColors(picture, blurHash, item, entry.pushKeys, scheme);
        } catch (e) {
          _logger.warning("$label: background CPU theme failed", e);
          if (_followedCovers[picture] == entry) {
            _followedCovers.remove(picture);
            _followWaiters.remove(picture)?.complete(null);
          }
        }
      }),
    );
    return waiter.future;
  }

  final gray = getGrayTheme(ui.Brightness.dark);
  final fallback = getDefaultTheme(ui.Brightness.dark);
  WatchDarkTheme? followed;
  void changed(ColorScheme scheme) {
    final theme = followed;
    if (theme == null) return;
    final current = _followedCovers[picture];
    if (current == null || current.theme != theme) return;
    // Finamp's default means `_fetchImage` or `_getColorsForImage` failed; release so the next watch ask retries.
    if (scheme == fallback) {
      _logger.warning(
        "Watch colours for $picture: Finamp's theme fell back to default "
        "(fullQuality=${theme.fullQuality}, app=${_appLifecycleName()})",
      );
      _followedCovers.remove(picture);
      scheduleMicrotask(theme.close);
      _followWaiters.remove(picture)?.complete(null);
      return;
    }
    // Grey: not analysed yet.
    if (!theme.fullQuality || scheme == gray) return;
    _followedCovers.remove(picture);
    scheduleMicrotask(theme.close);
    _deliverFollowedColors(picture, blurHash, item, current.pushKeys, scheme);
  }

  _logger.info(
    "Watch colours for $picture: following Finamp theme "
    "(id=${item.id.raw}, type=${item.type}, imageId=${item.imageId}, blurHash=${_blurHash(item) != null}, "
    "keys=${keys.join(',')}, app=${_appLifecycleName()})",
  );
  followed = WatchDarkTheme(ThemeInfo(item, useLargeImage: true), changed);
  _followedCovers[picture] = (theme: followed, since: DateTime.now(), pushKeys: keys);
  changed(followed.scheme);
  return waiter.future;
}

// The item itself as Finamp knows it (not a copy kept for another answer), for Finamp's theme of its cover.
Future<BaseItemDto?> _realCoverItem(String id) async {
  if (!_jellyfinId.hasMatch(id)) {
    _logger.warning("Watch colours for $id: invalid item id");
    return null;
  }
  try {
    final item = await _readOnce(itemByIdProvider(BaseItemId(id)));
    if (item == null || item.imageId == null) {
      _logger.warning("Watch colours for $id: item lookup had no imageId (item=${item != null}, type=${item?.type})");
      return null;
    }
    return item;
  } catch (e) {
    _logger.warning("Watch colours for $id: item lookup failed", e);
    return null;
  }
}

// Keep successes for a bridge retry. A miss must be retriable immediately.
const _coverKeptFor = Duration(seconds: 30);

// The most covers one watch request asks for.
const _watchCoverBatch = 20;

// Covers fetched from the server at the watch's size, kept by `flutter_cache_manager`, the package Finamp keeps its
// player's covers with (`lib/services/album_image_provider.dart`, `_imageCache`), in a cache of their own: in Finamp's
// (`DefaultCacheManager`,
// 200 files) they would push its own covers out. A whole batch downloads at once. Emptied when the account changes.
final _watchCoverCache = CacheManager(
  Config('finampWatchCovers', fileService: HttpFileService()..concurrentFetches = _watchCoverBatch),
);

Future<_Cover?> _coverJoined(
  String id,
  int size,
  String imageId,
  String imageTag,
  String? blurHash,
  Future<String?> Function(String, int, String, String, String?)? coverPath,
) {
  final files = _pair("$imageId-$imageTag", blurHash).files;
  final running = files[size];
  if (running != null) return running;
  final cover = coverPath == null
      ? _coverWithinLimit(id, size, imageId, imageTag, blurHash)
      : _coverFromHook(coverPath, id, size, imageId, imageTag, blurHash);
  files[size] = cover;
  unawaited(
    cover.then(
      (found) async {
        if (found != null) await Future<void>.delayed(_coverKeptFor);
        if (files[size] == cover) unawaited(files.remove(size));
      },
      onError: (Object error) {
        // The batch reports the error with the request identity.
        if (files[size] == cover) unawaited(files.remove(size));
      },
    ),
  );
  return cover;
}

Future<_Cover?> _coverWithinLimit(String id, int size, String imageId, String imageTag, String? blurHash) async {
  final search = _artwork(id, size, imageId, imageTag, blurHash);
  final tagLabel = imageTag.isEmpty ? "none" : imageTag;
  try {
    return await search.timeout(_watchCoverLimit);
  } on TimeoutException {
    // A cover that still arrives is too late for its answer; it stays in the cache for the next ask.
    search.ignore();
    _logger.warning(
      "Watch artwork for $id (image $imageId/$tagLabel): nothing after ${_watchCoverLimit.inSeconds} s "
      "(app ${WidgetsBinding.instance.lifecycleState?.name ?? "unknown"})",
    );
  } catch (e) {
    _logger.warning("Watch artwork for $id (image $imageId/$tagLabel): failed", e);
  }
  return null;
}

// Each cover gets at most `_watchCoverLimit`; a picture batch waits at most `_watchCoverAnswerAfter` for its files.
// Both well under the watch's wait for the answer (30 s, `ConnectionPolicy.Reply.normal` in
// `ios/FinampWatch Watch App/ConnectionPolicy.swift`).
const _watchCoverLimit = Duration(seconds: 10);
const _watchCoverAnswerAfter = Duration(seconds: 2);

// Cache playlist covers to avoid repeated lookups for first track.
final Map<BaseItemId, BaseItemDto?> _playlistFirstTracks = {};

Future<BaseItemDto?> _firstTrackById(String playlistId) =>
    _firstTrack(BaseItemDto(id: BaseItemId(playlistId), type: BaseItemDtoType.playlist.jellyfinName));

Future<BaseItemDto?> _firstTrack(BaseItemDto playlist) async {
  // Offline: from the download, as Finamp's playlist screen lists it; not cached, so going online asks the server.
  if (FinampSettingsHelper.finampSettings.isOffline) {
    return (await GetIt.instance<DownloadsService>().getCollectionTracks(playlist, playable: false)).firstOrNull;
  }
  if (_playlistFirstTracks.containsKey(playlist.id)) return _playlistFirstTracks[playlist.id];
  final tracks = await GetIt.instance<JellyfinApiHelper>().getItems(
    parentItem: playlist,
    includeItemTypes: BaseItemDtoType.track.jellyfinName,
    limit: 1,
  );
  final first = tracks?.firstOrNull;
  // Not kept for the new account when Finamp changed account while this waited.
  if (first?.imageId != null && _forCurrentAccount()) _playlistFirstTracks[playlist.id] = first;
  return first;
}

// The bridge needs only the file to send the JPEG. Keep the bytes out of the bridge message and
// the retained answer, and leave colour analysis to the separate worker queue.
// Build the lookup item solely from the requested picture identity so a stale/partial item in `_sentItems`
// can never hide an image.
Future<_Cover?> _artwork(String id, int size, String imageId, String imageTag, String? blurHash) async {
  final tagLabel = imageTag.isEmpty ? "none" : imageTag;
  final imageItem = BaseItemDto(
    id: BaseItemId(imageId),
    imageTags: {'Primary': imageTag},
    imageBlurHashes: blurHash == null
        ? null
        : ImageBlurHashes(primary: {imageTag.isEmpty ? 'Primary' : imageTag: blurHash}),
  );
  final picture = "$imageId-$imageTag";
  _Cover ready(String path) => (path: path, picture: picture, blurHash: blurHash);

  // 1. The downloaded cover.
  final file = _imageDownload(imageItem)?.file;
  if (file != null && await file.exists()) {
    _logger.fine("Watch artwork for $id (image $imageId/$tagLabel): the downloaded file");
    return ready(file.path);
  }

  // 2. The copy Finamp's player saved, full size, under the key `album_image_provider.dart` gives it (BlurHash, or
  // image ID, plus the size, which is "null" for full size). Needs no server, so it also works with no connection.
  final saved = await DefaultCacheManager().getFileFromCache("${blurHash ?? imageId}nullnull");
  if (saved != null && await saved.file.exists()) {
    _logger.fine("Watch artwork for $id (image $imageId/$tagLabel): the player's saved copy");
    return ready(saved.file.path);
  }

  // 3. The watch's size, fetched once from the server and kept (`_watchCoverCache`); a kept one needs no server.
  final key = "$imageId-$imageTag-$size";
  final kept = await _watchCoverCache.getFileFromCache(key);
  if (kept != null && await kept.file.exists()) {
    _logger.fine("Watch artwork for $id (image $imageId/$tagLabel): the watch's kept copy");
    return ready(kept.file.path);
  }
  if (FinampSettingsHelper.finampSettings.isOffline) {
    _logger.warning("Watch artwork for $id (image $imageId/$tagLabel): no local file in Offline Mode");
    return null;
  }
  if (!_jellyfinId.hasMatch(imageId)) {
    _logger.warning("Watch artwork for $id (image $imageId/$tagLabel): invalid image id");
    return null;
  }
  final url = GetIt.instance<JellyfinApiHelper>().getImageUrl(item: imageItem, maxWidth: size, maxHeight: size);
  if (url == null) {
    _logger.warning("Watch artwork for $id (image $imageId/$tagLabel): no image URL (blurHash: ${blurHash != null})");
    return null;
  }
  try {
    final fetched = await _watchCoverCache.downloadFile(url.toString(), key: key);
    _logger.fine("Watch artwork for $id: from the server");
    return ready(fetched.file.path);
  } on HttpExceptionWithStatus catch (e) {
    _logger.warning("Watch artwork for $id (image $imageId/$tagLabel): server answered ${e.statusCode}");
    return null;
  }
}
