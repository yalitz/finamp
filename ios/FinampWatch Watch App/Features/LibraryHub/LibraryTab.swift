import SwiftUI

// One library list's state: its own filters (the letter, the search and the session-only Unplayed;
// Finamp's favourites, downloaded and sort are the phone's, in `LibraryFilterStore`), its rows, paging and, on Downloads,
// the counts for its card. The Library hub's tabs keep one each while the app runs (`LibraryTabs`), so a tab pushed again
// comes back with its rows and filters instead of starting over; a genre's list owns a fresh one. The page
// (`LibraryPage`) only draws it and tells it when to refresh.
@MainActor @Observable
final class LibraryTab {
    let kind: LibraryKind
    let genre: LibraryItem?

    var letter: String?
    var search: String?
    var unplayed = false
    private(set) var items: [LibraryItem]?
    private(set) var error: String?
    private(set) var hasMore = false
    // Scrolling past the triggering row must not cancel the next page: the page's task runs it.
    private(set) var isLoadingMore = false
    // The next page failed: the rows stay, with a Retry under them.
    private(set) var moreFailed: String?
    func retryMore() {
        moreFailed = nil
        if hasMore { isLoadingMore = true }
    }
    private(set) var downloadCounts: DownloadCounts?
    // Where the list was left (`KeepsScrollPlace`): put back when the page is shown again with the same rows.
    var spot: Spot?

    // The row nearest the middle of the screen.
    struct Spot: Equatable {
        let id: String
        let index: Int
    }

    @ObservationIgnored private var phoneOffset = 0
    // Invalidates pages still on their way when the list starts over.
    @ObservationIgnored private var generation = 0
    // What the rows on screen were asked for (`needsReload`).
    @ObservationIgnored private(set) var loadedQuery: Query?

    init(kind: LibraryKind, genre: LibraryItem? = nil) {
        self.kind = kind
        self.genre = genre
    }

    // The Downloads tab shows the iPhone's downloads or this watch's own (kept across launches); in Watch Mode every
    // page is this watch's own already.
    static let downloadsOnWatchKey = "downloadsOnWatch"
    var showsWatchDownloads: Bool {
        kind == .downloads && (UserDefaults.standard.bool(forKey: Self.downloadsOnWatchKey) || WatchMode.shared.isOn)
    }

    private var filterStore: LibraryFilterStore { .shared }
    var favorites: Bool { kind == .downloads ? false : filterStore.favorites }
    var downloaded: Bool { kind == .downloads ? false : filterStore.downloaded }
    var hasActiveFilter: Bool { favorites || downloaded || unplayed || letter != nil || (search?.isEmpty == false) }

    // Everything the rows depend on. A context can change several inputs together, also while the list is covered.
    struct Query: Equatable {
        // Which account the rows belong to (`AccountStore.source` counts account changes).
        let source: Int
        let options: LibraryListOptions?
        let offline: Bool?
        let albumArtists: Bool?
        let letter: String?
        let search: String?
        let unplayed: Bool
        // Finamp: `lib/services/music_screen_provider.dart`, `_buildHomeSectionItemsOffline`. A filter change
        // invalidates the page.
        let showDownloadsWithUnknownLibrary: Bool?
        let watchDownloads: Bool
    }

    var query: Query {
        let options = LibraryListOptions(sortBy: filterStore.currentSortBy(for: kind).rawValue,
                                         sortOrder: filterStore.currentSortOrder(for: kind).rawValue,
                                         favorites: favorites, downloaded: downloaded)
        return Query(source: AccountStore.shared.source, options: kind == .downloads ? nil : options,
                     offline: PhoneSettings.shared.offline,
                     albumArtists: kind == .artists ? PhoneSettings.shared.albumArtists : nil,
                     letter: letter, search: search, unplayed: unplayed,
                     showDownloadsWithUnknownLibrary: filterStore.showDownloadsWithUnknownLibrary,
                     watchDownloads: showsWatchDownloads)
    }

    // Inputs changed since the rows were asked for: the list starts over. Settings that came back with the rows
    // themselves (`refresh`) are already counted, so they never ask a second time.
    func needsReload(_ query: Query) -> Bool { loadedQuery != nil && query != loadedQuery }

