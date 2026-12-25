import Foundation

// Search.
extension PhoneConnection {
    func search(_ query: String) async throws -> SearchResults {
        guard let sections = try await request("search", ["query": query])["result"] as? [String: Any] else { throw PhoneError.unexpectedReply }
        return SearchResults(
            artists: Self.items(from: sections["artists"]),
            performingArtists: Self.items(from: sections["performingArtists"]),
            albums: Self.items(from: sections["albums"]),
            playlists: Self.items(from: sections["playlists"]),
            genres: Self.items(from: sections["genres"]),
            tracks: Self.items(from: sections["tracks"])
        )
    }
}
