import 'dart:convert';
import 'dart:io';

import 'package:finamp/color_schemes.g.dart';
import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/l10n/app_localizations_en.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:logging/logging.dart';

const _storedBlurHash = 'LEHV6nWB2yk8pyo0adR*.7kCMdnj';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUpAll(() async {
    directory = Directory.systemTemp.createTempSync('watch_download_item_test');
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
    final themes = await Hive.openBox<RawThemeResult>('CachedThemes');
    await themes.put(_storedBlurHash, RawThemeResult.fromColors(const Color(0xFFD9822B), const Color(0xFF8A5A2B)));
  });

  tearDownAll(() async {
    await Hive.close();
    directory.deleteSync(recursive: true);
  });

  tearDown(WatchHandler.watchClearCachesForTest);

  test('a transcoded download combines the format at the first enabled position in both chip lists', () {
    final item = BaseItemDto(
      id: const BaseItemId('track'),
      officialRating: 'Explicit',
      people: [BaseItemPerson(name: 'Lee', role: 'Composer')],
    );
    final profile = DownloadProfile(transcodeCodec: FinampTranscodingCodec.aac, bitrate: 256000);
    const configuration = FinampFeatureChipsConfiguration(
      enabled: true,
      migrated: true,
      features: [
        FinampFeatureChipType.bitRate,
        FinampFeatureChipType.explicit,
        FinampFeatureChipType.playbackMode,
        FinampFeatureChipType.codec,
        FinampFeatureChipType.additionalPeople,
        FinampFeatureChipType.bitDepth,
        FinampFeatureChipType.sampleRate,
        FinampFeatureChipType.size,
      ],
    );
    final english = AppLocalizationsEn();
    expect(WatchDownloadsToWatchTesting.watchDownloadFeatures(item, profile, configuration), {
      'features': ['AAC @ ${english.kiloBitsPerSecondLabel(256)}', 'E', 'Locally Playing', 'Composer: Lee'],
      'shortFeatures': [
        {'type': 'format', 'codec': 'AAC', 'kbps': 256},
        {'type': 'explicit'},
        {'type': 'mode', 'mode': 'local'},
      ],
    });
    // Finamp's own "Show Advanced Track Info" doesn't decide for the watch, which shows or hides them itself.
    expect(
      WatchDownloadsToWatchTesting.watchDownloadFeatures(item, profile, configuration.copyWith(enabled: false)),
      WatchDownloadsToWatchTesting.watchDownloadFeatures(item, profile, configuration),
    );
  });

  test('watch download metadata keeps the saved fields, Finamp sort name and only the three playback flags', () {
    final expected = <String, dynamic>{
      'Id': 'track',
      'Name': 'Song',
      'SortName': 'song',
      'Type': 'Audio',
      'Album': 'Album',
      'AlbumId': 'album',
      'AlbumArtist': 'Artist',
      'AlbumArtists': [
        {'Id': 'artist', 'Name': 'Artist'},
      ],
      'Artists': ['Artist'],
      'ArtistItems': [
        {'Id': 'artist', 'Name': 'Artist'},
      ],
      'RunTimeTicks': 4000000000,
      'ProductionYear': 2020,
      'PremiereDate': '2020-01-01',
      'DateCreated': '2020-02-01',
      'ChildCount': 1,
      'UserData': {'IsFavorite': false, 'Played': true, 'PlayCount': 2},
      'ImageTags': {'Primary': 'tag'},
      'ImageBlurHashes': {
        'Primary': {'tag': 'hash'},
      },
      'AlbumPrimaryImageTag': 'album-tag',
      'ParentPrimaryImageItemId': 'parent',
      'ParentPrimaryImageTag': 'parent-tag',
      'IndexNumber': 2,
      'ParentIndexNumber': 1,
      'PlaylistItemId': 'entry',
    };
    final item = BaseItemDto.fromJson({
      ...expected,
      'UserData': {
        'IsFavorite': false,
        'Played': true,
        'PlayCount': 2,
        'PlaybackPositionTicks': 500,
        'Rating': 3.0,
        'Key': 'unused',
      },
      'Path': '/music/song.flac',
      'ServerId': 'unused',
      'Overview': 'unused',
    });

    expect(WatchDownloadsToWatchTesting.watchDownloadItem(item), equals(expected));
  });

  test("Finamp's sort name goes only when it differs from the name", () {
    final album = BaseItemDto(id: const BaseItemId('album'), name: 'The Wall', type: 'MusicAlbum', sortName: 'wall');
    expect(WatchDownloadsToWatchTesting.watchDownloadItem(album)['SortName'], 'wall');
    final plain = BaseItemDto(id: const BaseItemId('album'), name: 'Wall', type: 'MusicAlbum', sortName: 'Wall');
    expect(WatchDownloadsToWatchTesting.watchDownloadItem(plain).containsKey('SortName'), isFalse);
  });

  test('tracks send Finamp clean names for Watch Mode sorting', () {
    final track = BaseItemDto(
      id: const BaseItemId('track'),
      type: 'Audio',
      name: "(Whát's the Story)",
      sortName: '0001 - ignored',
    );
    expect(WatchDownloadsToWatchTesting.watchDownloadItem(track)['SortName'], 'what s the story');
  });

  test('absent fields stay absent, including UserData and image metadata', () {
    final item = BaseItemDto(id: const BaseItemId('track'));
    expect(WatchDownloadsToWatchTesting.watchDownloadItem(item), equals({'Id': 'track'}));
  });

  Future<Map<String, Object?>> page(BaseItemDto album, Future<ColorScheme?> Function(BaseItemDto) theme) =>
      WatchDownloadsToWatchTesting.watchDownloadPage(
        album,
        tracks: const [],
        featureChipsConfiguration: const FinampFeatureChipsConfiguration(enabled: false, migrated: true, features: []),
        imageUrl: (item, {maxWidth, maxHeight}) =>
            Uri.parse('https://example.invalid/Items/${item.id.raw}/Images/Primary'),
        trackDownloadUrl: (item, {transcodingProfile}) =>
            Uri.parse('https://example.invalid/Audio/${item.id.raw}/stream'),
        coverTheme: theme,
      );

  test('watch download carries Finamp\'s own full-quality theme with every menu colour', () async {
    const albumId = '11111111111111111111111111111111';
    final album = BaseItemDto(
      id: BaseItemId(albumId),
      type: 'MusicAlbum',
      name: 'Own Theme',
      imageTags: {'Primary': 'tag1'},
      imageBlurHashes: ImageBlurHashes(primary: {'tag1': 'L00000fQfQfQfQfQfQfQfQfQfQfR'}),
    );
    BaseItemDto? asked;
    final result = await page(album, (cover) async {
      asked = cover;
      return darkColorScheme;
    });
    expect(asked?.imageId, albumId);
    final palette = (result['colors'] as Map<String, Map<String, int>>)[albumId]!;
    expect(
      palette.keys,
      unorderedEquals(['coverPrimary', 'coverSecondary', 'color', 'onPrimary', 'background', 'surface', 'onSurface']),
    );
    expect(palette['coverPrimary'], darkColorScheme.primary.toARGB32());
    expect(palette['coverSecondary'], darkColorScheme.secondary.toARGB32());
    expect(palette['onPrimary'], darkColorScheme.onPrimary.toARGB32());
    expect(palette['surface'], darkColorScheme.surface.toARGB32());
  });

  test('watch download reuses Finamp stored player theme without a theme run', () async {
    const albumId = '22222222222222222222222222222222';
    final album = BaseItemDto(
      id: BaseItemId(albumId),
      type: 'MusicAlbum',
      name: 'Stored',
      imageTags: {'Primary': 'tag2'},
      imageBlurHashes: ImageBlurHashes(primary: {'tag2': _storedBlurHash}),
    );
    final result = await page(album, (_) => throw StateError('Stored theme needs no run'));
    final expected = (await watchHashScheme(_storedBlurHash))!;
    final palette = (result['colors'] as Map<String, Map<String, int>>)[albumId]!;
    expect(palette['coverPrimary'], expected.primary.toARGB32());
    expect(palette['onPrimary'], expected.onPrimary.toARGB32());
    expect(palette['surface'], expected.surface.toARGB32());
  });

  test('a cover Finamp gives no theme for gets Finamp\'s default colours, with a warning naming the item', () async {
    const albumId = '33333333333333333333333333333333';
    final album = BaseItemDto(
      id: BaseItemId(albumId),
      type: 'MusicAlbum',
      name: 'Missing Cover',
      imageTags: {'Primary': 'tag3'},
      imageBlurHashes: ImageBlurHashes(primary: {'tag3': 'L00000fQfQfQfQfQfQfQfQfQfQfQ'}),
    );
    final warnings = <LogRecord>[];
    final sub = Logger('WatchHandler').onRecord.listen((record) {
      if (record.level >= Level.WARNING) warnings.add(record);
    });
    addTearDown(sub.cancel);
    final result = await page(album, (_) async => null);
    expect(result['colors'], isNotEmpty);
    expect(warnings.any((r) => r.message.contains(albumId) && r.message.contains("Finamp's default")), isTrue);
  });

  test('watch downloads support artists and genres alongside tracks, albums and playlists', () {
    expect(
      WatchDownloadsToWatchTesting.watchDownloadTypes,
      containsAll([
        BaseItemDtoType.track,
        BaseItemDtoType.album,
        BaseItemDtoType.playlist,
        BaseItemDtoType.genre,
        BaseItemDtoType.artist,
      ]),
    );
  });

  test('artist watch downloads merge album-artist and performing tracks without duplicates', () {
    final a1 = BaseItemDto(id: const BaseItemId('a1'), name: 'Album Track 1');
    final a2 = BaseItemDto(id: const BaseItemId('a2'), name: 'Album Track 2');
    final f1 = BaseItemDto(id: const BaseItemId('a2'), name: 'Duplicate');
    final f2 = BaseItemDto(id: const BaseItemId('f2'), name: 'Feature Track');
    final merged = WatchDownloadsToWatchTesting.watchMergeArtistTracks([a1, a2], [f1, f2]);
    expect(merged.map((t) => t.id.raw), ['a1', 'a2', 'f2']);
  });

  test('a photoless artist watch download succeeds and its tracks keep their album covers and colours', () async {
    const artistId = '44444444444444444444444444444444';
    const albumId = '55555555555555555555555555555555';
    const trackId = '66666666666666666666666666666666';
    final artist = BaseItemDto(id: BaseItemId(artistId), type: 'MusicArtist', name: 'No Photo Artist');
    final track = BaseItemDto(
      id: BaseItemId(trackId),
      type: 'Audio',
      name: 'Song',
      albumId: BaseItemId(albumId),
      albumPrimaryImageTag: 'tag5',
    );
    final result = await WatchDownloadsToWatchTesting.watchDownloadPage(
      artist,
      tracks: [track],
      featureChipsConfiguration: const FinampFeatureChipsConfiguration(enabled: false, migrated: true, features: []),
      imageUrl: (item, {maxWidth, maxHeight}) =>
          Uri.parse('https://example.invalid/Items/${item.id.raw}/Images/Primary'),
      trackDownloadUrl: (item, {transcodingProfile}) =>
          Uri.parse('https://example.invalid/Audio/${item.id.raw}/stream'),
      coverTheme: (_) async => darkColorScheme,
    );
    expect((result['collection'] as Map)['Type'], 'MusicArtist');
    expect((result['colors'] as Map).keys, [albumId]);
  });
  // The running byte count (`_watchDownloadPage`) must cut every page exactly where encoding the whole page after each
  // track did: same rows, covers, palettes and next offset, and the count equal to the full encode after every track.
  group('a download page counted as it grows matches the page encoded in full after each track', () {
    const names = ['Song', 'A much longer song title with many words in it', 'Café déjà vu', '日本語の曲名', 'Émoji 🎵🎶'];
    List<BaseItemDto> tracksOf(int count) => [
      for (var i = 0; i < count; i++)
        BaseItemDto(
          id: BaseItemId('t${i.toString().padLeft(31, '0')}'),
          type: 'Audio',
          // Varied lengths and multi-byte text, so the cut falls at different tracks on each page.
          name: '${names[i % names.length]} ${'x' * (i * 37 % 400)}',
          album: 'Album ${i % 40}',
          albumId: BaseItemId('a${(i % 40).toString().padLeft(31, '0')}'),
          albumPrimaryImageTag: 'tag${i % 40}',
          imageBlurHashes: ImageBlurHashes(primary: {'tag${i % 40}': _storedBlurHash}),
          artistItems: [NameIdPair(name: 'Artist ${i % 7}', id: BaseItemId('r${(i % 7).toString().padLeft(31, '0')}'))],
          albumArtists: [NameIdPair(name: 'Band ${i % 3}', id: BaseItemId('b${(i % 3).toString().padLeft(31, '0')}'))],
          runTimeTicks: 1000000 * i,
          indexNumber: i,
        ),
    ];
    final album = BaseItemDto(
      id: const BaseItemId('c0000000000000000000000000000000'),
      type: 'MusicAlbum',
      name: 'Collection',
      imageTags: {'Primary': 'ctag'},
      imageBlurHashes: ImageBlurHashes(primary: {'ctag': _storedBlurHash}),
    );

    Future<Map<String, Object?>> pageAt(
      List<BaseItemDto> tracks,
      int offset,
      int Function(Map<String, Object?> page, int counted)? pageBytes,
    ) => WatchDownloadsToWatchTesting.watchDownloadPage(
      album,
      tracks: tracks,
      offset: offset,
      offer: 'offer',
      featureChipsConfiguration: DefaultSettings.featureChipsConfiguration,
      imageUrl: (item, {maxWidth, maxHeight}) =>
          Uri.parse('https://example.invalid/Items/${item.id.raw}/Images/Primary?maxWidth=$maxWidth'),
      trackDownloadUrl: (item, {transcodingProfile}) =>
          Uri.parse('https://example.invalid/Audio/${item.id.raw}/stream'),
      coverTheme: (_) async => darkColorScheme,
      pageBytes: pageBytes,
    );

    // The watch never holds the server's login: the iPhone adds the header itself when it fetches a file.
    test('a server address with a user name, password or query downloads nothing to the watch', () {
      bool safe(String public, [String local = '']) => WatchDownloadsToWatchTesting.watchSafeAddresses(public, local);
      expect(safe('https://music.example.org/jellyfin'), isTrue);
      expect(safe('https://music.example.org:8920', 'http://192.168.1.5:8096'), isTrue);
      expect(safe('https://user:secret@music.example.org'), isFalse);
      expect(safe('https://music.example.org/jellyfin?token=secret'), isFalse);
      expect(safe('https://music.example.org/#fragment'), isFalse);
      expect(safe('https://music.example.org', 'http://user@192.168.1.5:8096'), isFalse);
    });

    test('a page carries no login', () async {
      final page = await pageAt(tracksOf(3), 0, null);
      expect(page.containsKey('authorization'), isFalse);
      expect(jsonEncode(page).toLowerCase(), isNot(contains('authorization')));
    });

    for (final count in [1, 50, 300]) {
      test('$count tracks', () async {
        final tracks = tracksOf(count);
        var offset = 0;
        var pages = 0;
        var checked = 0;
        while (true) {
          final counted = await pageAt(tracks, offset, (page, counted) {
            expect(counted, WatchDownloadsToWatchTesting.replyBytes(page));
            checked++;
            return counted;
          });
          final full = await pageAt(tracks, offset, (page, _) => WatchDownloadsToWatchTesting.replyBytes(page));
          // Rows in order, every field; covers and palettes, their order too; and the same next offset.
          expect(counted, equals(full));
          expect((counted['covers'] as Map).keys.toList(), (full['covers'] as Map).keys.toList());
          expect((counted['colors'] as Map).keys.toList(), (full['colors'] as Map).keys.toList());
          // Within WatchConnectivity's budget once the real palettes replace the reserved ones.
          expect(WatchDownloadsToWatchTesting.replyBytes(counted), lessThanOrEqualTo(40 * 1024));
          pages++;
          final next = counted['next'] as int?;
          if (next == null) break;
          expect(next, greaterThan(offset));
          offset = next;
        }
        if (count == 300) expect(pages, greaterThan(2), reason: 'the budget must cut the 300-track download');
        expect(checked, greaterThanOrEqualTo(count));
      });
    }

    test('a single track too large for any reply is refused by both', () async {
      final huge = [BaseItemDto(id: const BaseItemId('h0000000000000000000000000000000'), name: 'y' * (41 * 1024))];
      await expectLater(pageAt(huge, 0, null), throwsA(isA<PlatformException>()));
      await expectLater(
        pageAt(huge, 0, (page, _) => WatchDownloadsToWatchTesting.replyBytes(page)),
        throwsA(isA<PlatformException>()),
      );
    });
  });
}
