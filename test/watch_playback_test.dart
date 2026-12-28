import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/watch_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<BaseItemDto> tracks(int count) => [
    for (var i = 0; i < count; i++) BaseItemDto(id: BaseItemId('$i'), playlistItemId: 'entry$i'),
  ];

  for (final count in [9, 10, 11, 30]) {
    for (final index in [0, count ~/ 2, count - 1]) {
      for (final seed in [null, 1, 2]) {
        test('$count tracks, tap $index, shuffle seed $seed keeps the tapped entry within the limit', () {
          final all = tracks(count);
          final selected = WatchHandler.watchPlaybackSelection(all, limit: 10, startId: '$index', shuffleSeed: seed);
          expect(selected.tracks.length, count > 10 ? 10 : count);
          expect(selected.tracks[selected.startingIndex!], same(all[index]));
          expect(selected.tracks.toSet().length, selected.tracks.length);
          if (count <= 10) {
            expect(selected.tracks, same(all));
            expect(selected.startingIndex, index);
          } else if (seed == null) {
            final start = (index - 1).clamp(0, count - 10).toInt();
            expect(selected.tracks, all.sublist(start, start + 10));
            expect(selected.startingIndex, index - start);
          } else {
            expect(selected.startingIndex, 0);
          }
        });
      }
    }
  }

  test('the last linear window uses the full limit and a limit of one keeps the tap', () {
    final all = tracks(30);
    final nearEnd = WatchHandler.watchPlaybackSelection(all, limit: 10, startId: '27');
    expect(nearEnd.tracks, all.sublist(20));
    expect(nearEnd.startingIndex, 7);
    for (final seed in [null, 1]) {
      final single = WatchHandler.watchPlaybackSelection(all, limit: 1, startId: '15', shuffleSeed: seed);
      expect(single.tracks, [all[15]]);
      expect(single.startingIndex, 0);
    }
  });

  for (final count in [9, 10, 30]) {
    test('duplicate track IDs keep the tapped playlist entry among $count tracks', () {
      final all = tracks(count);
      all[0] = BaseItemDto(id: const BaseItemId('same'), playlistItemId: 'first');
      all[count - 1] = BaseItemDto(id: const BaseItemId('same'), playlistItemId: 'tapped');
      for (final seed in [null, 1]) {
        final selected = WatchHandler.watchPlaybackSelection(
          all,
          limit: 10,
          startId: 'same',
          playlistEntryId: 'tapped',
          shuffleSeed: seed,
        );
        expect(selected.tracks[selected.startingIndex!], same(all[count - 1]));
      }
    });
  }

  test('shuffle samples the whole list and does not mutate it', () {
    final all = tracks(30);
    final original = List.of(all);
    final seen = <BaseItemDto>{};
    final orders = <String>{};
    for (var seed = 0; seed < 100; seed++) {
      final selected = WatchHandler.watchPlaybackSelection(all, limit: 10, startId: '27', shuffleSeed: seed);
      seen.addAll(selected.tracks);
      orders.add(selected.tracks.map((track) => track.id.raw).join(','));
    }
    expect(seen, all.toSet());
    expect(orders.length, greaterThan(1));
    expect(all, original);
  });

  test('without a tap, or with a missing tap, Finamp receives the original list', () {
    final all = tracks(30);
    for (final startId in [null, 'missing']) {
      for (final seed in [null, 1]) {
        final selected = WatchHandler.watchPlaybackSelection(all, limit: 10, startId: startId, shuffleSeed: seed);
        expect(selected.tracks, same(all));
        expect(selected.startingIndex, isNull);
      }
    }
  });
}
