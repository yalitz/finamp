import Foundation

// A download's tracks, asked of the phone (`fetch`); the store keeps the files still needed by any download.
@MainActor
enum WatchDownloadSync {
    private struct DownloadPage: Decodable {
        struct Track: Decodable {
            let item: JFItem
            let url: URL
            let `extension`: String
            let features: [String]?
            @DownloadStore.ShortFeatures var shortFeatures: [[String: Any]]?
        }

        let collection: JFItem
        let tracks: [Track]
        let covers: [String: URL]
        let colors: [String: [String: Int64]]
        let requireWifiForDownloads: Bool?
        let total: Int
        let next: Int?
    }

    // A page carries its covers' colours, which have no time limit on the phone, as a file has none
    // (`_watchCoverColors`): an answer later than the usual wait (`PhoneError.noAnswer`) is asked for again and joins
    // the work still running there. A phone out of reach or not answering at all ends it, as any request.
    private static func page(
        _ itemID: String, transcode: Bool, offer: String?, offset: Int, kbps: Int?
    ) async throws -> [String: Any] {
        while true {
            try Task.checkCancellation()
            do {
                return try await PhoneConnection.shared.watchDownload(
                    itemID, transcode: transcode, offer: offer, offset: offset, kbps: kbps
                )
            } catch PhoneError.noAnswer {
                WatchLog.info("watchDownload: page at \(offset) still being made on the phone; asking again")
            }
        }
    }

    // The store gets the complete collection once, preserving the order and repeated tracks of a playlist.
    static func fetch(_ itemID: String, transcode: Bool, offer: String? = nil, kbps: Int? = nil) async throws {
        // Finamp: `lib/models/finamp_models.dart`, `FinampSettings.downloadTranscodingProfile`. Sync gets its profile
        // token with the first page.
        var offer = offer
        let source = AccountStore.shared.source
        var tracks: [DownloadStore.DownloadTrack] = []
        var covers: [String: URL] = [:]
        var colors: [String: DownloadStore.CoverColors] = [:]
        var total: Int?
        while true {
            let reply = try await page(itemID, transcode: transcode, offer: offer, offset: tracks.count, kbps: kbps)
            offer = reply["offer"] as? String ?? offer
            let data = try JSONSerialization.data(withJSONObject: reply)
            let page = try JSONDecoder().decode(DownloadPage.self, from: data)
            guard source == AccountStore.shared.source, !WatchMode.shared.isOn, page.collection.id == itemID,
                  total == nil || total == page.total else { throw PhoneError.unexpectedReply }
            total = page.total
            tracks += page.tracks.map { ($0.item, $0.url, $0.extension, $0.features, $0.shortFeatures) }
            covers.merge(page.covers) { _, new in new }
            for (id, palette) in page.colors {
                guard let color = palette["color"],
                      let primary = palette["coverPrimary"],
                      let secondary = palette["coverSecondary"] else { throw PhoneError.unexpectedReply }
                func optionalInt(_ key: String) -> Int? { palette[key].map { Int(truncatingIfNeeded: $0) } }
                // ARGB occupies all 32 bits. Preserve the bit pattern even on watches with a signed 32-bit Int.
                colors[id] = DownloadStore.CoverColors(
                    color: Int(truncatingIfNeeded: color),
                    primary: Int(truncatingIfNeeded: primary),
                    secondary: Int(truncatingIfNeeded: secondary),
                    onPrimary: optionalInt("onPrimary"),
                    background: optionalInt("background"),
                    surface: optionalInt("surface"),
                    onSurface: optionalInt("onSurface")
                )
            }
            if let next = page.next {
                guard !page.tracks.isEmpty, next == tracks.count, next < page.total else {
                    throw PhoneError.unexpectedReply
                }
            } else {
                guard tracks.count == page.total else { throw PhoneError.unexpectedReply }
                try DownloadStore.shared.download(
                    page.collection, tracks: tracks, covers: covers, colors: colors,
                    transcoded: transcode || kbps != nil, kbps: kbps,
                    requireWifiForDownloads: page.requireWifiForDownloads ?? true
                )
                return
            }
        }
    }
}
