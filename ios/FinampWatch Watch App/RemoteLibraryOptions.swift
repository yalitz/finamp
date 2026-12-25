import Foundation

// Remote Mode's library choices, kept on the watch: each library tab's sort and order, the Favorites and Downloaded
// filters, and the Artists tab's switch (Album Artists or Performing Artists). The settings are the watch's own: Finamp's
// on the iPhone are neither read nor written for them. The library shows these (`LibraryFilterStore`,
// `PhoneSettings.albumArtists`), and every request to the phone carries them (`library`, watch_protocol.md), so the
// phone lists by them. Watch Mode keeps its own (`WatchModeConfig`), and each mode keeps its choices when the other
// is used.
@MainActor
final class RemoteLibraryOptions {
    static let shared = RemoteLibraryOptions()

    private struct Sort: Codable {
        var sortBy: String
        var sortOrder: String
    }

    private struct Saved: Codable {
        var tabs: [String: Sort] = [:]
        var favorites = false
        var downloaded = false
        var albumArtists = true
    }

    private static let key = "remoteLibraryOptions"
    private var saved: Saved {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Self.key) }
    }

    private init() {
        saved = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    // What every request to the phone carries.
    var sent: [String: Any] {
        [
            "tabs": saved.tabs.mapValues { ["sortBy": $0.sortBy, "sortOrder": $0.sortOrder] },
            "favorites": saved.favorites, "downloaded": saved.downloaded, "albumArtists": saved.albumArtists,
        ]
    }

    // The library shows them: at launch in Remote Mode, and on coming back from Watch Mode.
    func show() {
        LibraryFilterStore.shared.showOwn(
            favorites: saved.favorites, downloaded: saved.downloaded,
            sorts: saved.tabs.mapValues { ($0.sortBy, $0.sortOrder) }
        )
        PhoneSettings.shared.albumArtists = saved.albumArtists
    }

    // A tab's sort or order, or a filter, chosen on the watch. The Downloads tab has no sort of its own.
    func set(_ type: String, sortBy: String? = nil, sortOrder: String? = nil, favorites: Bool? = nil,
             downloaded: Bool? = nil) {
        if type != "downloads", sortBy != nil || sortOrder != nil {
            let kept = saved.tabs[type] ?? Sort(sortBy: WatchSortBy.sortName.rawValue,
                                                sortOrder: WatchSortOrder.ascending.rawValue)
            saved.tabs[type] = Sort(sortBy: sortBy ?? kept.sortBy, sortOrder: sortOrder ?? kept.sortOrder)
        }
        if let favorites { saved.favorites = favorites }
        if let downloaded { saved.downloaded = downloaded }
        show()
    }

    // The Artists tab's switch.
    func setAlbumArtists(_ albumArtists: Bool) {
        saved.albumArtists = albumArtists
        show()
    }
}
