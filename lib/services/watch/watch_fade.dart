part of '../watch_helper.dart';

// The ring round the watch's play button that follows Finamp's fade in and out.
final _fadeFeature = _WatchFeature(
  follow: (container) => [
    // A fade starting, turning (a press during it) or ending goes to the watch; in between, the watch draws it from
    // that alone (Finamp's fade is a straight line), so nothing is sent while it runs.
    GetIt.instance<MusicPlayerBackgroundTask>().fadeState.listen((fade) {
      if (fade.fadeDirection == _fadeDirection) return;
      _fadeDirection = fade.fadeDirection;
      _fadeFrom = fade.fadeVolume;
      _fadeAt = DateTime.now().millisecondsSinceEpoch / 1000;
      _scheduleNowPlayingPush();
    }).cancel,
    container.listen(finampSettingsProvider.audioFadeInDuration, (_, _) => _scheduleNowPlayingPush()).close,
    container.listen(finampSettingsProvider.audioFadeOutDuration, (_, _) => _scheduleNowPlayingPush()).close,
  ],
  nowPlaying: (current) => current == null
      ? const <String, Object>{}
      : {
          // Finamp's fade times (s, 0 when off) and the fade running, for the watch's ring round its play button.
          'fadeIn': FinampSettingsHelper.finampSettings.audioFadeInDuration.inMilliseconds / 1000,
          'fadeOut': FinampSettingsHelper.finampSettings.audioFadeOutDuration.inMilliseconds / 1000,
          if (_fadeDirection != FadeDirection.none)
            'fade': {
              'direction': _fadeDirection == FadeDirection.fadeIn ? 'in' : 'out',
              'from': _fadeFrom,
              'at': _fadeAt,
            },
        },
);

// Finamp's fade as now playing sends it: the direction of the fade running (none between fades), the volume it
// started or turned at, and when (phone clock, s). Taken when it starts, turns or ends.
FadeDirection _fadeDirection = FadeDirection.none;

double _fadeFrom = 0;

double _fadeAt = 0;
