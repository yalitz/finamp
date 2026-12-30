import SwiftUI

// Finamp: `lib/models/finamp_models.dart`, `DefaultSettings.tabOrder`
enum LibraryKind: String {
    case artists, albums, playlists, tracks, genres, downloads

    // The one order of the kinds, for every page that lists them: the Library's tabs, Downloads and the search.
    // `_watchTabs` (`lib/services/watch/watch_library.dart`) is the same, for the phone's downloads.
    static let order: [LibraryKind] = [.albums, .artists, .playlists, .tracks, .genres]

    // Where a Jellyfin item of this type comes in that order.
    static func rank(itemType: String?) -> Int {
        let kind: LibraryKind? = switch itemType {
        case "MusicAlbum": .albums
        case "MusicArtist": .artists
        case "Playlist": .playlists
        case "Audio": .tracks
        case "MusicGenre": .genres
        default: nil
        }
        return kind.flatMap(order.firstIndex) ?? order.count
    }

    var type: String { rawValue }

    // Finamp: `lib/l10n/app_en.arb`, `tracks`
    var title: String {
        switch self {
        case .artists: return String(localized: "Artists")
        case .albums: return String(localized: "Albums")
        case .playlists: return String(localized: "Playlists")
        // Finamp: `lib/l10n/app_en.arb`, `genres`
        case .genres: return String(localized: "Genres")
        case .tracks: return String(localized: "Tracks")
        case .downloads: return String(localized: "Downloads")
        }
    }
}

enum ListState {
    case loading
    case loaded([LibraryItem])
    case failed(String)
}

// The paging the album/playlist, artist and favourites pages share: the first page, then the next as the list nears
// its end (`nearsEnd`). The offset counts every row the phone sent, and a row it sends twice is kept once (a playlist
// can hold a track twice).
@MainActor @Observable
final class Pager {
    // The phone's most rows per request (`_defaultPageSize`, `lib/services/watch_helper.dart`), not Finamp's own page
    // of 100 (`lib/services/music_screen_provider.dart`, `musicScreenPageSize`).
    static let pageSize = 50
    // The next page is asked for this many rows before the end.
    static let prefetchRows = 10
    private(set) var state: ListState = .loading
    // First-page details stay in place as scrolling adds rows.
    private(set) var total: Int?
    private(set) var performerIndex: Int?
    private(set) var hasMore = false
    // Scrolling past the triggering row must not cancel the next page. The list owns the task.
    private(set) var isLoadingMore = false
    // The next page failed: the rows stay, with a Retry under them (`moreFailed`, `retryMore`).
    private(set) var moreFailed: String?
    func requestMore() {
        if hasMore { isLoadingMore = true }
    }
    func retryMore() {
        moreFailed = nil
        requestMore()
    }
    @ObservationIgnored private var phoneOffset = 0
    // Which list the rows are: a new first page (`show`) makes the pages still on their way stale.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let fetch: (_ offset: Int, _ limit: Int) async throws -> ListPage

    init(fetch: @escaping (_ offset: Int, _ limit: Int) async throws -> ListPage) {
        self.fetch = fetch
    }

    var loading: Bool {
        if case .loading = state { return true }
        return false
    }

    // Artist retries also need the placeholders while their single answer fills both pagers.
    func beginLoading() { state = .loading }

    func load() async {
        beginLoading()
        do {
            let first = try await fetch(0, Self.pageSize)
            show(first)
        } catch {
            fail(error)
        }
    }

    func fail(_ error: Error) {
        // A load cancelled by its own view (navigating, the task starting over) or by a change of source is not a
        // failure to show.
        guard !Task.isCancelled, !(error is CancellationError) else { return }
        state = .failed(error.localizedDescription)
    }

    // Even a four-track album used to ask for an empty page to find its end. The answer already knows it.
    func show(_ first: ListPage) {
        generation += 1
        // A new list: the failure of the one before's next page goes with it.
        moreFailed = nil
        total = first.total
        performerIndex = first.performerIndex
        hasMore = first.hasMore
        phoneOffset = first.items.count
        state = .loaded(first.items)
    }

