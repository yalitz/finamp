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

    // Without an index (the watch face's quick action complications), the phone finds the action on Finamp's Home by name;
    // with one it checks the name, as the actions may have been reordered.
    func runQuickAction(_ action: String, at index: Int? = nil) async throws {
        var args: [String: Any] = ["action": action]
        args["index"] = index
        _ = try await request("quickAction", args)
    }
}
