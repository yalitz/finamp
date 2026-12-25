import Foundation

// Watch Mode plays local downloads. With it off, the watch controls Finamp on the iPhone.
@Observable
final class WatchMode {
    static let shared = WatchMode()

    private(set) var isOn: Bool
    private(set) var config: WatchModeConfig?

    // The choice, kept across launches.
    nonisolated static let onKey = "watchModeOn"
    // The log reads the mode off the main actor.
    nonisolated static var isOnNow: Bool { onLock.withLock { onNow } }
    nonisolated private static let onLock = NSLock()
    nonisolated(unsafe) private static var onNow = UserDefaults.standard.bool(forKey: onKey)
    private static let configKey = "watchModeConfig"
    private static let ownerKey = "watchModeOwner"

    private init() {
        config = UserDefaults.standard.data(forKey: Self.configKey)
            .flatMap { try? JSONDecoder().decode(WatchModeConfig.self, from: $0) }
        isOn = UserDefaults.standard.bool(forKey: Self.onKey)
        Self.onLock.withLock { Self.onNow = isOn }
    }

    func resume() {
        if isOn { turnOn() } else { RemoteLibraryOptions.shared.show() }
    }

    func turnOn() {
        if config == nil { keep(Self.defaultConfig) }
        setOn(true)
        reloadPages()
    }

    func turnOff() {
        guard isOn else { return }
        setOn(false)
        WatchModeHelper.shared.stop()
        // The library shows Remote Mode's own choices again.
        RemoteLibraryOptions.shared.show()
        AccountStore.shared.sourceChanged()
        PhoneConnection.shared.takePhoneState()
        // The remote's Playback shows what Finamp plays (nothing to ask while Finamp is signed out).
        if !AccountStore.shared.isLoggedOut { Task { try? await PhoneConnection.shared.refreshNowPlaying() } }
        // Downloads waiting for Remote: the iPhone fetches and sends them.
        DownloadStore.shared.resumeQueued()
    }

    // The account the downloads belong to (`rememberOwner`), none before the first.
    var owner: String? { UserDefaults.standard.string(forKey: Self.ownerKey) }

    func rememberOwner(_ account: String) {
        guard UserDefaults.standard.string(forKey: Self.ownerKey) == nil else { return }
        UserDefaults.standard.set(account, forKey: Self.ownerKey)
    }

    // Logging out leaves finished downloads available, but stops pending transfers.
    // A different account cannot inherit them.
    func phoneAccount(_ account: String) {
        if account.isEmpty {
            // Signed in until now (`AccountStore` still has the account before this one): said on the watch once, when
            // it holds downloads, so the change isn't found later as downloads that stopped.
            let signedOut = !(AccountStore.shared.account ?? "").isEmpty
            DownloadStore.shared.cancelPending()
            if signedOut, DownloadStore.shared.hasDownloads {
                PhoneMessage.shared.text = String(localized: "Finamp on your iPhone signed out. Downloads still in progress stopped; what is already on this watch still plays in Watch Mode.")
            }
        } else {
            dropData(unlessOwnedBy: account)
        }
    }

    private func dropData(unlessOwnedBy account: String) {
        guard let owner = UserDefaults.standard.string(forKey: Self.ownerKey), owner != account else { return }
        WatchLog.info("watch mode: another account; deleting the downloads of the one before")
        DownloadStore.shared.deleteAll()
        WatchModeHelper.shared.forget()
        UserDefaults.standard.removeObject(forKey: Self.ownerKey)
    }

    func reloadPages() {
        AccountStore.shared.sourceChanged()
        WatchModeHelper.shared.start()
    }

    func setListOptions(_ config: WatchModeConfig) {
        keep(config)
    }

    private func setOn(_ on: Bool) {
        let changed = on != isOn
        if changed, on {
            WatchLog.info("switched to Watch Mode")
            WatchLog.shared.flush()
        }
        isOn = on
        Self.onLock.withLock { Self.onNow = on }
        if changed { PhoneConnection.shared.forgetUpdateTimes() }
        UserDefaults.standard.set(on, forKey: Self.onKey)
        if changed, !on {
            WatchLog.info("switched to Remote")
            WatchLog.shared.flush()
        }
    }

    private func keep(_ config: WatchModeConfig) {
        self.config = config
        UserDefaults.standard.set(try? JSONEncoder().encode(config), forKey: Self.configKey)
    }

    // Finamp: `lib/models/finamp_models.dart`, `DefaultSettings` (`artistItemSectionsOrder`, `onlyShowFavorites`,
    // `defaultArtistType`, `trackShuffleItemCount`), `FinampSettings.getTabSortBy`, `FinampSettings.getSortOrder`
    private static var defaultConfig: WatchModeConfig {
        let byName = WatchModeConfig.Sort(by: "SortName", order: "Ascending")
        return WatchModeConfig(
            sort: [
                "albums": byName, "tracks": WatchModeConfig.Sort(by: "Name", order: "Ascending"),
                "artists": byName, "playlists": byName,
            ],
            artistAlbumsSort: WatchModeConfig.Sort(by: "PremiereDate,SortName", order: "Ascending"),
            albumArtists: true, onlyFavorites: false, artistSections: ["albums", "appearsOn"],
            shuffleCount: 250
        )
    }
}