    // Finamp: `lib/components/MusicScreen/music_screen_tab_view.dart`, `_MusicScreenTabViewState.build` (its
    // `PagedListView`)
    func loadMore() async {
        guard isLoadingMore, case .loaded = state else { return }
        defer { isLoadingMore = false }
        let (asked, offset) = (generation, phoneOffset)
        moreFailed = nil
        let page: ListPage
        do {
            page = try await fetch(offset, Self.pageSize)
        } catch {
            if !Task.isCancelled, !(error is CancellationError), generation == asked { moreFailed = error.localizedDescription }
            return
        }
        // A refresh replaced the list meanwhile: this page belongs to the one before. The rows as they are now get it.
        guard generation == asked, case .loaded(let current) = state else { return }
        let known = Set(current.map(\.listKey))
        state = .loaded(current + page.items.filter { !known.contains($0.listKey) })
        phoneOffset = offset + page.items.count
        hasMore = page.hasMore
    }

    // Asked again with the list shown (`refreshOnPhoneUpdate`): the first page quietly, keeping the later pages if it
    // hasn't shifted; a failure keeps what is there.
    func refresh() async {
        guard case .loaded = state, let first = try? await fetch(0, Self.pageSize), !Task.isCancelled else { return }
        takeQuietly(first)
    }

    // A first page asked again with the list shown (also by pages that fetch it themselves, `ArtistView`): the later
    // pages stay if it hasn't shifted and the list's total is the same, else the list starts over from it (an item
    // added or removed past the first page changes only the total).
    func takeQuietly(_ first: ListPage) {
        guard case .loaded(let current) = state else { return show(first) }
        if first.hasMore, current.count > first.items.count, first.total == nil || first.total == total,
           current.prefix(first.items.count).map(\.listKey) == first.items.map(\.listKey) {
            state = .loaded(first.items + current.dropFirst(first.items.count))
        } else {
            show(first)
        }
    }

    func nearsEnd(_ key: String, in items: [LibraryItem]) -> Bool {
        items.suffix(Self.prefetchRows).contains { $0.listKey == key }
    }

    static func nearsEnd(_ index: Int, of count: Int) -> Bool { index >= count - prefetchRows }
}

// A list's place kept across visits. As the page goes, the row nearest the middle of the visible
// area (the scroll view less its insets) is saved; when it is pushed again (its rows kept by `LibraryTab`), that row is
// centred again. On a watchOS List `scrollTo` centres the row whatever anchor it is given (measured on the 45 mm:
// anchors 0.42, 0.52 and 0.71 all landed the row centred), so the list comes back within half a row of where it was.
// Rows report where they are from inside their card (`RowFrameReport`). From watchOS 11 on (the scroll view's size and
// insets); on watchOS 10 a tab comes back at its top.
private struct KeepsScrollPlace: ViewModifier {
    let tab: LibraryTab

    func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content.modifier(ScrollPlace(tab: tab))
        } else {
            content
        }
    }
}

@available(watchOS 11.0, *)
private struct ScrollPlace: ViewModifier {
    let tab: LibraryTab
    @State private var rows = ListRowFrames()
    // Put back once per visit, when the rows are first there.
    @State private var placed = false

    private struct Geometry: Equatable {
        let height: CGFloat
        let insets: EdgeInsets
    }

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .environment(\.listRowFrames, rows)
                .onScrollGeometryChange(for: Geometry.self) {
                    Geometry(height: $0.containerSize.height, insets: $0.contentInsets)
                } action: { _, geometry in
                    rows.height = geometry.height
                    rows.insets = geometry.insets
                }
                .task(id: tab.items != nil) {
                    guard !placed, tab.items != nil else { return }
                    placed = true
                    guard let spot = tab.spot, tab.items?.indices.contains(spot.index) == true,
                          tab.items?[spot.index].id == spot.id else { return }
                    await place(spot, proxy)
                }
                .onDisappear { if let items = tab.items, let spot = spot(in: items) { tab.spot = spot } }
        }
    }

    // The visible area: the scroll view less its insets.
    private var visibleTop: CGFloat { rows.insets.top }
    private var visibleHeight: CGFloat { rows.height - rows.insets.top - rows.insets.bottom }

    private func spot(in items: [LibraryItem]) -> LibraryTab.Spot? {
        let middle = visibleTop + visibleHeight / 2
        guard visibleHeight > 0,
              let (index, _) = rows.frames.filter({ items.indices.contains($0.key) })
                  .min(by: { abs($0.value.midY - middle) < abs($1.value.midY - middle) }) else { return nil }
        return LibraryTab.Spot(id: items[index].id, index: index)
    }

    private func place(_ spot: LibraryTab.Spot, _ proxy: ScrollViewProxy) async {
        await Task.yield()
        proxy.scrollTo(spot.id, anchor: .center)
    }
}

