import Foundation
import Observation

// The favourites Finamp changed since the rows were sent, so liking an item on the phone updates the watch too. The
// phone pushes every change, from the phone or the watch (`favorites`, `watch_favorite.dart`), and
// every card, Home tile and page header shows it over the row's own flag (`LibraryItem.liveFavorite`). Playback's heart
// changes Finamp's state, so its change comes back the same way. Empty after a change of source (`reset`).
@Observable
final class FavoriteState {
    static let shared = FavoriteState()

    private(set) var changed: [String: Bool] = [:]

    func applyPushed(_ value: Any?) {
        guard let pushed = value as? [String: Bool], pushed != changed else { return }
        let newest = pushed.filter { changed[$0.key] != $0.value }
        // Counts only: the keys are item IDs, which the log never holds (WatchLog.swift).
        WatchLog.info("favorites pushed: \(pushed.count), changed \(newest.count) (\(newest.values.filter { $0 }.count) liked)")
        changed = pushed
    }

    // Another source (Watch Mode, Remote, another account): its own items' flags until its own changes come. Back in
    // Remote, the phone's context brings its changes again (`takePhoneState`).
    func reset() {
        changed = [:]
    }
}

extension LibraryItem {
    // The heart to show: Finamp's latest change, else what the row said when it was sent.
    var liveFavorite: Bool { FavoriteState.shared.changed[id] ?? favorite }
}
