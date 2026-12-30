import SwiftUI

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
                        ForEach(LibraryKind.order, id: \.self) { kind in section(kind, of: results) }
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

    // One kind's results, in the watch's order of the kinds (Finamp's `lib/services/music_providers.dart`,
    // `globalSearch`, returns one list, not sections); each opens its item's page.
    @ViewBuilder
    private func section(_ kind: LibraryKind, of results: SearchResults) -> some View {
        switch kind {
        case .albums:
            cards(kind.title, results.albums) { .tracks($0, type: "albums") }
        case .artists:
            cards(kind.title, results.artists, circular: true) { .artistAlbums($0) }
            cards(String(localized: "Performing Artists"), results.performingArtists, circular: true) { .artistAlbums($0) }
        case .playlists:
            cards(kind.title, results.playlists) { .tracks($0, type: "playlists") }
        case .tracks:
            HomeSection(title: kind.title, items: results.tracks) { track in
                TrackRow(
                    track: track,
                    play: { try await PhoneConnection.shared.play("search", startId: track.id, extra: ["query": query]) },
                    onPlayed: onPlay
                )
            }
        case .genres:
            cards(kind.title, results.genres) { .genre($0) }
        case .downloads:
            EmptyView()
        }
    }

    private func cards(
        _ title: String, _ items: [LibraryItem], circular: Bool = false,
        destination: @escaping (LibraryItem) -> LibraryDestination
    ) -> some View {
        HomeSection(title: title, items: items) { item in
            HomeCard(item: item, circular: circular) { open(destination(item)) }
        }
    }
}