// A library list on a navigation stack: a tab pushed from the Library hub, or a genre's albums, artists or tracks. It
// draws its `LibraryTab`, which holds the filters and rows, and tells it when to refresh; its rows open on the same
// stack. Finamp: `lib/components/GenreScreen/genre_screen_content.dart`, `_GenreScreenContentState.openSeeAll`
struct LibraryPage: View {
    @Bindable var tab: LibraryTab
    let onPlay: () -> Void
    // Asks the list again: shown, a retry, this watch's downloads changed, inputs changed (`LibraryTab.needsReload`).
    @State private var reload = 0
    // The Downloads tab's iPhone / This Watch pills write it; the list follows (`LibraryTab.showsWatchDownloads`).
    @AppStorage(LibraryTab.downloadsOnWatchKey) private var downloadsOnWatch = false
    @Environment(\.openLibrarySheet) private var openSheet
    @Environment(\.openLibraryDestination) private var open
    // A tap on one of This Watch's downloads in Remote Mode, waiting for its answer.
    @State private var asked: ThisWatchTap?
    // In Remote Mode, This Watch's downloads ask before they open: in Watch Mode, from the watch, or in Remote, from
    // the iPhone.
    private var asksFirst: Bool { tab.showsWatchDownloads && !WatchMode.shared.isOn }

    private var kind: LibraryKind { tab.kind }
    private var showsArtistPills: Bool { kind == .artists && PhoneSettings.shared.albumArtists != nil }
    private var filterState: FilterSortState {
        FilterSortState(kind: kind, letter: $tab.letter, search: $tab.search, unplayed: $tab.unplayed)
    }

