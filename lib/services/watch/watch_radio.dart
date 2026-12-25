part of '../watch_helper.dart';

// Finamp's radio, on the queue page's radio button: whether it is on, in which mode, and whether it can run. The
// button turns it on and off (`control` `toggleRadio`), in the mode chosen on the phone.
final _radioFeature = _WatchFeature(
  follow: (container) => [
    container.listen(finampSettingsProvider.radioEnabled, (_, _) => _scheduleNowPlayingPush()).close,
    container.listen(finampSettingsProvider.radioMode, (_, _) => _scheduleNowPlayingPush()).close,
    container.listen(currentRadioAvailabilityStatusProvider, (_, _) => _scheduleNowPlayingPush()).close,
  ],
  nowPlaying: (current) => current == null
      ? const <String, Object>{}
      : {
          'radio': FinampSettingsHelper.finampSettings.radioEnabled,
          // For the button's icon while radio is on.
          'radioMode': FinampSettingsHelper.finampSettings.radioMode.name,
          // The button takes the track's colour only when radio can run.
          'radioAvailable': GetIt.instance<ProviderContainer>()
              .read(currentRadioAvailabilityStatusProvider)
              .isAvailable,
        },
);
