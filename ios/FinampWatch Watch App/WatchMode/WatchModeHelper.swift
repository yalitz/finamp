import Foundation
import ImageIO
import UIKit

// Watch Mode answers the same page requests as Finamp on the iPhone. The watch's downloads supply the
// library and covers, and the local player supplies the queue, playback state and audio route.
final class WatchModeHelper {
    static let shared = WatchModeHelper()

    private var config: WatchModeConfig?
    private let player = WatchPlayer.shared
    private let downloads = DownloadStore.shared

    // The pages can ask again for items such as artists derived from the downloaded tracks.
    private var sent: [String: JFItem] = [:]
    private var sentOrder: [String] = []
    private static let sentLimit = 500
    // The list being paged through, by "<type>:<parentId>".
    // An artist's two sections can scroll independently, so keep both until another parent opens.
    private var children: [String: [JFItem]] = [:]
    // The tab being paged through, with everything its list is worked out from (`TabKey`): its next pages reuse it.
    private var tabList: (key: TabKey, items: [JFItem])?
    // The first track of a playlist without a cover of its own, whose cover it shows.
    private var playlistCovers: [String: String] = [:]
    private var loggedMissingPalette: Set<String> = []

    // This launch and a count, as the phone's now playing carries, so the pages can order what they get.
    private let session = "watch-\(UUID().uuidString)"
    private var revision = 0
    // The play button's newest press answered here, echoed in now playing; the newest one taken, and what it chose.
    private var pressSettled: [String: Any]?
    private var newestPress: (launch: Double, seq: Int) = (0, 0)
    private var wantedPlaying = false
    // Where the queue plays from, in the queue page's words.
    private var queueSource = ""
    private var fromAllTracks = false
    // The album, playlist or artist it plays from: the queue page's "From" opens it, as the phone's does.
    private var queueSourceItem: JFItem?

    // What Home's "recently played" lists: the albums, playlists and artists played from this watch.
    private var recent: [JFItem] = (UserDefaults.standard.data(forKey: "watchModeRecent")
        .flatMap { try? JSONDecoder().decode([JFItem].self, from: $0) }) ?? []
    private static let recentLimit = 6

    private static let unavailable = PhoneError.phone(String(localized: "Not available in Watch Mode"))
    private static let goneFromQueue = PhoneError.phone(String(localized: "That track is no longer in the queue"))

    // MARK: Starting and stopping

    // A source change replaces the phone's settings and playback state with the watch's.
    func start() {
        guard let config = WatchMode.shared.config else { return }
        self.config = config
        player.onChange = { [weak self] in
            guard let self else { return }
            let route = player.route
            push(["nowPlaying": nowPlaying(), "outputRoute": ["route": route.name, "routeType": route.type]])
        }
        let route = player.route
        push([
            "offline": true,
            "albumArtists": config.albumArtists, "listOptions": allListOptions(),
            "airPlay": false, "outputRoute": ["route": route.name, "routeType": route.type], "nowPlaying": nowPlaying(),
        ])
    }

    func stop() {
        player.stop()
        player.onChange = nil
        sent = [:]
        sentOrder = []
        children = [:]
        tabList = nil
        loggedMissingPalette = []
    }

    // A different account starts with empty playback history.
    func forget() {
        recent = []
        playlistCovers = [:]
        loggedMissingPalette = []
        UserDefaults.standard.removeObject(forKey: "watchModeRecent")
    }

    private func push(_ values: [String: Any]) { PhoneConnection.shared.applyWatchMode(values) }

    // MARK: Requests

