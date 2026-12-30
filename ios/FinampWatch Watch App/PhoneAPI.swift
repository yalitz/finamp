import Foundation

// Typed watch → phone endpoints, built over `PhoneConnection.request`.
extension PhoneConnection {
    // Byte limits and filters can shorten a page. The phone's hasMore says whether to continue.
    // Cached pages refresh quietly. Later pages prefetch as the end approaches.
    // The phone's most rows per request (`_defaultPageSize`, `lib/services/watch_helper.dart`), not Finamp's own page
    // of 100 (`lib/services/music_screen_provider.dart`, `musicScreenPageSize`).
    func list(
        _ type: String, parentId: String? = nil, offset: Int = 0, limit: Int = 50, quiet: Bool = false,
        letter: String? = nil, search: String? = nil, unplayed: Bool = false,
        genreID: String? = nil, performerID: String = "", onWatch: Bool = false
    ) async throws -> ListPage {
        var args: [String: Any] = ["type": type, "offset": offset, "limit": limit]
        if let parentId { args["parentId"] = parentId }
        if let letter { args["letter"] = letter }
        if let search, !search.isEmpty { args["search"] = search }
        if unplayed { args["unplayed"] = true }
        if let genreID { args["genreId"] = genreID }
        if !performerID.isEmpty { args["performerId"] = performerID }
        // `onWatch`: the Downloads tab's This Watch, answered by the watch's own downloads (`WatchModeHelper`).
        let reply = try await request("list", args, quiet: quiet || offset > 0, onWatch: onWatch,
                                      priority: offset > 0 ? .background : .page)
        return try Self.listPage(reply["result"])
    }

    // An artist's two sections are ordinary list pages, each with its own offset and end.
    private static func listPage(_ value: Any?) throws -> ListPage {
        guard let reply = value as? [String: Any],
              let rows = reply["items"] as? [[String: Any]], let hasMore = reply["hasMore"] as? Bool else {
            throw PhoneError.unexpectedReply
        }
        // Watch Mode's options for a tab, answered by `WatchModeHelper`.
        // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `TrackingSortAndFilterController._getValue`
        return ListPage(
            items: Self.items(from: rows), hasMore: hasMore, nextOffset: reply["nextOffset"] as? Int,
            options: (reply["options"] as? [String: Any]).map { Self.decodeListOptions($0) },
            total: reply["total"] as? Int,
            counts: DownloadCounts(reply["stats"]),
            performerIndex: reply["performerIndex"] as? Int
        )
    }

    // The Artists tab's switch ("Album Artists" / "Performing Artists") and the library's other choices are the
    // watch's own, never written to Finamp's settings: Remote keeps them itself (`RemoteLibraryOptions`) and sends
    // them with each list request; Watch Mode answers them (`WatchModeHelper`).
    func setSetting(_ name: String, _ enabled: Bool) async throws {
        guard WatchMode.shared.isOn else {
            guard name == "albumArtists" else { throw PhoneError.unexpectedReply }
            RemoteLibraryOptions.shared.setAlbumArtists(enabled)
            return
        }
        _ = try await WatchModeHelper.shared.handle("setSetting", ["name": name, "enabled": enabled])
    }

    // Watch Mode's per tab sort and library filters (Remote Mode's: `LibraryFilterStore.updateOptions`).
    // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`,
    // `TrackingSortAndFilterController._updateConfiguration`
    func setListOptions(
        _ type: String, sortBy: String? = nil, sortOrder: String? = nil,
        favorites: Bool? = nil, downloaded: Bool? = nil
    ) async throws -> LibraryListOptions {
        var args: [String: Any] = ["type": type]
        if let sortBy { args["sortBy"] = sortBy }
        if let sortOrder { args["sortOrder"] = sortOrder }
        if let favorites { args["favorites"] = favorites }
        if let downloaded { args["downloaded"] = downloaded }
        guard let reply = try await WatchModeHelper.shared.handle("setListOptions", args)["result"] as? [String: Any] else {
            throw PhoneError.unexpectedReply
        }
        return Self.decodeListOptions(reply)
    }

