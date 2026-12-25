import SwiftUI

// A tab's sort and the library's filters, the watch's own (Watch Mode answers them from its own settings).
// Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `TrackingSortAndFilterController._getValue`
struct LibraryListOptions: Equatable {
    let sortBy: String
    let sortOrder: String
    let favorites: Bool
    let downloaded: Bool
    var showDownloadsWithUnknownLibrary: Bool?
}

// Finamp's sort fields for library tabs, with their localized labels and Tabler icons.
// Finamp: `lib/models/jellyfin_models.dart`, `SortBy.defaultsFor`
enum WatchSortBy: String, CaseIterable, Identifiable {
    case sortName
    case album
    case albumArtist
    case artist
    case premiereDate
    case dateCreated
    case datePlayed
    case playCount
    case runtime
    case random

    var id: String { rawValue }

    // Finamp: `lib/models/jellyfin_models.dart`, `SortBy.onlineOnly`
    var onlineOnly: Bool {
        self == .datePlayed || self == .playCount
    }

    // Finamp: `lib/models/jellyfin_models.dart`, `SortBy.toLocalisedString`
    var label: String {
        switch self {
        case .sortName: return String(localized: "Name")
        case .album: return String(localized: "Album")
        case .albumArtist: return String(localized: "Album Artist")
        case .artist: return String(localized: "Performing Artist")
        case .premiereDate: return String(localized: "Release Date")
        case .dateCreated: return String(localized: "Date Added")
        case .datePlayed: return String(localized: "Date Last Played")
        case .playCount: return String(localized: "Play Count")
        case .runtime: return String(localized: "Duration")
        case .random: return String(localized: "Random")
        }
    }

    // Finamp: `lib/models/jellyfin_models.dart`, `SortBy.getIcon`
    var iconAsset: String {
        switch self {
        case .sortName: return "tabler-abc"
        case .album: return "tabler-disc"
        case .albumArtist, .artist: return "tabler-user"
        case .premiereDate: return "tabler-calendar"
        case .dateCreated: return "tabler-calendar-plus"
        case .datePlayed: return "tabler-clock"
        case .playCount: return "tabler-sum"
        case .runtime: return "tabler-stopwatch"
        case .random: return "tabler-arrows-shuffle"
        }
    }

    // Finamp: `lib/models/jellyfin_models.dart`, `SortBy.defaultsFor`
    static func options(for kind: LibraryKind) -> [WatchSortBy] {
        switch kind {
        case .tracks:
            return [.sortName, .album, .albumArtist, .artist, .premiereDate, .dateCreated, .datePlayed, .playCount, .runtime, .random]
        case .albums:
            return [.sortName, .albumArtist, .premiereDate, .dateCreated, .runtime, .random]
        case .artists, .playlists:
            return [.sortName, .dateCreated, .runtime, .random]
        // Finamp: `lib/models/jellyfin_models.dart`, `SortBy.defaultsFor`
        case .genres:
            return [.sortName, .dateCreated, .random]
        case .downloads:
            return []
        }
    }

    // Finamp falls back to sortName offline for online only sorts.
    // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`,
    // `SortAndFilterController.resolveOfflineWithoutFallback`
    func resolved(offline: Bool) -> WatchSortBy {
        offline && onlineOnly ? .sortName : self
    }
}

// Finamp's sort direction with its ascending and descending Tabler icons.
// Finamp: `lib/models/jellyfin_models.dart`, `SortOrder`
enum WatchSortOrder: String, CaseIterable, Identifiable {
    case ascending
    case descending

    var id: String { rawValue }

    // Finamp: `lib/l10n/app_en.arb`, `ascending`
    var label: String {
        switch self {
        case .ascending: return String(localized: "Ascending")
        case .descending: return String(localized: "Descending")
        }
    }

    // Finamp: `lib/models/jellyfin_models.dart`, `SortOrder.getIcon`
    var iconAsset: String {
        switch self {
        case .ascending: return "tabler-sort-ascending-letters"
        case .descending: return "tabler-sort-descending-letters"
        }
    }

