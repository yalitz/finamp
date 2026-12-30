import SwiftUI

struct CollectionView: View {
    let collection: LibraryItem
    let type: String
    let onPlay: () -> Void
    @State private var pager: Pager
    // The page has gone to the first track of the artist whose Appears On opened it: once a visit.
    @State private var placed = false
    @Environment(\.openLibraryDestination) private var open
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(collection: LibraryItem, type: String, performerID: String = "", onPlay: @escaping () -> Void) {
        self.collection = collection
        self.type = type
        self.onPlay = onPlay
        _pager = State(initialValue: Pager { offset, limit in
            try await PhoneConnection.shared.list(type, parentId: collection.id, offset: offset, limit: limit, performerID: offset == 0 ? performerID : "")
        })
    }

    var body: some View {
        Group {
            switch pager.state {
            case .loading:
                // The real header (its name, cover and totals are known) over placeholder tracks, in the same list
                List {
                    header([])
                        .clearListRow()
                    tracksSection { SkeletonTrackRows(count: 4) }
                }
                .cardList()
            case .failed(let message):
                RetryView(message: message) { pager.beginLoading() }
            case .loaded(let tracks):
                ScrollViewReader { proxy in
                List {
                    header(tracks)
                        .clearListRow()
                    tracksSection {
                        // Loaded with nothing to come: empty, even where the total is unknown (offline favourites).
                        if tracks.isEmpty && !pager.hasMore {
                            EmptyNote(
                                // Finamp: `lib/components/AlbumScreen/album_screen_content.dart`,
                                // `_TracksSliverListState.build`
                                text: type == "favorites" ? String(localized: "No items found") : String(localized: "No tracks."),
                                inList: true
                            )
                            .clearListRow()
                        }
                        ForEach(tracks, id: \.listKey) { track in
                            TrackRow(
                                track: track,
                                play: {
                                    try await playRequest(startId: track.id, entryID: track.playlistEntryID,
                                                          index: tracks.firstIndex { $0.listKey == track.listKey })
                                },
                                onPlayed: onPlay
                            )
                            .onAppear {
                                if pager.nearsEnd(track.listKey, in: tracks) { pager.requestMore() }
                            }
                        }
                        // The next page failed: a Retry under the rows already shown.
                        if let failed = pager.moreFailed {
                            RetryView(message: failed, inList: true) { pager.retryMore() }
                                .clearListRow()
                        }
                    }
                }
                .cardList()
                // Again as later pages arrive, until the one with the artist's track.
                .task(id: tracks.count) { goToPerformer(in: tracks, proxy) }
                }
            }
        }
        // Favorite Tracks has its name at the top right, as the queue page's "Queue", and so does every album and
        // playlist page, as Finamp's album page.
        // Finamp: `lib/components/AlbumScreen/item_info.dart`, `ItemInfo.build`,
        // `lib/components/AlbumScreen/album_screen_content.dart`, `_AlbumScreenContentState.build`
        .activityTitle(verbatim: collection.name)
        .accentTitle()
        .task(id: pager.loading) { if pager.loading { await pager.load() } }
        .task(id: pager.isLoadingMore) { await pager.loadMore() }
        .refreshOnPhoneUpdate { await pager.refresh() }
    }


