import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('genre chips keep every named genre in the item order', () {
    final item = BaseItemDto(id: BaseItemId('item'));
    expect(WatchHandler.watchGenreItems(item), isEmpty);
    item.genreItems = [
      NameLongIdPair(id: BaseItemId('rock'), name: 'Rock'),
      NameLongIdPair(id: BaseItemId('empty')),
      NameLongIdPair(id: BaseItemId('folk'), name: 'Folk'),
    ];
    expect(WatchHandler.watchGenreItems(item), [
      {'id': 'rock', 'name': 'Rock'},
      {'id': 'folk', 'name': 'Folk'},
    ]);
  });
}
