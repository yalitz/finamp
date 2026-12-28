# Finamp for Apple Watch

Where to start reading the watch app and the iPhone code that serves it. The message format between the two is in
[`../watch_protocol.md`](../watch_protocol.md).

## What it is

A watchOS app with two modes:

- **Remote** (the default): the watch is a remote for Finamp on the iPhone. It shows Finamp's library, queue and now
  playing, and every action is carried out by Finamp on the iPhone. The watch never connects to the server itself;
  covers too come through the iPhone.
- **Watch Mode**: the watch plays music downloaded to it, with no iPhone needed. Downloads are started from Remote;
  the iPhone fetches the audio and covers from Jellyfin and sends them to the watch over WatchConnectivity
  (`watchFile`, `WatchFileRelay` in `WatchBridge.swift`).

## Where the code is

| Part | Where | Language |
|---|---|---|
| The watch app | `ios/FinampWatch Watch App/` | Swift, SwiftUI |
| The complication | `ios/FinampWatch Complication/` | Swift |
| The iPhone's end of the connection | `ios/Runner/WatchBridge.swift` | Swift |
| Finamp's side | `lib/services/watch_helper.dart`, with `watch/*.dart` parts | Dart |

Finamp's own files the PR changes:

- `lib/main.dart`: the import, `WatchHandler.stateObserver` beside Finamp's own provider observer, and
  `WatchHandler.setup()`.
- `ios/Runner/AppDelegate.swift`: one call, `setupWatchChannel()`.
- `ios/Runner.xcodeproj/project.pbxproj`: the watch app and complication targets and the "Embed Watch Content" phase.
  The project uses `objectVersion` 70. The watch app uses watchOS 26 APIs
  (behind `#available`, so it still runs on watchOS 10), which need the watchOS 26 SDK to compile: Xcode 26 or later.
  Runner embeds the watch app, so building Finamp for iOS needs Xcode 26 too. (The watch targets also use Swift 6.2's
  MainActor default isolation, from Xcode 26. App Store uploads need the current SDK anyway, under Apple's yearly SDK
  requirement.)
- `pubspec.yaml`: adds `image` (decoding covers on the CPU while the iPhone is locked, when iOS gives Finamp no GPU).
- `pubspec.lock`: `image` listed as a direct dependency (it was already there as a transitive one).
- `lib/l10n/app_en.arb`: the English of the texts the phone sends the watch (keys starting with `watch`, and a few
  general ones such as `unknownItem`), translated through Finamp's usual process; the other languages fall back to
  English until translated.
- `ios/FinampWatch Watch App/Localizable.xcstrings`: the watch's own interface texts (English source). If
  Finamp's Weblate supports Apple String Catalogs, this file can be its own component; otherwise `xcodebuild
  -exportLocalizations` writes XLIFF, which Weblate supports, and `-importLocalizations` brings the translations back.
  Until then the watch shows them in English.
- `lib/services/theme_provider.dart`: two public functions (`rawThemeFromPalette`, `colorSchemeFromRawTheme`)
  share Finamp's cover colour recipe with the watch.

Five small pieces of Finamp's logic are copied rather than called, because Finamp's versions need a screen or live
inside one: the feature chips (`_features`), the genre counts (`_genreCount`), the queue source (`_queueSourcePage`),
a row's subtitle (`_subtitle`) and a download's file extension (`_watchExtension`). Each names its original
(`// Finamp: `lib/<file>.dart`, `name``).

## Copying Finamp's logic

Never write logic Finamp already has. Before adding anything that decides what the user sees (what is listed, sorted,
filtered, counted or labelled, when something plays, retries or fails), search Finamp's own code: `lib/` outside
`lib/services/watch*`, and `ios/Runner` outside `WatchBridge.swift`.