    // An album from an artist's Appears On goes to their first track, which can be deep in a compilation; its pages load
    // until that track is there. The first track of the album is in view already. The watch's own: Finamp opens it at
    // the top.
    private func goToPerformer(in tracks: [LibraryItem], _ proxy: ScrollViewProxy) {
        guard !placed, let index = pager.performerIndex, index > 0 else { return }
        guard tracks.indices.contains(index) else { return pager.requestMore() }
        placed = true
        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(tracks[index].listKey, anchor: .center) }
    }

    // A count the phone hasn't sent yet shows as a placeholder, not "0 Tracks" or the first page's length.
    private var countUnknown: Bool {
        if type == "favorites", pager.total == nil {
            // Finamp: `lib/services/downloads_service.dart`, `DownloadsService.getFavoritesCount`. Even a complete page
            // cannot supply a missing total.
            return true
        }
        if case .loading = pager.state { return collection.trackCount == 0 }
        return false
    }

    @ViewBuilder
    private func header(_ tracks: [LibraryItem]) -> some View {
        if type == "favorites" {
            PageCoverRow {
                FavoritesLogo()
            } info: {
                if !countUnknown || pager.loading {
                    TrackTotalLine(count: trackCount(tracks), duration: totalDuration(tracks), countUnknown: countUnknown)
                }
            }
        } else {
            collectionHeader(tracks)
        }
    }

    // Favorite Tracks' tracks under a heading that separates them from the logo, as the queue's "Next Up"
    // do.
    @ViewBuilder
    private func tracksSection<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if type == "favorites" {
            HeadedSection(title: LibraryKind.tracks.title, content: content)
        } else {
            content()
        }
    }

    private func collectionHeader(_ tracks: [LibraryItem]) -> some View {
        VStack(alignment: .leading, spacing: PageHeader.spacing) {
            PageCoverRow {
                CoverView(item: collection)
                    .favoriteCut(collection.liveFavorite, circular: false)
                    .opensFullCover(collection)
            } info: {
                CollectionStats(collection: collection, type: type, trackCount: trackCount(tracks),
                                duration: totalDuration(tracks), countUnknown: countUnknown,
                                offlineTotal: offlineTotal)
            }
            // An album or a playlist: Finamp's New Queue buttons, and its download to the watch; Favourite Tracks: its
            // Play and Shuffle.
            if type == "albums" || type == "playlists" {
                ItemPlayButtons(item: collection, kind: type == "playlists" ? .playlists : .albums, onPlay: onPlay)
            } else {
                CollectionPlayButtons { shuffle in await play(shuffle: shuffle) }
            }
        }
    }

    // Offline, an album or playlist the phone holds only part of: its full track count, for "12 Tracks, 5 Downloaded".
    // Finamp: `lib/components/AlbumScreen/item_info.dart`, `ItemInfo.build`
    private var offlineTotal: Int? {
        guard PhoneSettings.shared.offline == true, let listed = pager.total, collection.trackCount > 0,
              listed != collection.trackCount else { return nil }
        return collection.trackCount
    }

    // Favourite Tracks: the whole list's length, from the phone (the list itself loads in pages).
    private func trackCount(_ tracks: [LibraryItem]) -> Int { max(pager.total ?? collection.trackCount, tracks.count) }

    // Known only when it covers every track (Favourite Tracks loads in pages and has no total duration). The album's or
    // playlist's own total time only when the phone lists all its tracks, else the listed tracks' sum (offline: the
    // downloaded ones).
    // Finamp: `lib/components/AlbumScreen/item_info.dart`, `ItemInfo.build`
    private func totalDuration(_ tracks: [LibraryItem]) -> Double? {
        if collection.duration > 0, pager.total.map({ $0 == collection.trackCount }) ?? true { return collection.duration }
        guard tracks.count >= trackCount(tracks) else { return nil }
        return tracks.reduce(0) { $0 + $1.duration }
    }

    // Favourites play a window around the tapped track (its index), so any favourite plays however long the list is.
    // A playlist entry names its own place: the same track can be in a playlist more than once.
    private func playRequest(startId: String? = nil, entryID: String = "", index: Int? = nil, shuffle: Bool = false) async throws {
        var extra: [String: Any] = type == "favorites" ? index.map { ["index": $0] } ?? [:] : [:]
        if !entryID.isEmpty { extra["playlistEntryId"] = entryID }
        try await PhoneConnection.shared.play(type, parentId: collection.id, startId: startId, shuffle: shuffle, extra: extra)
    }

    private func play(startId: String? = nil, index: Int? = nil, shuffle: Bool = false) async {
        await playThenShowPlayback(onPlay) {
            try await playRequest(startId: startId, index: index, shuffle: shuffle)
        }
    }
}

// An album's or a playlist's stats, one line each (long ones scroll): album artists, the track total, release date; a
// playlist has only its track count and total time.
// Finamp: `lib/components/AlbumScreen/item_info.dart`, `ItemInfo.build`
struct CollectionStats: View {
    let collection: LibraryItem
    let type: String
    let trackCount: Int
    let duration: Double?
    var countUnknown = false
    var offlineTotal: Int? = nil
    @Environment(\.openLibraryDestination) private var open

