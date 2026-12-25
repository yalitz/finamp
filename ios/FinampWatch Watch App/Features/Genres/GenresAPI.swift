import Foundation

// The genre page's header.
extension PhoneConnection {
    // The genre page's counts, header and playback choices (artist pages use `artistPage`; menus use `item`).
    func genreInfo(_ id: String) async throws -> ArtistInfo {
        guard let reply = try await request("genreInfo", ["id": id])["result"] as? [String: Any] else {
            throw PhoneError.unexpectedReply
        }
        return Self.artistInfo(reply)
    }
}