    var body: some View {
        lists
            .modifier(KeepsScrollPlace(tab: tab))
            .activityTitle(verbatim: tab.genre?.name ?? kind.title)
        .themedBackground()
        // The Filter and Sort page's button (its search is on the page), top right: watchOS's back button is left.
        // A top-right button: the status sign finds the clock centred (`TopBarKey`).
        .topBarTrailingButton()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                FilterSortButton(activeCount: FilterUndoChips.count(filterState, kind: kind)) {
                    openSheet(.filterSort(filterState))
                }
            }
        }
        .confirmationDialog("Switch to Watch Mode?", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }),
                            titleVisibility: .visible, presenting: asked) { tap in
            Button("Switch to Watch Mode") { switchToWatchMode(tap) }
            Button("Open in Remote") { openInRemote(tap) }
        }
        .task(id: reload) { await tab.refresh() }
        .task(id: tab.isLoadingMore) { await tab.loadMore() }
        .refreshOnPhoneUpdate { await tab.refresh() }
        // A real change of inputs starts one list; settings that came back with the rows don't ask again.
        .onChange(of: tab.query) { _, query in
            if tab.needsReload(query) { reload += 1 }
        }
        // This watch's downloads: added, finished or removed, the list follows.
        .onChange(of: tab.showsWatchDownloads ? DownloadStore.shared.listedState : [:]) {
            if tab.showsWatchDownloads { reload += 1 }
        }
    }

    private var lists: some View {
        ZStack {
            if kind == .downloads {
                downloadsList
            } else if let items = tab.items, kind == .tracks {
                List {
                    topRows
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        trackRow(item, index: index)
                            .environment(\.listRowKey, index)
                            .onAppear { tab.rowAppeared(at: index) }
                    }
                    if tab.isLoadingMore {
                        SkeletonTrackRows(count: 1)
                    } else if let failed = tab.moreFailed {
                        RetryView(message: failed, inList: true) { tab.retryMore() }
                            .clearListRow()
                    }
                }
                .cardList()
                // The letter pill can sit close under the title. Cards keep their own minimum height.
                .environment(\.defaultMinListRowHeight, Lists.minimumRowHeight)
            } else if let items = tab.items {
                // A List like the track pages, for watchOS's shrinking rows at the screen edges.
                List {
                    topRows
                    coverRows(items, items.indices)
                    if tab.isLoadingMore {
                        SkeletonCoverRows(count: 1, circular: kind == .artists)
                    } else if let failed = tab.moreFailed {
                        RetryView(message: failed, inList: true) { tab.retryMore() }
                            .clearListRow()
                    }
                }
                .coverList()
            } else if let error = tab.error {
                RetryView(message: error) { reload += 1 }
            } else if kind == .tracks {
                // Placeholders in the same list, with the same rows, as the loaded page (Skeleton.swift)
                List {
                    topRows
                    SkeletonTrackRows()
                }
                .cardList()
                .environment(\.defaultMinListRowHeight, Lists.minimumRowHeight)
            } else {
                List {
                    topRows
                    SkeletonCoverRows(circular: kind == .artists)
                }
                .coverList()
            }
        }
    }

    // Genres uses the same sort and filter controls as the other music tabs.
    // Finamp: `lib/screens/music_screen.dart`, `_MusicScreenState.build`
    // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`,
    // `_SortAndFilterMenuEntriesMixin.toggalableFilterTypes`
    // Over the list: the sort and filter strip with active chips, the Artists tab's switch, and the empty state.
    // What the block over the list shows: the search, the Artists tab's pills.
    private var hasTopRows: Bool { FilterUndoChips.count(filterState, kind: kind) > 0 || showsArtistPills }

    @ViewBuilder private var topRows: some View {
        // Nothing in its place when the block is empty: the list's own top gap (`Lists.topGap`) puts the first cover or
        // card where the block would start.
        if hasTopRows { topRowsBlock }
        emptyState
    }

    // One row, so the gap between the search chip and the Artists tab's pills is `LibraryTopRows`' own, not
    // watchOS's gap between list rows; the same gap again down to the first cover or card.
    private var topRowsBlock: some View {
        VStack(alignment: .leading, spacing: LibraryTopRows.spacing) {
            if FilterUndoChips.count(filterState, kind: kind) > 0 {
                FilterUndoChips(state: filterState)
            }
            // Under the sort and filter row, as on Finamp's Artists tab.
            // Finamp: `lib/screens/music_screen.dart`, `_MusicScreenState.build`
            if showsArtistPills, let albumArtists = PhoneSettings.shared.albumArtists {
                ArtistTypePills(albumArtists: albumArtists)
            }
        }
        .padding(.bottom, LibraryTopRows.bottomPadding(endsWithPills: showsArtistPills, coverList: kind != .tracks))
        .clearListRow()
        .id(kind)
    }

    // The tab's empty state: Finamp's "No items found" with Reset filters while filters are on, else a note.
    @ViewBuilder private var emptyState: some View {
        if tab.items?.isEmpty == true {
            if tab.hasActiveFilter {
                EmptyFilteredList { tab.clearFilters() }
                    .clearListRow()
            } else {
                EmptyNote(
                    text: tab.showsWatchDownloads ? String(localized: "Nothing downloaded to this watch yet.")
                        : kind == .downloads ? String(localized: "No items downloaded.")
                        : String(localized: "No items found"),
                    inList: true
                )
                .clearListRow()
            }
        }
    }

    private var downloadsList: some View {
        List {
            // Whose downloads: Finamp's on the iPhone, or this watch's own (Watch Mode shows only the watch's).
            if !WatchMode.shared.isOn {
                PillPair(
                    titles: (String(localized: "iPhone"), String(localized: "This Watch")),
                    names: ("iPhone", "This Watch"), firstChosen: !downloadsOnWatch
                ) { downloadsOnWatch = !$0 }
                .clearListRow()
            }
            if let downloadCounts = tab.downloadCounts {
                DownloadsCard(counts: downloadCounts)
            }
            // The letter and the search, each with its undo chip, as the other tabs show them.
            if FilterUndoChips.count(filterState, kind: kind) > 0 {
                FilterUndoChips(state: filterState)
                    .clearListRow()
            }
            emptyState
            if let items = tab.items {
                // Finamp: `lib/screens/downloads_screen.dart`, `DownloadsScreen.build`
                ForEach(Self.kindRuns(items), id: \.first) { run in
                    let group = items[run.startIndex].kind
                    if group == "tracks" {
                        HeadedSection(title: LibraryKind.tracks.title) { downloadedTracks(items, run) }
                    } else {
                        HeadedSection(title: Self.downloadKind(group).title) { coverRows(items, run) }
                    }
                }
                if tab.isLoadingMore {
                    SkeletonCoverRows(count: 1)
                } else if let failed = tab.moreFailed {
                    RetryView(message: failed, inList: true) { tab.retryMore() }
                        .clearListRow()
                }
            } else if let error = tab.error {
                RetryView(message: error, inList: true) { reload += 1 }
                    .clearListRow()
            } else {
                SkeletonCoverRows(sectionHeader: true)
            }
        }
        .coverList()
        // The rows' grey line says each download's size and format, without the downloaded mark (Rows.swift).
        .environment(\.showsDownloadInfo, true)
    }

    private func coverRows(_ items: [LibraryItem], _ indices: Range<Int>) -> some View {
        ForEach(Array(zip(indices, items[indices])), id: \.1.id) { index, item in
            let itemKind = kind == .downloads ? Self.downloadKind(item.kind) : kind
            CollectionLink(item: item, kind: itemKind,
                           onTapInstead: asksFirst ? { asked = .collection(item, itemKind) } : nil)
                .environment(\.listRowKey, index)
                .onAppear { tab.rowAppeared(at: index) }
        }
    }

    // Tracks downloaded on their own: a tap plays them from the tapped one on.
    private func downloadedTracks(_ items: [LibraryItem], _ indices: Range<Int>) -> some View {
        ForEach(Array(zip(indices, items[indices])), id: \.1.id) { index, item in
            TrackRow(
                track: item,
                play: { try await PhoneConnection.shared.play("downloads", startId: item.id) },
                onPlayed: onPlay,
                onTapInstead: asksFirst ? { asked = .track(item) } : nil
            )
            .environment(\.listRowKey, index)
            .onAppear { tab.rowAppeared(at: index) }
        }
    }

    // "Switch to Watch Mode": the watch switches, then the item opens from the watch's own copy (the hub opens it once
    // the pages have started over, `LibraryHub.openAfterSourceChange`), or the track plays on the watch.
    private func switchToWatchMode(_ tap: ThisWatchTap) {
        switch tap {
        case let .collection(item, kind):
            LibraryHub.openAfterSourceChange = [.tab(.downloads), .collection(item, kind: kind)]
            WatchMode.shared.turnOn()
        case let .track(item):
            LibraryHub.openAfterSourceChange = [.tab(.downloads)]
            WatchMode.shared.turnOn()
            Task { await playThenShowPlayback(onPlay) { try await PhoneConnection.shared.play("downloads", startId: item.id) } }
        }
    }

    // "Open in Remote": the same item through the iPhone, its page or, for a track, played on the iPhone; one the
    // iPhone can't find says "Couldn't find this item" (the phone's answer).
    private func openInRemote(_ tap: ThisWatchTap) {
        switch tap {
        case let .collection(item, kind):
            open(.collection(item, kind: kind))
        case let .track(item):
            Task { await playThenShowPlayback(onPlay) { try await PhoneConnection.shared.playMenuItem(item.id) } }
        }
    }

    // The ranges of `items` that hold one kind each.
    private static func kindRuns(_ items: [LibraryItem]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start = 0
        for index in items.indices.dropFirst() where items[index].kind != items[index - 1].kind {
            runs.append(start..<index)
            start = index
        }
        if !items.isEmpty { runs.append(start..<items.count) }
        return runs
    }

    private static func downloadKind(_ kind: String) -> LibraryKind {
        switch kind {
        case "artists": return .artists
        case "playlists": return .playlists
        // A downloaded genre opens the genre's page, as on the Genres tab.
        case "genres": return .genres
        default: return .albums
        }
    }

    private func trackRow(_ item: LibraryItem, index: Int) -> some View {
        TrackRow(
            track: item,
            play: {
                try await PhoneConnection.shared.playTracks(
                    index: index, startId: item.id, letter: tab.letter, search: tab.search, unplayed: tab.unplayed,
                    genreID: tab.genre?.id
                )
            },
            onPlayed: onPlay
        )
    }

}

