import Foundation

// Downloads to the watch.
extension PhoneConnection {
    // `kbps`: the bitrate chosen on the watch (Download to Watch's question); nil for the original files.
    func watchDownload(_ id: String, offer: String?, offset: Int, kbps: Int?) async throws -> [String: Any] {
        var args: [String: Any] = ["id": id, "offset": offset]
        args["offer"] = offer
        args["kbps"] = kbps
        guard let page = try await request("watchDownload", args)["result"] as? [String: Any] else {
            throw PhoneError.unexpectedReply
        }
        return page
    }
}
