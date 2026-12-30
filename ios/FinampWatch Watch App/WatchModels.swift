import Foundation

// A plain value, compared off the main actor too (Playback's `Equatable` artist chips).
nonisolated struct LibraryItem: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    // Image ID plus tag; empty when there is no cover.
    let artworkKey: String
    // Playback and queue can open a destination before its full header has arrived.
    var needsDetails = false
    // Destination type in mixed lists.
    var kind = ""
    // Seconds; zero means unknown.
    var duration: Double = 0
    // Zero means unknown.
    var year = 0
    // Finamp's formatted release date (its Release Date Format setting); empty when unknown.
    var releaseDate = ""
    // Album or playlist total; zero means unknown.
    var trackCount = 0
    var blurHash = ""
    // Album artist for albums, first artist for tracks.
    var artistID = ""
    // Includes queued downloads.
    var downloaded = false
    // Downloaded only as part of another download (an album of an artist's download): marked as downloaded.
    var downloadLocked = false
    // A track whose file is on the iPhone (Finamp's SD-card mark in lists).
    var onDevice = false
    // A row of the Downloads tab: the download's size in bytes and its format ("AAC@256"), on the phone or this watch.
    var downloadSize: Int64 = 0
    var downloadFormat = ""
    // Still downloading (or queued): the row says so in place of its size.
    var downloading = false
    // A watch download of it failed (This Watch's list): "Failed" instead of "Downloading…".
    var downloadFailed = false
    // A track Finamp has as a favourite (the heart on its card).
    var favorite = false
    // Album artists with photos; empty for other item types (a track's own, asked by itself: `item`).
    var artists: [LibraryItem] = []
    // The queue entry a queue row was listed for (empty elsewhere): a skip names it.
    var queueEntryID = ""
    // A playlist's own entry for this row (Jellyfin's `PlaylistItemId`; empty elsewhere): a playlist can hold the same
    // track more than once, and each entry is its own row and plays from its own place.
    var playlistEntryID = ""
    // The row's identity in a list: the playlist entry where there is one, else the item.
    var listKey: String { playlistEntryID.isEmpty ? id : playlistEntryID }
    // A track's album, asked by itself (`item`); empty in lists.
    var album = ""
    var albumID = ""
    // First genre of an album or track, for its genre chip; empty when none.
    // Each additional genre opens the same destination.
    var genreItems: [LibraryItem] = []

    static func artists(from value: Any?) -> [LibraryItem] {
        // Each once, as Finamp's chips: a track's tags can name one twice.
        // Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `ArtistChips.build`
        var seen = Set<String>()
        return ((value as? [[String: Any]]) ?? []).compactMap { artist in
            let id = artist["id"] as? String ?? ""
            return !seen.insert(id).inserted ? nil : LibraryItem(
                id: id,
                name: artist["name"] as? String ?? "",
                subtitle: "",
                artworkKey: id.isEmpty ? "" : "artist-\(id)"
            )
        }
    }
}

struct HomeSections {
    let recent: [LibraryItem]
    let newAlbums: [LibraryItem]
    let actions: [QuickAction]
}

struct QuickAction: Identifiable, Hashable {
    let index: Int
    let title: String
    let action: String

    var id: Int { index }

    // Used for Home's first frame before the phone replies.
    static var cached: [QuickAction]? {
        get {
            guard let rows = UserDefaults.standard.array(forKey: "quickActions") as? [[String: Any]] else { return nil }
            return rows.compactMap { decode($0) }
        }
        set {
            let rows = newValue?.map { ["index": $0.index, "title": $0.title, "action": $0.action] as [String: Any] }
            UserDefaults.standard.set(rows, forKey: "quickActions")
        }
    }

    static func decode(_ row: [String: Any]) -> QuickAction? {
        guard let index = row["index"] as? Int else { return nil }
        return QuickAction(index: index, title: row["title"] as? String ?? "", action: row["action"] as? String ?? "")
    }

    // Finamp: `lib/models/finamp_models.dart`, `FinampQuickActions.getIcon`
    var systemImage: String {
        switch action {
        case "shuffleTracks": return "shuffle"
        case "playRandomItem": return "dice"
        case "playRandomFavoriteItem": return "heart.circle"
        case "playPreviousQueue": return "clock.arrow.circlepath"
        case "surpriseMe": return "sparkles"
        case "playSpecificItem": return "tabler-music-pin"
        default: return "play"
        }
    }
}

// Finamp: `lib/services/music_providers.dart`, `globalSearch`
struct SearchResults {
    let artists: [LibraryItem]
    // Artists credited only on tracks, not as album artists (Finamp's Performing Artists tab).
    let performingArtists: [LibraryItem]
    let albums: [LibraryItem]
    let playlists: [LibraryItem]
    // As the Genres tab.
    let genres: [LibraryItem]
    let tracks: [LibraryItem]

    var isEmpty: Bool {
        artists.isEmpty && performingArtists.isEmpty && albums.isEmpty && playlists.isEmpty && genres.isEmpty && tracks.isEmpty
    }
}

// Later pages carry the rows and where scrolling can continue.
struct ListPage {
    let items: [LibraryItem]
    let hasMore: Bool
    let nextOffset: Int?
    var options: LibraryListOptions?
    let total: Int?
    // The Downloads tab's counts, with its first page.
    var counts: DownloadCounts?
    // The first track of the artist an album was opened from (`CollectionView.performerID`), with its first page.
    var performerIndex: Int?
}