    var toggled: WatchSortOrder {
        self == .ascending ? .descending : .ascending
    }
}

// The library's filters and each tab's sort, shared by the tabs so switching tabs reflects changes at once: the watch's
// own in Remote Mode (`RemoteLibraryOptions`) and in Watch Mode (`WatchModeConfig`), never Finamp's on the iPhone.
// Finamp: `lib/models/finamp_models.dart`, `FinampSettings`
@MainActor @Observable
final class LibraryFilterStore {
    static let shared = LibraryFilterStore()

    // Filters shared across all library tabs, as Finamp's.
    // Finamp: `lib/models/finamp_models.dart`, `FinampSettings`
    var favorites = false
    // Finamp: `lib/models/finamp_models.dart`, `FinampSettings`
    var downloaded = false
    // Finamp: `lib/services/music_screen_provider.dart`, `_buildHomeSectionItemsOffline`
    var showDownloadsWithUnknownLibrary: Bool?
    // Per tab, as Finamp's.
    // Finamp: `lib/models/finamp_models.dart`, `FinampSettings`
    var sortBy: [LibraryKind: WatchSortBy] = [:]
    // Finamp: `lib/models/finamp_models.dart`, `FinampSettings`
    var sortOrder: [LibraryKind: WatchSortOrder] = [:]

    // Filters are shared; a reply for one tab sets only that tab's sort.
    func apply(_ options: LibraryListOptions, for kind: LibraryKind) {
        favorites = options.favorites
        downloaded = options.downloaded
        showDownloadsWithUnknownLibrary = options.showDownloadsWithUnknownLibrary
        sortBy[kind] = WatchSortBy(rawValue: options.sortBy) ?? .sortName
        sortOrder[kind] = WatchSortOrder(rawValue: options.sortOrder) ?? .ascending
    }

    // Remote Mode's choices, kept on the watch (`RemoteLibraryOptions`): shown whatever the phone last sent.
    func showOwn(favorites: Bool, downloaded: Bool, sorts: [String: (sortBy: String, sortOrder: String)]) {
        self.favorites = favorites
        self.downloaded = downloaded
        for kind in [LibraryKind.artists, .albums, .playlists, .tracks, .genres] {
            sortBy[kind] = sorts[kind.type].flatMap { WatchSortBy(rawValue: $0.sortBy) } ?? .sortName
            sortOrder[kind] = sorts[kind.type].flatMap { WatchSortOrder(rawValue: $0.sortOrder) } ?? .ascending
        }
    }

    // In Remote Mode, of the phone's library options only the one the watch follows: whether downloads of an unknown
    // library are listed (Finamp's setting, which decides which downloads Finamp itself has).
    func followPhone(_ options: [String: Any]) {
        if let value = options["showDownloadsWithUnknownLibrary"] as? Bool { showDownloadsWithUnknownLibrary = value }
    }

    // Watch Mode's own options, pushed when they change.
    func applyPushed(_ options: [String: Any]) {
        if let value = options["favorites"] as? Bool { favorites = value }
        if let value = options["downloaded"] as? Bool { downloaded = value }
        showDownloadsWithUnknownLibrary = options["showDownloadsWithUnknownLibrary"] as? Bool
        for (type, sort) in options["tabs"] as? [String: [String: Any]] ?? [:] {
            guard let kind = LibraryKind(rawValue: type) else { continue }
            if let by = (sort["sortBy"] as? String).flatMap(WatchSortBy.init(rawValue:)) { sortBy[kind] = by }
            if let order = (sort["sortOrder"] as? String).flatMap(WatchSortOrder.init(rawValue:)) { sortOrder[kind] = order }
        }
    }

