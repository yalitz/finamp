import 'dart:io';

import 'package:finamp/hive_registrar.g.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/locale_adapter.dart';
import 'package:finamp/models/theme_mode_adapter.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce/hive.dart';

// Finamp's offline favourites index, with a count or none (no favourites collection downloaded).
class _Downloads extends Fake implements DownloadsService {
  _Downloads(this.favorites);
  final int? favorites;

  // Only the tracks' count: a header asking for another type gets none.
  @override
  int? getFavoritesCount({BaseItemDtoType? baseItemType}) => baseItemType == BaseItemDtoType.track ? favorites : null;
}

void main() {
  late Directory directory;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    directory = Directory.systemTemp.createTempSync('watch_settings_test');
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
  });

  tearDownAll(() async {
    await Hive.close();
    directory.deleteSync(recursive: true);
  });

  tearDown(() => GetIt.instance.reset());

  test('the favourites count is Jellyfin\'s, else the offline index\'s, else none', () {
    GetIt.instance.registerSingleton<DownloadsService>(_Downloads(null));
    expect(WatchHandler.watchFavoritesHeader(12, ContentType.tracks), {'total': 12});
    // A missing offline favourites collection keeps its null count: no total rather than "0 Tracks".
    expect(WatchHandler.watchFavoritesHeader(null, ContentType.tracks), isEmpty);
    GetIt.instance.unregister<DownloadsService>();
    GetIt.instance.registerSingleton<DownloadsService>(_Downloads(5));
    expect(WatchHandler.watchFavoritesHeader(null, ContentType.tracks), {'total': 5});
    // Each tab asks for its own type's count.
    expect(WatchHandler.watchFavoritesHeader(null, ContentType.albums), isEmpty);
  });

  test('a change of the volume normalization mode pushes now playing', () async {
    final container = ProviderContainer();
    await container.read(finampSettingsProvider.future);
    final stops = WatchHandler.followPlaybackSettingsForTest(container);
    addTearDown(() {
      for (final stop in stops) {
        stop();
      }
      container.dispose();
    });
    expect(WatchHandler.takeNowPlayingPushForTest(), isFalse);
    final current = FinampSettingsHelper.finampSettings.volumeNormalizationMode;
    FinampSetters.setVolumeNormalizationMode(VolumeNormalizationMode.values.firstWhere((mode) => mode != current));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(WatchHandler.takeNowPlayingPushForTest(), isTrue);
  });
}
