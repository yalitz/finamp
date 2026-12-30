import SwiftUI

// Whose library the pages show: the phone's account, and the source (the iPhone, or the watch itself).
@Observable
final class AccountStore {
    static let shared = AccountStore()

    // nil until reported; empty means logged out.
    private(set) var account = UserDefaults.standard.string(forKey: "account")

    var isLoggedOut: Bool { account == "" }

    // Counts changes of what the pages show: another account, or another source (the iPhone, or the watch itself).
    // Each page starts over in place when it changes: back to its first screen, loading afresh, nothing of the one
    // before kept. The pages are never rebuilt for it: a change often comes from a sheet over them (Settings, the
    // sign-in, the Output sheet), and rebuilding the pages under a sheet closes it and leaves Home's list laid out
    // under its top buttons.
    private(set) var source = 0

    func sourceChanged() {
        PhoneConnection.shared.sourceChanged()
        QuickAction.cached = nil
        FavoriteState.shared.reset()
        NowPlayingStore.shared.sourceChanged()
        source += 1
    }

    func apply(_ value: Any?) {
        guard let new = value as? String, new != account else { return }
        let hadAccount = account != nil
        account = new
        UserDefaults.standard.set(new, forKey: "account")
        // Preserve data on first account discovery, but always clear on logout.
        guard hadAccount || new.isEmpty else { return }
        ArtworkStore.shared.removeAll()
        sourceChanged()
    }
}