    // A tab's sort or a filter chosen on the watch: kept on the watch in Remote Mode (`RemoteLibraryOptions`), by
    // Watch Mode in Watch Mode; the list reloads with it.
    func updateOptions(
        for kind: LibraryKind,
        sortBy: WatchSortBy? = nil, sortOrder: WatchSortOrder? = nil,
        favorites: Bool? = nil, downloaded: Bool? = nil
    ) async {
        guard kind != .downloads else { return }
        guard WatchMode.shared.isOn else {
            RemoteLibraryOptions.shared.set(kind.type, sortBy: sortBy?.rawValue, sortOrder: sortOrder?.rawValue,
                                            favorites: favorites, downloaded: downloaded)
            return
        }
        await PhoneMessage.attempt {
            let updated = try await PhoneConnection.shared.setListOptions(
                kind.type,
                sortBy: sortBy?.rawValue,
                sortOrder: sortOrder?.rawValue,
                favorites: favorites,
                downloaded: downloaded
            )
            apply(updated, for: kind)
        }
    }

    func currentSortBy(for kind: LibraryKind) -> WatchSortBy {
        sortBy[kind] ?? .sortName
    }

    func currentSortOrder(for kind: LibraryKind) -> WatchSortOrder {
        sortOrder[kind] ?? .ascending
    }
}

// Layout values for the library sort, filter, letter strip and its active chip row.
private enum LibraryFilterRowLayout {
    // An undo chip's icon against its text size.
    static let chipIconShare: CGFloat = 1.05
    static let iconSize: CGFloat = 17
    static let sheetIconSize: CGFloat = 18
    static let trailingSpacing: CGFloat = 8
    static let sortIconToLabel: CGFloat = 3
    static let rowSpacing: CGFloat = 6
    // How far past what they draw the row's controls take touches on their free sides: more than the shared margin
    // (`TouchMargin.controls`), because the row's small icons were hard to hit. Towards a neighbouring control, and
    // towards the chips' row, each takes half the gap, so no two touch shapes overlap.
    static let touchReach: CGFloat = 9
    static let chipGap: CGFloat = 4
    static let chipTextScale: CGFloat = 0.88
    static func chipTextSize(in context: Font.Context) -> CGFloat {
        TextSize.current(.footnote, in: context) * chipTextScale
    }
    static let chipHorizontalShare: CGFloat = 0.5
    static let chipVerticalShare: CGFloat = 0.35
    static let chipCrossShare: CGFloat = 0.9
    static let chipCrossGapShare: CGFloat = 0.35
    static let emptySpacing: CGFloat = 8
    static let resetIconSize: CGFloat = 16
    static let resetIconToText: CGFloat = 6
    // A sheet row: its icon, its text, then the check of the chosen one.
    static let sheetIconToText: CGFloat = 8
    static let sheetTextToCheck: CGFloat = 4
    // A switch's text takes two lines at most and shrinks to this share before a word is broken across lines
    // ("Fully down-loaded" on the 40 mm watch).
    static let sheetTextMinimumScale: CGFloat = 0.75
    // Press feedback for a control: a little smaller and fainter, in and out quickly.
    static let pressedScale: CGFloat = 0.88
    static let pressedOpacity: Double = 0.6
    static let pressFade: Double = 0.12
}

// The row's controls and chips when pressed: a little smaller and fainter.
private extension View {
    func rowPressed(_ pressed: Bool) -> some View {
        scaleEffect(pressed ? LibraryFilterRowLayout.pressedScale : 1)
            .opacity(pressed ? LibraryFilterRowLayout.pressedOpacity : 1)
            .animation(.easeOut(duration: LibraryFilterRowLayout.pressFade), value: pressed)
    }
}

// Shows the pressed look for a tap, then runs the action. A quick tap's press and release arrive together, and a
// sheet covers the page at once, so without the wait the pressed look never reaches the screen.
@MainActor
private func afterPressedLook(_ pressed: Binding<Bool>, _ action: @escaping () -> Void) {
    guard !pressed.wrappedValue else { return }
    pressed.wrappedValue = true
    Task {
        try? await Task.sleep(for: .seconds(LibraryFilterRowLayout.pressFade))
        action()
        pressed.wrappedValue = false
    }
}