    var body: some View {
        VStack(alignment: .leading, spacing: PageHeader.statSpacing) {
            // The artists first, beside the cover: up to four lines, with the buttons right under the cover row.
            // Long names or several artists scroll within the column.
            // Finamp: `lib/components/AlbumScreen/item_info.dart`, `ItemInfo.build`
            if type == "albums" {
                ArtistChipsLine(artists: collection.headerArtists) {
                    open(.artistAlbums($0))
                }
                .touchOwner()
            }
            TrackTotalLine(count: trackCount, duration: duration, countUnknown: countUnknown,
                           year: type == "albums" ? releaseDate : nil, offlineTotal: offlineTotal)
            if type == "albums" {
                genreStrip(collection.genreItems, open: open)
            }
        }
    }

    // The phone's release date in Finamp's format; the year when there is none.
    // Finamp: `lib/components/AlbumScreen/item_info.dart`, `ItemInfo.build`
    private var releaseDate: String {
        if !collection.releaseDate.isEmpty { return collection.releaseDate }
        return collection.year > 0 ? String(collection.year) : String(localized: "No Release Date")
    }
}

extension LibraryItem {
    // Fall back to collection artist if full artist list is absent.
    var headerArtists: [LibraryItem] {
        if !artists.isEmpty { return artists }
        guard !artistID.isEmpty else { return [] }
        return [LibraryItem(id: artistID, name: subtitle, subtitle: "", artworkKey: "artist-\(artistID)")]
    }
}

// An album's one stat line that takes turns showing its release date, its track count and its total time (those on in
// Settings → Layout → Album Info), with each value's own icon. With more than one, it moves on by itself every
// `StatCycle.interval`, and a tap shows the next and restarts the wait. Which value shows is the app's, not the page's: every album page opens on it,
// and it is kept across launches. A playlist and Favorite Tracks, with no date, show their count
// and time on two lines of their own instead.
// Finamp: `lib/components/AlbumScreen/item_info.dart`, `ItemInfo.build`
struct TrackTotalLine: View {
    let count: Int
    let duration: Double?
    var countUnknown = false
    // An album's release date; nil where there is none to show (a playlist, Favorite Tracks).
    var year: String? = nil
    // Offline, the full count of a collection only partly downloaded (`count` is then the downloaded tracks).
    var offlineTotal: Int? = nil
    private var cycle: StatCycle { .shared }

    // Finamp: `lib/components/AlbumScreen/item_info.dart`, `ItemInfo.build`
    private var countText: String {
        offlineTotal.map { FinampFormat.offlineTracks($0, downloaded: count) } ?? FinampFormat.tracks(count)
    }

    // The values this album has, those on in Settings; all it has when none of those is on (an album with no total
    // time while only Total Time is on).
    private var available: [StatCycle.Value] {
        let has = StatCycle.Value.allCases.filter {
            switch $0 {
            case .year: year != nil
            case .tracks: true
            case .time: duration != nil && !countUnknown
            }
        }
        let chosen = has.filter { WatchSettings.shared.showsAlbumInfo($0) }
        return chosen.isEmpty ? has : chosen
    }

    var body: some View {
        if year == nil {
            VStack(alignment: .leading, spacing: PageHeader.statSpacing) {
                StatLine(symbol: "music.note", text: countText)
                if let duration, !countUnknown {
                    StatLine(symbol: "tabler-clock", text: FinampFormat.duration(duration))
                }
            }
            .redacted(reason: countUnknown ? .placeholder : [])
        } else {
            cycling
        }
    }

    private var cycling: some View {
        let value = cycle.shown(in: available)
        return Group {
            switch value {
            case .year: StatLine(symbol: "calendar", text: year ?? "")
            case .tracks: StatLine(symbol: "music.note", text: countText)
            case .time: StatLine(symbol: "tabler-clock", text: FinampFormat.duration(duration ?? 0))
            }
        }
        .id(value)
        .redacted(reason: countUnknown ? .placeholder : [])
        .statTap(enabled: available.count > 1) { cycle.tapped(in: available) }
        .onAppear { cycle.appeared(available) }
        .onDisappear { cycle.disappeared() }
        .onChange(of: available) { _, now in cycle.appeared(now, again: true) }
    }
}

// Which value the track total lines show (`TrackTotalLine`), kept in the app's defaults, and the one timer that moves it
// on while a line with more than one value is on screen.
@MainActor @Observable
final class StatCycle {
    static let shared = StatCycle()
    // How long each value shows before the next.
    static let interval: Duration = .seconds(5)