    private static func decodeListOptions(_ reply: [String: Any]) -> LibraryListOptions {
        LibraryListOptions(
            sortBy: reply["sortBy"] as? String ?? "sortName",
            sortOrder: reply["sortOrder"] as? String ?? "ascending",
            favorites: reply["favorites"] as? Bool ?? false,
            downloaded: reply["downloaded"] as? Bool ?? false,
            showDownloadsWithUnknownLibrary: reply["showDownloadsWithUnknownLibrary"] as? Bool
        )
    }

    func refreshNowPlaying() async throws {
        if let state = try await request("nowPlaying", [:])["result"] as? [String: Any] {
            NowPlayingStore.shared.update(from: state)
        }
    }

    func control(_ action: String) async throws {
        _ = try await request("control", ["action": action])
    }


    // False when the phone dropped it: `queueEntry` is no longer playing.
    func seek(to position: Double, in queueEntry: String) async throws -> Bool {
        try await request("seek", ["position": position, "queueEntryId": queueEntry])["result"] as? Bool ?? true
    }

    // `offset` skips entries to reach the rest of the queue after a long Next Up.
    func queue(quiet: Bool = false, offset: Int = 0, preload: Bool = false) async throws -> [LibraryItem] {
        Self.items(from: try await request("queue", offset > 0 ? ["offset": offset] : [:], quiet: quiet || offset > 0, priority: preload ? .background : .page)["result"])
    }

    // Return the phone's authoritative state for optimistic UI updates.
    func setFavorite(_ id: String, _ favorite: Bool) async throws -> Bool {
        guard let result = try await request("favorite", ["id": id, "favorite": favorite])["result"] as? Bool else {
            throw PhoneError.unexpectedReply
        }
        return result
    }

    // Both first pages and the counts come from one reading of the artist's albums.
    func artistPage(_ id: String) async throws -> (info: ArtistInfo, albums: ListPage, appearsOn: ListPage) {
        guard let reply = try await request("artistPage", ["id": id])["result"] as? [String: Any] else {
            throw PhoneError.unexpectedReply
        }
        let albums = try Self.listPage(reply["albumPage"])
        let appearsOn = try Self.listPage(reply["appearsOnPage"])
        return (Self.artistInfo(reply), albums, appearsOn)
    }

    static func artistInfo(_ reply: [String: Any]) -> ArtistInfo {
        return ArtistInfo(
            tracks: reply["tracks"] as? Int ?? 0,
            albums: reply["albums"] as? Int ?? 0,
            artists: reply["artists"] as? Int ?? 0,
            sections: reply["sections"] as? [String] ?? ["albums", "appearsOn"],
            genreItems: Self.items(from: reply["genreItems"]),
            favorite: reply["favorite"] as? Bool ?? false
        )
    }

    func skipTo(id: String) async throws {
        _ = try await request("control", ["action": "skipTo", "id": id])
    }

    func play(
        _ type: String,
        parentId: String? = nil,
        startId: String? = nil,
        shuffle: Bool = false,
        extra: [String: Any] = [:]
    ) async throws {
        var args: [String: Any] = extra.merging(["type": type, "shuffle": shuffle]) { _, new in new }
        if let parentId { args["parentId"] = parentId }
        if let startId { args["startId"] = startId }
        _ = try await request("play", args)
    }

    // Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `PlayPlaybackAction.build`
    func playMenuItem(_ id: String, shuffle: Bool = false, albumShuffle: Bool = false) async throws {
        try await play("item", shuffle: shuffle, extra: ["id": id, "albumShuffle": albumShuffle])
    }


    // One item's row, e.g. the playing track's album before Playback opens its page.
    func item(_ id: String) async throws -> LibraryItem {
        guard let item = Self.item(from: try await request("item", ["id": id], quiet: true)["result"]) else {
            throw PhoneError.unexpectedReply
        }
        return item
    }

