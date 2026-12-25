import SwiftUI
import WatchConnectivity
import WatchKit

@main
struct FinampWatchApp: App {
    // What watchOS tells only an app delegate: that it brought the app to the front (`FinampWatchDelegate`).
    @WKApplicationDelegateAdaptor(FinampWatchDelegate.self) private var delegate

    init() {
        PhoneConnection.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // Text follows Text Size up to `TextSize.largest`.
                .dynamicTypeSize(...TextSize.largest)
                // Every switch in one colour (`FinampSwitchStyle`), sheets included.
                .toggleStyle(FinampSwitchStyle())
        }
        // Data the iPhone sent while the app was closed is taken in then, not at the next open.
        .backgroundTask(.watchConnectivity) { await PhoneConnection.shared.takePendingContent() }
    }
}

// When Finamp starts playing on the iPhone, watchOS brings this app to the front (its auto-launch for audio apps,
// "until the user pauses the audio or exits") and says so only here. Playback then shows what plays (`ContentView`), as
// watchOS's own Now Playing would; a resumed app would otherwise stay on the page it was left on.
final class FinampWatchDelegate: NSObject, WKApplicationDelegate {
    func handleRemoteNowPlayingActivity() {
        WatchLog.info("brought to the front: Finamp plays on the iPhone")
        RemoteNowPlaying.shared.broughtToFront += 1
    }
}

// The times watchOS brought the app to the front for Finamp's playback on the iPhone (`FinampWatchDelegate`).
@Observable
final class RemoteNowPlaying {
    static let shared = RemoteNowPlaying()
    var broughtToFront = 0
}