// One of the row's buttons, with the pressed look on every tap.
private struct RowButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var tapped = false

    var body: some View {
        Button { afterPressedLook($tapped, action) } label: { label }
            .buttonStyle(RowPressStyle(tapped: tapped))
    }
}

// The pressed look while a finger is down, and for a tap.
private struct RowPressStyle: ButtonStyle {
    let tapped: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.rowPressed(configuration.isPressed || tapped)
    }
}

// Downloads shows its search on its own. The other tabs show the same chip beside the letter filter.
struct LibraryFilterChip: View {
    let label: String
    // The filter's icon in place of its words (the tab's undo chips); the words stay for VoiceOver.
    var icon: String? = nil
    let action: () -> Void
    @Environment(\.fontResolutionContext) private var fontContext

    var body: some View {
        let size = LibraryFilterRowLayout.chipTextSize(in: fontContext)
        RowButton(action: action) {
            HStack(spacing: size * LibraryFilterRowLayout.chipCrossGapShare) {
                if let icon {
                    Image(icon).icon(size * LibraryFilterRowLayout.chipIconShare)
                } else {
                    Text(verbatim: label)
                        .font(.system(size: size, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `ActiveFilterChip.build`
                Image("tabler-x")
                    .icon(size * LibraryFilterRowLayout.chipCrossShare)
            }
            .foregroundStyle(ThemeStore.shared.scheme?.onPrimary ?? .white)
            .padding(.horizontal, size * LibraryFilterRowLayout.chipHorizontalShare)
            .padding(.vertical, size * LibraryFilterRowLayout.chipVerticalShare)
            .background(Capsule().fill(Color.finampBlue))
            .touchMargin(EdgeInsets(top: LibraryFilterRowLayout.rowSpacing / 2, leading: 0, bottom: TouchMargin.controls, trailing: 0))
        }
        .accessibilityLabel("Remove \(label)")
    }
}


// The Filter & Sort page's control row: Finamp's filter button on the left (its icon in the accent while a filter is
// on, and their number when more than one is), the sort on the right: a tap opens the sort sheet, a long press flips
// the order, as Finamp's secondary press does.
// Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `SortAndFilterRow.build`
struct LibraryFilterRow: View {
    let kind: LibraryKind
    let sortBy: WatchSortBy
    let sortOrder: WatchSortOrder
    let favorites: Bool
    let downloaded: Bool
    let unplayed: Bool
    let search: String?
    let onOpenFilters: () -> Void
    let onOpenSort: () -> Void
    let onFlipSortOrder: () -> Void

    @ScaledMetric(relativeTo: .caption2) private var iconSize = LibraryFilterRowLayout.iconSize
    // The sort control has a tap and a long press of its own, so it isn't a Button: held for the long press, or tapped.
    @State private var sortHeld = false
    @State private var sortTapped = false

    private var offline: Bool { PhoneSettings.shared.offline == true }
    private var displayedSortBy: WatchSortBy { sortBy.resolved(offline: offline) }

    private var activeFilterCount: Int {
        [favorites, downloaded, unplayed, !(search ?? "").isEmpty].filter { $0 }.count
    }

    // Lit by the same filters it counts, the search included, as Finamp counts its filters
    // (`lib/components/MusicScreen/sort_and_filter_row.dart`, `SortAndFilterRow.build`).
    private var hasToggleableFilters: Bool { activeFilterCount > 0 }

    var body: some View {
        controlRow
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // The controls' touch reach: `touchReach` on the free sides, half the gap towards a neighbouring control (given
    // by the caller).
    private func reach(leading: CGFloat = LibraryFilterRowLayout.touchReach,
                       trailing: CGFloat = LibraryFilterRowLayout.touchReach) -> EdgeInsets {
        EdgeInsets(top: LibraryFilterRowLayout.touchReach, leading: leading,
                   bottom: LibraryFilterRowLayout.touchReach, trailing: trailing)
    }

    private var controlRow: some View {
        HStack(spacing: LibraryFilterRowLayout.trailingSpacing) {
            // Finamp's filter button: its icon, and the number of active filters in the accent when more than one is
            // on. One button, as Finamp's: a tap anywhere on it opens the filters.
            // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `SortAndFilterRow.build`
            RowButton(action: onOpenFilters) {
                HStack(spacing: LibraryFilterRowLayout.sortIconToLabel) {
                    Image("tabler-filter")
                        .icon(iconSize)
                        .foregroundStyle(hasToggleableFilters ? Color.finampBlue : Color.fgPrimary)
                    if activeFilterCount > 1 {
                        // The number alone, so the sort's name keeps its room.
                        Text(verbatim: "\(activeFilterCount)")
                            .font(.caption2)
                            .lineLimit(1)
                            .foregroundStyle(Color.finampBlue)
                    }
                }
                .touchMargin(reach())
            }
            .accessibilityLabel("Filters")
            Spacer(minLength: LibraryFilterRowLayout.chipGap)
            // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `SortAndFilterRow.build`
            HStack(spacing: LibraryFilterRowLayout.sortIconToLabel) {
                Image(sortOrder.iconAsset)
                    .icon(iconSize)
                Text(verbatim: displayedSortBy.label)
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Color.fgPrimary)
            .rowPressed(sortHeld || sortTapped)
            .touchMargin(reach(leading: LibraryFilterRowLayout.trailingSpacing / 2))
            .layoutPriority(1)
            .onTapGesture { afterPressedLook($sortTapped, onOpenSort) }
            .onLongPressGesture(perform: onFlipSortOrder) { sortHeld = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Sort by")
            .accessibilityValue("\(displayedSortBy.label), \(sortOrder.label)")
            .accessibilityAddTraits(.isButton)
            // The hold that flips the order, for VoiceOver.
            .accessibilityAction(named: Text("Reverse Order")) { onFlipSortOrder() }
        }
        .frame(maxWidth: .infinity)
        .touchOwner()
    }
}

// The tab owns its local filters. The TabView presents the sheets so list and navigation changes leave them open
// (a sheet attached to a page closed and reopened whenever the page redrew). Settings too: both top bars' logos open
// the one Settings sheet here (having a sheet on each top bar caused the page to enter and exit in a loop).
enum LibrarySheet {
    case filterSort(FilterSortState)
    case filters(LibraryKind, Binding<Bool>)
    case sort(LibraryKind)
    case settings
}

extension EnvironmentValues {
    @Entry var openLibrarySheet: (LibrarySheet) -> Void = { _ in }
}

extension View {
    func librarySheetHost() -> some View { modifier(LibrarySheetHost()) }
}

private struct LibrarySheetHost: ViewModifier {
    @State private var request: LibrarySheet?
    private var store: LibraryFilterStore { .shared }

    func body(content: Content) -> some View {
        content
            .environment(\.openLibrarySheet) { request = $0 }
            .sheet(isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } })) {
                switch request {
                case .filterSort(let state):
                    FilterSortPage(state: state)
                        .environment(\.reportsListRowEdge, false)
                        .watchSheetChrome(appBackground: true)
                case .filters(let kind, let unplayed):
                    LibraryFilterSheet(kind: kind, unplayed: unplayed)
                        .environment(\.reportsListRowEdge, false)
                        .watchSheetChrome(appBackground: true)
                case .sort(let kind):
                    LibrarySortSheet(
                        kind: kind,
                        currentSortBy: store.currentSortBy(for: kind),
                        currentSortOrder: store.currentSortOrder(for: kind)
                    ) { by, order in
                        Task { await store.updateOptions(for: kind, sortBy: by, sortOrder: order) }
                    }
                    .environment(\.reportsListRowEdge, false)
                    .watchSheetChrome(appBackground: true)
                case .settings:
                    SettingsView()
                        .environment(\.reportsListRowEdge, false)
                        .watchSheetChrome(appBackground: true)
                case nil:
                    EmptyView()
                }
            }
    }
}

// Finamp's sort picker sheet for one library tab.
// Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `_SortAndFilterMenuEntriesMixin._getMenuEntries`
struct LibrarySortSheet: View {
    let kind: LibraryKind
    let currentSortBy: WatchSortBy
    let currentSortOrder: WatchSortOrder
    let onSelect: (WatchSortBy, WatchSortOrder) -> Void

    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var iconSize = LibraryFilterRowLayout.sheetIconSize

    private var offline: Bool { PhoneSettings.shared.offline == true }

    // Finamp moves online only sorts to the bottom when offline.
    // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `_SortAndFilterMenuEntriesMixin._getMenuEntries`
    private var sortOptions: [WatchSortBy] {
        let raw = WatchSortBy.options(for: kind)
        guard offline else { return raw }
        return raw.filter { !$0.onlineOnly } + raw.filter(\.onlineOnly)
    }

    var body: some View {
        NavigationStack {
            // Finamp's order: the sort field, then the direction.
            // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`,
            // `_SortAndFilterMenuEntriesMixin._getMenuEntries`
            List {
                // Finamp: `lib/l10n/app_en.arb`, `sortBy`
                HeadedSection(title: String(localized: "Sort by")) {
                    ForEach(sortOptions) { option in
                        sheetRow(icon: option.iconAsset, label: option.label, lines: 2, chosen: option == currentSortBy,
                                 dimmed: offline && option.onlineOnly) {
                            onSelect(option, currentSortOrder)
                        }
                    }
                    // Finamp's note under the sort field while an online-only sort can't be used.
                    // Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`,
                    // `_SortAndFilterMenuEntriesMixin._getMenuEntries`
                    if offline && currentSortBy.onlineOnly {
                        HStack(alignment: .top, spacing: LibraryFilterRowLayout.sheetIconToText) {
                            Image("tabler-info-circle")
                                .icon(iconSize)
                            Text("Sorting by \(currentSortBy.label) is only available online. Currently falling back to default sort order")
                                .font(.footnote)
                        }
                        .foregroundStyle(Color.fgSecondary)
                        .clearListRow()
                    }
                }
                // Finamp: `lib/l10n/app_en.arb`, `sortOrder`
                HeadedSection(title: String(localized: "Order")) {
                    ForEach(WatchSortOrder.allCases) { order in
                        sheetRow(icon: order.iconAsset, label: order.label, lines: 1, chosen: order == currentSortOrder,
                                 dimmed: false) {
                            onSelect(currentSortBy, order)
                        }
                    }
                }
            }
            .cardList()
            .activityTitle("Sort by")
            .accentTitle()
            .foregroundStyle(Color.fgPrimary)
            .themedBackground()
        }
    }

    // A choice in the sheet: Finamp's icon and name, watchOS's check on the chosen one; a tap chooses and closes.
    private func sheetRow(icon: String, label: String, lines: Int, chosen: Bool, dimmed: Bool,
                          select: @escaping () -> Void) -> some View {
        Button {
            select()
            dismiss()
        } label: {
            HStack(spacing: LibraryFilterRowLayout.sheetIconToText) {
                Image(icon)
                    .icon(iconSize)
                Text(verbatim: label)
                    .lineLimit(lines)
                Spacer(minLength: LibraryFilterRowLayout.sheetTextToCheck)
                if chosen {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.finampBlue)
                }
            }
            .foregroundStyle(dimmed ? Color.fgSecondary : Color.fgPrimary)
        }
        .card(.listRow(), keepsTouches: true)
    }
}

// Finamp's filter sheet for library tabs.
// Favorites and Fully downloaded are the watch's own (Remote: `RemoteLibraryOptions`; Watch Mode: `WatchModeConfig`),
// sent with each request, never written to Finamp's settings; Unplayed is session only for the tab.
// Finamp: `lib/components/MusicScreen/sort_and_filter_row.dart`, `_SortAndFilterMenuEntriesMixin.toggalableFilterTypes`
struct LibraryFilterSheet: View {
    let kind: LibraryKind
    @Binding var unplayed: Bool
    private struct Tap {
        let id = UUID()
        let value: Bool
    }
    @State private var wantedFavorites: Tap?
    @State private var wantedDownloaded: Tap?
    private var store: LibraryFilterStore { .shared }