- On the phone, call Finamp's provider or function.
- On the watch (Swift can't call Dart), copy it faithfully and say where it comes from on the line above:
  `// Finamp: `lib/<file>.dart`, `Class.method``, or a text's key: `// Finamp: `lib/l10n/app_en.arb`, `key``.
  Name the function, class, field or key, never a line number: line numbers move whenever Finamp changes.
- A deliberate difference, or a rule Finamp has no counterpart for (watchOS layout, the crown, WatchConnectivity,
  the watch's own downloads and player), says why in its comment.

`test/test_watch_citations.sh` checks that every cited file exists and still has the names cited after it. After Finamp
changes, `--since <commit>` lists the cited code that differs from that commit and the watch files that follow it.

## How a request travels

1. A page on the watch asks through `PhoneAPI.swift`, which calls `PhoneConnection.request` (`PhoneConnection.swift`).
2. `RequestScheduler.swift` orders requests by priority (pages before covers, covers before background work) and
   joins duplicates; every wait and timeout comes from `ConnectionPolicy.swift`.
3. WatchConnectivity carries the message to `WatchBridge.swift`. It answers `setSystemVolume`, `showOutputPicker`
   and `watchFile` natively. The first two have no login/account checks. `watchFile` has its own `starting`,
   `loggedOut` and `account` checks. Other requests go to Dart on `com.unicornsonlsd.finamp-ios/watch`.
4. `watch_helper.dart` checks login and the supplied account, then finds the request's handler: a core one, or a
   feature's (`_WatchFeature`, listed in `watch/watch_features.dart`). It calls Finamp's providers and services:
   `QueueService`, `JellyfinApiHelper`, `DownloadsService`, and the library and theme providers.
   It turns the result into plain values.
5. The answer goes back the same way.

Changes Finamp makes on its own (now playing, favourites, volume, cover colours) are pushed through the bridge.
Dart sends these pushes; the bridge adds native `systemVolume` from `AVAudioSession.outputVolume`.
The watch applies them in `PhoneConnection.apply`.

In Watch Mode, `WatchMode/WatchModeHelper.swift` answers a subset locally from `WatchMode/DownloadStore.swift`.
It handles library pages, search, home, items, genres, covers, playback, queue reads, the queue page's moves and
removals (`moveInQueue`, `removeFromQueue`) and output.
Local settings support `setListOptions` and `setSetting` for `albumArtists`.
Only `shuffleTracks` and `playRandomFavoriteItem` quick actions are supported. Controls support next, previous,
play, pause, skip, loop and playback order. Other methods and actions are refused as unavailable in Watch Mode.
`WatchMode/WatchPlayer.swift` plays the downloads.

## Finding things

- **A feature**: its own file on the phone (`lib/services/watch/watch_<feature>.dart`) and its own folder on the watch
  (`Features/<Name>/`). Registered Dart features attach through `_watchFeatures` in `watch_features.dart`.
  Core helpers such as `watch_downloads_info.dart` have direct callers; remove those references too.
- **Timings** (timeouts, retries, how long a status sign stays): `ConnectionPolicy.swift`, each with its reason.
- **Layout and Finamp's look** (sizes, cards, the press effect): `Layout.swift` and `CustomDesign/`.
- **Covers and their colours**: `Artwork.swift` on the watch; `watch/watch_artwork.dart` and `watch/watch_theme.dart`
  on the phone.
- **Logs**: `WatchLog.swift`. The watch keeps its own log and sends INFO and WARNING lines to Finamp's log,
  in Remote and in Watch Mode (they arrive once the iPhone is back).
- **Code taken from Finamp**: marked `// Finamp: `<file>`, `<name>`` (see "Copying Finamp's logic").

## Not in this PR

- **Plays in Watch Mode aren't reported to Jellyfin**, as Finamp's own offline playback isn't: Finamp keeps offline
  plays in its offline listen log (`OfflineListenLogHelper`). Adding the watch's plays to that log when it is back in
  reach of the iPhone is a natural follow-up.

## Tests

- `flutter test test/`: the Dart side, including `watch_protocol_test.dart`, which checks that the watch, the phone
  and `watch_protocol.md` list the same requests and pushes.
- Swift scripts (Swift 6.2, Xcode 26), each running one pure piece of the code under macOS Swift: the watch's cover
  store (`test/test_watch_artwork.sh`), request scheduler (`test_watch_requests.sh`) and downloads index
  (`test_watch_downloads.sh`); the iPhone's check of the addresses it fetches for the watch
  (`test_watch_file_access.sh`) and its pause for a call taken on another device (`test_watch_call_pause.sh`).
- `test/test_watch_citations.sh`: every `// Finamp:` citation names a file that exists and names in it that still do.
