part of '../watch_helper.dart';

// The native bridge uses Finamp's translations for the errors it sends to the watch.
void _setupWatchTexts() {
  WidgetsBinding.instance.addObserver(_watchTextsObserver);
  GetIt.instance<ProviderContainer>().listen(finampSettingsProvider.locale, (_, _) => _watchTextsObserver.schedule());
  _watchTextsObserver.schedule();
}

final _watchTextsObserver = _WatchTextsObserver();

class _WatchTextsObserver with WidgetsBindingObserver {
  bool _scheduled = false;

  // Sent at once with the localizations known now (frames don't run while Finamp is in the background), and again
  // after the next frame, once MaterialApp has applied a new locale.
  void schedule() {
    _sendWatchTexts();
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      _sendWatchTexts();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeLocales(List<Locale>? locales) => schedule();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) schedule();
  }
}

void _sendWatchTexts() {
  final l10n = GlobalSnackbar.requireL10n;
  // The bridge fills these tokens with the HTTP status or size limit when a download fails.
  final texts = {
    'watchDifferentAccount': l10n.watchDifferentAccount,
    'watchActionFailed': l10n.watchActionFailed,
    'watchUpdateFinamp': l10n.watchUpdateFinamp,
    'watchLogIn': l10n.watchLogIn,
    'watchServerRefused': l10n.watchServerRefused('{status}'),
    'watchFileNotFound': l10n.watchFileNotFound,
    'watchServerProblem': l10n.watchServerProblem('{status}'),
    'watchServerError': l10n.watchServerError('{status}'),
    'watchFileTooLarge': l10n.watchFileTooLarge('{mb}'),
    'watchFileNotKept': l10n.watchFileNotKept,
    'watchFileOutsideServer': l10n.watchFileOutsideServer,
    'watchDownloadWifiOnly': l10n.watchDownloadWifiOnly,
    'watchServerUnreachable': l10n.watchServerUnreachable,
    'watchFileNotSent': l10n.watchFileNotSent,
    'watchServerSilent': l10n.watchServerSilent,
    'watchTransferSilent': l10n.watchTransferSilent,
  };
  unawaited(
    _watchChannel.invokeMethod<void>('watchTexts', texts).catchError((Object error) {
      _logger.warning("Couldn't send the watch's translated texts to the bridge: $error");
    }),
  );
}