// The Downloads tab's card: how many downloads, and the tracks and images they hold (Finamp's Downloads screen).
struct DownloadCounts: Equatable {
    let total: Int
    let tracks: Int
    let images: Int

    init?(_ reply: Any?) {
        guard let reply = reply as? [String: Any], let total = reply["total"] as? Int,
              let tracks = reply["tracks"] as? Int, let images = reply["images"] as? Int else { return nil }
        self.total = total
        self.tracks = tracks
        self.images = images
    }
}

// Finamp: `lib/models/finamp_models.dart`, `ArtistItemSections`
struct ArtistInfo {
    let tracks: Int
    let albums: Int
    let artists: Int
    // The order of the artist page's album sections ("albums", "appearsOn"), from Finamp's artist screen setting.
    let sections: [String]
    let genreItems: [LibraryItem]
    // The artist's favourite, for a page opened from a chip (its row knew nothing of it); genre pages have none.
    var favorite = false
}

enum PhoneError: LocalizedError {
    case notReachable
    case phone(String)
    case serverUnreachable
    // Finamp on the iPhone hasn't started its Flutter side yet (a cold wake): answered in seconds, so asked again.
    case starting
    case noAnswer
    case unexpectedReply
    // A command not sent: the phone wasn't in reach within its time, and sent later it would surprise.
    case expired
    // A command not sent: the phone is in reach and answers nothing (`ConnectionPolicy.Health`). Sent anyway it may be
    // carried out without the watch ever learning it, so a second tap undoes the first.
    case notAnswering

    var errorDescription: String? {
        switch self {
        case .notReachable: return String(localized: "Can't reach your iPhone")
        case .serverUnreachable: return String(localized: "Can't reach your Jellyfin server")
        case .starting: return String(localized: "Finamp is still starting")
        case .noAnswer, .notAnswering: return String(localized: "Your iPhone didn't answer")
        case .phone(let message): return message
        case .unexpectedReply: return String(localized: "Unexpected reply from your iPhone")
        case .expired: return String(localized: "Not sent: your iPhone wasn't in reach in time")
        }
    }
}

extension Duration {
    var ms: Int64 { components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000 }
}

// The colours of an item's cover (its menu's, its row's, the queue bar's), ARGB: the primary, readable on black, and its
// on-primary; the cover's own primary and secondary (`coverPrimary`, `coverSecondary`) for the queue bar and the playing
// row.
struct ItemColors: Equatable {
    let primary: Int
    let onPrimary: Int
    // Not Finamp's own full-quality theme of the cover (the phone marks that one `final`): a stand-in, like the blurred
    // picture, shown until Finamp's own arrives. Colours saved before the mark are stand-ins too, so they are replaced.
    var fromHash = true
    let coverPrimary: Int?
    let coverSecondary: Int?

    var dictionary: [String: Any] {
        var result: [String: Any] = ["color": primary, "onPrimary": onPrimary]
        result["coverPrimary"] = coverPrimary
        result["coverSecondary"] = coverSecondary
        if !fromHash { result["final"] = true }
        return result
    }

    // Finamp's grey (`getGrayTheme`, dark, at the normal contrast the watch keeps): what Finamp shows until a cover is
    // analysed, and for one it can't analyse. Worked out from Finamp's own code; update it if Finamp's grey changes.
    // Without the alpha byte, which the watch ignores (`Color(argb:)` draws opaque) and which overflows the 32-bit
    // `Int` of the watch's own chip.
    // Finamp: `lib/services/theme_provider.dart`, `getGrayTheme`
    static let finampGrey = ItemColors([
        "color": 0xDEDEDE, "onPrimary": 0x2F3131, "coverPrimary": 0xDEDEDE, "coverSecondary": 0xC8C6C6,
    ])!

    // The better of two palettes for the same cover: the picture's own over the BlurHash's; otherwise the first.
    static func best(_ first: ItemColors?, _ second: ItemColors?) -> ItemColors? {
        guard let first else { return second }
        guard let second else { return first }
        return first.fromHash && !second.fromHash ? second : first
    }

    // Watch Mode keeps the readable primary with the download, without the phone's sheet surfaces.
    static func fromRow(_ row: [String: Any]) -> ItemColors? {
        if let menu = row["coverMenu"] as? [String: Any] {
            return ItemColors(menu.merging(row) { menuValue, _ in menuValue })
        }
        guard WatchMode.shared.isOn, let color = row["coverColor"] as? NSNumber else { return nil }
        var download = row
        download["color"] = color
        download["onPrimary"] = 0
        return ItemColors(download)
    }

    init?(_ reply: [String: Any]) {
        guard let primary = (reply["color"] as? NSNumber)?.intValue,
              let onPrimary = (reply["onPrimary"] as? NSNumber)?.intValue else { return nil }
        func color(_ key: String) -> Int? { (reply[key] as? NSNumber)?.intValue }
        self.primary = primary
        self.onPrimary = onPrimary
        coverPrimary = color("coverPrimary")
        coverSecondary = color("coverSecondary")
        fromHash = !(reply["final"] as? Bool ?? false)
    }
}
