import SwiftUI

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
