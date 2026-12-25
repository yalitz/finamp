part of '../watch_helper.dart';

// The playing track's chips on now playing: Finamp's feature chips (codec, bitrate, gain) and artist chips with their
// pictures.
final _chipsFeature = _WatchFeature(
  follow: (container) => [
    container.listen(finampSettingsProvider.featureChipsConfiguration, (_, _) => _scheduleNowPlayingPush()).close,
  ],
  nowPlaying: (current) => current == null ? const <String, Object>{} : _playingFeatures(current),
);

Map<String, Object> _playingFeatures(FinampQueueItem current) {
  final settings = FinampSettingsHelper.finampSettings;
  // Finamp's own "Show Advanced Track Info" doesn't decide for the watch: its settings are its own, and it
  // shows or hides them itself. Finamp's list says which chips and in which order.
  final configuration = settings.featureChipsConfiguration;
  final metadata = GetIt.instance<ProviderContainer>().read(currentTrackMetadataProvider).valueOrNull;
  final item = current.baseItem;
  final local = metadata?.isDownloaded ?? false;
  final transcoding = !local && (current.item.extras?["shouldTranscode"] as bool? ?? false);
  final format = settings.transcodingStreamingFormat;
  final source = metadata?.mediaSourceInfo;
  final audio =
      source?.mediaStreams.firstWhereOrNull((stream) => stream.type == "Audio") ?? source?.mediaStreams.firstOrNull;
  // Finamp: `lib/components/PlayerScreen/feature_chips.dart`, `FeatureState.features` (outside its metadata check)
  final includeGain =
      settings.volumeNormalizationActive && configuration.features.contains(FinampFeatureChipType.normalizationGain);
  return _features(
    configuration: configuration,
    item: item,
    mode: local ? _PlaybackMode.local : (transcoding ? _PlaybackMode.transcoding : _PlaybackMode.direct),
    hasMetadata: metadata != null,
    codec: transcoding ? format.codec : audio?.codec,
    bitrate: transcoding
        ? (format == FinampTranscodingStreamingFormat.flacFragmentedMp4 ? null : settings.transcodeBitrate)
        : audio?.bitRate ?? source?.bitrate,
    sampleRate: transcoding ? format.sampleRate : audio?.sampleRate,
    bitDepth: transcoding ? (format.lossless ? source?.mediaStreams.firstOrNull?.bitDepth : null) : audio?.bitDepth,
    size: transcoding ? null : source?.size,
    people: metadata?.people ?? item.people,
    speed: GetIt.instance<QueueService>().playbackSpeed,
    volume: settings.currentVolume,
    gain: includeGain ? getGainForCurrentPlayback(current.item, item) : null,
  );
}