    @ScaledMetric(relativeTo: .body) private var iconSize = LibraryFilterRowLayout.sheetIconSize

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Finamp: `lib/l10n/app_en.arb`, `isFavoriteFilter`
                    filterToggle(title: "Favorites", icon: "tabler-heart", isOn: phoneToggle(\.favorites, $wantedFavorites) {
                        await store.updateOptions(for: kind, favorites: $0)
                    })
                    // Finamp: `lib/l10n/app_en.arb`, `isFullyDownloadedFilter`
                    filterToggle(title: "Fully downloaded", icon: "tabler-download",
                                 isOn: phoneToggle(\.downloaded, $wantedDownloaded) {
                        await store.updateOptions(for: kind, downloaded: $0)
                    })
                    // Finamp: `lib/l10n/app_en.arb`, `isUnplayedFilter`
                    filterToggle(title: "Unplayed", icon: "tabler-headphones-off", isOn: $unplayed)
                }
            }
            .activityTitle("Filters")
            .accentTitle()
            .foregroundStyle(Color.fgPrimary)
            .themedBackground()
        }
    }

    // The switch follows the tap immediately. Only the phone's confirmed values drive the list.
    // A failed request reveals the last confirmed value unless another tap is still waiting.
    private func phoneToggle(_ field: KeyPath<LibraryFilterStore, Bool>, _ wanted: Binding<Tap?>,
                             send: @escaping (Bool) async -> Void) -> Binding<Bool> {
        Binding(get: { wanted.wrappedValue?.value ?? store[keyPath: field] }, set: { value in
            guard value != (wanted.wrappedValue?.value ?? store[keyPath: field]) else { return }
            let tap = Tap(value: value)
            wanted.wrappedValue = tap
            Task {
                await send(value)
                if wanted.wrappedValue?.id == tap.id { wanted.wrappedValue = nil }
            }
        })
    }

    private func filterToggle(title: LocalizedStringResource, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: LibraryFilterRowLayout.sheetIconToText) {
                Image(icon)
                    .icon(iconSize)
                Text(title)
                    .lineLimit(2)
                    .minimumScaleFactor(LibraryFilterRowLayout.sheetTextMinimumScale)
            }
        }
        .card(.listRow(), keepsTouches: true)
    }
}

