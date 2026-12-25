import Foundation
import Security
import WatchConnectivity

// Earlier builds kept the server's login header in the Keychain for the iPhone's file fetches. The iPhone now adds it
// itself, so the watch keeps no credential: any item left from an earlier build is removed at launch.
private enum LegacyDownloadAuthorization {
    static func remove() {
        let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: "FinampWatch.downloads",
                                  kSecAttrAccount as String: "authorization"]
        let status = SecItemDelete(key as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            WatchLog.warning("downloads: could not remove an earlier build's stored login (\(status))")
        }
    }
}

// Tracks downloaded to the watch, with their covers and what the lists need to show them without the server. The
// iPhone fetches each file and sends it over (`watchFile`, `WatchFileRelay`), so transfers go on while the watch app
// is suspended or closed. The index (collections, their tracks in order, each track's item, states) is one JSON file,
// rewritten whole after every change (off the main actor, `IndexWriter`), so a kill mid-download leaves a consistent
// copy.
final class DownloadStore {
    static let shared = DownloadStore()

    // The cover's colours, ready to draw: playback tints (`color`, `primary`, `secondary`) and the menu palette
    // (`onPrimary`, `background`, `surface`, `onSurface`, absent only on older downloads).
    nonisolated struct CoverColors: Codable {
        var color, primary, secondary: Int
        var onPrimary, background, surface, onSurface: Int?

        var hasMenuPalette: Bool {
            onPrimary != nil && background != nil && surface != nil && onSurface != nil
        }

        var menuDictionary: [String: Any]? {
            guard let onPrimary, let background, let surface, let onSurface else { return nil }
            // The phone's menu colours (`_menuColors`), the cover's own two included.
            return [
                "coverPrimary": primary,
                "coverSecondary": secondary,
                "color": color,
                "onPrimary": onPrimary,
                "background": background,
                "surface": surface,
                "onSurface": onSurface,
                // Downloads carry Finamp's own full-quality theme of the cover (`_watchCoverColors` on the phone).
                "final": true,
            ]
        }
    }

    // Short chips use the same string and integer fields in download pages, the index and now playing.
    @propertyWrapper
    nonisolated struct ShortFeatures: Codable {
        var wrappedValue: [[String: Any]]?

        init(wrappedValue: [[String: Any]]?) {
            self.wrappedValue = wrappedValue
        }

        private enum Field: Codable {
            case text(String)
            case number(Int)

            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let text = try? value.decode(String.self) {
                    self = .text(text)
                } else {
                    self = .number(try value.decode(Int.self))
                }
            }

            func encode(to encoder: Encoder) throws {
                var value = encoder.singleValueContainer()
                switch self {
                case .text(let text): try value.encode(text)
                case .number(let number): try value.encode(number)
                }
            }

            var value: Any {
                switch self {
                case .text(let text): text
                case .number(let number): number
                }
            }
        }

        init(from decoder: Decoder) throws {
            let chips = try [[String: Field]](from: decoder)
            wrappedValue = chips.map { $0.mapValues(\.value) }
        }

