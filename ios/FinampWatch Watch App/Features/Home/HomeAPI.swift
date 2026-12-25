import Foundation

// The Home page and Finamp's quick actions.
extension PhoneConnection {
    func home(quiet: Bool = false, preload: Bool = false) async throws -> HomeSections {
        guard let sections = try await request("home", [:], quiet: quiet, priority: preload ? .background : .page)["result"] as? [String: Any] else { throw PhoneError.unexpectedReply }
        let actions = ((sections["actions"] as? [[String: Any]]) ?? []).compactMap(QuickAction.decode)
        return HomeSections(
            recent: Self.items(from: sections["recent"]),
            newAlbums: Self.items(from: sections["newAlbums"]),
            actions: actions
        )
    }

    // The phone checks the action name against its current index after reordering.
    func runQuickAction(_ index: Int, action: String) async throws {
        _ = try await request("quickAction", ["index": index, "action": action])
    }

    // A quick action started from the watch face (the Finamp Quick Action complication), run as Home runs it: by its
    // place on Finamp's Home, looked up in the actions Home last showed, or asked for when it isn't among them.
    func runQuickAction(named action: String) async throws {
        var actions = QuickAction.cached ?? []
        if !actions.contains(where: { $0.action == action }) { actions = try await home(quiet: true).actions }
        guard let found = actions.first(where: { $0.action == action }) else {
            throw PhoneError.phone(String(localized: "This quick action isn't on Finamp's Home."))
        }
        try await runQuickAction(found.index, action: found.action)
    }
}
