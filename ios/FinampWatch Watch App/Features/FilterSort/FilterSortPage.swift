import SwiftUI

// Filter and Sort: a library tab's top-left button opens one page with the tab's search (top
// right), Finamp's filter row (without its letter button) and the letter arc. The tab itself shows only the undo
// chips of what is on. Everything the page changes is the tab's own state, handed over as bindings.

// What the page changes: the tab's letter, search and session-only Unplayed filter, and Finamp's sort and filters
// (kept by `LibraryFilterStore`).
struct FilterSortState {
    let kind: LibraryKind
    let letter: Binding<String?>
    let search: Binding<String?>
    let unplayed: Binding<Bool>
}

// The tab's top-left button: Finamp's filter icon, blue while any filter is on.
struct FilterSortButton: View {
    let activeCount: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image("tabler-filter")
                .icon(IconButtons.upperIconSize)
                .foregroundStyle(activeCount > 0 ? Color.finampBlue : .white)
        }
        .upperButtonStyle()
        .accessibilityLabel("Filter and Sort")
        .accessibilityValue(activeCount > 0 ? "\(activeCount) on" : "")
    }
}

// The undo chips over a tab's list: each filter that is on, from the left; a tap takes it off.
struct FilterUndoChips: View {
    let state: FilterSortState
    private var store: LibraryFilterStore { .shared }

    var body: some View {
        HStack(spacing: FilterSortLayout.chipGap) {
            // Downloads has none of the phone's filters (`count`).
            if store.favorites, state.kind != .downloads {
                LibraryFilterChip(label: String(localized: "Favorites"), icon: "tabler-heart") {
                    Task { await store.updateOptions(for: state.kind, favorites: false) }
                }
            }
            if store.downloaded, state.kind != .downloads {
                LibraryFilterChip(label: String(localized: "Fully downloaded"), icon: "tabler-download") {
                    Task { await store.updateOptions(for: state.kind, downloaded: false) }
                }
            }
            if state.unplayed.wrappedValue {
                LibraryFilterChip(label: String(localized: "Unplayed"), icon: "tabler-headphones-off") {
                    state.unplayed.wrappedValue = false
                }
            }
            if let letter = state.letter.wrappedValue {
                LibraryFilterChip(label: LetterFilter.spoken(letter)) { state.letter.wrappedValue = nil }
            }
            if let search = state.search.wrappedValue, !search.isEmpty {
                LibraryFilterChip(label: search) { state.search.wrappedValue = nil }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .touchOwner()
    }

    static func count(_ state: FilterSortState, kind: LibraryKind) -> Int {
        let store = LibraryFilterStore.shared
        let phone = kind == .downloads ? 0 : (store.favorites ? 1 : 0) + (store.downloaded ? 1 : 0)
        return phone + (state.unplayed.wrappedValue ? 1 : 0) + (state.letter.wrappedValue != nil ? 1 : 0)
            + (state.search.wrappedValue?.isEmpty == false ? 1 : 0)
    }
}

struct FilterSortPage: View {
    let state: FilterSortState
    // A search sends you back to the tab, narrowed to it.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FilterSortContent(state: state)
                .activityTitle("Filter & Sort")
                // A top-right button: the status sign finds the clock centred (`TopBarKey`).
                .topBarTrailingButton()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        TextFieldLink(prompt: Text("Search")) {
                            UpperIcon(systemName: "magnifyingglass")
                        } onSubmit: { text in
                            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            state.search.wrappedValue = trimmed.isEmpty ? nil : trimmed
                            if !trimmed.isEmpty { dismiss() }
                        }
                        .upperButtonStyle()
                        .accessibilityLabel("Search")
                    }
                }
        }
        // The filters and sort pickers open over this page. Its content reads them from here (`FilterSortContent`).
        .librarySheetHost()
    }
}

// The page's content: Finamp's filter row and the letter wheel as an arc under it. Not scrolling, so the crown turns
// the arc.
private struct FilterSortContent: View {
    let state: FilterSortState
    @Environment(\.openLibrarySheet) private var openSheet
    // A letter applied sends you back to the tab, once its press has played (`FilterSortLayout.backAfterLetter`).
    @Environment(\.dismiss) private var dismiss
    private var store: LibraryFilterStore { .shared }
    // The page's own copies of the tab's letter and Unplayed filter: the tab's state changes behind the sheet, which
    // doesn't redraw with it. Each change goes to the tab too.
    @State private var letter: String?
    @State private var unplayed = false

    init(state: FilterSortState) {
        self.state = state
        _letter = State(initialValue: state.letter.wrappedValue)
        _unplayed = State(initialValue: state.unplayed.wrappedValue)
    }

    private var unplayedBinding: Binding<Bool> {
        Binding(get: { unplayed }, set: { unplayed = $0; state.unplayed.wrappedValue = $0 })
    }

    private func setLetter(_ value: String?) {
        withAnimation(.snappy(duration: LetterWheelLayout.moveTime)) { letter = value }
        state.letter.wrappedValue = value
        guard value != nil else { return }
        Task {
            try? await Task.sleep(for: FilterSortLayout.backAfterLetter)
            // Still the letter just applied: a quick second tap took it off, and the page stays.
            if letter == value { dismiss() }
        }
    }

    var body: some View {
        VStack(spacing: FilterSortLayout.rowToArc) {
            // Downloads has no sort and none of the filters (Finamp's Downloads screen lists in its own order): the
            // letters only.
            if state.kind != .downloads {
                LibraryFilterRow(
                    kind: state.kind,
                    sortBy: store.currentSortBy(for: state.kind),
                    sortOrder: store.currentSortOrder(for: state.kind),
                    favorites: store.favorites,
                    downloaded: store.downloaded,
                    unplayed: unplayed,
                    search: state.search.wrappedValue,
                    onOpenFilters: { openSheet(.filters(state.kind, unplayedBinding)) },
                    onOpenSort: { openSheet(.sort(state.kind)) },
                    onFlipSortOrder: {
                        Task {
                            await store.updateOptions(for: state.kind, sortOrder: store.currentSortOrder(for: state.kind).toggled)
                        }
                    }
                )
                .scenePadding(.horizontal)
            }
            LetterWheel(current: letter, applied: letter, onClear: { setLetter(nil) }) { setLetter($0) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

enum FilterSortLayout {
    static let chipGap: CGFloat = 6
    // The page: the gap between the filter row and the arc.
    static let rowToArc: CGFloat = 10
    // When the page goes back to the tab after a letter is applied: as the press ends, so the press and the move read
    // as one motion. The press goes in, then springs
    // back; a spring looks settled at about ⅔ of its time, so the move starts there, over its last wobble (0.2 s).
    static let settledShare = 2.0 / 3
    static var backAfterLetter: Duration {
        .seconds(LetterWheelLayout.pressIn + LetterWheelLayout.pressOut * settledShare)
    }
}
