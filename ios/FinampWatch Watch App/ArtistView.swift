import SwiftUI

// Finamp: `lib/components/ArtistScreen/artist_screen_content.dart`, `_ArtistScreenContentState.build`
struct ArtistView: View {
    let artist: LibraryItem
    let onPlay: () -> Void

    // Finamp's artist screen sections: their albums, and the albums they appear on.
    @State private var pager: Pager
    @State private var appearsOn: Pager
    @State private var info: ArtistInfo?
    private var loaded: Bool { info != nil }

    init(artist: LibraryItem, onPlay: @escaping () -> Void) {
        self.artist = artist
        self.onPlay = onPlay
        _pager = State(initialValue: Pager { offset, limit in
            try await PhoneConnection.shared.list("artists", parentId: artist.id, offset: offset, limit: limit)
        })
        _appearsOn = State(initialValue: Pager { offset, limit in
            try await PhoneConnection.shared.list("appearsOn", parentId: artist.id, offset: offset, limit: limit)
        })
    }

    @Environment(\.openLibraryDestination) private var open

    var body: some View {
        // A List like the track pages, for watchOS's shrinking rows at the screen edges.
        List {
            Group {
                header
                switch pager.state {
                case .loading:
                    SkeletonCoverRows(count: 3, sectionHeader: true)
                case .failed(let message):
                    RetryView(message: message, inList: true) { pager.beginLoading() }
                case .loaded(let albums):
                    if albums.isEmpty, case .loaded(let other) = appearsOn.state, other.isEmpty {
                        EmptyNote(text: String(localized: "No albums"), inList: true)
                    } else {
                        // In the order of Finamp's artist screen setting; a section with nothing in it isn't shown.
                        ForEach(info?.sections ?? ["albums", "appearsOn"], id: \.self) { section in
                            if section == "appearsOn" {
                                appearsOn.coverSection(.albums, title: String(localized: "Appears On"), performerID: artist.id)
                            } else {
                                pager.coverSection(.albums)
                            }
                        }
                    }
                }
            }
            .clearListRow()
        }
        .activityTitle(verbatim: artist.name)
        .accentTitle()
        .coverList()
        .task(id: pager.loading) { if pager.loading { await load() } }
        .task(id: pager.isLoadingMore) { await pager.loadMore() }
        .task(id: appearsOn.isLoadingMore) { await appearsOn.loadMore() }
        .refreshOnPhoneUpdate { await load(quiet: true) }
    }

    // Finamp: `lib/components/ArtistScreen/artist_screen_content.dart`, `_ArtistScreenContentState.build`
    private var header: some View {
        VStack(alignment: .leading, spacing: PageHeader.spacing) {
            // Finamp: `lib/components/ArtistScreen/artist_item_info.dart`, `ArtistItemInfo.build`
            PageCoverRow {
                // A rounded square here, round in lists.
                CoverView(item: artist)
                    // Finamp's latest change, else the page's answer, else the row's.
                    .favoriteCut(FavoriteState.shared.changed[artist.id] ?? info?.favorite ?? artist.favorite, circular: false)
                    .opensFullCover(artist)
            } info: {
                // Placeholder counts until the phone has answered.
                VStack(alignment: .leading, spacing: PageHeader.statSpacing) {
                    ArtistStats(tracks: loaded ? info?.tracks : 0, albums: loaded ? info?.albums : 0)
                        .loadedFromPhone(loaded)
                    // Finamp: `lib/components/ArtistScreen/artist_item_info.dart`, `ArtistItemInfo.build`
                    genreStrip(info?.genreItems ?? artist.genreItems, open: open)
                        .loadedFromPhone(loaded)
                }
            }
            ItemPlayButtons(item: artist, kind: .artists, onPlay: onPlay)
        }
    }

    // The counts, section order and both first pages describe the same albums. Show them in one pass. `quiet`: asked
    // again with the page shown (`refreshOnPhoneUpdate`): no placeholders, and a failure keeps what is there.
    private func load(quiet: Bool = false) async {
        if !quiet { pager.beginLoading() }
        do {
            let page = try await PhoneConnection.shared.artistPage(artist.id)
            info = page.info
            if quiet {
                pager.takeQuietly(page.albums)
                appearsOn.takeQuietly(page.appearsOn)
            } else {
                pager.show(page.albums)
                appearsOn.show(page.appearsOn)
            }
        } catch {
            if !quiet { pager.fail(error) }
        }
    }

}

