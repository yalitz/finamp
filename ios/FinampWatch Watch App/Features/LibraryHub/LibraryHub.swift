import SwiftUI

// One page for the library's tabs, right of Playback, in place of a page per tab: two columns of
// the tabs, plain, as Finamp's own tab bar, each with Finamp's icon for its kind. The tab you pick
// gets a tile in Finamp's button colour that slides from the last one to it; when it arrives the tab is pushed on the
// hub's own navigation stack, as any watchOS page, with watchOS's back button. Only the page on screen is alive; a
// tab's rows and search live in its `LibraryTab`, so it comes back as it was (keeping hidden tabs alive behind the hub
// shifted watchOS's clock, intercepted taps meant for the visible page and slowed the watch).
// Finamp: `lib/components/MusicScreen/music_screen_tab_view.dart` (its tab bar's indicator)
struct LibraryHub: View {
    let onPlay: () -> Void
    // A tab to open from elsewhere (Playback's queue source); taken and cleared.
    @Binding var request: LibraryKind?
    // The tab opened last, where the tile starts.
    @AppStorage("libraryHubTab") private var chosen = LibraryKind.albums.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.fontResolutionContext) private var fontContext
    @State private var path: [LibraryDestination] = []
    // What the hub opens once the pages have started over for another source: the page a tap on This Watch's
    // download asked for when it switched to Watch Mode (`ThisWatchTap`); empty, the hub itself.
    static var openAfterSourceChange: [LibraryDestination] = []

    // Each tab with Finamp's Tabler icon for its kind: the album, artist, playlist and track icons of Finamp's own
    // screens, its genre chip's swatch, and its download icon.
    // Finamp: `lib/screens/layout_settings_screen.dart`, `_LayoutSettingsScreenState.build` (disc, user, color_swatch),
    // `lib/components/MusicScreen/view_list_tile.dart`, `getViewIcon` (playlist)
    private static let tabs: [(kind: LibraryKind, title: LocalizedStringKey, icon: String)] =
        (LibraryKind.order + [.downloads]).map { kind in
            switch kind {
            case .albums: (kind, "Albums", "tabler-disc")
            case .artists: (kind, "Artists", "tabler-user")
            case .playlists: (kind, "Playlists", "tabler-playlist")
            case .tracks: (kind, "Tracks", "tabler-music")
            case .genres: (kind, "Genres", "tabler-color-swatch")
            case .downloads: (kind, "Downloads", "tabler-download")
            }
        }

    // Smaller than the body text, and growing with Text Size up to the body's size at Large, which it reaches at the
    // largest Text Size.
    private var labelSize: CGFloat {
        TextSize.atLarge(.body) * TextSize.current(.body, in: fontContext) / TextSize.atLargest(.body)
    }

    var body: some View {
        LibraryNavigationStack(path: $path) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: LibraryHubLayout.gap),
                                    GridItem(.flexible(), spacing: LibraryHubLayout.gap)],
                          spacing: LibraryHubLayout.gap) {
                    ForEach(Self.tabs, id: \.kind) { tab in label(tab.kind, tab.title, icon: tab.icon) }
                }
                // One tile behind the labels, moved to the chosen one: it slides from label to label, as Finamp's tab
                // bar's indicator, not one fading out and another in.
                .backgroundPreferenceValue(HubLabelFrames.self) { frames in
                    GeometryReader { proxy in
                        if let anchor = frames[chosen] {
                            let rect = proxy[anchor]
                            RoundedRectangle(cornerRadius: LibraryHubLayout.cornerRadius, style: .continuous)
                                .fill(Color.finampButton)
                                .frame(width: rect.width, height: rect.height)
                                .offset(x: rect.minX, y: rect.minY)
                        }
                    }
                }
                .scenePadding(.horizontal)
            }
            // watchOS's own title, centred under the clock, staying there as the page scrolls.
            .activityTitle("Library")
            .toolbarTitleDisplayMode(.inline)
            .libraryDestinations(onPlay: onPlay)
            .themedBackground()
            // Finamp's logo (Settings) and the search, as on Home.
            .libraryTopBar(path: $path)
        }
        // Opened from elsewhere: the tile goes there too, and the tab opens at once.
        .onChange(of: request, initial: true) { _, kind in
            guard let kind else { return }
            request = nil
            chosen = kind.rawValue
            path = [.tab(kind)]
        }
        // Pages opened from the list belong to the account before.
        .onChange(of: AccountStore.shared.source) {
            path = Self.openAfterSourceChange
            Self.openAfterSourceChange = []
        }
    }

    private func label(_ kind: LibraryKind, _ title: LocalizedStringKey, icon: String) -> some View {
        let isChosen = chosen == kind.rawValue
        return Button {
            // The tile arrives, then the tab opens. The tab replaces whatever the stack held, so quick taps can't
            // queue pages.
            if reduceMotion {
                chosen = kind.rawValue
                path = [.tab(kind)]
            } else {
                withAnimation(.snappy(duration: LibraryHubLayout.slide)) {
                    chosen = kind.rawValue
                } completion: {
                    path = [.tab(kind)]
                }
            }
        } label: {
            // The icon above the name, so a name keeps the column's whole width. One size for every name
            // (`labelSize`), following Text Size; a name with no room ends in "…" rather than shrinking on its own
            //.
            VStack(spacing: LibraryHubLayout.iconGap) {
                Image(icon)
                    .icon(labelSize * LibraryHubLayout.iconShare)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: labelSize, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            // On the tile, Finamp's colour on its buttons; elsewhere the text colour.
            .foregroundStyle(isChosen ? Color.onFinampButton : Color.fgPrimary)
            .padding(.vertical, LibraryHubLayout.labelPadding)
            .padding(.horizontal, LibraryHubLayout.labelSidePadding)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .anchorPreference(key: HubLabelFrames.self, value: .bounds) { [kind.rawValue: $0] }
        }
        .buttonStyle(.plain)
    }
}

// Each label's frame, by its tab, for the tile behind them.
private struct HubLabelFrames: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

private enum LibraryHubLayout {
    static let gap: CGFloat = 8
    // Above and below a tab's icon and name: 5 with the icons, so all six fit.
    static let labelPadding: CGFloat = 5
    // Inside a tab's sides, so a long name stays clear of the tile's edge.
    static let labelSidePadding: CGFloat = 6
    // The tab's icon, as a share of the name's size, and its gap to the name.
    static let iconShare: CGFloat = 1.25
    static let iconGap: CGFloat = 2
    // Finamp's tab indicator: a rounded rectangle.
    static let cornerRadius: CGFloat = 10
    // The tile's slide; the tab opens when it ends.
    static let slide: Double = 0.3
}
