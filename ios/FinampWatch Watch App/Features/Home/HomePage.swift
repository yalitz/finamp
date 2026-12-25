import SwiftUI

// Finamp: `lib/components/HomeScreen/home_screen_content.dart`, `_HomeScreenContentState.build`
struct HomePage: View {
    let isActive: Bool
    let onPlay: () -> Void

    @State private var sections: HomeSections?
    @State private var error: String?
    @State private var reloadID = 0
    @State private var path: [LibraryDestination] = []

    // As the stack's own opening (`LibraryNavigationStack`): Home holds the stack, so its environment has none.
    private func open(_ destination: LibraryDestination) { path = LibraryPath.opening(destination, in: path) }

    // Finamp: `lib/models/finamp_models.dart`, `DefaultSettings.homeScreenConfiguration`
    private static let favoriteCards: [(destination: LibraryDestination, title: String, kind: LibraryKind)] = [
        (.favoriteAlbums, String(localized: "Favorite Albums"), .albums),
        (.favoriteArtists, String(localized: "Favorite Artists"), .artists),
        (.favorites, String(localized: "Favorite Tracks"), .tracks),
    ]

    private static let columns = [GridItem(.flexible(), spacing: HomeTiles.gap), GridItem(.flexible(), spacing: HomeTiles.gap)]

    // The tiles in one row, so they keep their gaps; it shrinks at the screen edges as one block. The placeholders use
    // it too, so the real tiles take their place without a jump.
    private func tileGrid<Tiles: View>(@ViewBuilder _ tiles: () -> Tiles) -> some View {
        LazyVGrid(columns: Self.columns, spacing: HomeTiles.gap, content: tiles)
            // The gaps between the tiles take no tile's tap.
            .touchOwner()
            .widenToCardEdge()
            .clearListRow()
    }

    private func quickAction(_ action: QuickAction) -> some View {
        QuickActionButton(action: action) {
            await playThenShowPlayback(onPlay) {
                try await PhoneConnection.shared.runQuickAction(action.index, action: action.action)
            }
        }
    }

    var body: some View {
        homeStack
    }

    private var homeStack: some View {
        // Home's own screen has buttons on both sides (clock centred); pages opened from it say where theirs is.
        LibraryNavigationStack(path: $path) {
            // A List like the other pages, for watchOS's shrinking rows at the screen edges.
            List {
                Group {
                    if let actions = sections?.actions ?? QuickAction.cached, !actions.isEmpty {
                        tileGrid { ForEach(actions) { action in quickAction(action) } }
                    } else if sections == nil {
                        // Wait for cached or fetched actions to avoid briefly showing a different button.
                        tileGrid {
                            ForEach(0..<HomeTiles.placeholderCount, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: HomeTiles.cornerRadius)
                                    .fill(Color.finampBlue.opacity(HomeTiles.placeholderFillOpacity))
                                    .frame(minHeight: HomeTiles.minHeight)
                            }
                        }
                    }

                    if let sections {
                        // Finamp: `lib/l10n/app_en.arb`, `recentlyPlayed`
                        HomeSection(title: String(localized: "Recently Played"), items: sections.recent) { item in
                            HomeCard(item: item, circular: item.kind == "artists") {
                                open(item.kind == "artists" ? .artistAlbums(item) : .tracks(item, type: item.kind))
                            }
                        }
                        HeadedSection(title: String(localized: "Favorites")) {
                            ForEach(Self.favoriteCards, id: \.title) { card in
                                HomeCard(
                                    item: LibraryItem(id: card.destination.screenKey, name: card.title, subtitle: "", artworkKey: ""),
                                    circular: card.kind == .artists,
                                    favorites: true
                                ) { open(card.destination) }
                            }
                        }
                        HomeSection(title: String(localized: "Newly Added Albums"), items: sections.newAlbums) { album in
                            HomeCard(item: album) { open(.tracks(album, type: "albums")) }
                        }
                    } else if let error {
                        RetryView(message: error, inList: true) { reloadID += 1 }
                            .clearListRow()
                    } else {
                        SkeletonHomeCards()
                    }
                }
            }
            .homeCardList()
            .libraryDestinations(onPlay: onPlay)
            .themedBackground()
            // Finamp's logo (Settings) and the search, as on the Library hub; buttons on both sides centre the clock.
            .libraryTopBar(path: $path)
        }
        .onChange(of: AccountStore.shared.source) {
            path = []
            sections = nil
            error = nil
            reloadID += 1
        }
        // Only preload an empty Home. Changing tabs cancels the visible wait. Asked again, quietly, when the phone's
        // library may have changed (`PhoneUpdates`).
        .task(id: [reloadID, isActive ? 1 : 0, path.isEmpty ? 1 : 0, PhoneUpdates.shared.generation]) {
            guard path.isEmpty, isActive || sections == nil else { return }
            // Asked again (Retry): the placeholders while it loads, as the other pages show.
            if sections == nil { error = nil }
            do {
                let home = try await PhoneConnection.shared.home(quiet: sections != nil, preload: !isActive)
                sections = home
                QuickAction.cached = home.actions
                error = nil
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                if sections == nil { self.error = error.localizedDescription }
            }
        }
    }
}

struct QuickActionButton: View {
    let action: QuickAction
    let run: () async -> Void