        func encode(to encoder: Encoder) throws {
            let chips = try wrappedValue?.map { chip in
                try chip.mapValues { value -> Field in
                    if let text = value as? String { return .text(text) }
                    if let number = value as? Int { return .number(number) }
                    throw EncodingError.invalidValue(value, .init(codingPath: encoder.codingPath,
                                                                   debugDescription: "Invalid short chip field"))
                }
            }
            try chips.encode(to: encoder)
        }
    }

    typealias DownloadTrack = (
        item: JFItem, url: URL, ext: String, features: [String]?, shortFeatures: [[String: Any]]?
    )

    nonisolated private enum State: String, Codable {
        case queued, running, done, failed

        // A state from a later version reads as queued, as a running transfer does after a relaunch (`init`): asked
        // again, rather than the whole index unreadable.
        init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .queued
        }
    }
    nonisolated private struct Collection: Codable {
        var item: JFItem
        var trackIDs: [String]
        var playlistEntryIDs: [String?]?
        // Sync uses the collection's choice even when a shared track has a different encoding.
        var transcoded: Bool?
        // The quality picked for it (320, 256, 128, 64); nil for the original files. Sync asks for it again, and the
        // Downloads tab shows it ("AAC@128"), as the iPhone's does.
        var kbps: Int?
        // The file type that quality was asked in ("m4a"), for its label: a track shared with another download keeps
        // that one's file, so the files can't say it. Older downloads lack it.
        var requestedExt: String?
    }
    nonisolated private struct Track: Codable {
        var item: JFItem
        var state: State
        var url: URL?
        var ext: String?
        var requireWifiForDownloads: Bool?
        var features: [String]?
        // Kept as `ShortFeatures` itself, not through its wrapper (whose storage a nonisolated type can't hold under
        // Swift 6): an index without the field reads as none, as before.
        private var storedShortFeatures: ShortFeatures
        var shortFeatures: [[String: Any]]? {
            get { storedShortFeatures.wrappedValue }
            set { storedShortFeatures.wrappedValue = newValue }
        }

        private enum CodingKeys: String, CodingKey {
            case item, state, url, ext, requireWifiForDownloads, features, storedShortFeatures = "shortFeatures"
        }

        init(
            item: JFItem, state: State, url: URL?, ext: String?, requireWifiForDownloads: Bool?, features: [String]?,
            shortFeatures: [[String: Any]]?
        ) {
            (self.item, self.state, self.url, self.ext) = (item, state, url, ext)
            (self.requireWifiForDownloads, self.features) = (requireWifiForDownloads, features)
            storedShortFeatures = ShortFeatures(wrappedValue: shortFeatures)
        }
    }
    nonisolated private struct Index: Codable {
        var order: [String] = []
        var collections: [String: Collection] = [:]
        var tracks: [String: Track] = [:]
        var covers: [String: State] = [:]
        var coverURLs: [String: URL] = [:]
        // Finamp: `lib/services/downloads_service.dart`, `DownloadsService`. Preserve the policy for queued artwork
        // across launches.
        var wifiOnlyCovers: Set<String> = []
        var colors: [String: CoverColors] = [:]
        // Transfers a logout stopped while the iPhone still had them (`cancelPending`), kept across launches: their
        // late end (a file, or a failure) is dropped until the next download from the phone queues them again.
        var stopped: Set<String> = []

        init() {}

        // Fields another version doesn't write read as empty, and fields this one doesn't know are skipped.
        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            order = try data.decodeIfPresent([String].self, forKey: .order) ?? []
            collections = try data.decodeIfPresent([String: Collection].self, forKey: .collections) ?? [:]
            tracks = try data.decodeIfPresent([String: Track].self, forKey: .tracks) ?? [:]
            covers = try data.decodeIfPresent([String: State].self, forKey: .covers) ?? [:]
            coverURLs = try data.decodeIfPresent([String: URL].self, forKey: .coverURLs) ?? [:]
            wifiOnlyCovers = try data.decodeIfPresent(Set<String>.self, forKey: .wifiOnlyCovers) ?? Set(coverURLs.keys)
            colors = try data.decodeIfPresent([String: CoverColors].self, forKey: .colors) ?? [:]
            stopped = try data.decodeIfPresent(Set<String>.self, forKey: .stopped) ?? []
        }
    }

    // Finamp: `lib/models/finamp_models.dart`, `DefaultSettings.maxConcurrentDownloads`
    private static let maxRunning = 5
    // The room a download of original files needs at least: one lossless track of a few minutes (`hasRoom`).
    private static let roomForOriginalTrack: Int64 = 50 << 20
    nonisolated private static let folder = URL.applicationSupportDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
    nonisolated private static let indexFile = folder.appending(path: "index.json")
    // Where an index that couldn't be read is kept (the last one only), for a later version to read again.
    nonisolated private static let unreadableIndexFile = folder.appending(path: "index-unreadable.json")

    // Rows observe index changes without polling the file system (bumped on every save). Not private: the
    // @Observable macro's generated code needs to see the class.
    @Observable final class Revision {
        var value = 0
    }
    private let revision = Revision()
    // How many times the index changed: a caller's own cache of what it works out from the downloads is good while
    // this stays the same (`WatchModeHelper.list`).
    var changes: Int { revision.value }
    private var allTracksMemo: (revision: Int, tracks: [JFItem])?
    private var collectionsMemo: (revision: Int, items: [JFItem])?
    private var index = Index()
    // Silent retries (`ConnectionPolicy.Download`): how many a transfer had, by "kind:id", and when a queued one may
    // start again. In memory only: after a relaunch a queued transfer starts at once.
    private var retries: [String: Int] = [:]
    private var retryAt: [String: ContinuousClock.Instant] = [:]
    // For the log only: when each transfer was started (a transfer that never starts or never ends leaves no other
    // trace).
    private var startedAt: [String: ContinuousClock.Instant] = [:]
    // When the iPhone last showed a transfer moving (its answer, its progress notes, the file): with no word for
    // `ConnectionPolicy.Download.noDataFailAfter` the transfer ends as failed.
    private var heardAt: [String: ContinuousClock.Instant] = [:]
    // Why a track last failed, by "track:id", to show on the watch ("Download failed"); gone once it downloads.
    private var failureReason: [String: String] = [:]
    // Reasons already shown in "Download failed" since the last download from the phone: each shows once, not once per
    // track or per silent retry.
    private var announced: Set<String> = []
    private var lastPumpHold = ""

    private init() {
        LegacyDownloadAuthorization.remove()
        Self.prepareFolder()
        // An index that can't be read is set aside, and its downloads' files are left where they are. Finamp deletes
        // files no entry points to only in its repair (`DownloadsService.repairAllDownloads`), from a database it could
        // read; one it can't open stops on an error screen (`main`, `FinampErrorApp`), and nothing is rebuilt from the
        // files. Their room comes back with Delete All Downloads, or a file is replaced when its track is downloaded
        // again (`keep`).
        IndexWriter.shared.flush()
        if FileManager.default.fileExists(atPath: Self.indexFile.path) {
            do {
                index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: Self.indexFile))
            } catch {
                let error = error as NSError
                WatchLog.warning("downloads: the index couldn't be read (\(error.domain) \(error.code)); set aside, its files kept")
                try? FileManager.default.removeItem(at: Self.unreadableIndexFile)
                try? FileManager.default.moveItem(at: Self.indexFile, to: Self.unreadableIndexFile)
            }
        }
        // Transfers are asked of the iPhone, and an ask doesn't outlive the app: every running one is queued again,
        // before anything can start one (`PhoneConnection.activate` resumes the queue).
        var requeued = false
        for (id, track) in index.tracks where track.state == .running {
            index.tracks[id]?.state = .queued
            requeued = true
        }
        for (id, state) in index.covers where state == .running {
            index.covers[id] = .queued
            requeued = true
        }
        if requeued { save() }
    }

    // How many transfers are in each state; logged when the app comes on screen with transfers pending, so a download
    // that hangs shows where.
    func logStatus(_ reason: String) {
        func counts<T>(_ states: [T]) -> String where T: Hashable {
            Dictionary(grouping: states, by: { "\($0)" }).map { "\($0.value.count) \($0.key)" }.sorted().joined(separator: ", ")
        }
        let tracks = index.tracks.values.map(\.state), covers = Array(index.covers.values)
        guard tracks.contains(where: { $0 == .queued || $0 == .running })
            || covers.contains(where: { $0 == .queued || $0 == .running }) else { return }
        WatchLog.fine("downloads (\(reason)): tracks \(counts(tracks)); covers \(counts(covers))")
    }

    // MARK: Asked by the helper

    // Repeated playlist entries keep their positions but share one audio file.
    func download(
        _ collection: JFItem, tracks: [DownloadTrack], covers: [String: URL],
        colors: [String: CoverColors], transcoded: Bool, kbps: Int? = nil,
        requireWifiForDownloads: Bool
    ) throws {
        guard let account = AccountStore.shared.account, !account.isEmpty,
              Self.isSafeID(collection.id),
              tracks.allSatisfy({ Self.isSafeID($0.item.id) })
        else { throw PhoneError.unexpectedReply }
        // Nothing in it (an empty playlist) would stay on "Downloading" for good.
        guard !tracks.isEmpty else { throw PhoneError.phone(String(localized: "Nothing to download")) }
        guard hasRoom(for: tracks, kbps: kbps) else {
            throw PhoneError.phone(String(localized: "This watch is full. Remove some downloads or choose a lower quality."))
        }
        WatchMode.shared.rememberOwner(account)
        var prepared = Set<String>()
        for (track, url, ext, features, shortFeatures) in tracks {
            guard prepared.insert(track.id).inserted else { continue }
            if let kept = index.tracks[track.id], kept.state == .running || fileURL(forTrack: track.id) != nil {
                index.tracks[track.id]?.item = track
                // A shared file keeps the chips for its actual encoding, even if the new request chose another.
                if kept.url == url {
                    index.tracks[track.id]?.features = features ?? kept.features
                    index.tracks[track.id]?.shortFeatures = shortFeatures ?? kept.shortFeatures
                }
                continue
            }
            index.tracks[track.id] = Track(
                item: track, state: .queued, url: url, ext: Self.fileExtension(ext),
                requireWifiForDownloads: requireWifiForDownloads,
                features: features, shortFeatures: shortFeatures
            )
        }
        if index.collections[collection.id] == nil { index.order.append(collection.id) }
        index.collections[collection.id] = Collection(
            item: collection, trackIDs: tracks.map { $0.item.id },
            playlistEntryIDs: collection.type == "Playlist" ? tracks.map { $0.item.playlistItemID } : nil,
            transcoded: transcoded,
            kbps: kbps,
            requestedExt: tracks.first.map { Self.fileExtension($0.ext) }
        )
        for (id, url) in covers where Self.isSafeID(id) {
            if let palette = colors[id] { index.colors[id] = palette }
            if index.covers[id] == .running { continue }
            let done = fileExists(kind: "cover", id: id)
            index.covers[id] = done ? .done : .queued
            index.coverURLs[id] = done ? nil : url
            if !done && requireWifiForDownloads { index.wifiOnlyCovers.insert(id) }
            else { index.wifiOnlyCovers.remove(id) }
        }
        let itemCovers = Set(([collection] + tracks.map(\.item)).compactMap { $0.cover?.itemID }.filter(Self.isSafeID))
        for id in itemCovers where index.colors[id]?.hasMenuPalette != true {
            WatchLog.warning("downloads: a cover stored without full palette")
        }
        // With a new download from the phone, every track that failed before is tried again (`ConnectionPolicy.Download`).
        announced.removeAll()
        index.stopped.removeAll()
        for (id, track) in index.tracks where (track.state == .failed || retries["track:\(id)"] != nil) && track.url != nil {
            index.tracks[id]?.state = .queued
            retries["track:\(id)"] = nil
            retryAt["track:\(id)"] = nil
            failureReason["track:\(id)"] = nil
        }
        // And every cover that failed (a logout stopped it, or the link did), as the tracks.
        for (id, state) in index.covers where (state == .failed || retries["cover:\(id)"] != nil) && index.coverURLs[id] != nil {
            index.covers[id] = .queued
            retries["cover:\(id)"] = nil
            retryAt["cover:\(id)"] = nil
        }
        pruneUnneededFiles()
        WatchLog.info("downloads: a collection of \(tracks.count) tracks chosen")
        failUnaddressed()
        save()
        pump()
    }

    // Finamp checks no space before a download: a file that fails on a full disk waits until the user makes room
    // (`DownloadsService`, `filesystemFull`). A watch holds far less, and a download stopped halfway leaves an album
    // that can't play whole, so one that can't fit is refused before any file is asked for. The room it needs: its
    // tracks not yet on the watch at the picked quality (length × kbps), or for the original files, whose sizes the
    // watch isn't told, `roomForOriginalTrack`. watchOS gives only the volume's free space
    // (`volumeAvailableCapacityForImportantUsage` is iOS only); when it can't be read nothing is refused.
    private func hasRoom(for tracks: [DownloadTrack], kbps: Int?) -> Bool {
        guard let free = try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        else { return true }
        guard let kbps else { return Int64(free) >= Self.roomForOriginalTrack }
        var counted = Set<String>()
        let seconds = tracks.map(\.item)
            .filter { counted.insert($0.id).inserted && fileURL(forTrack: $0.id) == nil }
            .reduce(0) { $0 + $1.seconds }
        return Double(free) >= seconds * Double(kbps) * 1000 / 8
    }

    func trackInfo(_ id: String) -> (features: [String]?, shortFeatures: [[String: Any]]?) {
        let track = index.tracks[id]
        return (track?.features, track?.shortFeatures)
    }

    func colors(forCover id: String) -> CoverColors? { index.colors[id] }

    // Anything downloaded or downloading on the watch.
    var hasDownloads: Bool {
        _ = revision.value
        return !index.collections.isEmpty
    }

    // Chosen by the user, finished or still downloading.
    func isDownloaded(_ collectionID: String) -> Bool {
        _ = revision.value
        return index.collections[collectionID] != nil
    }

    // A track of it failed (and isn't downloaded since): it says "Failed" at once, even while the failure is still
    // tried again silently (`ConnectionPolicy.Download.retryAfter`); a retry that succeeds turns it to "On Watch".
    func hasFailed(_ collectionID: String) -> Bool {
        _ = revision.value
        return (index.collections[collectionID]?.trackIDs ?? [collectionID]).contains { id in
            index.tracks[id]?.state == .failed || (index.tracks[id]?.state != .done && retries["track:\(id)"] != nil)
        }
    }

    // Why it failed, as the watch shows it: the reason of its first failed track, in the collection's order.
    func failure(_ collectionID: String) -> String? {
        (index.collections[collectionID]?.trackIDs ?? [collectionID]).lazy.compactMap { self.failureReason["track:\($0)"] }.first
    }

    // The quality a download was chosen with, to try it again the same way (nil: the original files).
    func chosenKbps(_ collectionID: String) -> Int? { index.collections[collectionID]?.kbps }

    // Finamp: `lib/menus/components/menuEntries/lock_download_menu_entry.dart`, `LockDownloadMenuEntry.isVisibleFor`
    // Names the parent watch download that already includes this track or album, so the menu shows a lock instead of Download.
    func downloadLock(for id: String, itemType: String, trackCount: Int = 0) -> String? {
        guard !isDownloaded(id) else { return nil }
        for collectionID in index.order {
            guard let collection = index.collections[collectionID] else { continue }
            switch itemType {
            case "track":
                if collection.trackIDs.contains(id) { return Self.lockMessage(for: collection.item) }
            case "album":
                guard collection.item.type == "MusicArtist" || collection.item.type == "MusicGenre" else { continue }
                let matched = Set(collection.trackIDs.filter { index.tracks[$0]?.item.albumID == id }).count
                if matched > 0 && (trackCount == 0 || matched >= trackCount) {
                    return Self.lockMessage(for: collection.item)
                }
            default:
                return nil
            }
        }
        return nil
    }

    private static func lockMessage(for parent: JFItem) -> String {
        if let name = parent.name, !name.isEmpty {
            return String(localized: "Downloaded as part of \(name)")
        }
        return String(localized: "Downloaded as part of another download")
    }

    // An artist can be downloaded on its own, or credited on another collection or a downloaded track.
    func hasArtist(_ id: String) -> Bool { artistOfItems(id) != nil }

    // An artist known through the downloads: its own download, else a credit (album artist or performer) on a
    // downloaded item, with the name the credit gives.
    func artistOfItems(_ id: String) -> JFItem? {
        if let own = index.collections[id]?.item, own.type == "MusicArtist" { return own }
        func credit(_ item: JFItem) -> JFItem.Named? {
            item.albumArtists?.first { $0.id == id } ?? item.artistItems?.first { $0.id == id }
        }
        let named = index.collections.values.lazy.compactMap { credit($0.item) }.first
            ?? index.tracks.values.lazy.filter { self.fileURL(forTrack: $0.item.id) != nil }.compactMap { credit($0.item) }.first
        return named.map { JFItem(id: id, name: $0.name, type: "MusicArtist") }
    }

    // A genre known through the downloads: its own download, else one a downloaded item is filed under, with its name.
    func genreOfItems(_ id: String) -> JFItem? {
        if let own = index.collections[id]?.item, own.type == "MusicGenre" { return own }
        let items = index.collections.values.map(\.item) + allTracks()
        guard let genre = items.lazy.compactMap({ $0.genreItems?.first { $0.id == id } }).first else { return nil }
        return JFItem(id: id, name: genre.name, type: "MusicGenre")
    }

    func collection(_ id: String, containsTrack trackID: String) -> Bool {
        index.collections[id]?.trackIDs.contains(trackID) ?? false
    }




    // What the Downloads tab lists for this watch: each download and whether it is whole, downloading or failed. It
    // changes when one is added, finishes, fails or is removed, so the tab reloads instead of leaving an item stuck on
    // "Downloading…".
    var listedState: [String: String] {
        _ = revision.value
        return index.collections.keys.reduce(into: [:]) {
            $0[$1] = isFullyDownloaded($1) ? "whole" : hasFailed($1) ? "failed" : "downloading"
        }
    }

    func isFullyDownloaded(_ id: String) -> Bool {
        if let collection = index.collections[id] {
            return !collection.trackIDs.isEmpty && collection.trackIDs.allSatisfy { fileURL(forTrack: $0) != nil }
        }
        return fileURL(forTrack: id) != nil
    }

    // The Downloads tab's card, as the phone's (`_downloadCounts`): what was chosen to download, and the tracks and
    // images it holds.
    func stats() -> [String: Any] {
        ["total": collections().count, "tracks": index.tracks.count, "images": index.covers.count]
    }

    private func fileExists(kind: String, id: String) -> Bool {
        guard let file = Self.file(kind: kind, id: id, ext: index.tracks[id]?.ext) else { return false }
        return FileManager.default.fileExists(atPath: file.path)
    }

    private func pruneUnneededFiles() {
        let wanted = Set(index.collections.values.flatMap(\.trackIDs))
        for (id, track) in index.tracks where !wanted.contains(id) && track.state != .running {
            index.tracks[id] = nil
            Self.removeFile(kind: "track", id: id, ext: track.ext)
        }
        let covers = Self.pictures(of: index.collections.values.map(\.item) + index.tracks.values.map(\.item))
        for (id, state) in index.covers where !covers.contains(id) && state != .running {
            removeCover(id)
        }
    }

    private func removeCover(_ id: String) {
        index.covers[id] = nil
        index.coverURLs[id] = nil
        index.wifiOnlyCovers.remove(id)
        index.colors[id] = nil
        Self.removeFile(kind: "cover", id: id)
    }

    func fileURL(forTrack id: String) -> URL? {
        guard let track = index.tracks[id], track.state == .done,
              let url = Self.file(kind: "track", id: id, ext: track.ext),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    // Finamp: `lib/screens/downloads_screen.dart`, `DownloadsScreen.build`
    // A download's size on this watch (its finished track files) and its format, as its tracks' format chip has it
    // ("AAC@256", or the codec alone): for the Downloads tab's This Watch.
    func info(_ collectionID: String) -> (bytes: Int64, format: String) {
        guard let collection = index.collections[collectionID] else { return (0, "") }
        var bytes: Int64 = 0
        for id in Set(collection.trackIDs) {
            if let url = fileURL(forTrack: id),
               let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize { bytes += Int64(size) }
        }
        // A picked quality: its codec (from the files) and kbps, as the iPhone's "AAC@256". The original files: the
        // format the iPhone gave their tracks.
        if let kbps = collection.kbps, let ext = collection.requestedExt {
            return (bytes, "\(Self.codecName(ext))@\(kbps)")
        }
        let format = collection.trackIDs.lazy.compactMap { self.index.tracks[$0]?.shortFeatures }
            .compactMap { chips in
                chips.compactMap(ShortChip.init).lazy.compactMap { chip -> String? in
                    if case .format(let text) = chip { return text }
                    return nil
                }.first
            }.first ?? ""
        return (bytes, format)
    }

    // A file's extension as a codec's name: what Finamp's transcoding writes (AAC in .m4a, Opus in .ogg).
    private static func codecName(_ ext: String) -> String {
        switch ext.lowercased() {
        case "m4a", "aac", "mp4": "AAC"
        case "ogg", "opus", "oga": "OPUS"
        default: ext.uppercased()
        }
    }

    // Worked out once per change of the index, as `allTracks`: a genre page asks once per artist.
    func collections() -> [JFItem] {
        if let memo = collectionsMemo, memo.revision == revision.value { return memo.items }
        // Finamp's Downloads order: playlists, artists, albums, genres, then tracks downloaded on their own.
        // Finamp: `lib/screens/downloads_screen.dart`, `DownloadsScreen.build`
        func rank(_ item: JFItem) -> Int {
            switch item.type {
            case "Playlist": 0
            case "MusicArtist": 1
            case "MusicAlbum": 2
            case "MusicGenre": 3
            default: 4
            }
        }
        let items = index.collections.values.map(\.item).sorted {
            rank($0) != rank($1) ? rank($0) < rank($1) : ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending
        }
        collectionsMemo = (revision.value, items)
        return items
    }

    // Finamp: `lib/services/downloads_service.dart`, `DownloadsService.getCollectionTracks`
    func tracks(of collectionID: String) -> [JFItem] {
        guard let collection = index.collections[collectionID] else { return tracks(ofAlbum: collectionID) }
        let entryIDs = collection.playlistEntryIDs
        return collection.trackIDs.enumerated().compactMap { offset, id in
            guard fileURL(forTrack: id) != nil, var item = index.tracks[id]?.item else { return nil }
            item.playlistItemID = entryIDs.flatMap { $0.indices.contains(offset) ? $0[offset] : nil }
            return item
        }
    }

    // An album not downloaded itself but known through its downloaded tracks (a playlist's, an artist's, a genre's):
    // the album a track's chip opens. Its tracks in the album's order; empty for any other ID.
    private func tracks(ofAlbum id: String) -> [JFItem] {
        allTracks().filter { $0.albumID == id }.sorted {
            ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0)
        }
    }

    // That album itself, from its first track: its name, album artists, year and cover (the album's picture, which
    // its tracks show); nothing more is known.
    func albumOfTracks(_ id: String) -> JFItem? {
        guard let first = tracks(ofAlbum: id).first else { return nil }
        var album = JFItem(id: id, name: first.album, type: "MusicAlbum")
        album.albumArtist = first.albumArtist
        album.albumArtists = first.albumArtists
        album.productionYear = first.productionYear
        album.albumID = id
        album.albumPrimaryImageTag = first.albumPrimaryImageTag
        return album
    }

    // The albums of an artist's downloaded tracks that aren't downloaded themselves (an artist's download, a
    // playlist's): what an artist page lists for them, as album artist or (`performer`) on the tracks.
    func albumsOfTracks(byAlbumArtist artist: String) -> [JFItem] { albumsOfTracks(artist, performer: false) }
    func albumsOfTracks(byPerformer artist: String) -> [JFItem] { albumsOfTracks(artist, performer: true) }

    private func albumsOfTracks(_ artist: String, performer: Bool) -> [JFItem] {
        let own = Set(index.collections.keys)
        let ids = Set(allTracks().compactMap { track in
            ((performer ? track.artistItems : track.albumArtists)?.contains { $0.id == artist } ?? false) ? track.albumID : nil
        }).subtracting(own)
        return ids.compactMap(albumOfTracks)
    }

    // Every downloaded track, by name. Worked out once per change of the index (`save` bumps `revision`, and every
    // change goes through it; a transfer's start, unsaved until the next change (`pump`), changes no list): a genre
    // page asks once per artist, an artist page once per album known through tracks.
    func allTracks() -> [JFItem] {
        if let memo = allTracksMemo, memo.revision == revision.value { return memo.tracks }
        let wanted = Set(index.collections.values.flatMap(\.trackIDs))
        let tracks = wanted.compactMap { id in fileURL(forTrack: id) == nil ? nil : index.tracks[id]?.item }
            .sorted { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }
        allTracksMemo = (revision.value, tracks)
        return tracks
    }

    func item(_ id: String) -> JFItem? { index.collections[id]?.item ?? index.tracks[id]?.item }

    // Without reading the picture: whether the item's cover is downloaded.
    func hasCover(itemID: String) -> Bool {
        index.covers[itemID] == .done && fileExists(kind: "cover", id: itemID)
    }

    func cover(itemID: String) -> Data? {
        guard index.covers[itemID] == .done, let url = Self.file(kind: "cover", id: itemID) else { return nil }
        return try? Data(contentsOf: url)
    }

    // Deletes a collection, and each of its tracks and covers no other collection still needs.
    func delete(_ collectionID: String) {
        guard let removed = index.collections.removeValue(forKey: collectionID) else { return }
        index.order.removeAll { $0 == collectionID }
        let neededTracks = Set(index.collections.values.flatMap(\.trackIDs))
        for id in removed.trackIDs where !neededTracks.contains(id) {
            guard let track = index.tracks.removeValue(forKey: id) else { continue }
            Self.removeFile(kind: "track", id: id, ext: track.ext)
            // Its retries and its last failure go with it: a new download of it starts clean.
            forget("track:\(id)")
            failureReason["track:\(id)"] = nil
        }
        let neededCovers = Self.pictures(of: index.collections.values.map(\.item) + index.tracks.values.map(\.item))
        for id in index.covers.keys where !neededCovers.contains(id) {
            removeCover(id)
            forget("cover:\(id)")
        }
        WatchLog.info("downloads: a collection deleted")
        save()
        pump()
    }

    // What the downloads take on the watch: every file in their folder (tracks and covers), counted off the main actor.
    nonisolated static func totalBytes() async -> Int64 {
        await Task.detached(priority: .utility) { folderBytes() }.value
    }

    nonisolated private static func folderBytes() -> Int64 {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        // The music and the covers: the index alone (about 80 bytes once everything is deleted) is not a download.
        for case let file as URL in files where file.lastPathComponent != indexFile.lastPathComponent {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0)
        }
        return total
    }

    // Everything: when the account changes, or from Settings' "Delete All Downloads".
    func deleteAll() {
        index = Index()
        retries = [:]
        retryAt = [:]
        startedAt = [:]
        heardAt = [:]
        failureReason = [:]
        announced = []
        try? FileManager.default.removeItem(at: Self.folder)
        Self.prepareFolder()
        WatchLog.info("downloads: all deleted")
        save()
    }

    // Stops queued and running transfers (on logout); finished downloads stay playable.
    func cancelPending() {
        // Nothing is tried again after a logout; the next download from the phone queues these again.
        retryAt = [:]
        var changed = false
        for (id, track) in index.tracks where track.state == .queued || track.state == .running {
            index.tracks[id]?.state = .failed
            index.stopped.insert("track:\(id)")
            forget("track:\(id)")
            changed = true
        }
        for (id, state) in index.covers where state == .queued || state == .running {
            index.covers[id] = .failed
            index.stopped.insert("cover:\(id)")
            forget("cover:\(id)")
            changed = true
        }
        if changed {
            WatchLog.info("downloads: pending transfers cancelled")
            save()
        }
    }

    // MARK: Transfers

    func resumeQueued() {
        if failUnaddressed() {
            save()
            pump()
        } else {
            pumpAndSave()
        }
    }

    // Only the phone can supply a missing address. A file without one must not hold up other downloads.
    @discardableResult private func failUnaddressed() -> Bool {
        var changed = false
        for (id, track) in index.tracks where track.state == .queued && track.url == nil {
            index.tracks[id]?.state = .failed
            changed = true
        }
        for (id, state) in index.covers where state == .queued && index.coverURLs[id] == nil {
            index.covers[id] = .failed
            changed = true
        }
        return changed
    }

    // The pictures kept with downloaded items: each one's cover, and its artists' photos, so the Artists tab has them
    // offline (an artist without a photo on the server fails once and is not asked again).
    private static func pictures(of items: [JFItem]) -> Set<String> {
        Set(items.flatMap { item in
            [item.cover?.itemID].compactMap { $0 } + (item.albumArtists ?? []).map(\.id) + (item.artistItems ?? []).map(\.id)
        }.filter(isSafeID))
    }

    // Starts queued transfers, tracks first in their collections' order, up to `maxRunning` at once; whether it started
    // any. Their start isn't written here: a relaunch turns every running transfer back to queued (`init`), so after a
    // caller's own save the index on disk already holds all a relaunch can use, and one write per change is enough.
    @discardableResult private func pump() -> Bool {
        var running = index.tracks.values.filter { $0.state == .running }.count + index.covers.values.filter { $0 == .running }.count
        var waiting = index.order.flatMap { index.collections[$0]?.trackIDs ?? [] }
            .filter { index.tracks[$0]?.state == .queued }.map { ("track", $0) }
        waiting += index.covers.filter { $0.value == .queued }.map { ("cover", $0.key) }
        if waiting.isEmpty && running == 0 { return false }
        // A transfer waiting to be tried again starts only when its time comes.
        let now = ContinuousClock.now
        let due = waiting.filter { retryAt["\($0.0):\($0.1)"].map { $0 <= now } ?? true }
        guard !due.isEmpty else {
            noteHold("\(waiting.count) waiting to be tried again")
            return false
        }
        // The iPhone fetches the files, and Watch Mode asks it nothing: they wait for Remote (`WatchMode.turnOff`).
        guard !WatchMode.shared.isOn else {
            noteHold("\(waiting.count) waiting for Remote: the iPhone sends them")
            return false
        }
        // The account they are for, known once the phone has said it (at launch, not yet): they wait for it.
        guard let account = AccountStore.shared.account, !account.isEmpty else {
            noteHold("\(waiting.count) waiting for the iPhone's account")
            return false
        }
        var started = Set<String>()
        for (kind, id) in due where running < Self.maxRunning && !started.contains("\(kind):\(id)") {
            let key = "\(kind):\(id)"
            retryAt[key] = nil
            guard let url = kind == "track" ? index.tracks[id]?.url : index.coverURLs[id] else { continue }
            // Finamp: `lib/services/downloads_service.dart`, `DownloadsService`. The iPhone fetches over its own
            // network.
            let wifiOnly = kind == "track" ? (index.tracks[id]?.requireWifiForDownloads ?? true) : index.wifiOnlyCovers.contains(id)
            let description = kind == "track" ? "\(key):\(Self.fileExtension(index.tracks[id]?.ext))" : key
            started.insert(key)
            startedAt[key] = .now
            heard(key)
            let line = "downloads: a \(kind) asked of the iPhone (\(wifiOnly ? "Wi-Fi only" : "any network"))"
            if kind == "track" { WatchLog.info(line) } else { WatchLog.fine(line) }
            if kind == "track" { index.tracks[id]?.state = .running } else { index.covers[id] = .running }
            running += 1
            // The iPhone fetches the file from the server and sends it (`watchFile`, `WatchBridge`): the watch needs
            // no connection of its own, and reaches nothing the iPhone reaches only through its own network (a VPN,
            // a home network).
            // The account it is for: the iPhone starts nothing for an account it is no longer signed in to.
            let args: [String: Any] = [
                "key": description, "url": url.absoluteString, "wifiOnly": wifiOnly,
                "account": account,
            ]
            Task { @MainActor [weak self] in
                do {
                    _ = try await PhoneConnection.shared.request("watchFile", args, quiet: true)
                    self?.heard(key)
                } catch is CancellationError {
                    self?.backInQueue(key)
                } catch PhoneError.phone(let message) {
                    // The iPhone refused it (another account, a request it can't read): final, as the scheduler takes
                    // a phone's own answer. "Finamp is still starting" (`PhoneError.starting`) is tried again below.
                    self?.ended(description, ok: false, detail: message, retryable: false, url: url.absoluteString, account: account)
                } catch {
                    self?.ended(description, ok: false, detail: error.localizedDescription, retryable: true, url: url.absoluteString,
                               account: account)
                }
            }
        }
        let left = due.count - started.count
        if left > 0 { noteHold("\(left) waiting for a free slot (\(running) running)") } else { lastPumpHold = "" }
        return !started.isEmpty
    }

    // For a caller with no change of its own (a retry's time come, Remote back): what starts is written as before.
    private func pumpAndSave() {
        if pump() { save() }
    }

    // A word from the iPhone about a transfer (asked, moving): the transfer ends as failed if nothing more comes
    // within `ConnectionPolicy.Download.noDataFailAfter` (not tried again silently: the download says "Failed", and a
    // tap tries it again). Only silence while the iPhone can reach the watch counts: out of reach (wrist down, the app
    // suspended) it sends no progress, while the transfer goes on. A long gap between two checks is the app
    // suspended, so each check adds at most `checkGap`.
    private func heard(_ key: String) {
        let now = ContinuousClock.now
        heardAt[key] = now
        Task { @MainActor [weak self] in
            var silent = Duration.zero
            var last = ContinuousClock.now
            while silent < ConnectionPolicy.Download.noDataFailAfter {
                try? await Task.sleep(for: ConnectionPolicy.Download.silenceCheck)
                guard let self, self.heardAt[key] == now else { return }
                let checked = ContinuousClock.now
                if WCSession.default.isReachable { silent += min(checked - last, ConnectionPolicy.Download.checkGap) }
                last = checked
            }
            self?.heardNothing(key)
        }
    }

    private func heardNothing(_ key: String) {
        guard let (kind, id, _) = Self.parse(key) else { return }
        if kind == "track", index.tracks[id]?.state == .running {
            index.tracks[id]?.state = .failed
        } else if kind == "cover", index.covers[id] == .running {
            index.covers[id] = .failed
        } else {
            return
        }
        forget(key)
        if kind == "track" {
            let reason = String(localized: "Nothing came from your iPhone for a minute. Keep the watch near your iPhone, with Finamp open on it.")
            failureReason[key] = reason
            announce(reason)
        }
        WatchLog.warning("downloads: a \(kind) heard nothing from the iPhone in \(ConnectionPolicy.Download.noDataFailAfter); failed")
        save()
        pump()
    }

    // The ask never went (Watch Mode came on): queued again for Remote.
    private func backInQueue(_ key: String) {
        guard let (kind, id, _) = Self.parse(key) else { return }
        if kind == "track", index.tracks[id]?.state == .running { index.tracks[id]?.state = .queued }
        if kind == "cover", index.covers[id] == .running { index.covers[id] = .queued }
        forget(key)
        save()
    }

    private func forget(_ key: String) {
        startedAt[key] = nil
        heardAt[key] = nil
        retries[key] = nil
        retryAt[key] = nil
    }

    // From the iPhone (`PhoneConnection`): it is still fetching or sending this file.
    func phoneProgress(_ description: String) {
        guard let (kind, id, ext) = Self.parse(description), !isEarlierFile(kind, id, ext) else { return }
        let key = "\(kind):\(id)"
        guard heardAt[key] != nil else { return }
        heard(key)
    }

    // "Download failed" with its reason, on screen at once (the watch's message, `PhoneMessage`): a download that fails
    // says why where it is seen, not only behind its "Failed" button.
    private func announce(_ reason: String) {
        guard announced.insert(reason).inserted else { return }
        PhoneMessage.shared.text = String(localized: "Download failed") + "\n\n" + reason
    }

    // A failure as the watch shows it: the iPhone's own words, else the connection's message.
    private static func readable(_ detail: String) -> String {
        if detail.hasPrefix("iPhone: ") { return String(detail.dropFirst("iPhone: ".count)) }
        return detail
    }

    // From the iPhone: it couldn't fetch or send this file. `retry`: it can pass (the server busy, the link dropped),
    // so it is tried again silently; one that showed no progress for a minute, or a refusal, ends as failed.
    // `url` and `account`: what that transfer was asked with (none from an older iPhone app).
    func phoneFailed(_ description: String, detail: String, retry: Bool, url: String? = nil, account: String? = nil) {
        ended(description, ok: false, detail: "iPhone: \(detail)", retryable: retry, url: url, account: account)
    }

    // A file the iPhone sent, set aside under a name of its own before WatchConnectivity deletes it (it does once the
    // delegate returns). It replaces the download's file only once `ended` accepts it, so a late or broken delivery
    // never costs a good copy.
    struct Received: Sendable {
        let url: URL
        let size: Int
    }

    nonisolated static func keep(_ file: URL, as description: String) -> Received? {
        guard let (kind, id, ext) = parse(description), let destination = Self.file(kind: kind, id: id, ext: ext) else { return nil }
        // When it was set aside, in its name: a moved file keeps its original dates (`prepareFolder`).
        let staged = destination.appendingPathExtension("incoming-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString)")
        let manager = FileManager.default
        do {
            try manager.moveItem(at: file, to: staged)
            try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: staged.path)
            return Received(url: staged, size: (try? staged.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        } catch {
            try? manager.removeItem(at: staged)
            return nil
        }
    }

    // After `keep`: the transfer done (a file that arrives after its download was given up still counts), or failed.
    // An empty file is a failed transfer, tried again.
    func phoneSent(_ description: String, file: Received?, requested: String? = nil, account: String? = nil) {
        guard let file else {
            ended(description, ok: false, detail: String(localized: "The watch couldn't store the file; it may be full."), retryable: true, url: requested, account: account)
            return
        }
        guard file.size > 0 else {
            try? FileManager.default.removeItem(at: file.url)
            ended(description, ok: false, detail: "an empty file from the iPhone", retryable: true, url: requested, account: account)
            return
        }
        ended(description, ok: true, detail: "\(file.size / 1024) KB from the iPhone", received: file.url, url: requested,
              account: account)
    }

    // The received file in place of the download's own.
    nonisolated private static func install(_ received: URL, kind: String, id: String, ext: String?) -> Bool {
        guard let destination = file(kind: kind, id: id, ext: ext) else { return false }
        let manager = FileManager.default
        do {
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: received)
            } else {
                try manager.moveItem(at: received, to: destination)
            }
            return true
        } catch {
            try? manager.removeItem(at: received)
            return false
        }
    }

    // A transfer is named by its track and the file's extension (`pump`), with no ID of its own: a track asked again in
    // another format (downloaded again at another quality) while its first transfer was still on its way gets that
    // transfer's end too. Its file went to another path (`keep`): marking the track done would leave it without its
    // file, and its newer transfer's failure would then be ignored, for good.
    private func isEarlierFile(_ kind: String, _ id: String, _ ext: String?) -> Bool {
        guard kind == "track", let track = index.tracks[id] else { return false }
        return Self.fileExtension(track.ext) != Self.fileExtension(ext)
    }

    // Why queued transfers didn't start, logged once until it changes.
    private func noteHold(_ reason: String) {
        guard reason != lastPumpHold else { return }
        lastPumpHold = reason
        WatchLog.info("downloads: \(reason)")
    }

    // A transfer's end: its file received (`ok`, set aside by `keep` and put in place here once accepted) or not.
    // `retryable`: a failure that can pass, tried again silently while `ConnectionPolicy.Download.retryAfter` lasts.
    // `url` and `account`: what the transfer was asked with, when known. Together they name the request: the same
    // track asked again at another quality has another address, and asked by another account (the same server, the
    // same address) another account.
    private func ended(
        _ description: String, ok: Bool, detail: String, retryable: Bool = false, received: URL? = nil, url: String? = nil,
        account: String? = nil
    ) {
        // Whatever isn't put in place below is deleted.
        var received = received
        defer { if let received { try? FileManager.default.removeItem(at: received) } }
        guard let (kind, id, ext) = Self.parse(description) else { return }
        let key = "\(kind):\(id)"
        // Stopped by a logout: an unfinished download stays stopped, with no retry or "Download failed" after it.
        if index.stopped.contains(key) {
            WatchLog.info("downloads: a \(kind) stopped by the logout ended late (\(detail)); dropped")
            return
        }
        // Not this track's file now: it must neither finish nor fail the transfer that replaced it.
        if isEarlierFile(kind, id, ext) {
            WatchLog.info("downloads: an earlier transfer of a track, in another format, ended late (\(detail)); dropped")
            return
        }
        // Asked for an account that no longer owns the downloads (a logout, then another account's download of the same
        // file): neither finishes nor fails this one's.
        if let account, let owner = WatchMode.shared.owner, owner != account {
            WatchLog.info("downloads: a \(kind) asked for another account ended late (\(detail)); dropped")
            return
        }
        // Asked with another address than the download's now: an earlier request's, which must neither finish nor fail
        // the one that replaced it.
        let current = kind == "track" ? index.tracks[id]?.url : index.coverURLs[id]
        if let url, let current, current.absoluteString != url {
            WatchLog.info("downloads: an earlier request for a \(kind) ended late (\(detail)); dropped")
            return
        }
        // A finished cover keeps no address to compare (`coverURLs`), and asking for it again queues it first: a file for
        // one that's done is a late or repeated delivery.
        if ok, kind == "cover", index.covers[id] == .done {
            WatchLog.info("downloads: a finished cover was delivered again (\(detail)); dropped")
            return
        }
        // A failure from an earlier attempt, arriving after a later one finished, leaves the finished file as it is.
        if !ok, kind == "track" ? index.tracks[id]?.state == .done : index.covers[id] == .done { return }
        // Deleted while it ran: its file isn't wanted.
        guard kind == "track" ? index.tracks[id] != nil : index.covers[id] != nil else { return }
        var ok = ok, detail = detail, retryable = retryable
        if ok, let file = received {
            received = nil
            if !Self.install(file, kind: kind, id: id, ext: ext) {
                (ok, detail, retryable) = (false, String(localized: "The watch couldn't store the file; it may be full."), true)
            }
        }
        let attempt = retries[key, default: 0]
        let retry = !ok && retryable && attempt < ConnectionPolicy.Download.retryAfter.count
        let state: State = ok ? .done : retry ? .queued : .failed
        if kind == "track" {
            index.tracks[id]?.state = state
        } else {
            index.covers[id] = state
            // Done, or refused for good (an artist with no photo on the server): not asked again with every later
            // download; downloading its item again asks again.
            if ok || !retryable {
                index.coverURLs[id] = nil
                index.wifiOnlyCovers.remove(id)
            }
        }
        heardAt[key] = nil
        let took = startedAt.removeValue(forKey: key).map { " after \(Int((ContinuousClock.now - $0).components.seconds)) s" } ?? ""
        if kind == "track" {
            failureReason[key] = ok ? nil : Self.readable(detail)
            // A failure tried again silently says nothing yet (`ConnectionPolicy.Download.retryAfter`); the last one does.
            if !ok, !retry { announce(Self.readable(detail)) }
        }
        if ok {
            retries[key] = nil
            let line = "downloads: a \(kind) finished (\(detail))\(took)"
            if kind == "track" { WatchLog.info(line) } else { WatchLog.fine(line) }
        } else if retry {
            let wait = ConnectionPolicy.Download.retryAfter[attempt]
            retries[key] = attempt + 1
            retryAt[key] = .now + wait
            WatchLog.warning("downloads: a \(kind) download failed (\(detail)); tried again in \(wait)")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: wait)
                self?.pumpAndSave()
            }
        } else {
            WatchLog.warning("downloads: a \(kind) download failed (\(detail))")
        }
        pruneUnneededFiles()
        save()
        pump()
    }

    // Written by `IndexWriter`, off the main actor: encoding a large index took ~30 ms on a Mac for 3,000 tracks, on
    // every change. The newest snapshot is what's written; a burst of changes is written once.
    private func save() {
        revision.value &+= 1
        IndexWriter.shared.write(IndexSnapshot(index: index), for: self)
    }

    // A copy of the index, never changed after it's taken. `@unchecked`: its short chips are plist values
    // (`[String: Any]` of strings and numbers).
    nonisolated private struct IndexSnapshot: @unchecked Sendable {
        let index: Index
    }

    // Writes the newest snapshot, one write at a time, in the order taken. `flush` waits for the one on its way (a new
    // store reads the index the last one wrote; the app leaving the screen keeps it).
    nonisolated private final class IndexWriter: @unchecked Sendable {
        static let shared = IndexWriter()
        private let queue = DispatchQueue(label: "downloads.index", qos: .utility)
        private let lock = NSLock()
        private var waiting: (snapshot: IndexSnapshot, owner: DownloadStore)?

        // `owner` hears how the write went.
        func write(_ snapshot: IndexSnapshot, for owner: DownloadStore) {
            lock.lock()
            let scheduled = waiting != nil
            waiting = (snapshot, owner)
            lock.unlock()
            guard !scheduled else { return }
            queue.async { [self] in
                lock.lock()
                let next = waiting
                waiting = nil
                lock.unlock()
                guard let next else { return }
                let failure = Self.store(next.snapshot.index)
                DispatchQueue.main.async { next.owner.written(failure) }
            }
        }

        func flush() { queue.sync {} }

        private static func store(_ index: Index) -> NSError? {
            do {
                let data = try JSONEncoder().encode(index)
                try data.write(to: DownloadStore.indexFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return nil
            } catch {
                return error as NSError
            }
        }
    }

    nonisolated static func flushIndex() { IndexWriter.shared.flush() }

    private func written(_ error: NSError?) {
        guard let error else {
            toldFull = false
            return
        }
        WatchLog.warning("downloads: the index couldn't be written (\(error.domain) \(error.code))")
        // A full watch: the list of downloads can't be kept, so finished ones would be fetched again after the app
        // restarts. Said once, until a save works again.
        let full = (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError)
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC))
        if full, !toldFull {
            toldFull = true
            PhoneMessage.shared.text = String(localized: "This watch is full. Remove some downloads to keep the ones that finished.")
        }
    }
    private var toldFull = false

    // MARK: Files

    // Jellyfin's IDs are 32 hex characters; only those become part of a file name, so server data can't choose a path.
    nonisolated private static func isSafeID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }

    // An index without an extension holds AAC. Only short alphanumeric suffixes can enter file names.
    nonisolated private static func fileExtension(_ ext: String?) -> String {
        guard let ext else { return "aac" }
        guard (1...5).contains(ext.utf8.count),
              ext.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
        else { return "audio" }
        return ext
    }

    nonisolated private static func parse(_ description: String) -> (kind: String, id: String, ext: String?)? {
        let parts = description.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count >= 2, parts[0] == "track" || parts[0] == "cover", isSafeID(parts[1]) else { return nil }
        return (parts[0], parts[1], parts.count == 3 ? parts[2] : nil)
    }

    nonisolated private static func file(kind: String, id: String, ext: String? = nil) -> URL? {
        guard isSafeID(id) else { return nil }
        return kind == "track"
            ? folder.appending(path: "tracks/\(id).\(fileExtension(ext))")
            : folder.appending(path: "covers/\(id)")
    }

    nonisolated private static func removeFile(kind: String, id: String, ext: String? = nil) {
        if let url = file(kind: kind, id: id, ext: ext) { try? FileManager.default.removeItem(at: url) }
    }

    // Readable after the first unlock (playback goes on with the wrist down), and left out of backups: the server
    // has them all.
    nonisolated private static func prepareFolder() {
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        for sub in ["tracks", "covers"] {
            // Files set aside by `keep` that an earlier run ended before accepting. Only old ones, by the time in their
            // name: `keep` can set one aside before this store first starts (a delivery is what woke the app), and
            // `ended` takes it a moment later.
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: sub).path)) ?? []
            for name in names {
                guard let range = name.range(of: ".incoming-") else { continue }
                let setAside = name[range.upperBound...].split(separator: "-").first.flatMap { Double($0) } ?? 0
                if setAside < Date().timeIntervalSince1970 - 3600 {
                    try? FileManager.default.removeItem(at: folder.appending(path: "\(sub)/\(name)"))
                }
            }
            try? FileManager.default.createDirectory(at: folder.appending(path: sub), withIntermediateDirectories: true,
                                                     attributes: protection)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = folder
        try? url.setResourceValues(values)
    }
}

// A missing key means the phone supplied no chips. An empty array means the user switched them off.
nonisolated extension KeyedDecodingContainer {
    func decode(_ type: DownloadStore.ShortFeatures.Type, forKey key: Key) throws -> DownloadStore.ShortFeatures {
        try decodeIfPresent(type, forKey: key) ?? DownloadStore.ShortFeatures(wrappedValue: nil)
    }
}
