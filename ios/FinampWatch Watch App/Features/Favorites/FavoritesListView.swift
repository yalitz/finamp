import SwiftUI

// Finamp: `lib/models/finamp_models.dart`, `HomeScreenSectionConfiguration`
struct FavoritesListView: View {
    let title: String
    let type: String
    @State private var pager: Pager

    init(title: String, type: String) {
        self.title = title
        self.type = type
        _pager = State(initialValue: Pager { offset, limit in
            try await PhoneConnection.shared.list(type, offset: offset, limit: limit)
        })
    }

    private var isArtists: Bool { type == "favoriteArtists" }
    private var kind: LibraryKind { isArtists ? .artists : .albums }

    var body: some View {
        // A List like the track pages, for watchOS's shrinking rows at the screen edges.
        List {
            Group {
                header
                // The list under a heading that separates it from the logo, as the Downloads headings do.
                HeadedSection(title: kind.title) {
                    switch pager.state {
                    case .loading:
                        SkeletonCoverRows(count: 3, coverShare: kind.coverShare, circular: isArtists)
                    case .failed(let message):
                        RetryView(message: message, inList: true) { pager.beginLoading() }
                    case .loaded(let items) where items.isEmpty:
                        EmptyNote(
                            text: isArtists ? String(localized: "No favorite artists yet") : String(localized: "No favorite albums yet"),
                            inList: true
                        )
                    case .loaded(let items):
                        ForEach(items) { item in
                            CollectionLink(item: item, kind: kind)
                                .onAppear {
                                    if pager.nearsEnd(item.id, in: items) { pager.requestMore() }
                                }
                        }
                        // The next page failed: a Retry under the rows already shown, as on the other library lists.
                        if let failed = pager.moreFailed {
                            RetryView(message: failed, inList: true) { pager.retryMore() }
                        }
                    }
                }
            }
            .clearListRow()
        }
        .coverList()
        .activityTitle(verbatim: title)
        .accentTitle()
        .task(id: pager.loading) { if pager.loading { await pager.load() } }
        .task(id: pager.isLoadingMore) { await pager.loadMore() }
        .refreshOnPhoneUpdate { await pager.refresh() }
    }

    // The page's name is the title at the top right, as the queue page's "Queue"; no Play/Shuffle. Logo and count
    // sit in the cover row.
    // Finamp: `lib/screens/music_screen.dart`, `_MusicScreenState.build`
    private var header: some View {
        PageCoverRow {
            FavoritesLogo(circular: isArtists)
        } info: {
            // Jellyfin counts the whole list with its first page. Without a total, wait for the last rows.
            if case .loaded(let items) = pager.state, let count = pager.total ?? (pager.hasMore ? nil : items.count) {
                // As the other pages' headers (Finamp's wording, its icon for the kind).
                if isArtists {
                    StatLine(symbol: "person", text: FinampFormat.artists(count))
                } else {
                    StatLine(symbol: "opticaldisc", text: FinampFormat.albums(count))
                }
            }
        }
    }
}