// Finamp's empty state when active filters, letter or search yield no items.
// Finamp: `lib/components/MusicScreen/music_screen_tab_view.dart`, `_MusicScreenTabViewState.build`
struct EmptyFilteredList: View {
    let onReset: () -> Void
    @ScaledMetric(relativeTo: .footnote) private var iconSize = LibraryFilterRowLayout.resetIconSize

    var body: some View {
        VStack(spacing: LibraryFilterRowLayout.emptySpacing) {
            // Finamp: `lib/l10n/app_en.arb`, `emptyFilteredListTitle`
            Text("No items found")
                .font(.headline)
                .foregroundStyle(Color.fgPrimary)
                .multilineTextAlignment(.center)
            // Finamp: `lib/l10n/app_en.arb`, `emptyFilteredListSubtitle`
            Text("No items match the filter. Try turning off the filter or changing the search term.")
                .font(.footnote)
                .foregroundStyle(Color.fgSecondary)
                .multilineTextAlignment(.center)
            // Finamp: `lib/components/MusicScreen/music_screen_tab_view.dart`, `_MusicScreenTabViewState.build`
            Button(action: onReset) {
                HStack(spacing: LibraryFilterRowLayout.resetIconToText) {
                    Image("tabler-filter-x")
                        .icon(iconSize)
                    // Finamp: `lib/l10n/app_en.arb`, `resetFiltersButton`
                    Text("Reset filters")
                }
            }
            .tint(.finampBlue)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, LibraryFilterRowLayout.emptySpacing)
    }
}