    // One row the phone sent inside another answer (the menu state's track).
    static func item(from row: Any?) -> LibraryItem? { items(from: [row].compactMap { $0 }).first }

    static func items(from rows: Any?) -> [LibraryItem] {
        ((rows as? [[String: Any]]) ?? []).compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            let item = LibraryItem(
                id: id,
                name: row["name"] as? String ?? "",
                subtitle: row["subtitle"] as? String ?? "",
                artworkKey: row["artworkKey"] as? String ?? "",
                kind: row["kind"] as? String ?? "",
                duration: row["duration"] as? Double ?? 0,
                year: row["year"] as? Int ?? 0,
                releaseDate: row["releaseDate"] as? String ?? "",
                trackCount: row["trackCount"] as? Int ?? 0,
                blurHash: row["blurHash"] as? String ?? "",
                artistID: row["artistId"] as? String ?? "",
                downloaded: row["downloaded"] as? Bool ?? false,
                downloadLocked: row["downloadLocked"] as? Bool ?? false,
                onDevice: row["onDevice"] as? Bool ?? false,
                downloadSize: (row["downloadSize"] as? NSNumber)?.int64Value ?? 0,
                downloadFormat: row["downloadFormat"] as? String ?? "",
                downloading: row["downloading"] as? Bool ?? false,
                downloadFailed: row["downloadFailed"] as? Bool ?? false,
                favorite: row["favorite"] as? Bool ?? false,
                artists: LibraryItem.artists(from: row["artists"]),
                queueEntryID: row["entryId"] as? String ?? "",
                playlistEntryID: row["playlistEntryId"] as? String ?? "",
                album: row["album"] as? String ?? "",
                albumID: row["albumId"] as? String ?? "",
                genreItems: items(from: row["genreItems"])
            )
            // Library and queue rows arrive before a menu can open. Seed the same cache as the playing push.
            ArtworkStore.shared.remember(row: row, for: item)
            return item
        }
    }

    func playTracks(index: Int, startId: String, letter: String? = nil, search: String? = nil,
                    unplayed: Bool = false, genreID: String? = nil) async throws {
        var args: [String: Any] = ["type": "tracks", "index": index, "startId": startId]
        if let letter { args["letter"] = letter }
        if let search, !search.isEmpty { args["search"] = search }
        if unplayed { args["unplayed"] = true }
        if let genreID { args["genreId"] = genreID }
        _ = try await request("play", args)
    }

    // Keys are <id>-<size>; absent from both covers and missing means retry for a picture.
    // Carry the picture's own identity (`artworkKey`, `blurHash`) so the phone never resolves covers through a
    // cached item copy (`_sentItems`) that another path could overwrite.
    struct ArtworkAsk {
        let id: String
        let size: Int
        let artworkKey: String
        let blurHash: String
        // Colours only: the watch keeps the BlurHash's palette and wants the picture's own.
        var upgrade = false
    }

    // Quiet: a cover or its colours never turn the activity sign or mark the link failed. The cover's own placeholder
    // (BlurHash, or none) is its loading state, and `ArtworkStore` retries what fails.
    func artworks(_ requests: [ArtworkAsk], colorsOnly: Bool = false, priority: Priority? = nil) async throws
        -> (covers: [String: Data], colors: [String: [String: Any]], missing: Set<String>) {
        let items = requests.map { request in
            var item: [String: Any] = ["id": request.id, "size": request.size]
            if !request.artworkKey.isEmpty { item["artworkKey"] = request.artworkKey }
            if !request.blurHash.isEmpty { item["blurHash"] = request.blurHash }
            if colorsOnly { item["colorsOnly"] = true }
            if request.upgrade { item["upgrade"] = true }
            return item
        }
        let reply = try await request("artworks", ["items": items], quiet: true, priority: priority ?? (colorsOnly ? .colors : .cover))
        return (reply["artworks"] as? [String: Data] ?? [:], reply["colors"] as? [String: [String: Any]] ?? [:],
                Set(reply["missing"] as? [String] ?? []))
    }

}