    // Finamp: `lib/services/music_screen_provider.dart`, `homeScreenSectionItemLimit`
    // Finamp: `lib/services/quick_actions_service.dart`, `QuickActionsService.handleAction`
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_PreviousTracksListState.build`
    func handle(_ method: String, _ args: [String: Any]) async throws -> [String: Any] {
        func result(_ value: Any) -> [String: Any] { ["result": value] }
        switch method {
        case "list":
            return result(try list(args))
        case "setListOptions":
            return result(try listOptions(args, writing: true))
        case "home":
            // History keeps the play order across launches. Only the current downloads can supply Home's cards.
            let available = recent.compactMap { item -> JFItem? in
                if item.type == "MusicArtist" { return downloads.hasArtist(item.id) ? item : nil }
                // An album known only through its tracks plays from Home too.
                return downloads.item(item.id) ?? (item.type == "MusicAlbum" ? downloads.albumOfTracks(item.id) : nil)
            }
            // Newest first, as the phone's "Newly Added Albums" (`watch_home.dart`: DateCreated, descending).
            let new = downloads.collections().filter { $0.type == "MusicAlbum" }
                .sorted { ($0.dateCreated ?? "", $1.name ?? "") > ($1.dateCreated ?? "", $0.name ?? "") }
                .prefix(8)
            return result(["recent": available.map(row), "newAlbums": new.map(row), "actions": Self.actions])
        case "search":
            return result(search(args["query"] as? String ?? ""))
        case "item":
            return result(trackRow(try item(args["id"])))
        case "artistPage":
            // A chip can name an artist who has only a credit in the store, with no row in the Artists tab (`item`).
            return result(artistPage(try item(args["id"])))
        case "genreInfo":
            return result(genreInfo(try Self.id(args["id"])))
        case "play":
            try await play(args)
            return result(true)
        case "quickAction":
            switch args["action"] as? String {
            case "shuffleTracks": try await shuffle(favoritesOnly: config?.onlyFavorites ?? false)
            case "playRandomFavoriteItem": try await shuffle(favoritesOnly: true)
            default: throw Self.unavailable
            }
            return result(true)
        case "nowPlaying":
            return result(nowPlaying())
        case "queue":
            // `offset` skips entries to reach the rest of the queue after a long Next Up, as the phone does.
            return result(upcoming.dropFirst(max(0, args["offset"] as? Int ?? 0)).prefix(Self.queueWindow).map(queueRow))
        case "previousTracks":
            // The most recently played tracks come last, beside the playing track.
            return result(played.suffix(Self.queueWindow).map(queueRow))
        // The queue page's drag and swipe, as the phone answers them (`watch_queue_edit.dart`), refused alike for an
        // entry no longer queued.
        case "moveInQueue":
            guard let id = args["id"] as? String, let to = args["to"] as? Int else { throw Self.unavailable }
            guard player.moveInQueue(entry: id, to: to) else { throw Self.goneFromQueue }
            return result(true)
        case "removeFromQueue":
            guard let id = args["id"] as? String else { throw Self.unavailable }
            guard player.removeFromQueue(entry: id) else { throw Self.goneFromQueue }
            return result(true)
        case "setPlaying":
            return result(try await setPlaying(args))
        case "control":
            try await control(args)
            return result(true)
        case "seek":
            guard let position = args["position"] as? Double, position.isFinite, let entry = args["queueEntryId"] as? String
            else { return result(false) }
            return result(player.seek(to: max(0, position), entry: entry))
        case "output":
            let route = player.route
            return result(["route": route.name, "routeType": route.type])
        case "setSetting":
            guard let enabled = args["enabled"] as? Bool else { throw Self.unavailable }
            switch args["name"] as? String {
            case "albumArtists":
                guard var config else { throw Self.unavailable }
                config.albumArtists = enabled
                self.config = config
                WatchMode.shared.setListOptions(config)
                push(["albumArtists": enabled])
            default:
                throw Self.unavailable
            }
            return result(true)
        case "artworks":
            return await artworks(args["items"] as? [[String: Any]] ?? [])
        default:
            throw Self.unavailable
        }
    }

    // Home's tiles, as Finamp's quick actions look: the two the watch can do by itself.
    // Finamp: `lib/models/finamp_models.dart`, `DefaultSettings.homeScreenConfiguration`
    private static let actions: [[String: Any]] = [
        ["index": 0, "title": String(localized: "Shuffle Tracks"), "action": "shuffleTracks"],
        ["index": 1, "title": String(localized: "Random Favorite"), "action": "playRandomFavoriteItem"],
    ]

    // Home can shuffle all downloaded tracks or just favourites; a genre limits it to that genre's tracks.
    // Finamp: `lib/services/audio_service_helper.dart`, `AudioServiceHelper.shuffleAll`
    private func shuffle(favoritesOnly: Bool) async throws {
        let count = config?.shuffleCount ?? 250
        let tracks = Array(downloads.allTracks().filter { track in
            !favoritesOnly || track.isFavorite
        }.shuffled().prefix(count))
        let source = favoritesOnly ? String(localized: "Your Likes") : String(localized: "Shuffle All")
        try await start(tracks, at: nil, shuffle: true, source: Self.capped(source), allTracks: !favoritesOnly)
    }

    // MARK: Lists

    // A page is never bigger than the pages ask for, whatever is asked: the phone's own cap (`_defaultPageSize`,
    // `watch_helper.dart`), not Finamp's page size.
    private static let pageLimit = 50

    private func listOptions(_ args: [String: Any], writing: Bool) throws -> [String: Any] {
        guard let type = args["type"] as? String,
              let kind = LibraryKind(rawValue: type) else { throw Self.unavailable }
        // Remote can show this watch's downloads before Watch Mode has ever been turned on.
        var sort = config?.sort[type] ?? WatchModeConfig.Sort(by: "SortName", order: "Ascending")
        if writing {
            guard var config else { throw Self.unavailable }
            if let raw = args["sortBy"] as? String {
                guard let by = WatchSortBy(rawValue: raw), WatchSortBy.options(for: kind).contains(by) else {
                    throw Self.unavailable
                }
                sort.by = by.rawValue
            }
            if let raw = args["sortOrder"] as? String {
                guard let order = WatchSortOrder(rawValue: raw) else { throw Self.unavailable }
                sort.order = order == .ascending ? "Ascending" : "Descending"
            }
            config.sort[type] = sort
            if let favorites = args["favorites"] as? Bool { config.onlyFavorites = favorites }
            if let downloaded = args["downloaded"] as? Bool { config.onlyDownloaded = downloaded }
            self.config = config
            WatchMode.shared.setListOptions(config)
        }
        return [
            "sortBy": Self.watchSort(sort).rawValue, "sortOrder": sort.order.lowercased(),
            "favorites": config?.onlyFavorites ?? false, "downloaded": config?.onlyDownloaded ?? false,
        ]
    }

    private static func watchSort(_ sort: WatchModeConfig.Sort) -> WatchSortBy {
        let key = sort.by.split(separator: ",").first?.lowercased()
        return WatchSortBy.allCases.first { $0.rawValue.lowercased() == key } ?? .sortName
    }

    // Finamp: `lib/screens/downloads_screen.dart`, `DownloadsScreen.build`
    private func list(_ args: [String: Any]) throws -> [String: Any] {
        let type = args["type"] as? String ?? ""
        let offset = max(0, args["offset"] as? Int ?? 0)
        let limit = min(max(args["limit"] as? Int ?? Self.pageLimit, 1), Self.pageLimit)
        let items: [JFItem]
        // By kind (`LibraryKind.order`).
        if type == "downloads" {
            items = narrowed(downloads.collections(), by: args)
        } else if type.hasPrefix("favorite") {
            // The favourites pages name themselves as the parent: no item's ID, so before the parent's check.
            items = offlineTab(type)
        } else if let parent = args["parentId"] as? String {
            let key = "\(type):\(parent)"
            if offset == 0 || children[key] == nil {
                // Another parent: only its lists are kept (an artist's two sections page on their own).
                if !children.keys.contains(where: { $0.hasSuffix(":\(parent)") }) { children = [:] }
                children[key] = self.children(type, of: try Self.id(parent))
            }
            items = children[key] ?? []
        } else {
            // Its first page works the list out afresh, as a parent's does; the next pages page through it while none
            // of its inputs changed.
            let key = tabKey(type, args)
            if offset == 0 || tabList?.key != key { tabList = (key, tab(type, args: args)) }
            items = tabList?.items ?? []
        }
        // The store knows the exact end, even when the last page is full. The first page fills the same controls
        // as the phone's answer, including the overview when Remote shows this watch's downloads.
        var answer = listPage(items, offset: offset, limit: limit)
        // Each download's size and format on this watch (the Downloads tab's rows), on every page.
        if type == "downloads", let rows = answer["items"] as? [[String: Any]] {
            answer["items"] = rows.map { row -> [String: Any] in
                guard let id = row["id"] as? String else { return row }
                let info = downloads.info(id)
                let whole = downloads.isFullyDownloaded(id)
                var row = row
                row["downloadSize"] = info.bytes
                row["downloading"] = !whole
                row["downloadFailed"] = !whole && downloads.hasFailed(id)
                if !info.format.isEmpty { row["downloadFormat"] = info.format }
                return row
            }
        }
        guard offset == 0 else { return answer }
        // A favourites page or a parent's list (an album, a playlist) knows its whole length.
        if type.hasPrefix("favorite") || args["parentId"] is String {
            answer["total"] = items.count
            // As the phone answers it (`_performerIndex`).
            if let performer = args["performerId"] as? String {
                answer["performerIndex"] = items.firstIndex { $0.artistItems?.contains { $0.id == performer } ?? false }
            }
        } else if LibraryKind(rawValue: type) != nil {
            answer["options"] = try listOptions(args, writing: false)
            if type == "downloads" {
                // The Downloads tab's card counts what was chosen to download (its list's items), not every file.
                answer["stats"] = downloads.stats()
            }
        }
        return answer
    }

    private func listPage(_ items: [JFItem], offset: Int = 0, limit: Int = WatchModeHelper.pageLimit) -> [String: Any] {
        let rows = items.dropFirst(offset).prefix(limit).map(row)
        return ["items": rows, "hasMore": offset + rows.count < items.count]
    }

    // Every input of `tab`'s list: the request's narrowing as `narrowed` reads it, the watch's library choices (each
    // tab's sort, the filters, the Artists tab's switch) and the downloads as they are now. The random sort needs none:
    // it is fixed for the launch (`session`).
    private struct TabKey: Equatable {
        let type: String
        let letter: String?
        let search: String?
        let unplayed: Bool
        let genre: String?
        let config: WatchModeConfig?
        let downloads: Int
    }

    private func tabKey(_ type: String, _ args: [String: Any]) -> TabKey {
        TabKey(type: type, letter: Self.letter(args), search: Self.searchTerm(args),
               unplayed: args["unplayed"] as? Bool == true, genre: args["genreId"] as? String, config: config,
               downloads: downloads.changes)
    }

    private func tab(_ type: String, args: [String: Any]) -> [JFItem] {
        let items = offlineTab(type).filter {
            (config?.onlyFavorites != true || $0.isFavorite) &&
                (config?.onlyDownloaded != true || ["MusicArtist", "MusicGenre"].contains($0.type ?? "") ||
                    downloads.isFullyDownloaded($0.id))
        }
        return narrowed(items, by: args)
    }

    private static func searchTerm(_ args: [String: Any]) -> String? {
        guard let search = args["search"] as? String else { return nil }
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // A tab narrowed to a letter, as Finamp's letter filter: "A" to "Z", or "#" for names that start with none.
    // Finamp: `lib/components/MusicScreen/alphabet_item_list.dart`, `_AlphabetListState`
    private static func letter(_ args: [String: Any]) -> String? {
        (args["letter"] as? String).flatMap { LetterFilter.letters.contains($0) ? $0 : nil }
    }

    private func narrowed(_ items: [JFItem], by args: [String: Any]) -> [JFItem] {
        let letter = Self.letter(args)
        let search = Self.searchTerm(args)
        let unplayed = args["unplayed"] as? Bool == true
        let genre = args["genreId"] as? String
        return items.filter { item in
            (genre.map { inGenre(item, $0) } ?? true) &&
                (letter == nil || LetterFilter.letter(of: item.sortName ?? item.name) == letter) &&
                (search.map { (item.name ?? "").localizedStandardContains($0) } ?? true) &&
                (!unplayed || !(item.userData?.played ?? ((item.userData?.playCount ?? 0) > 0)))
        }
    }

    // Whether a downloaded item is in a genre: its own genres (or downloaded directly under that genre);
    // an artist's, through the downloaded albums or tracks they are credited on: as album artist, or with the Artists
    // tab's switch on performing artists, as a track's performer (Finamp's `infoForType` track).
    // Finamp: `lib/services/genre_screen_provider.dart`, `fetchItems`; the phone asks it the same way
    // (`lib/services/watch/watch_genres.dart`, `_genreCount`).
    // An artist's tracks are found by the credit first: a track's genre test can scan a downloaded genre's whole list.
    private func inGenre(_ item: JFItem, _ genre: String) -> Bool {
        if item.type == "MusicArtist", !(config?.albumArtists ?? true) {
            return downloads.allTracks().contains { track in
                (track.artistItems?.contains { $0.id == item.id } ?? false) && inGenre(track, genre)
            }
        }
        if item.type == "MusicArtist" {
            return downloads.collections().contains { album in
                (album.genreItems?.contains { $0.id == genre } ?? false) &&
                    (album.albumArtists?.contains { $0.id == item.id } ?? false)
            } || downloads.allTracks().contains { track in
                (track.albumArtists?.contains { $0.id == item.id } ?? false) && inGenre(track, genre)
            }
        }
        return (item.genreItems?.contains { $0.id == genre } ?? false) || downloads.collection(genre, containsTrack: item.id)
    }

    // Finamp: `lib/components/ArtistScreen/artist_screen_content.dart`, `_ArtistScreenContentState.build`
    private func children(_ type: String, of parent: String) -> [JFItem] {
        switch type {
        case "artists":
            // Albums only: a track downloaded on its own is a collection too, but not one of the artist's albums.
            // And the albums known only through the artist's downloaded tracks (an artist's own download).
            return inArtistOrder(downloads.collections().filter {
                $0.type == "MusicAlbum" && ($0.albumArtists?.contains { $0.id == parent } ?? false)
            } + downloads.albumsOfTracks(byAlbumArtist: parent))
        case "appearsOn":
            // Offline as Finamp: the downloaded albums the artist performs on without being their album artist; a
            // performer is found through the album's tracks, as Finamp's downloads query does (`infoFor`).
            // Finamp: `lib/services/downloads_service.dart`, `DownloadsService.getAllCollections`
            let performedOn = Set(downloads.allTracks().compactMap { track in
                (track.artistItems?.contains { $0.id == parent } ?? false) ? track.albumID : nil
            })
            // And the albums known only through those tracks (a playlist's guest performer), not the artist's own.
            let known = downloads.albumsOfTracks(byPerformer: parent).filter {
                !($0.albumArtists?.contains { $0.id == parent } ?? false)
            }
            return inArtistOrder(downloads.collections().filter { album in
                album.type == "MusicAlbum" && !(album.albumArtists?.contains { $0.id == parent } ?? false)
                    && ((album.artistItems?.contains { $0.id == parent } ?? false) || performedOn.contains(album.id))
            } + known)
        default:
            return downloads.tracks(of: parent)
        }
    }

    // An artist's albums as the artist page orders them (`WatchModeConfig.artistAlbumsSort`: release date, then name),
    // as Remote's from Finamp's artist screen.
    // Finamp: `lib/components/ArtistScreen/artist_screen_content.dart`, `_ArtistScreenContentState.build`
    private func inArtistOrder(_ albums: [JFItem]) -> [JFItem] {
        let sorted = albums.sorted { a, b in
            let (first, second) = (a.premiereDate ?? String(a.productionYear ?? 0), b.premiereDate ?? String(b.productionYear ?? 0))
            if first != second { return first < second }
            return (a.name ?? "").localizedStandardCompare(b.name ?? "") == .orderedAscending
        }
        let descending = config?.artistAlbumsSort.order.caseInsensitiveCompare("Descending") == .orderedSame
        return descending ? sorted.reversed() : sorted
    }

    // Finamp: `lib/services/music_screen_provider.dart`, `_buildHomeSectionItemsOffline`
    private func offlineTab(_ type: String) -> [JFItem] {
        let collections = downloads.collections()
        // In the tab's own sort, as Finamp sorts downloaded items.
        // Finamp: `lib/services/music_screen_provider.dart`, `_buildHomeSectionItemsOffline`
        let sort = config?.sort[type] ?? WatchModeConfig.Sort(by: "SortName", order: "Ascending")
        func inTabOrder(_ items: [JFItem]) -> [JFItem] {
            let by = Self.watchSort(sort).resolved(offline: true)
            // A stable order for successive pages and for tapping a track from that list.
            if by == .random {
                return items.sorted { "\(session)\($0.id)".hashValue < "\(session)\($1.id)".hashValue }
            }
            let sorted = items.sorted { a, b in
                let comparison: ComparisonResult = switch by {
                case .album: (a.album ?? "").localizedStandardCompare(b.album ?? "")
                case .albumArtist: (a.albumArtist ?? "").localizedStandardCompare(b.albumArtist ?? "")
                // Finamp: `lib/services/music_screen_provider.dart`, `sortItems` (the artists in name order, then
                // joined)
                case .artist: (a.artists?.sorted().joined(separator: ", ") ?? "").localizedStandardCompare(b.artists?.sorted().joined(separator: ", ") ?? "")
                case .premiereDate: (a.premiereDate ?? String(a.productionYear ?? 0)).compare(b.premiereDate ?? String(b.productionYear ?? 0))
                case .dateCreated: (a.dateCreated ?? "").compare(b.dateCreated ?? "")
                case .runtime: a.seconds == b.seconds ? .orderedSame : a.seconds < b.seconds ? .orderedAscending : .orderedDescending
                // Finamp's sort name, as its offline sort (`lib/services/music_screen_provider.dart`, `sortItems`),
                // else the name.
                case .sortName: (a.sortName ?? a.name ?? "").localizedStandardCompare(b.sortName ?? b.name ?? "")
                default: .orderedSame
                }
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return (a.name ?? "").localizedStandardCompare(b.name ?? "") == .orderedAscending
            }
            return sort.order.caseInsensitiveCompare("Descending") == .orderedSame ? sorted.reversed() : sorted
        }
        switch type {
        case "albums": return inTabOrder(collections.filter { $0.type == "MusicAlbum" })
        case "playlists": return inTabOrder(collections.filter { $0.type == "Playlist" })
        case "tracks": return inTabOrder(downloads.allTracks())
        case "favorites": return inTabOrder(downloads.allTracks().filter(\.isFavorite))
        case "favoriteAlbums": return inTabOrder(collections.filter { $0.type == "MusicAlbum" && $0.isFavorite })
        // The Artists tab's artists that are favourites: only a downloaded artist carries its favourite flag.
        case "favoriteArtists": return inTabOrder(offlineTab("artists").filter(\.isFavorite))
        case "artists":
            // The Artists tab's switch: downloaded artists and album artists, or performing artists.
            return inTabOrder(artists(albumArtists: config?.albumArtists ?? true))
        case "genres":
            // The genres of what is downloaded (including genres downloaded directly), once each.
            var seen = Set<String>()
            var items: [JFItem] = []
            for genre in collections where genre.type == "MusicGenre" && seen.insert(genre.id).inserted {
                items.append(genre)
            }
            let named = (collections + downloads.allTracks()).flatMap { $0.genreItems ?? [] }
            for genre in named where seen.insert(genre.id).inserted {
                items.append(JFItem(id: genre.id, name: genre.name, type: "MusicGenre"))
            }
            return inTabOrder(items)
        default: return []
        }
    }

    // The downloads' artists: downloaded artists and album artists, or (`albumArtists` false) the tracks' performers.
    private func artists(albumArtists: Bool) -> [JFItem] {
        let collections = downloads.collections()
        var seen = Set<String>()
        let direct = Dictionary(uniqueKeysWithValues: collections.filter { $0.type == "MusicArtist" }.map { ($0.id, $0) })
        var items: [JFItem] = []
        if albumArtists {
            for artist in direct.values where seen.insert(artist.id).inserted { items.append(artist) }
        }
        let named = albumArtists ? (collections + downloads.allTracks()).flatMap { $0.albumArtists ?? [] }
            : downloads.allTracks().flatMap { $0.artistItems ?? [] }
        for artist in named where seen.insert(artist.id).inserted {
            items.append(direct[artist.id] ?? JFItem(id: artist.id, name: artist.name, type: "MusicArtist"))
        }
        return items
    }

    // Each kind matched by name without case, as Finamp's offline lists filter by name.
    // Finamp: `lib/services/downloads_service.dart`, `DownloadsService.getAllCollections`
    private func search(_ query: String) -> [String: Any] {
        let sections = LibraryKind.order.map(\.type)
        // Artists as the phone's search lists them (`watch_search.dart`): album artists, then the artists credited only
        // on tracks.
        let matches = { (artist: JFItem) in (artist.name ?? "").localizedCaseInsensitiveContains(query) }
        let byName = { (a: JFItem, b: JFItem) in (a.name ?? "").localizedStandardCompare(b.name ?? "") == .orderedAscending }
        let albumArtists = artists(albumArtists: true).filter(matches).sorted(by: byName)
        let named = Set(albumArtists.map(\.id))
        let performing = artists(albumArtists: false).filter { matches($0) && !named.contains($0.id) }.sorted(by: byName)
        var found: [String: Any] = [
            "artists": albumArtists.prefix(Self.searchLimit).map(row),
            "performingArtists": performing.prefix(Self.searchLimit).map(row),
        ]
        for section in sections where section != "artists" {
            let items = section == "tracks" ? searchTracks(query) : Array(
                offlineTab(section).filter { ($0.name ?? "").localizedCaseInsensitiveContains(query) }
                    .prefix(Self.searchLimit)
            )
            found[section] = items.map(row)
        }
        return found
    }

    // A search's tracks, as the phone's helper lists them: those whose name holds the text, then tracks of the artists
    // whose name holds it (so a track shows when any of its artists matches), once each, each part with its own share.
    // A tap plays this same list.
    private func searchTracks(_ query: String) -> [JFItem] {
        let all = offlineTab("tracks")
        let named = Array(all.filter { ($0.name ?? "").localizedCaseInsensitiveContains(query) }.prefix(Self.searchLimit))
        let taken = Set(named.map(\.id))
        let byArtist = all.filter { track in
            !taken.contains(track.id) && (track.artists ?? []).contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return named + byArtist.prefix(Self.searchLimit)
    }

    private static let searchLimit = 5

    // A genre's page: its three counts from the downloads (`GenreView`).
    // Finamp: `lib/services/genre_screen_provider.dart`, `getCuratedItemsOffline` (the counting)
    private func genreInfo(_ genre: String) -> [String: Any] {
        [
            "albums": downloads.collections().filter { $0.type == "MusicAlbum" && inGenre($0, genre) }.count,
            "tracks": downloads.allTracks().filter { inGenre($0, genre) }.count,
            "artists": offlineTab("artists").filter { inGenre($0, genre) }.count,
        ]
    }

    // As Finamp counts them: every track of the artist's, their own albums' and the ones they only perform on.
    // Finamp: `lib/services/artist_content_provider.dart`, `getArtistTracks`
    private func artistTrackCount(_ id: String) -> Int {
        downloads.allTracks().filter { track in
            (track.albumArtists?.contains { $0.id == id } ?? false) ||
                (track.artistItems?.contains { $0.id == id } ?? false)
        }.count
    }

    // Finamp: `lib/components/ArtistScreen/artist_screen_content_flexible_space_bar.dart`,
    // `ArtistScreenContentFlexibleSpaceBar.build`
    private func artistPage(_ artist: JFItem) -> [String: Any] {
        let albums = children("artists", of: artist.id)
        let others = children("appearsOn", of: artist.id)
        children = ["artists:\(artist.id)": albums, "appearsOn:\(artist.id)": others]
        return [
            "tracks": artistTrackCount(artist.id),
            "albums": albums.count,
            "favorite": artist.isFavorite,
            "genreItems": genreItems(artist),
            "sections": config?.artistSections ?? ["albums", "appearsOn"],
            "albumPage": listPage(albums),
            "appearsOnPage": listPage(others),
        ]
    }

    // An item's row; a track's also with its own artists and album (its menu's header chips, its album chip), as the
    // phone answers.
    private func trackRow(_ item: JFItem) -> [String: Any] {
        var answer = row(item)
        if item.type == "Audio" {
            answer["artists"] = (item.artistItems ?? []).prefix(8).map { ["id": $0.id, "name": Self.capped($0.name)] }
            answer["album"] = Self.capped(item.album ?? "")
            answer["albumId"] = item.albumID ?? ""
        }
        return answer
    }

    // Every tab's sort and order and the global filters, pushed as the phone's `listOptions` (the watch's own here).
    private func allListOptions() -> [String: Any] {
        let tabs = LibraryKind.order.map(\.type)
        var sorts: [String: Any] = [:]
        for tab in tabs {
            if let options = try? listOptions(["type": tab], writing: false) {
                sorts[tab] = ["sortBy": options["sortBy"] as Any, "sortOrder": options["sortOrder"] as Any]
            }
        }
        return ["favorites": config?.onlyFavorites ?? false, "downloaded": config?.onlyDownloaded ?? false, "tabs": sorts]
    }

    // The item can come from a page or from the download index.
    private func item(_ id: Any?) throws -> JFItem {
        let id = try Self.id(id)
        if let known = sent[id] ?? downloads.item(id) { return known }
        // Known only through the downloads (an album through its tracks, a genre or an artist through a credit), with
        // their names: remembered, so the queue's "From" and Recently Played find them.
        if let derived = downloads.albumOfTracks(id) ?? downloads.genreOfItems(id) ?? downloads.artistOfItems(id) {
            remember(derived)
            return derived
        }
        throw Self.unavailable
    }

    // Only the 32 hexadecimal characters of an item ID can be used in a file name.
    private static func id(_ value: Any?) throws -> String {
        guard let id = value as? String, id.utf8.count == 32, id.utf8.allSatisfy({ $0 < 128 && Character(UnicodeScalar($0)).isHexDigit })
        else {
            throw PhoneError.phone(String(localized: "Couldn't find this item"))
        }
        return id
    }

    // MARK: Rows

    private static func capped(_ text: String?) -> String { String((text ?? "").prefix(300)) }

    // Finamp: `lib/models/jellyfin_models.dart`, `BaseItemDto.imageId`
    private func artworkKey(_ item: JFItem) -> String {
        if let cover = item.cover { return "\(cover.itemID)-\(cover.tag)" }
        if item.type == "Playlist" { return "first-\(item.id)" }
        if item.type == "MusicArtist", downloads.hasCover(itemID: item.id) { return "artist-\(item.id)" }
        return ""
    }

    private func coverID(of item: JFItem) -> String? {
        if let id = item.cover?.itemID { return id }
        guard item.type == "Playlist" else { return nil }
        if playlistCovers[item.id] == nil, let first = children("playlists", of: item.id).first?.cover?.itemID {
            playlistCovers[item.id] = first
        }
        return playlistCovers[item.id]
    }

    private static func kind(_ item: JFItem) -> String {
        switch item.type {
        case "MusicAlbum": "albums"
        case "Playlist": "playlists"
        case "MusicArtist": "artists"
        case "Audio": "tracks"
        case "MusicGenre": "genres"
        default: ""
        }
    }

    private func addColors(of item: JFItem, to target: inout [String: Any]) {
        guard let id = coverID(of: item) else { return }
        guard let colors = downloads.colors(forCover: id) else {
            if downloads.hasCover(itemID: id), loggedMissingPalette.insert(id).inserted {
                WatchLog.warning("downloads: a cover has no palette; re-download to restore colours")
            }
            return
        }
        if let menu = colors.menuDictionary {
            target["coverMenu"] = menu
        } else if loggedMissingPalette.insert(id).inserted {
            WatchLog.warning(
                "downloads: a cover has an older partial palette; re-download for full menu colours"
            )
        }
        target["coverColor"] = colors.color
        target["coverPrimary"] = colors.primary
        target["coverSecondary"] = colors.secondary
    }

    // A list row, as `_rows` in the phone's helper builds it.
    // Finamp: `lib/services/generate_subtitle.dart`, `generateSubtitle`
    private func row(_ item: JFItem) -> [String: Any] {
        remember(item)
        let album = item.type == "MusicAlbum"
        let artists = item.artists.flatMap { $0.isEmpty ? nil : $0.joined(separator: ", ") }
        // An album's subtitle as Finamp's: its album artists in their own order when there are several or they differ
        // from its album-artist text, else that text.
        let named = item.albumArtists ?? []
        let albumArtist = !named.isEmpty && (named.count > 1 || named.first?.name != item.albumArtist)
            ? named.map { $0.name ?? "" }.joined(separator: ", ") : item.albumArtist ?? named.first?.name
        // A BlurHash is a few dozen characters; a longer text isn't one.
        let blurHash = item.blurHash.count <= 100 ? item.blurHash : ""
        var row: [String: Any] = [
            "id": item.id,
            "name": Self.capped(item.name),
            "subtitle": Self.capped(album ? albumArtist ?? artists : artists ?? albumArtist),
            "artistId": (album ? item.albumArtists?.first?.id : item.artistItems?.first?.id) ?? "",
            "artworkKey": artworkKey(item),
            "blurHash": blurHash,
            "duration": item.seconds,
            "year": item.productionYear ?? 0,
            "releaseDate": Self.releaseDate(item),
            "trackCount": item.childCount ?? 0,
            "favorite": item.isFavorite,
            "downloaded": downloads.isDownloaded(item.id),
            "kind": Self.kind(item),
        ]
        // The download marks the cards draw, as the phone sends them: a track with its file here, and a collection
        // downloaded as part of another (an album of an artist's download).
        if item.type == "Audio", downloads.fileURL(forTrack: item.id) != nil { row["onDevice"] = true }
        let lockType = item.type == "Audio" ? "track" : item.type == "MusicAlbum" ? "album" : nil
        if let lockType, downloads.downloadLock(for: item.id, itemType: lockType, trackCount: item.childCount ?? 0) != nil {
            row["downloadLocked"] = true
        }
        if album {
            row["artists"] = (item.albumArtists ?? []).prefix(5).map { ["id": $0.id, "name": Self.capped($0.name)] }
        }
        if item.genreItems?.isEmpty == false { row["genreItems"] = genreItems(item) }
        // A playlist's own entry, as the phone sends it: the same track can be in a playlist more than once.
        if let entry = item.playlistItemID { row["playlistEntryId"] = entry }
        addColors(of: item, to: &row)
        return row
    }

    // The genre chips and rows, as the phone sends them (`watchGenreItems`).
    private func genreItems(_ item: JFItem) -> [[String: String]] {
        (item.genreItems ?? []).map { ["id": $0.id, "name": Self.capped($0.name)] }
    }

    private func remember(_ item: JFItem) {
        if sent.updateValue(item, forKey: item.id) == nil { sentOrder.append(item.id) }
        if sentOrder.count > Self.sentLimit { sent[sentOrder.removeFirst()] = nil }
    }

    // The release date shows the premiere year
    // or the production year if the date is missing or invalid.
    // Finamp: `lib/services/datetime_helper.dart`, `ReleaseDateHelper.autoFormat`
    private static func releaseDate(_ item: JFItem) -> String {
        if let premiere = item.premiereDate, let year = Int(premiere.prefix(4)), year > 1 { return String(year) }
        return item.productionYear.map(String.init) ?? ""
    }

    // MARK: Playing

    private static let queueWindow = 30

    private var upcoming: ArraySlice<QueueEntry> {
        guard let index = player.index, index + 1 < player.entries.count else { return [] }
        return player.entries[(index + 1)...]
    }

    private var played: ArraySlice<QueueEntry> {
        guard let index = player.index, index > 0 else { return [] }
        return player.entries[..<index]
    }

    // Finamp: `lib/services/queue_service.dart`, `QueueService.generateMediaItem`
    private func queueRow(_ entry: QueueEntry) -> [String: Any] {
        var result = row(entry.track)
        result["entryId"] = entry.id
        result["subtitle"] = Self.capped(entry.track.artists?.joined(separator: ", "))
        return result
    }

    // Finamp: `lib/services/music_providers.dart`, `getPlayableSlice`
    private func play(_ args: [String: Any]) async throws {
        let type = args["type"] as? String ?? ""
        let startID = args["startId"] as? String
        let shuffle = args["shuffle"] as? Bool ?? false
        let count = config?.shuffleCount ?? 250
        // Finamp includes a few earlier tracks and up to `count` tracks from the tapped one.
        let tapped = min(max(args["index"] as? Int ?? 0, 0), 100_000)
        // Finamp: up to 20 before, fewer for a short play (a tenth of it).
        // Finamp: `lib/services/music_providers.dart`, `getPlayableSlice`
        let from = tapped - min(min(20, (count + 9) / 10), tapped)
        let window = tapped - from + count
        var tracks: [JFItem]
        let source: String
        var sourceItem: JFItem?
        switch (type, args["parentId"] as? String) {
        case ("favorites", _):
            tracks = offlineTab("favorites")
            source = String(localized: "Your Likes")
        case ("tracks", nil):
            tracks = Array(tab("tracks", args: args).dropFirst(from).prefix(window))
            // A genre's Tracks list plays from the genre, as the phone's (`_playTracksPage`).
            let genre = (args["genreId"] as? String).flatMap { sent[$0] ?? downloads.item($0) ?? downloads.genreOfItems($0) }
            source = genre.map { Self.capped($0.name) } ?? String(localized: "All Tracks")
        case ("downloads", _):
            // The tracks downloaded on their own, as the Downloads page lists them.
            tracks = downloads.collections().filter { $0.type == "Audio" }.flatMap { downloads.tracks(of: $0.id) }
            source = String(localized: "Downloads")
        case ("item", _):
            let seed = try item(args["id"])
            tracks = try menuTracks(seed)
            source = Self.capped(seed.name)
            // What "From" opens and Home's Recently Played lists, once it plays (`start`).
            if ["MusicAlbum", "Playlist", "MusicArtist"].contains(seed.type) { sourceItem = seed }
        case ("search", _):
            let query = args["query"] as? String ?? ""
            tracks = searchTracks(query)
            source = Self.capped(query)
        case (_, let parent?):
            let collection = try item(parent)
            let key = "\(type):\(collection.id)"
            tracks = children[key] ?? children(type, of: collection.id)
            source = Self.capped(collection.name)
            sourceItem = collection
        default:
            throw Self.unavailable
        }
        let albumShuffle = args["albumShuffle"] as? Bool == true
        if albumShuffle { tracks = Self.shuffledAlbums(tracks) }
        let entry = args["playlistEntryId"] as? String
        var start = entry.flatMap { entry in tracks.firstIndex { $0.playlistItemID == entry } }
            ?? startID.flatMap { id in tracks.firstIndex { $0.id == id } }
        // A list in a random order answers differently each time: the tapped track then goes first, as on the phone.
        if let startID, start == nil {
            tracks.insert(try item(startID), at: 0)
            start = 0
        }
        if start == nil, !shuffle { start = 0 }
        try await self.start(
            tracks, at: start, shuffle: shuffle && !albumShuffle, source: source, sourceItem: sourceItem,
            allTracks: type == "tracks" && args["parentId"] == nil && args["genreId"] == nil
        )
    }

    private func menuTracks(_ item: JFItem) throws -> [JFItem] {
        switch item.type {
        case "Audio":
            return downloads.fileURL(forTrack: item.id) != nil ? [item] : []
        case "MusicArtist":
            // As Finamp plays an artist offline: the tracks of their albums and every track they perform on, once each
            // (their own download's among them), album by album.
            // Finamp: `lib/services/artist_content_provider.dart`, `getArtistTracks`
            return sortedLikeAlbums(downloads.allTracks().filter {
                $0.albumArtists?.contains { $0.id == item.id } == true || $0.artistItems?.contains { $0.id == item.id } == true
            })
        case "MusicGenre":
            let own = downloads.tracks(of: item.id)
            if !own.isEmpty { return own }
            return Self.inAlbumOrder(downloads.allTracks().filter { inGenre($0, item.id) })
        case "MusicAlbum", "Playlist":
            return downloads.tracks(of: item.id)
        default: throw Self.unavailable
        }
    }

    // Tracks gathered from the downloads (which have no order of their own): album by album, each in its disc and
    // track order, as a genre's own download plays them.
    private static func inAlbumOrder(_ tracks: [JFItem]) -> [JFItem] {
        tracks.sorted { a, b in
            let albums = (a.album ?? "").localizedStandardCompare(b.album ?? "")
            if albums != .orderedSame { return albums == .orderedAscending }
            return (a.parentIndexNumber ?? 0, a.indexNumber ?? 0, a.name ?? "") < (b.parentIndexNumber ?? 0, b.indexNumber ?? 0, b.name ?? "")
        }
    }

    // An artist's tracks as Finamp orders them to play: grouped by album, each album's tracks in disc and track order,
    // the albums in the artist page's album order. That order is always release date (`WatchModeConfig.artistAlbumsSort`,
    // Finamp's default, `lib/components/MusicScreen/sort_and_filter_row.dart`, `type.defaultArtistAlbumSort`), so only
    // it and Finamp's fallback, the album's name, are here.
    // Jellyfin's dates are ISO 8601 in UTC, which sort as text in date order.
    // Finamp: `lib/services/music_providers.dart`, `getChildTracks`
    // Finamp: `lib/services/music_screen_provider.dart`, `sortTracksLikeAlbums`
    private func sortedLikeAlbums(_ tracks: [JFItem]) -> [JFItem] {
        // Finamp's `compareNullable`: a missing value after the others, or before them with `nilFirst`.
        func compare<T: Comparable>(_ a: T?, _ b: T?, nilFirst: Bool = false) -> Int {
            switch (a, b) {
            case (nil, nil): return 0
            case (nil, _): return nilFirst ? -1 : 1
            case (_, nil): return nilFirst ? 1 : -1
            case let (a?, b?): return a < b ? -1 : a > b ? 1 : 0
            }
        }
        // Finamp's `compareAlbumName`: names that start with numbers by those numbers, then as text.
        func compareAlbumName(_ a: String?, _ b: String?) -> Int {
            guard let a, let b else { return compare(a, b) }
            let digits = { (name: String) in Int(String(name.prefix { ("0"..."9").contains($0) })) }
            if let numberA = digits(a), let numberB = digits(b), numberA != numberB { return numberA < numberB ? -1 : 1 }
            return compare(a, b)
        }
        var albums: [[JFItem]] = []
        var place: [String: Int] = [:]
        for track in tracks {
            let key = track.albumID ?? track.id
            if let at = place[key] { albums[at].append(track) } else { place[key] = albums.count; albums.append([track]) }
        }
        let sorted = albums.map { album in
            album.sorted { a, b in
                let order = [compare(a.parentIndexNumber, b.parentIndexNumber), compare(a.indexNumber, b.indexNumber),
                             compare(a.sortName ?? a.name, b.sortName ?? b.name)]
                return (order.first { $0 != 0 } ?? 0) < 0
            }
        }
        let sort = config?.artistAlbumsSort ?? WatchModeConfig.Sort(by: "PremiereDate", order: "Ascending")
        let modifier = sort.order.caseInsensitiveCompare("Descending") == .orderedSame ? -1 : 1
        let byDate = Self.watchSort(sort) == .premiereDate
        return sorted.sorted { albumA, albumB in
            let (a, b) = (albumA[0], albumB[0])
            guard byDate else { return compareAlbumName(a.album ?? a.name, b.album ?? b.name) * modifier < 0 }
            let dates = compare(a.premiereDate?.trimmingCharacters(in: .whitespaces),
                                b.premiereDate?.trimmingCharacters(in: .whitespaces), nilFirst: true)
            return (dates != 0 ? dates : compareAlbumName(a.album, b.album)) * modifier < 0
        }.flatMap { $0 }
    }

    private static func shuffledAlbums(_ tracks: [JFItem]) -> [JFItem] {
        let albums = Dictionary(grouping: tracks) { $0.albumID ?? $0.id }
        return albums.values.shuffled().flatMap { $0 }
    }

    private func start(
        _ tracks: [JFItem], at index: Int?, shuffle: Bool, source: String, sourceItem: JFItem? = nil,
        allTracks: Bool = false
    ) async throws {
        guard !tracks.isEmpty else { throw PhoneError.phone(String(localized: "Nothing to play")) }
        try await player.play(tracks, startAt: index, shuffle: shuffle)
        // Only once it plays: a play that fails (no headphones chosen) leaves the queue, its "From" and Home's Recently
        // Played as they were. Recently Played lists what the phone's does: albums, playlists and artists
        // (`watch_home.dart`), which are also what "From" opens.
        queueSource = source
        fromAllTracks = allTracks
        let collection = sourceItem.flatMap { ["MusicAlbum", "Playlist", "MusicArtist"].contains($0.type ?? "") ? $0 : nil }
        queueSourceItem = collection
        if let collection { played(collection) }
    }

    private func played(_ collection: JFItem) {
        recent.removeAll { $0.id == collection.id }
        recent.insert(collection, at: 0)
        recent = Array(recent.prefix(Self.recentLimit))
        UserDefaults.standard.set(try? JSONEncoder().encode(recent), forKey: "watchModeRecent")
    }

    // A press of the play button, as the state it chose; dropped when another entry plays by now. Answered with now
    // playing, as the phone answers it.
    private func setPlaying(_ args: [String: Any]) async throws -> [String: Any] {
        guard let playing = args["playing"] as? Bool, let seq = args["seq"] as? Int, let launch = args["launch"] as? Double
        else { throw Self.unavailable }
        // An older press, or the same one sent again, changes nothing; only the newest settles.
        guard launch > newestPress.launch || (launch == newestPress.launch && seq > newestPress.seq) else {
            return ["seq": seq, "state": nowPlaying()]
        }
        newestPress = (launch, seq)
        if args["queueEntryId"] as? String == player.current?.id {
            wantedPlaying = playing
            do {
                try await player.setPlaying(playing)
                // Starting can wait for the route picker; a newer press made meanwhile wins.
                if player.playing != wantedPlaying { try await player.setPlaying(wantedPlaying) }
            } catch {
                // The press is answered all the same (it isn't sent again); what stopped it shows once.
                PhoneMessage.show(error)
            }
        }
        if newestPress == (launch, seq) { pressSettled = ["launch": launch, "seq": seq] }
        return ["seq": seq, "state": nowPlaying()]
    }

    private func control(_ args: [String: Any]) async throws {
        switch args["action"] as? String {
        case "next": player.next()
        case "previous": player.previous()
        case "toggleLoop": player.toggleLoop()
        case "togglePlaybackOrder": player.toggleOrder()
        case "play": try await player.setPlaying(true)
        case "pause": try await player.setPlaying(false)
        case "skipTo":
            guard let entry = args["id"] as? String, player.skip(toEntry: entry) else {
                throw PhoneError.phone(String(localized: "That track is no longer in the queue"))
            }
        case let action:
            // Its name only when it is one of the watch's own words (letters), never anything else a request carried.
            let named = action.flatMap { $0.count <= 30 && $0.allSatisfy { $0.isASCII && $0.isLetter } ? $0 : nil }
            WatchLog.warning("control: \(named ?? "an unknown action") isn't available in Watch Mode")
            throw Self.unavailable
        }
    }

    // The now-playing dict, as `_nowPlaying` in the phone's helper builds it.
    // Finamp: `lib/l10n/app_en.arb`, `playbackModeLocal`
    private func nowPlaying() -> [String: Any] {
        revision += 1
        let now = Date().timeIntervalSince1970
        guard let entry = player.current, let index = player.index else {
            return ["hasTrack": false, "playing": false, "advancing": false, "position": 0.0, "updatedAt": now,
                    "phoneSession": session, "rev": revision]
        }
        let track = entry.track
        // An empty list is a choice. Only missing lists need the local label and file extension.
        let info = downloads.trackInfo(track.id)
        var features = info.features ?? [String(localized: "Locally Playing")]
        var shortFeatures = info.shortFeatures ?? [["type": "mode", "mode": "local"]]
        if info.features == nil || info.shortFeatures == nil,
           let ext = downloads.fileURL(forTrack: track.id)?.pathExtension, ext != "audio" {
            if info.features == nil { features.append(ext.uppercased()) }
            if info.shortFeatures == nil { shortFeatures.append(["type": "format", "codec": ext.uppercased()]) }
        }
        // Finamp keeps the artists in their own order here.
        let artists = (track.artists ?? []).joined(separator: ", ")
        var state: [String: Any] = [
            "hasTrack": true,
            "id": track.id,
            "queueEntryId": entry.id,
            "title": Self.capped(track.name),
            "artist": Self.capped(artists.isEmpty ? track.albumArtist : artists),
            "artworkKey": artworkKey(track),
            "blurHash": track.blurHash.count <= 100 ? track.blurHash : "",
            "artists": (track.artistItems ?? []).prefix(8).map { ["id": $0.id, "name": Self.capped($0.name)] },
            "features": features,
            "shortFeatures": shortFeatures,
            "duration": track.seconds,
            "position": player.position,
            "updatedAt": now,
            "phoneSession": session,
            "rev": revision,
            "speed": 1.0,
            "playing": player.playing,
            "advancing": player.advancing,
            "loop": player.loop,
            "shuffled": player.shuffled,
            "radio": false,
            "radioAvailable": false,
            "queueSource": queueSource,
            "queueIndex": index + 1,
            "queueCount": player.entries.count,
            "queueRemaining": upcoming.reduce(0) { $0 + $1.track.seconds },
            // The watch has no "Next Up": the queue page lists its rows without headings.
            "queueNextUp": 0,
            // All of it is "the queue": the count the queue page's "… N more" needs, as the phone's `queueRest`.
            "queueRest": upcoming.count,
            "favorite": track.isFavorite,
            "upNext": upcoming.prefix(2).map { ["id": $0.track.id, "artworkKey": artworkKey($0.track)] },
            "queueEntryIds": upcoming.prefix(Self.queueWindow).map(\.id),
            "fadeIn": 0.0,
            "fadeOut": 0.0,
        ]
        if fromAllTracks {
            state["queueSourceType"] = "allTracks"
        } else if let source = queueSourceItem {
            state["queueSourceId"] = source.id
            state["queueSourceType"] = Self.kind(source)
        }
        addColors(of: track, to: &state)
        if let pressSettled { state["watchPress"] = pressSettled }
        // Remembered, so their covers (the album's) can be found when Playback loads them ahead.
        remember(track)
        upcoming.prefix(2).forEach { remember($0.track) }
        return state
    }

    // MARK: Covers

    // Covers and palettes by "<id>-<size>", as the phone answers `artworks`: the ones found, and the ones that have none.
    private func artworks(_ requests: [[String: Any]]) async -> [String: Any] {
        var covers: [String: Data] = [:]
        var colors: [String: [String: Any]] = [:]
        var missing: [String] = []
        await withTaskGroup(of: (String, Data?, DownloadStore.CoverColors?, Bool).self) { group in
            for request in requests.prefix(20) {
                guard let id = request["id"] as? String, let asked = request["size"] as? Int else { continue }
                let artworkKey = request["artworkKey"] as? String ?? ""
                let colorsOnly = request["colorsOnly"] as? Bool == true
                let size = min(max(asked, 16), 1200)
                group.addTask {
                    let found = await self.cover(id, artworkKey: artworkKey, size: size, colorsOnly: colorsOnly)
                    return ("\(id)-\(asked)", found.data, found.colors, colorsOnly)
                }
            }
            for await (key, data, palette, colorsOnly) in group {
                if let menu = palette?.menuDictionary { colors[key] = menu }
                if colorsOnly { continue }
                if let data { covers[key] = data } else { missing.append(key) }
            }
        }
        return ["artworks": covers, "colors": colors, "missing": missing]
    }

    private static func coverID(fromArtworkKey key: String) -> String? {
        if key.hasPrefix("artist-") { return try? id(String(key.dropFirst("artist-".count))) }
        if key.hasPrefix("first-") || key.isEmpty { return nil }
        return try? id(String(key.split(separator: "-", maxSplits: 1).first ?? ""))
    }

    // The stored cover is scaled to the requested size before the page decodes it, alongside its saved palette.
    private func cover(
        _ id: String, artworkKey: String, size: Int, colorsOnly: Bool
    ) async -> (data: Data?, colors: DownloadStore.CoverColors?) {
        guard let id = try? Self.id(id) else { return (nil, nil) }
        let known = sent[id] ?? downloads.item(id)
        let coverItem: String
        // A playlist without a cover of its own shows its first track's.
        if let playlist = known, playlist.type == "Playlist", playlist.cover == nil {
            guard let first = coverID(of: playlist) else { return (nil, nil) }
            coverItem = first
        } else {
            coverItem = known?.cover?.itemID ?? Self.coverID(fromArtworkKey: artworkKey) ?? id
        }
        let palette = downloads.colors(forCover: coverItem)
        if colorsOnly { return (nil, palette) }
        guard let data = downloads.cover(itemID: coverItem) else { return (nil, palette) }
        // Scaled off the main actor, so a batch's covers are made side by side while the list keeps scrolling.
        let scaled = await Task.detached(priority: .userInitiated) { Self.scaled(data, to: size) }.value
        return (scaled, palette)
    }

    // ImageIO can make the thumbnail without decoding a large image at full size.
    nonisolated private static func scaled(_ data: Data, to side: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.85)
    }
}
