part of '../watch_helper.dart';

// Finamp's accent colour on the watch (controlled by Settings → Layout → Accent Colors on the watch): its dark
// scheme, which the watch draws its accent, backgrounds and text with when the switch is on, and whether Finamp's icon
// is monochrome (Finamp's Monochrome Icon, which the watch's logo follows: no switch of its own). With them Finamp's
// Enable Vibration, which the watch's haptics follow (no switch of their own either).
final _accentFeature = _WatchFeature(
  follow: (container) => [
    container.listen(finampSettingsProvider.accentColor, (_, _) => _pushAccent(), fireImmediately: true).close,
    container.listen(finampSettingsProvider.systemAccentColor, (_, _) => _pushAccent()).close,
    container.listen(finampSettingsProvider.useSystemAccentColor, (_, _) => _pushAccent()).close,
    container.listen(finampSettingsProvider.amoledTheme, (_, _) => _pushAccent()).close,
    container.listen(finampSettingsProvider.useMonochromeIcon, (_, _) => _pushAccent()).close,
    container.listen(finampSettingsProvider.enableVibration, (_, _) => _pushAccent()).close,
  ],
);

void _pushAccent() => _pushIfChanged('accent', _watchAccent());

// The watch uses Finamp's dark scheme for both its pages and the system controls on them.
// Finamp: `lib/color_schemes.g.dart`, `getColorScheme`
Map<String, Object> _watchAccent() {
  final settings = FinampSettingsHelper.finampSettings;
  final seed = settings.useSystemAccentColor ? settings.systemAccentColor : settings.accentColor;
  final scheme = getColorScheme(seed, ui.Brightness.dark, settings.amoledTheme);
  return {
    // Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
    'useMonochromeIcon': settings.useMonochromeIcon,
    // Finamp: `lib/services/feedback_helper.dart`, `FeedbackHelper.feedback`
    'enableVibration': settings.enableVibration,
    'usesCustomAccent': settings.useSystemAccentColor || settings.accentColor != null,
    // The accent Finamp's settings show (its code, or Default without one), for the watch's Settings.
    // Finamp: `lib/components/LayoutSettingsScreen/accent_color_selector.dart`, `AccentColorSelector.build`
    'accentColor': ?seed?.toARGB32(),
    'dark': {
      'primary': scheme.primary.toARGB32(),
      'onPrimary': scheme.onPrimary.toARGB32(),
      // Finamp's floating buttons: Material's primary container.
      'primaryContainer': scheme.primaryContainer.toARGB32(),
      'onPrimaryContainer': scheme.onPrimaryContainer.toARGB32(),
      'surface': scheme.surface.toARGB32(),
      'onSurface': scheme.onSurface.toARGB32(),
      'onSurfaceVariant': scheme.onSurfaceVariant.toARGB32(),
    },
  };
}