    enum Value: String, CaseIterable { case year, tracks, time }

    private(set) var value = Value(rawValue: UserDefaults.standard.string(forKey: "statCycle") ?? "") ?? .tracks {
        didSet { UserDefaults.standard.set(value.rawValue, forKey: "statCycle") }
    }
    @ObservationIgnored private var lineAvailable: [Value] = []
    @ObservationIgnored private var visible = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    // The app on screen (`ContentView`'s scene phase): no turning while the wrist is down or the app is behind another.
    @ObservationIgnored var appActive = true {
        didSet { if appActive != oldValue { restart() } }
    }

    // The kept value where the line has it, else the line's next one in the cycle's order.
    func shown(in available: [Value]) -> Value {
        if available.contains(value) { return value }
        return next(after: value, in: available)
    }

    func tapped(in available: [Value]) {
        value = next(after: shown(in: available), in: available)
        restart()
    }

    func appeared(_ available: [Value], again: Bool = false) {
        lineAvailable = available
        if !again { visible += 1 }
        restart()
    }

    func disappeared() {
        visible = max(0, visible - 1)
        restart()
    }

    // The timer runs only while a line is on screen and the app is active; it starts its wait over each time.
    func restart() {
        timer?.cancel()
        guard appActive, visible > 0, lineAvailable.count > 1 else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                guard !Task.isCancelled, let self else { return }
                withAnimation { self.value = self.next(after: self.shown(in: self.lineAvailable), in: self.lineAvailable) }
            }
        }
    }

    private func next(after current: Value, in available: [Value]) -> Value {
        let order = Value.allCases
        let start = order.firstIndex(of: current) ?? 0
        for step in 1...order.count {
            let candidate = order[(start + step) % order.count]
            if available.contains(candidate) { return candidate }
        }
        return available.first ?? .tracks
    }
}

// A list's Play and Shuffle where the page isn't one item (Favourite Tracks): the same buttons as `ItemPlayButtons`,
// played from the list itself.
// Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `PlayPlaybackAction.build`
struct CollectionPlayButtons: View {
    let play: (_ shuffle: Bool) async -> Void

    var body: some View {
        ButtonStrip {
            LabeledIconButton(title: "Play", systemImage: "tabler-player-play") { await play(false) }
            LabeledIconButton(title: "Shuffle", systemImage: "tabler-arrows-shuffle") { await play(true) }
        }
    }
}

// An album's, playlist's, artist's or genre's own Play and Shuffle, as Finamp's New Queue buttons: no Play on a genre,
// Shuffle Albums on a genre, and Download to Watch after them.
// Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `getPlaybackActionPages`
struct ItemPlayButtons: View {
    let item: LibraryItem
    let kind: LibraryKind
    let onPlay: () -> Void

    var body: some View {
        ButtonStrip {
            // Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `getPlaybackActionPages`
            if kind != .genres {
                // Finamp: `lib/l10n/app_en.arb`, `playButtonLabel`
                LabeledIconButton(title: "Play", systemImage: "tabler-player-play") {
                    await playThenShowPlayback(onPlay) { try await PhoneConnection.shared.playMenuItem(item.id) }
                }
            }
            // Finamp: `lib/l10n/app_en.arb`, `shuffleButtonLabel`
            LabeledIconButton(title: "Shuffle", systemImage: "tabler-arrows-shuffle") {
                await playThenShowPlayback(onPlay) { try await PhoneConnection.shared.playMenuItem(item.id, shuffle: true) }
            }
            // Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `getPlaybackActionPages`
            if kind == .genres {
                // Finamp: `lib/l10n/app_en.arb`, `shuffleAlbums`
                LabeledIconButton(title: "Shuffle Albums", systemImage: "tabler-arrows-shuffle", titleLines: 2) {
                    await playThenShowPlayback(onPlay) {
                        try await PhoneConnection.shared.playMenuItem(item.id, shuffle: true, albumShuffle: true)
                    }
                }
            }
            // Downloading to the watch, third: an artist's in place of its Shuffle Albums, a genre's after it.
            WatchDownloadButton(item: item, itemType: kind.downloadType)
        }
    }
}