// The two artist sections page independently and omit headings for empty sections.
private extension Pager {
    @ViewBuilder func coverSection(_ kind: LibraryKind, title: String? = nil, performerID: String = "") -> some View {
        if case .loaded(let items) = state, !items.isEmpty {
            HeadedSection(title: title ?? kind.title) {
                ForEach(items) { item in
                    CollectionLink(item: item, kind: kind, performerID: performerID)
                        .onAppear {
                            if self.nearsEnd(item.id, in: items) { self.requestMore() }
                        }
                }
                // The next page failed: a Retry under the section's rows, as on the other library lists.
                if let failed = moreFailed {
                    RetryView(message: failed, inList: true) { self.retryMore() }
                }
            }
        }
    }
}

// Finamp: `lib/components/GenreScreen/genre_screen_content.dart`, `_GenreScreenContentState.build`,
// `lib/components/GenreScreen/genre_count_column.dart`, `buildCountColumn`
struct GenreView: View {
    let genre: LibraryItem
    let onPlay: () -> Void
    @State private var info: ArtistInfo?
    @State private var loaded = false
    // The counts' load failed and nothing is shown yet: a retry, as the other pages have.
    @State private var error: String?
    @Environment(\.openLibraryDestination) private var open

    // Finamp: `lib/components/GenreScreen/genre_screen_content.dart`, `_GenreScreenContentState.build`
    private var artistsLabel: LocalizedStringResource {
        PhoneSettings.shared.albumArtists == false ? "Performing Artists" : "Album Artists"
    }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: PageHeader.spacing) {
                // Finamp: `lib/components/GenreScreen/genre_screen_content.dart`, `_GenreScreenContentState.build`,
                // `lib/components/GenreScreen/genre_count_column.dart`, `buildCountColumn`
                ButtonStrip(alignsIconTops: false) {
                    countTile(loaded ? info?.albums : 0, label: "Albums",
                              destination: .genreItems(genre, kind: .albums))
                    countTile(loaded ? info?.tracks : 0, label: "Tracks",
                              destination: .genreItems(genre, kind: .tracks))
                    countTile(loaded ? info?.artists : 0, label: artistsLabel,
                              destination: .genreItems(genre, kind: .artists))
                }
                // Every tile as tall as the tallest one (the two-word label's).
                .fixedSize(horizontal: false, vertical: true)
                .loadedFromPhone(loaded)
                // Finamp: `lib/components/GenreScreen/genre_screen_content.dart`, `_GenreScreenContentState.build`
                ItemPlayButtons(item: genre, kind: .genres, onPlay: onPlay)
            }
            .clearListRow()
            if let error, info == nil {
                RetryView(message: error, inList: true) { Task { await load() } }
                    .clearListRow()
            }
        }
        .activityTitle(verbatim: genre.name)
        .accentTitle()
        .cardList()
        .task { if !loaded { await load() } }
        .refreshOnPhoneUpdate { await refreshInfo() }
        // The artists' count is the album artists' or the performers': asked again when the switch changes.
        .onChange(of: PhoneSettings.shared.albumArtists) { Task { await refreshInfo() } }
    }

    // Finamp: `lib/components/GenreScreen/genre_count_column.dart`, `buildCountColumn`
    private func countTile(_ count: Int?, label: LocalizedStringResource, destination: LibraryDestination) -> some View {
        LabeledIconButton(title: label, count: count.map(String.init) ?? "-", titleLines: 2) { open(destination) }
            .background(Color.listFill, in: RoundedRectangle(cornerRadius: Cards.trackCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Cards.trackCornerRadius)
                    .strokeBorder(LogoTile.outline, lineWidth: ArtistPills.outline)
                    .allowsHitTesting(false)
            }
    }

    private func load() async {
        error = nil
        loaded = false
        do {
            info = try await PhoneConnection.shared.genreInfo(genre.id)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
        loaded = true
    }

    // A quiet refresh keeps what is shown when it fails.
    private func refreshInfo() async {
        if let latest = try? await PhoneConnection.shared.genreInfo(genre.id) { info = latest }
    }
}

// An artist's stats: Finamp's artist header, tracks then albums (each shown once known). The page and its item menu
// show the same.
// Finamp: `lib/components/ArtistScreen/artist_item_info.dart`, `ArtistItemInfo.build`
struct ArtistStats: View {
    let tracks: Int?
    let albums: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: PageHeader.statSpacing) {
            // Offline, Finamp says the tracks counted are the downloaded ones.
            // Finamp: `lib/components/ArtistScreen/artist_item_info.dart`, `ArtistItemInfo.build`
            if let tracks {
                StatLine(symbol: "music.note", text: PhoneSettings.shared.offline == true
                         ? FinampFormat.offlineArtistTracks(tracks) : FinampFormat.tracks(tracks))
            }
            if let albums { StatLine(symbol: "opticaldisc", text: FinampFormat.albums(albums)) }
        }
    }
}