// A genre's albums, artists or tracks: a list of its own, fresh each time it is opened.
struct GenreListPage: View {
    @State private var tab: LibraryTab
    let onPlay: () -> Void

    init(kind: LibraryKind, genre: LibraryItem, onPlay: @escaping () -> Void) {
        _tab = State(initialValue: LibraryTab(kind: kind, genre: genre))
        self.onPlay = onPlay
    }

    var body: some View { LibraryPage(tab: tab, onPlay: onPlay) }
}

// Two pills over a list: the chosen one filled with the accent, the other outlined, as Finamp's chips. Text Size scales
// the pair, up to the size at which it fills the row.
// Finamp: `lib/components/MusicScreen/artist_type_selection_row.dart`, `ArtistTypeSelectionRow.build`
private struct PillPair: View {
    let titles: (String, String)
    // What VoiceOver says for each.
    let names: (LocalizedStringKey, LocalizedStringKey)
    let firstChosen: Bool
    // Told which pill was tapped: true for the first.
    let choose: (Bool) -> Void
    @Environment(\.fontResolutionContext) private var fontContext

    // The pills' text size (`ArtistPills.textSize`), less when the pair would be wider than the page's content
    // (the screen between watchOS's margins): everything in a pill is a share of its text size, so the pair's width
    // follows it. The room is the page's, not the pair's own frame: a pair too wide widens its frame with it.
    private var size: CGFloat {
        let full = ArtistPills.textSize(in: fontContext)
        let font = UIFont.systemFont(ofSize: full, weight: .medium)
        let text = [titles.0, titles.1].reduce(0) { $0 + ($1 as NSString).size(withAttributes: [.font: font]).width }
        let width = text + full * (4 * ArtistPills.horizontalShare + ArtistPills.gapShare)
        let room = Margins.screenSize.width - 2 * WatchMetrics.shared.margin
        return width > room ? full * room / width * PageHeader.longWordFit : full
    }

