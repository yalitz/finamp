import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/favorite_provider.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// The favourites the watch is pushed (`favorites`, `watch_favorite.dart`): every change Finamp makes, newest last.
void main() {
  BaseItemDto item(String id) => BaseItemDto(id: BaseItemId(id), name: id);

  test('keeps each favourite change, the newest last, and ignores other state', () {
    WatchHandler.favoriteChangedForTest(isFavoriteProvider(item('album')), true);
    WatchHandler.favoriteChangedForTest(isFavoriteProvider(item('artist')), true);
    WatchHandler.favoriteChangedForTest(isFavoriteProvider(item('album')), false);
    WatchHandler.favoriteChangedForTest(Provider((_) => true), true);
    final changed = WatchHandler.changedFavoritesForTest;
    expect(changed, {'artist': true, 'album': false});
    expect(changed.keys.last, 'album');
  });

  test('an update to the same value records nothing', () {
    WatchHandler.favoriteChangedForTest(isFavoriteProvider(item('same')), true, previous: true);
    expect(WatchHandler.changedFavoritesForTest.containsKey('same'), isFalse);
    WatchHandler.favoriteChangedForTest(isFavoriteProvider(item('same')), true, previous: false);
    expect(WatchHandler.changedFavoritesForTest['same'], isTrue);
  });

  test('keeps the newest 200', () {
    for (var i = 0; i < 250; i++) {
      WatchHandler.favoriteChangedForTest(isFavoriteProvider(item('item$i')), true);
    }
    final changed = WatchHandler.changedFavoritesForTest;
    expect(changed.length, 200);
    expect(changed.containsKey('item49'), isFalse);
    expect(changed.containsKey('item50'), isTrue);
    expect(changed.keys.last, 'item249');
  });
}