    // The list is shown, or asked again: the first page, or, with rows already here, the first page again quietly,
    // keeping the later pages if it hasn't shifted. Errors replace only empty content.
    func refresh() async {
        let asked = query
        if asked != loadedQuery { startOver() }
        loadedQuery = asked
        // Asked again (Retry): the placeholders while it loads, as the other pages show.
        if items == nil { error = nil }
        let started = generation
        do {
            // Every row shown of this watch's downloads: one further down can have finished or gone, with the first page
            // the same.
            let page = try await listPage(offset: 0, limit: showsWatchDownloads ? items?.count ?? 0 : 0, quiet: items != nil)
            guard !Task.isCancelled, generation == started, query == asked else { return }
            // The rows and their options draw together. Asking for options first cost 0.5–0.6 s.
            // Not from this watch's own downloads list in Remote: those are Watch Mode's options, not Remote's.
            if !showsWatchDownloads || WatchMode.shared.isOn, let options = page.options { filterStore.apply(options, for: kind) }
            if kind == .downloads { downloadCounts = page.counts }
            let first = page.items
            if page.hasMore, let current = items, current.count > first.count,
               current.prefix(first.count).map(\.id) == first.map(\.id) {
                items = first + current.dropFirst(first.count)
            } else {
                items = first
                phoneOffset = page.nextOffset ?? first.count
                hasMore = page.hasMore
                generation += 1
                // A failed next page belonged to the list before (as `Pager.show`).
                moreFailed = nil
            }
            loadedQuery = query
            error = nil
        } catch {
            // A load cancelled by its own view (navigating, the task starting over) is not a failure to show.
            guard !Task.isCancelled, generation == started, query == asked else { return }
            if items == nil { self.error = error.localizedDescription }
        }
    }

    // A row near the end of the list has appeared: the next page is asked for before the list runs out.
    func rowAppeared(at index: Int) {
        if hasMore, let items, Pager.nearsEnd(index, of: items.count) { isLoadingMore = true }
    }

    func loadMore() async {
        guard isLoadingMore else { return }
        defer { isLoadingMore = false }
        guard items != nil, hasMore else { return }
        let started = generation
        moreFailed = nil
        do {
            let page = try await listPage(offset: phoneOffset)
            guard generation == started, let latest = items else { return }
            let known = Set(latest.map(\.id))
            // A duplicate still occupied a place in the phone's page. Skip it when asking for the next one.
            phoneOffset = page.nextOffset ?? (phoneOffset + page.items.count)
            items = latest + page.items.filter { !known.contains($0.id) }
            hasMore = page.hasMore
        } catch {
            // Shown under the rows with a Retry; scrolling to the end again retries too.
            guard !Task.isCancelled, !(error is CancellationError), generation == started else { return }
            moreFailed = error.localizedDescription
        }
    }

    // Clears the filters, the search and the letter.
    func clearFilters() {
        letter = nil
        search = nil
        unplayed = false
        if kind != .downloads && (filterStore.favorites || filterStore.downloaded) {
            Task { await filterStore.updateOptions(for: kind, favorites: false, downloaded: false) }
        }
    }

    private func startOver() {
        // A new list: the failure of the one before's next page goes with it.
        moreFailed = nil
        items = nil
        error = nil
        hasMore = false
        isLoadingMore = false
        phoneOffset = 0
        downloadCounts = nil
        spot = nil
        generation += 1
    }

    // A letter and a search can leave a whole server page without a visible row to trigger the next one: follow the
    // phone's offset until a match or the end, keeping the first page's filter settings.
    private func listPage(offset: Int, limit: Int = 0, quiet: Bool = false) async throws -> ListPage {
        let started = generation
        var from = offset
        var options: LibraryListOptions?
        while true {
            var page = try await PhoneConnection.shared.list(
                kind.type, offset: from, limit: max(limit, Pager.pageSize), quiet: quiet,
                letter: letter, search: search, unplayed: unplayed, genreID: genre?.id,
                onWatch: showsWatchDownloads && !WatchMode.shared.isOn
            )
            if let options { page.options = options }
            guard page.items.isEmpty, page.hasMore, let next = page.nextOffset else { return page }
            guard next > from else { throw PhoneError.unexpectedReply }
            guard generation == started else { throw CancellationError() }
            try Task.checkCancellation()
            options = page.options
            from = next
        }
    }
}

// The Library hub's tabs, one `LibraryTab` each, kept while the app runs.
@MainActor
final class LibraryTabs {
    static let shared = LibraryTabs()
    private var tabs: [LibraryKind: LibraryTab] = [:]

    func tab(_ kind: LibraryKind) -> LibraryTab {
        if let tab = tabs[kind] { return tab }
        let tab = LibraryTab(kind: kind)
        tabs[kind] = tab
        return tab
    }
}
