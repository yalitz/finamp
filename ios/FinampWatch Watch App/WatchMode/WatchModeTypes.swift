import Foundation

// The watch keeps its own library choices between launches.
struct WatchModeConfig: Codable, Equatable {
    struct Sort: Codable, Equatable {
        // Jellyfin's `SortBy` and `SortOrder` values.
        var by: String
        var order: String
    }

    // By tab: `albums`, `tracks`, `artists`, `playlists`.
    var sort: [String: Sort]
    // An artist page's albums.
    var artistAlbumsSort: Sort
    // Finamp's default artist type: the Artists tab lists album artists, or performing artists.
    var albumArtists: Bool
    // Finamp's "only show favourites" filter on the tabs.
    var onlyFavorites: Bool
    // The watch's own fully downloaded filter. Older saved configurations omit it.
    var onlyDownloaded: Bool? = nil
    // The artist page's sections in order (`albums`, `appearsOn`).
    var artistSections: [String]
    // How many tracks a shuffle of everything takes.
    var shuffleCount: Int
}

// The item metadata kept with a download.
nonisolated struct JFItem: Codable, Equatable, Identifiable {
    struct Named: Codable, Equatable {
        var id: String
        var name: String?
        enum CodingKeys: String, CodingKey { case id = "Id", name = "Name" }
    }
    struct UserData: Codable, Equatable {
        var isFavorite: Bool?
        var played: Bool?
        var playCount: Int?
        enum CodingKeys: String, CodingKey { case isFavorite = "IsFavorite", played = "Played", playCount = "PlayCount" }
    }

    var id: String
    var name: String?
    // `Audio`, `MusicAlbum`, `MusicArtist`, `Playlist`.
    var type: String?
    var album: String?
    var albumID: String?
    var albumArtist: String?
    var albumArtists: [Named]?
    var artists: [String]?
    var artistItems: [Named]?
    // 100 ns units.
    var runTimeTicks: Int64?
    var productionYear: Int?
    var premiereDate: String?
    var dateCreated: String?
    var childCount: Int?
    var userData: UserData?
    var imageTags: [String: String]?
    var imageBlurHashes: [String: [String: String]]?
    var albumPrimaryImageTag: String?
    var parentPrimaryImageItemID: String?
    var parentPrimaryImageTag: String?
    var indexNumber: Int?
    var parentIndexNumber: Int?
    // A track's entry in the playlist it was listed from.
    var playlistItemID: String?
    // Its genres: the downloads are Watch Mode's library, genres included, as Finamp's offline mode reads them.
    var genreItems: [Named]?
    // Finamp's name to sort it by, when it differs from its name (the phone's `nameForSorting`); older downloads lack it.
    var sortName: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", type = "Type", album = "Album", albumID = "AlbumId", albumArtist = "AlbumArtist"
        case albumArtists = "AlbumArtists", artists = "Artists", artistItems = "ArtistItems", runTimeTicks = "RunTimeTicks"
        case productionYear = "ProductionYear", premiereDate = "PremiereDate", dateCreated = "DateCreated"
        case childCount = "ChildCount"
        case userData = "UserData", imageTags = "ImageTags", imageBlurHashes = "ImageBlurHashes"
        case albumPrimaryImageTag = "AlbumPrimaryImageTag", parentPrimaryImageItemID = "ParentPrimaryImageItemId"
        case parentPrimaryImageTag = "ParentPrimaryImageTag", indexNumber = "IndexNumber"
        case parentIndexNumber = "ParentIndexNumber", playlistItemID = "PlaylistItemId", genreItems = "GenreItems"
        case sortName = "SortName"
    }

    // Seconds; zero when unknown (Finamp: any length the server gives).
    // Finamp: `lib/models/jellyfin_models.dart`, `RunTimeTickDuration.runTimeTicksDuration`
    var seconds: Double {
        guard let ticks = runTimeTicks, ticks > 0 else { return 0 }
        return Double(ticks) / 10_000_000
    }

    // Finamp: `lib/services/favorite_provider.dart`, `IsFavorite.build`
    var isFavorite: Bool { userData?.isFavorite ?? false }

    // The item whose Primary image is this item's cover, with that image's tag (empty when the server gave none): its
    // own, else its parent's, else its album's (Finamp's `imageId`); nil without a cover.
    // Finamp: `lib/models/jellyfin_models.dart`, `BaseItemDto.imageId`
    var cover: (itemID: String, tag: String)? {
        if let tag = imageTags?["Primary"] { return (id, tag) }
        if let parent = parentPrimaryImageItemID { return (parent, parentPrimaryImageTag ?? "") }
        if let album = albumID, let tag = albumPrimaryImageTag { return (album, tag) }
        return nil
    }

    // Finamp: `lib/models/jellyfin_models.dart`, `BaseItemDto.blurHash`
    var blurHash: String { imageBlurHashes?["Primary"]?.values.first ?? "" }
}

// One place in the play queue: the same track queued twice has two entries.
// Finamp: `lib/models/finamp_models.dart`, `FinampQueueItem`
struct QueueEntry: Identifiable, Equatable {
    let id: String
    let track: JFItem

    init(_ track: JFItem) {
        id = UUID().uuidString
        self.track = track
    }
}
