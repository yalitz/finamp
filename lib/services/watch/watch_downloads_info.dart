part of '../watch_helper.dart';

// The Downloads tab's numbers and each download's size and format, as Finamp's Downloads screen shows them: the first
// page carries the counts (`stats`), and each row its size in bytes (`downloadSize`) and its format (`downloadFormat`,
// "AAC@256", or the original file's container).

// `total` is what was chosen to download (the items the Downloads list shows: albums, playlists, artists, genres and
// tracks on their own), not Finamp's count of every individual file (counting files made 3 items read as 47 downloads).
// Finamp: `lib/components/DownloadsScreen/downloads_overview.dart`, `DownloadsOverview.build`
// `total`: the Downloads list's own length, which its page has already read.
Map<String, Object> _downloadCounts({required int total}) {
  final downloads = GetIt.instance<DownloadsService>();
  downloads.updateDownloadCounts();
  final counts = downloads.downloadCounts;
  return {'total': total, 'tracks': counts['track'] ?? 0, 'images': counts['image'] ?? 0};
}

// A few downloads' sizes at once, as Finamp's Downloads screen asks for each visible tile's
// (`downloadSizeTextProvider`). Each is read in Finamp's worker isolate, which its server calls share, so never a whole
// page's at once.
final _downloadSizeSlots = _WorkerSlots(4);

// Each listed download's size and format, by its item's ID.
// Finamp: `lib/components/DownloadsScreen/item_file_size.dart`, `downloadSizeTextProvider`
Future<Map<String, Map<String, Object>>> _downloadInfos(List<BaseItemDto> items) async {
  final downloads = GetIt.instance<DownloadsService>();
  final container = GetIt.instance<ProviderContainer>();
  final wanted = {for (final item in items) item.id.raw};
  final stubs = [
    for (final category in DownloadsScreenCategory.values)
      ...container.read(downloads.userDownloadedItemsProvider(category)),
  ].where((stub) => wanted.contains((stub.finampCollection?.item ?? stub.baseItem)?.id.raw));
  Future<Map<String, Object>?> info(DownloadStub stub) async {
    // Held while it loads (as `_readOnce`): an auto-dispose provider with no listener may go before it answers.
    final held = container.listen(downloads.itemProvider(stub).future, (_, _) {});
    final DownloadItem? item;
    try {
      item = await held.read();
    } finally {
      held.close();
    }
    if (item == null) return null;
    final size = await downloads.getFileSize(item);
    final String codec;
    String? kbps;
    if (item.type == DownloadItemType.track) {
      final profile = item.fileTranscodingProfile;
      if (profile == null || profile.codec == FinampTranscodingCodec.original) {
        codec = item.baseItem?.mediaSources?.firstOrNull?.container ?? "";
      } else {
        codec = profile.codec.name;
        kbps = profile.bitrateKbps;
      }
    } else {
      final profile = item.userTranscodingProfile ?? item.syncTranscodingProfile;
      final transcoded = profile != null && profile.codec != FinampTranscodingCodec.original;
      codec = transcoded ? profile.codec.name : "";
      kbps = transcoded ? profile.bitrateKbps : null;
    }
    final format = codec.isEmpty ? "" : (kbps == null ? codec.toUpperCase() : "${codec.toUpperCase()}@$kbps");
    return {
      'downloadSize': size,
      if (format.isNotEmpty) 'downloadFormat': format,
      // As Finamp's own Downloads screen says it (`item_file_size.dart`): still on its way (queued, downloading, to be
      // downloaded again), or its sync failed; the watch says so in place of the size.
      if (const {
        DownloadItemState.notDownloaded,
        DownloadItemState.downloading,
        DownloadItemState.enqueued,
        DownloadItemState.needsRedownload,
      }.contains(item.state))
        'downloading': true,
      if (item.state == DownloadItemState.syncFailed) 'downloadFailed': true,
    };
  }

  final listed = stubs.toList();
  final found = await Future.wait([for (final stub in listed) _downloadSizeSlots.run(() => info(stub))]);
  // By the list's order, as when they were read one by one.
  return {
    for (final (index, stub) in listed.indexed) (stub.finampCollection?.item ?? stub.baseItem)!.id.raw: ?found[index],
  };
}