    var body: some View {
        let size = size
        HStack(spacing: size * ArtistPills.gapShare) {
            pill(titles.0, named: names.0, first: true, size: size)
            pill(titles.1, named: names.1, first: false, size: size)
        }
        .frame(maxWidth: .infinity)
        .touchOwner()
    }

    private func pill(_ title: String, named name: LocalizedStringKey, first: Bool, size: CGFloat) -> some View {
        let chosen = firstChosen == first
        return Button { choose(first) } label: {
            Text(verbatim: title)
                .font(.system(size: size, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .pill(chosen: chosen, size: size)
                .touchMargin(first ? [.vertical, .leading] : [.vertical, .trailing])
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// The switch on Finamp's Artists tab ("Album Artists" / "Performing Artists") as the two pills. A word each, under the
// page's title "Artists": the two names in full don't fit a watch side by side at a size that reads. The choice is
// the watch's own (Remote: `RemoteLibraryOptions`; Watch Mode: `WatchModeConfig`), sent with each request, never
// Finamp's setting on the iPhone.
// Finamp: `lib/components/MusicScreen/artist_type_selection_row.dart`, `ArtistTypeSelectionRow.build`
private struct ArtistTypePills: View {
    let albumArtists: Bool
    // The pill just tapped, shown chosen while the phone is told.
    @State private var asked: Bool?

    var body: some View {
        PillPair(
            titles: (String(localized: "Album"), String(localized: "Performing")),
            names: ("Album Artists", "Performing Artists"), firstChosen: asked ?? albumArtists
        ) { album in Task { await choose(album) } }
    }

    // The pill shows chosen at once; the list starts over once the setting has changed (asked before, the phone would
    // list the artists it listed until now).
    private func choose(_ album: Bool) async {
        guard asked == nil, album != albumArtists else { return }
        asked = album
        defer { asked = nil }
        await PhoneMessage.attempt {
            _ = try await PhoneConnection.shared.setSetting("albumArtists", album)
            PhoneSettings.shared.albumArtists = album
        }
    }
}

extension View {
    // A pill of the Artists tab: the chosen one filled with the accent, the other outlined, as Finamp's chips.
    // Finamp: `lib/components/MusicScreen/artist_type_selection_row.dart`, `ArtistTypeSelectionRow.build`
    func pill(chosen: Bool, size: CGFloat) -> some View {
        // On the accent: Finamp's colour on it (black on a light accent), as the full version.
        foregroundStyle(chosen ? ThemeStore.shared.scheme?.onPrimary ?? .white : Color.fgPrimary)
            .padding(.horizontal, size * ArtistPills.horizontalShare)
            .padding(.vertical, size * ArtistPills.verticalShare)
            .background {
                if chosen {
                    Capsule().fill(Color.finampBlue)
                } else {
                    Capsule().strokeBorder(Color.fgSecondary, lineWidth: ArtistPills.outline)
                }
            }
    }
}

// The Downloads tab's card, as Finamp's Downloads screen opens: how many downloads, then the tracks and images they
// hold.
// Finamp: `lib/components/DownloadsScreen/downloads_overview.dart`, `DownloadsOverview.build`
private struct DownloadsCard: View {
    let counts: DownloadCounts

    var body: some View {
        VStack(alignment: .leading, spacing: TrackRows.titleToSubtitle) {
            Text("\(counts.total) downloads")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.fgPrimary)
            Text("\(counts.tracks) tracks · \(counts.images) images")
                .font(.caption2)
                .foregroundStyle(Color.fgSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(.listRow())
    }
}

// A tap on one of This Watch's downloads in Remote Mode: asked whether to open it in Watch Mode or in Remote.
enum ThisWatchTap {
    case collection(LibraryItem, LibraryKind)
    case track(LibraryItem)
}
