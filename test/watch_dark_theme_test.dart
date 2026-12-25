import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/color_schemes.g.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/theme_provider.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:finamp/services/widget_bindings_observer_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce/hive.dart';

// Verifies that the watch's cover colours are Finamp's dark-theme colours while the phone is in light theme.
const _blurHash = 'LEHV6nWB2yk8pyo0adR*.7kCMdnj';

BaseItemDto _item({String? blurHash = _blurHash}) => BaseItemDto(
  id: BaseItemId('item'),
  imageBlurHashes: blurHash == null ? null : ImageBlurHashes(primary: {'tag': blurHash}),
);

const _coverA = 'a0000000000000000000000000000001';
const _coverB = 'b0000000000000000000000000000002';
const _coverC = 'c0000000000000000000000000000003';
const _coverD = 'd0000000000000000000000000000004';
const _coverE = 'e0000000000000000000000000000005';
const _coverF = 'f0000000000000000000000000000006';

// Nothing downloaded on the iPhone.
class _NoDownloads extends Fake implements DownloadsService {
  @override
  DownloadItemStatus getStatus(DownloadStub stub, int? children) => DownloadItemStatus.notNeeded;
}

void main() {
  late Directory directory;
  late ProviderContainer phone;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    directory = Directory.systemTemp.createTempSync('watch_dark_theme_test');
    Hive.init(directory.path);
    Hive.registerAdapters();
    Hive.registerAdapter(ThemeModeAdapter());
    Hive.registerAdapter(LocaleAdapter());
    final settings = await Hive.openBox<FinampSettings>('FinampSettings');
    await settings.put(
      'FinampSettings',
      FinampSettings(
        downloadLocations: [],
        downloadLocationsMap: {},
        tabSortBy: {},
        tabSortOrder: {},
        homeScreenConfiguration: DefaultSettings.homeScreenConfiguration,
        gridImageSize: DefaultSettings.gridImageSize,
        homeScreenImageSize: DefaultSettings.homeScreenImageSize,
        deviceId: 'test',
      ),
    );
    // A cover Finamp has analysed before: its theme is made from the cached colours, without any picture.
    final themes = await Hive.openBox<RawThemeResult>('CachedThemes');
    await themes.put(_blurHash, RawThemeResult.fromColors(const Color(0xFFD9822B), const Color(0xFF8A5A2B)));
  });

  tearDownAll(() async {
    await Hive.close();
    directory.deleteSync(recursive: true);
  });

  setUp(() async {
    phone = ProviderContainer();
    // Finamp's settings stream has its first value by the time a track plays.
    await phone.read(finampSettingsProvider.future);
    GetIt.instance.registerSingleton<ProviderContainer>(phone);
  });

  tearDown(() async {
    WatchHandler.watchClearCachesForTest();
    await GetIt.instance.reset();
    phone.dispose();
  });

  test("a light phone's own theme for the cover is light, so the test can tell the two apart", () {
    final dark = phone.read(finampThemeProvider(ThemeInfo(_item())));
    phone.read(brightnessProvider.notifier).state = Brightness.light;
    final light = phone.read(finampThemeProvider(ThemeInfo(_item())));
    expect(dark.brightness, Brightness.dark);
    expect(light.brightness, Brightness.light);
    expect(light.primary, isNot(dark.primary));
  });

  test('a cover gets the colours of Finamp dark theme while the phone is in light theme', () async {
    // A phone in dark theme, for what Finamp itself draws.
    final reference = ProviderContainer();
    addTearDown(reference.dispose);
    await reference.read(finampSettingsProvider.future);
    final expected = reference.read(finampThemeProvider(ThemeInfo(_item())));

    phone.read(brightnessProvider.notifier).state = Brightness.light;
    final theme = WatchDarkTheme(ThemeInfo(_item()), (_) {});
    addTearDown(theme.close);

    expect(theme.scheme.brightness, Brightness.dark);
    expect(theme.scheme, expected);
  });

  test('a stored theme travels on the first row before any menu or picture request', () {
    final item = _item();
    final expected = phone.read(finampThemeProvider(ThemeInfo(item)));
    phone.read(brightnessProvider.notifier).state = Brightness.light;
    final row = WatchHandler.watchRowCover(item);
    expect(row['blurHash'], _blurHash);
    expect(row['coverMenu'], containsPair('color', isA<int>()));
    expect(row['coverMenu'], containsPair('onPrimary', expected.onPrimary.toARGB32()));
    expect(row['coverMenu'], WatchHandler.menuStateColors(item));
  });

  // A list's rows and the queue's carry each cover's key, hash and known colours, so the watch draws them at once.
  test('both lists seed the watch cache', () {
    GetIt.instance.registerSingleton<DownloadsService>(_NoDownloads());
    final item = _item()
      ..userData = UserItemDataDto(playbackPositionTicks: 0, playCount: 0, isFavorite: false, played: false);
    final cover = WatchHandler.watchRowCover(item);
    expect(cover, isNotEmpty);
    final hasCover = allOf([for (final entry in cover.entries) containsPair(entry.key, entry.value)]);
    expect(WatchHandler.watchRows([item]).single, hasCover);
    final queued = FinampQueueItem(
      item: MediaItem(id: 'entry', title: 'Track', extras: {'itemJson': item.toJson()}),
      source: QueueItemSource.rawId(
        type: QueueItemSourceType.album,
        name: const QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: 'Album'),
        id: 'album',
      ),
    );
    expect(WatchHandler.watchQueueRow(queued), hasCover);
  });

  test('a cold row starts the stand-in and later rows carry it until Finamp\'s own replaces it', () async {
    final hash = _blurHash.replaceFirst('WB', 'WX');
    final item = _item(blurHash: hash)..imageTags = {'Primary': 'tag'};
    final row = WatchHandler.watchRowCover(item);
    expect(row.containsKey('coverMenu'), isFalse);
    final key = row['artworkKey'] as String;
    final joined = await WatchHandler.watchArtworkEntry(key, '', blurHash: hash, colorsOnly: true);
    expect(joined['colors'], isNot(containsPair('final', true)));
    expect(WatchHandler.watchRowCover(item)['coverMenu'], joined['colors']);
  });

  test('Finamp\'s own theme replaces the BlurHash stand-in, never the reverse', () async {
    final hash = _blurHash.replaceFirst('WB', 'WY');
    const picture = '$_coverA-tagA';
    final finamp = Completer<ColorScheme?>();
    final standIn = await WatchHandler.watchArtworkEntry(
      picture,
      '',
      blurHash: hash,
      colorsOnly: true,
      finampTheme: (_) => finamp.future,
    );
    expect(standIn['colors'], isNot(containsPair('final', true)));
    finamp.complete(darkColorScheme);
    final upgraded = await WatchHandler.watchArtworkEntry(
      picture,
      '',
      blurHash: hash,
      colorsOnly: true,
      wantFinal: true,
      finampTheme: (_) => finamp.future,
    );
    expect(upgraded['colors'], containsPair('final', true));
    expect(upgraded['colors'], containsPair('coverPrimary', darkColorScheme.primary.toARGB32()));
    final later = await WatchHandler.watchArtworkEntry(picture, '', blurHash: hash, colorsOnly: true);
    expect(later['colors'], upgraded['colors']);
  });

  test('a picture goes at once with the stand-in, not yet final', () async {
    final hash = _blurHash.replaceFirst('WB', 'WZ');
    final answer = await WatchHandler.watchArtworkEntry(
      '$_coverB-tagB',
      'cover.jpg',
      blurHash: hash,
      colorsOnly: false,
      finampTheme: (_) => Completer<ColorScheme?>().future,
    );
    expect(answer['path'], 'cover.jpg');
    expect((answer['colors'] as Map?)?['final'], isNot(true));
  });

  test('Finamp\'s theme runs for the cover\'s own image ID, tag and BlurHash', () async {
    final hash = _blurHash.replaceFirst('WB', 'WQ');
    BaseItemDto? asked;
    final answer = await WatchHandler.watchArtworkEntry(
      '$_coverC-tagC',
      '',
      blurHash: hash,
      colorsOnly: true,
      wantFinal: true,
      finampTheme: (cover) async {
        asked = cover;
        return darkColorScheme;
      },
    );
    expect(asked?.imageId, _coverC);
    expect(asked?.imageTags?['Primary'], 'tagC');
    expect(asked?.blurHash, hash);
    expect(answer['colors'], containsPair('final', true));
  });

  test('queue and album rows share the playing theme by image key or hash, never by title', () {
    const colors = {'color': 0xff123456, 'onPrimary': 0xff000000};
    const playing = {'artworkKey': 'album-tag', 'blurHash': 'same', 'coverMenu': colors};
    final track = _item(blurHash: null)
      ..albumId = BaseItemId('album')
      ..albumPrimaryImageTag = 'tag';
    expect(WatchHandler.watchRowCover(track, playing: playing)['coverMenu'], colors);
    expect(WatchHandler.watchRowCover(_item(blurHash: 'same'), playing: playing)['coverMenu'], colors);
    final other = WatchHandler.watchRowCover(_item(blurHash: 'different'), playing: playing);
    expect(other.containsKey('coverMenu'), isFalse);
  });

  test('a cache miss leaves colours open for the picture and never waits for it', () {
    expect(WatchHandler.menuStateColors(_item(blurHash: 'uncached')), isEmpty);
    expect(WatchHandler.menuStateColors(_item(blurHash: null)), isEmpty);
    final playlist = BaseItemDto(id: BaseItemId('playlist'), type: 'Playlist');
    expect(WatchHandler.menuStateColors(playlist), isEmpty);
  });

  test('an uncached hash can supply the theme without a JPEG or Flutter image decoding', () async {
    final fresh = _blurHash.replaceFirst('WB', 'WE');
    final reply = await WatchHandler.watchArtworkEntry('uncached', '', blurHash: fresh, colorsOnly: true);
    expect(reply['colors'], isNotEmpty);
    expect(WatchHandler.watchRowCover(_item(blurHash: fresh))['coverMenu'], reply['colors']);
  });

  test('a Finamp theme that does not come leaves no grey and is asked again', () async {
    const picture = '$_coverD-retry';
    final failed = await WatchHandler.watchArtworkEntry(
      picture,
      '',
      colorsOnly: true,
      wantFinal: true,
      finampTheme: (_) async => null,
    );
    expect(failed, isEmpty);
    final retried = await WatchHandler.watchArtworkEntry(
      picture,
      '',
      colorsOnly: true,
      wantFinal: true,
      finampTheme: (_) async => darkColorScheme,
    );
    expect(retried['colors'], containsPair('final', true));
  });

  test('a stored BlurHash theme is reused without a theme run', () async {
    final reference = ProviderContainer();
    addTearDown(reference.dispose);
    await reference.read(finampSettingsProvider.future);
    final expected = reference.read(finampThemeProvider(ThemeInfo(_item())));

    phone.read(brightnessProvider.notifier).state = Brightness.light;
    final scheme = await watchHashScheme(_blurHash);
    expect(scheme?.brightness, Brightness.dark);
    expect(scheme, expected);
  });

  test('the menu uses a stored theme with no image ID, file or artwork service', () {
    final item = _item();
    expect(item.imageId, isNull);
    final expected = phone.read(finampThemeProvider(ThemeInfo(item)));
    phone.read(brightnessProvider.notifier).state = Brightness.light;

    final colors = WatchHandler.menuStateColors(item);
    expect(colors['coverPrimary'], expected.primary.toARGB32());
    expect(colors['coverPrimary'], isNot(getGrayTheme(Brightness.dark).primary.toARGB32()));
    expect(colors['onPrimary'], expected.onPrimary.toARGB32());
  });

  test('Finamp\'s stored theme is final at once, with the picture and without a theme run', () async {
    Future<Map<String, Object>> entry(bool colorsOnly) => WatchHandler.watchArtworkEntry(
      '$_coverE-stored',
      'picture.jpg',
      blurHash: _blurHash,
      colorsOnly: colorsOnly,
      finampTheme: (_) => throw StateError('A stored theme needs no run'),
    );
    final picture = await entry(false);
    expect(picture['path'], 'picture.jpg');
    expect(picture['colors'], containsPair('final', true));
    expect(await entry(true), {'colors': picture['colors']});
  });

  test('the colours stay dark when the phone changes theme afterwards', () {
    final theme = WatchDarkTheme(ThemeInfo(_item()), (_) {});
    addTearDown(theme.close);
    final before = theme.scheme;

    phone.read(brightnessProvider.notifier).state = Brightness.light;

    expect(theme.scheme, before);
    expect(theme.scheme.brightness, Brightness.dark);
  });

  test('an item without a cover gets the grey of Finamp dark theme', () {
    phone.read(brightnessProvider.notifier).state = Brightness.light;
    final theme = WatchDarkTheme(ThemeInfo(_item(blurHash: null)), (_) {});
    addTearDown(theme.close);

    expect(theme.scheme, getGrayTheme(Brightness.dark));
  });

  test('an album whose cached item copy lacks image info still gets its pair', () async {
    const albumId = '0d77179952e70d537858de87b7aedf9b';
    const imageTag = 'tag123';
    // Simulate a partial item copy without imageTags, parentPrimaryImageItemId, albumPrimaryImageTag, or blurHash.
    final strippedAlbum = BaseItemDto(id: BaseItemId(albumId), type: 'MusicAlbum', name: 'Wukong');
    expect(strippedAlbum.imageId, isNull);
    WatchHandler.watchRememberSentForTest(strippedAlbum);

    String? seenImageId;
    String? seenImageTag;
    final results = await WatchHandler.watchArtworks(
      {
        'items': [
          {'id': albumId, 'size': 200, 'artworkKey': '$albumId-$imageTag', 'blurHash': _blurHash},
        ],
      },
      coverPath: (id, size, imageId, tag, blurHash) async {
        seenImageId = imageId;
        seenImageTag = tag;
        return '/tmp/wukong.jpg';
      },
    );

    expect(seenImageId, albumId);
    expect(seenImageTag, imageTag);
    expect(results, hasLength(1));
    expect(results.single['path'], '/tmp/wukong.jpg');
    expect(results.single['colors'], isNotEmpty);
  });

  test('a colours-only request answers from the identity without any item lookup', () async {
    final fresh = _blurHash.replaceFirst('WB', 'WF');
    var coverLookedUp = false;
    final results = await WatchHandler.watchArtworks(
      {
        'items': [
          {
            'id': '0d77179952e70d537858de87b7aedf9b',
            'size': 400,
            'artworkKey': '0d77179952e70d537858de87b7aedf9b-tag456',
            'blurHash': fresh,
            'colorsOnly': true,
          },
        ],
      },
      coverPath: (id, size, imageId, tag, blurHash) async {
        coverLookedUp = true;
        return null;
      },
      finampTheme: (_) => Completer<ColorScheme?>().future,
    );

    expect(coverLookedUp, isFalse);
    expect(results, hasLength(1));
    expect(results.single['colors'], isNotEmpty);
    expect(results.single.containsKey('path'), isFalse);
  });

  test('an upgrade answers with the stand-in when Finamp\'s theme fails, and Finamp\'s once it comes', () async {
    final hash = _blurHash.replaceFirst('WB', 'WU');
    const picture = '$_coverF-tagUp';
    Map<String, Object> ask() => {
      'id': _coverF,
      'size': 200,
      'artworkKey': picture,
      'blurHash': hash,
      'colorsOnly': true,
      'upgrade': true,
    };
    final failed = await WatchHandler.watchArtworks({
      'items': [ask()],
    }, finampTheme: (_) async => null);
    expect((failed.single['colors'] as Map?)?['final'], isNot(true));
    final retried = await WatchHandler.watchArtworks({
      'items': [ask()],
    }, finampTheme: (_) async => darkColorScheme);
    expect(retried.single['colors'], containsPair('final', true));
  });
}