    // Every title on two lines, split at the space nearest its middle ("Shuffle\nTracks"); the words come from Finamp in
    // the phone's language.
    private var displayTitle: String {
        let title = action.title
        let middle = title.count / 2
        let spaces = title.indices.filter { title[$0] == " " }
        guard let split = spaces.min(by: {
            abs(title.distance(from: title.startIndex, to: $0) - middle) < abs(title.distance(from: title.startIndex, to: $1) - middle)
        }) else { return title }
        return title.replacingCharacters(in: split...split, with: "\n")
    }

    var body: some View {
        Button {
            Task { await run() }
        } label: {
            VStack(spacing: HomeTiles.iconToLabel) {
                FinampIcon(systemName: action.systemImage, size: HomeTiles.iconSize)
                    .font(.body.weight(.semibold))
                    .fixedIconSize()
                    .foregroundStyle(Color.finampBlue)
                Text(displayTitle)
                    .font(.caption2)
                    .foregroundStyle(Color.fgPrimary)
                    // Two lines kept for a one-line title, so every tile's icon sits at the same height.
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(HomeTiles.minimumLabelScale)
            }
            .padding(HomeTiles.padding)
            .frame(maxWidth: .infinity, minHeight: HomeTiles.minHeight)
            .background(Color.finampBlue.opacity(HomeTiles.fillOpacity), in: RoundedRectangle(cornerRadius: HomeTiles.cornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.title)
    }
}

struct HomeSection<Card: View>: View {
    let title: String
    let items: [LibraryItem]
    @ViewBuilder let card: (LibraryItem) -> Card

    var body: some View {
        if !items.isEmpty {
            HeadedSection(title: title) {
                ForEach(items) { item in
                    card(item)
                }
            }
        }
    }
}

// A Home or search card: a cover (or the Favorites logo) and the name, on the card background (`Cards`).
struct HomeCard: View {
    let item: LibraryItem
    var circular = false
    // A Favorites card: the Favorites cover instead of the item's.
    var favorites = false
    // The card's tap, with Finamp's ink; none on a placeholder.
    var onTap: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: Cards.homeCoverToTitle) {
            Group {
                if favorites {
                    FavoritesLogo(circular: circular)
                } else {
                    CoverView(item: item, circular: circular)
                        .favoriteCut(item.liveFavorite, circular: circular)
                }
            }
            .containerRelativeFrame(.horizontal) { width, _ in width * Cards.homeCoverShare }
            Text(item.name)
                .font(.headline.weight(Cards.homeTitleWeight))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .card(.home, onTap: onTap)
    }
}

struct SearchResultsView: View {
    let query: String
    let onPlay: () -> Void

    @State private var results: SearchResults?
    @Environment(\.openLibraryDestination) private var open
    @State private var retryID = 0
    @State private var error: String?

    var body: some View {
        Group {
            if let results {
                if results.isEmpty {
                    // Finamp: `lib/l10n/app_en.arb`, `noSearchResults`
                    EmptyNote(text: String(localized: "No search results."))
                } else {
                    // A List like the other pages, for watchOS's shrinking rows and its own row backgrounds.
                    List {
                        ForEach(cardGroups(results), id: \.title) { group in
                            HomeSection(title: group.title, items: group.items) { item in
                                HomeCard(item: item, circular: group.kind == .artists) { open(group.open(item)) }
                            }
                        }
                        HomeSection(title: String(localized: "Tracks"), items: results.tracks) { track in
                            TrackRow(
                                track: track,
                                play: { try await PhoneConnection.shared.play("search", startId: track.id, extra: ["query": query]) },
                                onPlayed: onPlay
                            )
                        }
                        // After the tracks.
                        HomeSection(title: String(localized: "Genres"), items: results.genres) { genre in
                            HomeCard(item: genre) { open(.genre(genre)) }
                        }
                    }
                    .homeCardList()
                }
            } else if let error {
                RetryView(message: error) { retryID += 1 }
            } else {
                List { SkeletonTrackRows(count: 5) }
                    .cardList()
            }
        }
        .activityTitle(verbatim: "“\(query)”")
        .task(id: retryID) { if results == nil { await load() } }
    }

    private func load() async {
        error = nil
        do {
            results = try await PhoneConnection.shared.search(query)
        } catch {
            // A load cancelled by its own view (navigating, the task starting over) or by a change of source is not a
            // failure to show.
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
        }
    }

    // The results' card sections, in the watch's order (Finamp's `lib/services/music_providers.dart`, `globalSearch`,
    // returns one list, not sections); each opens its item's page.
    private func cardGroups(_ results: SearchResults) -> [(title: String, items: [LibraryItem], kind: LibraryKind, open: (LibraryItem) -> LibraryDestination)] {
        [
            (String(localized: "Artists"), results.artists, .artists, { .artistAlbums($0) }),
            (String(localized: "Performing Artists"), results.performingArtists, .artists, { .artistAlbums($0) }),
            (String(localized: "Albums"), results.albums, .albums, { .tracks($0, type: "albums") }),
            (String(localized: "Playlists"), results.playlists, .playlists, { .tracks($0, type: "playlists") }),
        ]
    }
}

// The Favorites cover, as Finamp's: Tabler's heart in white on the accent colour; round for Favorite Artists.
// Finamp: `lib/menus/playlist_actions_menu.dart`, `showPlaylistActionsMenu`
struct FavoritesLogo: View {
    var circular = false

    var body: some View {
        Rectangle()
            .fill(Color.finampBlue.opacity(FavoritesCover.fillOpacity))
            .aspectRatio(1, contentMode: .fit)
            .overlay { CentredIcon(asset: "tabler-heart", share: FavoritesCover.iconShare).foregroundStyle(.white) }
            .coverClip(circular: circular)
            .accessibilityHidden(true)
    }
}
