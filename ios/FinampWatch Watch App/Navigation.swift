import SwiftUI

enum LibraryDestination: Hashable {
    // A library tab, pushed from the Library hub (`LibraryHub`).
    case tab(LibraryKind)
    // `performerID`: the artist whose Appears On opened the album, which then starts at their first track.
    case tracks(LibraryItem, type: String, performerID: String = "")
    case artistAlbums(LibraryItem)
    case genre(LibraryItem)
    case genreItems(LibraryItem, kind: LibraryKind)
    case favoriteAlbums
    case favoriteArtists
    case search(String)

    // Finamp: `lib/l10n/app_en.arb`, `favoriteTracks`
    static let favorites = LibraryDestination.tracks(
        LibraryItem(id: "favorites", name: String(localized: "Favorite Tracks"), subtitle: "", artworkKey: ""),
        type: "favorites"
    )
}

extension LibraryDestination {
    // A cover and the Open button in its menu lead to the same page.
    // Finamp: `lib/components/MusicScreen/item_wrapper.dart`, `_ItemCollectionWrapperState.initState`
    static func collection(_ item: LibraryItem, kind: LibraryKind) -> Self {
        switch kind {
        case .artists: .artistAlbums(item)
        case .genres: .genre(item)
        default: .tracks(item, type: kind.type)
        }
    }

    // Ignore metadata differences between entry points to the same screen.
    var screenKey: String {
        switch self {
        case .tab(let kind): return "tab:\(kind.type)"
        case .tracks(let item, let type, _): return "\(type):\(item.id)"
        case .artistAlbums(let artist): return "artist:\(artist.id)"
        case .genre(let item): return "genre:\(item.id)"
        case .genreItems(let item, let kind): return "genre:\(kind.type):\(item.id)"
        case .favoriteAlbums: return "favoriteAlbums"
        case .favoriteArtists: return "favoriteArtists"
        case .search(let query): return "search:\(query)"
        }
    }
}

// Move an existing screen to the top so Back returns to the caller; drop the oldest past maxDepth.
enum LibraryPath {
    static let maxDepth = 6

    static func opening(_ destination: LibraryDestination, in path: [LibraryDestination]) -> [LibraryDestination] {
        Array((path.filter { $0.screenKey != destination.screenKey } + [destination]).suffix(maxDepth))
    }

    // Deduplicate pushes while preserving pops.
    static func applying(_ new: [LibraryDestination], to old: [LibraryDestination]) -> [LibraryDestination] {
        guard new.count == old.count + 1, let pushed = new.last, Array(new.dropLast()) == old else { return new }
        return opening(pushed, in: old)
    }
}

extension EnvironmentValues {
    // Open without NavigationLink so row parts remain independently tappable.
    @Entry var openLibraryDestination: (LibraryDestination) -> Void = { _ in }
    // The pages pushed on the stack, by `screenKey`, bottom first.
    @Entry var libraryPath: [String] = []
}

struct LibraryNavigationStack<Root: View>: View {
    @Binding var path: [LibraryDestination]
    @ViewBuilder let root: Root

    var body: some View {
        NavigationStack(path: Binding(get: { path }, set: { path = LibraryPath.applying($0, to: path) })) {
            root
        }
        .environment(\.libraryPath, path.map(\.screenKey))
        .environment(\.openLibraryDestination) { destination in
            path = LibraryPath.opening(destination, in: path)
        }
    }
}

// The top bar of the pages that start the library (Home, the Library hub): Finamp's logo in the top left opens
// Settings (the one sheet the TabView presents, `LibrarySheet.settings`); the search in the top right opens its results
// on the page's own stack. One component, so both pages stay alike.
private struct LibraryTopBar: ViewModifier {
    @Binding var path: [LibraryDestination]
    @Environment(\.openLibrarySheet) private var openSheet

    func body(content: Content) -> some View {
        content
            // A top-right button: the status sign finds the clock centred (`TopBarKey`).
            .topBarTrailingButton()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    FinampLogoButton { openSheet(.settings) }
                        .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // watchOS's input sheet supplies text only on submit.
                    TextFieldLink(prompt: Text("Search")) {
                        UpperIcon(systemName: "magnifyingglass")
                    } onSubmit: { text in
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { path = LibraryPath.opening(.search(trimmed), in: path) }
                    }
                    .upperButtonStyle()
                    .accessibilityLabel("Search")
                }
            }
    }
}

extension View {
    func libraryTopBar(path: Binding<[LibraryDestination]>) -> some View { modifier(LibraryTopBar(path: path)) }
}

extension View {
    func libraryDestinations(onPlay: @escaping () -> Void) -> some View {
        navigationDestination(for: LibraryDestination.self) { destination in
            LibraryDestinationPage(destination: destination, onPlay: onPlay)
        }
    }
}

private struct LibraryDestinationPage: View {
    let destination: LibraryDestination
    let onPlay: () -> Void
    @Environment(\.libraryPath) private var path
    // Its depth in the stack for the status sign (`TopBarKey`): the page on top wins; a page being popped counts for
    // nothing.
    private var depth: Int { path.firstIndex(of: destination.screenKey).map { $0 + 1 } ?? -1 }

    var body: some View {
        Group {
            switch destination {
            case .tab(let kind):
                LibraryPage(tab: LibraryTabs.shared.tab(kind), onPlay: onPlay)
            case .tracks(let collection, let type, let performerID):
                DestinationHeader(item: collection) { item in
                    CollectionView(collection: item, type: type, performerID: performerID, onPlay: onPlay)
                }
            case .artistAlbums(let artist):
                DestinationHeader(item: artist) { item in
                    ArtistView(artist: item, onPlay: onPlay)
                }
            case .genre(let item):
                GenreView(genre: item, onPlay: onPlay)
            case .genreItems(let item, let kind):
                GenreListPage(kind: kind, genre: item, onPlay: onPlay)
            case .favoriteAlbums:
                FavoritesListView(title: String(localized: "Favorite Albums"), type: "favoriteAlbums")
            case .favoriteArtists:
                FavoritesListView(title: String(localized: "Favorite Artists"), type: "favoriteArtists")
            case .search(let query):
                SearchResultsView(query: query, onPlay: onPlay)
            }
        }
        .themedBackground()
        .transformPreference(TopBarKey.self) { $0.depth = depth }
    }
}

// A queue or playing push may carry only a title and an ID. Keep the page (and its pager)
// in place while the rest of the header loads independently.
private struct DestinationHeader<Content: View>: View {
    let item: LibraryItem
    @ViewBuilder let content: (LibraryItem) -> Content
    @State private var details: LibraryItem?

    var body: some View {
        content(details ?? item)
            .task(id: item.id) {
                guard item.needsDetails, details == nil else { return }
                details = try? await PhoneConnection.shared.item(item.id)
            }
    }
}
