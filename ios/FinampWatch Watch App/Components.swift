import SwiftUI

extension EnvironmentValues {
    // The colour of page buttons' icons and labels: the text colour, or white where a page sets it (the track menu).
    @Entry var pageButtonColor: Color = .fgPrimary
}

// A page button in a `ButtonStrip`: an icon over its label, centred in its part of the strip. The icon and label take
// the touches, plus the touch margin (half the strip's gap sideways); the strip's touch owner takes the rest of the
// part. The label is `PageButtons.labelSize` on every page and wraps between its words (`WordRows`).
struct LabeledIconButton: View {
    // A resource, not a key: its words are laid out one by one (`WordRows`).
    let title: LocalizedStringResource
    // An SF Symbol's name (`FinampIcon` draws Finamp's icon for it) or an app image's (`tabler-…`, `material-…`).
    var systemImage = ""
    // Genre tiles put a count where the other page buttons have their icon.
    var count: String? = nil
    // Finamp draws these actions in the text colour (`pageButtonColor`); the queue and Download colour their icon by
    // state.
    // Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `PlayPlaybackAction.build`
    var tint: Color? = nil
    var titleLines = 1
    let action: () async -> Void

    // The small text on Apple's curve at the current Text Size; the label size follows it (`PageButtons.labelSize`).
    @ScaledMetric(relativeTo: .caption2) private var appleScaled = SmallText.atLarge
    private var labelSize: CGFloat { PageButtons.labelSize(appleScaled: appleScaled) }
    // The button waits for the phone's answer before accepting another press so one intent never runs twice.
    @State private var running = false
    // Material's halo round the icon where Finamp has an IconButton (`iconButtonsHalo`, InkPress.swift); watchOS's
    // plain press elsewhere.
    @Environment(\.iconButtonHalo) private var halo
    @Environment(\.pageButtonColor) private var baseColor

    var body: some View {
        Button {
            guard !running else { return }
            running = true
            Task {
                await action()
                running = false
            }
        } label: {
            VStack(spacing: PageButtons.iconToLabel) {
                if let count {
                    Text(verbatim: count)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Color.fgPrimary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(PageHeader.countTileLabelScale)
                } else {
                    icon
                }
                WordRows(text: String(localized: title), lines: titleLines, reservesSpace: count != nil,
                         minimumScale: count == nil ? 1 : PageHeader.countTileLabelScale)
                    // One size on every page: a label that doesn't fit wraps between its words, then cuts (`WordRows`).
                    .font(.system(size: labelSize))
                    .foregroundStyle(count == nil ? baseColor : Color.fgSecondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(title))
            }
            // Half the strip's gap towards the neighbours: with the widest labels the full margin would reach into
            // the next button's.
            .touchMargin(horizontal: PageButtons.labelGap / 2, vertical: TouchMargin.controls)
            .frame(maxWidth: .infinity)
            .padding(.vertical, PageButtons.verticalPadding)
        }
        .iconPress(halo: halo)
    }

    // Finamp: `lib/menus/components/playbackActions/playback_action.dart`, `PlaybackAction.build`
    private var icon: some View {
        FinampIcon(systemName: systemImage, size: PageButtons.iconSize)
            .font(.title3)
            .fixedIconSize()
            .foregroundStyle(tint ?? baseColor)
            .inkHaloCentre()
            // The label says it; the icon's asset name would be read too.
            .accessibilityHidden(true)
    }
}

// A button label's words in up to `lines` centred rows. A word never splits across rows: one too wide for its row is
// cut short with "…" there, and the next word starts the next row. Words left over after the last row go on it, cut
// with "…", so a label never silently loses a word.
private struct WordRows: View {
    let text: String
    let lines: Int
    var reservesSpace = false
    var minimumScale: CGFloat = 1

    var body: some View {
        WordRowsLayout(lines: lines, reservesSpace: reservesSpace) {
            // Measure a space between words and the "…" a cut word ends with; never drawn.
            Text(verbatim: " ").hidden()
            Text(verbatim: "…").hidden()
            ForEach(Array(text.split(whereSeparator: \.isWhitespace).enumerated()), id: \.offset) { word in
                Text(verbatim: String(word.element))
                    .lineLimit(1)
                    .minimumScaleFactor(minimumScale)
            }
        }
    }
}

private struct WordRowsLayout: Layout {
    let lines: Int
    let reservesSpace: Bool

    private struct Row {
        var words: [(index: Int, width: CGFloat)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    // Greedy: each word on the current row if it fits after a space, else on the next; a word wider than the row gets
    // the row to itself, at the row's width.
    private func rows(width: CGFloat, subviews: Subviews) -> (rows: [Row], rowHeight: CGFloat) {
        guard subviews.count > 2 else { return ([], 0) }
        let space = subviews[0].sizeThatFits(.unspecified)
        let ellipsis = subviews[1].sizeThatFits(.unspecified).width
        var rows: [Row] = []
        for index in subviews.indices.dropFirst(2) {
            let ideal = subviews[index].sizeThatFits(.unspecified)
            let wordWidth = min(ideal.width, width)
            if var row = rows.last, row.width + space.width + wordWidth <= width {
                row.words.append((index, wordWidth))
                row.width += space.width + wordWidth
                row.height = max(row.height, ideal.height)
                rows[rows.count - 1] = row
            } else if rows.count < lines {
                rows.append(Row(words: [(index, wordWidth)], width: wordWidth, height: ideal.height))
            } else {
                // No row left: the rest of the label goes on the last row, cut with "…" (this word cut short where it
                // has room for it, else the row's last word).
                var row = rows[rows.count - 1]
                let room = width - row.width - space.width
                if room >= ellipsis {
                    row.words.append((index, room))
                    row.width = width
                } else if let last = row.words.last {
                    row.words[row.words.count - 1].width = max(0, last.width - (ellipsis - max(room, 0)))
                }
                rows[rows.count - 1] = row
                break
            }
        }
        return (rows, space.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let (rows, rowHeight) = rows(width: width, subviews: subviews)
        let height = reservesSpace ? CGFloat(lines) * rowHeight : rows.reduce(0) { $0 + $1.height }
        let widest = rows.map(\.width).max() ?? 0
        return CGSize(width: width.isFinite ? width : widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (rows, _) = rows(width: bounds.width, subviews: subviews)
        let space = subviews.first?.sizeThatFits(.unspecified).width ?? 0
        var placed = Set<Int>()
        var y = bounds.minY
        for row in rows {
            var x = bounds.midX - row.width / 2
            for word in row.words {
                subviews[word.index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                           proposal: ProposedViewSize(width: word.width, height: row.height))
                placed.insert(word.index)
                x += word.width + space
            }
            y += row.height
        }
        // The space measure and any word past the last row: nowhere to be seen.
        for index in subviews.indices where !placed.contains(index) {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: bounds.minY), proposal: .zero)
        }
    }
}

// watchOS draws the top buttons; only the icon is Finamp's.
struct UpperIcon: View {
    let systemName: String
    // White, as watchOS's own top buttons, whatever the page's text colour (even when Accent Colors tints text);
    // Playback's take its cover's colour.
    var color: Color = .white

    var body: some View {
        FinampIcon(systemName: systemName, size: IconButtons.upperIconSize)
            .foregroundStyle(color)
    }
}

extension View {
    // The top buttons keep watchOS's clear glass even when a control below uses Finamp's accent.
    func upperButtonStyle() -> some View {
        tint(nil as Color?)
            // Where watchOS puts its top buttons (`WatchMetrics.reportTopButton`): the clock's row, which places the
            // status sign. Any top button on any page reports it; they all sit on the same row.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { WatchMetrics.reportTopButton($0) }
    }
}

// A page's or section's "nothing here" note. In a List the row gives the margins; elsewhere watchOS's margin, in line
// with the top buttons.
struct EmptyNote: View {
    let text: String
    var inList = false

    var body: some View {
        if inList {
            note
        } else {
            note.scenePadding(.horizontal)
        }
    }

    private var note: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Color.fgSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

// A page of text with one action button (the mode page, an error with its action): the button keeps its own shape
// and sits at the bottom of the screen while the text fits; when the text is longer (a small watch, a large Text
// Size) the button follows the text and both scroll, so the button never covers it. This keeps a button from being
// pinned over long text on every page of this kind.
struct ScrollingActionPage<Content: View, Action: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let action: Action
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(spacing: StatusPages.spacing) {
                content
                Spacer(minLength: 0)
                action
            }
            .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
}

struct RetryView: View {
    let message: String
    // In a List: the list scrolls and gives the margins.
    var inList = false
    let retry: () -> Void

    var body: some View {
        if inList {
            // A list row aligns its content to the leading edge; the full width centres it as on every other page.
            content
                .frame(maxWidth: .infinity)
        } else {
            // On a short screen the page doesn't fit under the title: it scrolls rather than cutting its text, and is
            // centred when it fits. The text sits on watchOS's margin, in line with the top buttons.
            GeometryReader { proxy in
                ScrollView {
                    content
                        .scenePadding(.horizontal)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
        }
    }

    private var content: some View {
        VStack(spacing: StatusPages.spacing) {
            StatusIcon(asset: isServer ? "tabler-cloud-off" : "tabler-device-mobile-off", style: .title2)
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
            if let hint {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(Color.fgSecondary)
                    .multilineTextAlignment(.center)
            }
            // Finamp: `lib/l10n/app_en.arb`, `retry`
            Button("Retry", action: retry)
                .tint(.finampBlue)
            // The iPhone out of reach while this watch holds downloads: the watch can play them by itself. The mode
            // page's switch (`ModeSheet`), with its words. Its own style, so a tap in a list row never also retries.
            if offersWatchMode {
                Button("Switch to Watch Mode") { WatchMode.shared.turnOn() }
                    .buttonStyle(.bordered)
                    .tint(.finampBlue)
            }
        }
    }

    private var offersWatchMode: Bool {
        message == PhoneError.notReachable.localizedDescription && !WatchMode.shared.isOn
            && DownloadStore.shared.hasDownloads
    }

    private var isServer: Bool { message == PhoneError.serverUnreachable.localizedDescription }

    private var hint: LocalizedStringKey? {
        if isServer { return "Turn on Offline Mode in Finamp on your iPhone to play your downloads" }
        let phoneUnavailable = [PhoneError.notReachable.localizedDescription, PhoneError.noAnswer.localizedDescription,
                                PhoneError.starting.localizedDescription]
        return phoneUnavailable.contains(message) ? "Open Finamp on your iPhone" : nil
    }
}

// One line of a page's stats, as Finamp's IconAndText: the icon at half opacity stays put, and only the text, on one
// line, scrolls when it doesn't fit.
// Finamp: `lib/components/icon_and_text.dart`, `IconAndText.build`
struct StatLine: View {
    let symbol: String
    let text: String
    var genres: [LibraryItem] = []
    var openGenre: ((LibraryItem) -> Void)? = nil
    // Follows the stat's text.
    @ScaledMetric(relativeTo: .caption2) private var iconSize = PageHeader.statIconSize

    var body: some View {
        // When the line is a button (`statTap`), its icon and text take the touches, not the blank rest of the line,
        // plus `TouchMargin.controls` below and after the text (`TouchMarginShape`; not above, where the artist chips
        // are, nor left, where the cover is). No `touchMargin()`: its padding moves the `Marquee` (it shifted the
        // favourites page by 8 pt).
        HStack(spacing: PageHeader.statIconToText) {
            // White, as the chips beside it, whatever Accent Colors does to text (otherwise the icons and "Genres"
            // looked tinted).
            let icon = FinampIcon(systemName: symbol, size: iconSize)
                .foregroundStyle(Color.white.opacity(PageHeader.statIconOpacity))
                .contentShape(TouchMarginShape(edges: .bottom))
            if let openGenre {
                icon.accessibilityLabel(text)
                ArtistChipsLine(artists: genres, genres: true,
                                touchEdges: [.bottom, .horizontal], open: openGenre)
            } else {
                icon
                Marquee {
                    Text(text)
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .contentShape(TouchMarginShape(edges: [.bottom, .trailing]))
                }
            }
        }
    }
}

// Finamp's wording and number formats for the stats (trackCount, albumCount, printDuration). The counts' singular
// forms are plural variations in Localizable.xcstrings.
enum FinampFormat {
    // Finamp: `lib/l10n/app_en.arb`, `trackCount`
    static func tracks(_ n: Int) -> String { String(localized: "\(n) Tracks") }
    // Offline: a collection's count and how many of its tracks are downloaded; an artist's downloaded tracks.
    // Finamp: `lib/l10n/app_en.arb`, `offlineTrackCount`
    static func offlineTracks(_ n: Int, downloaded: Int) -> String { String(localized: "\(n) Tracks, \(downloaded) Downloaded") }
    // Finamp: `lib/l10n/app_en.arb`, `offlineTrackCountArtist`
    static func offlineArtistTracks(_ n: Int) -> String { String(localized: "\(n) Tracks Downloaded") }
    // Finamp: `lib/l10n/app_en.arb`, `albumCount`
    static func albums(_ n: Int) -> String { String(localized: "\(n) Albums") }
    static func artists(_ n: Int) -> String { String(localized: "\(n) Artists") }

    // A 0-1 fraction as a whole percentage. Outside 0-1 it shows the nearest end, and a value that isn't a number shows
    // 0, where converting it would trap.
    static func percent(_ fraction: Double) -> Int {
        fraction.isFinite ? Int((min(max(fraction, 0), 1) * 100).rounded()) : 0
    }

    // Fields of two digits with leading zeros (05:20, 01:02:03); unpadded, the first field has no leading zero (5:20).
    // A length no Int can hold (a server's impossible value, or NaN) would trap converting; it shows as the largest one
    // instead (`Int` is 32 bits on older watches).
    // Part seconds are cut off, not rounded, as Finamp's `printDuration` does: a playlist of 3:33:59.6 reads 03:33:59
    // on both. Finamp's player rounds its times before printing them; Playback does the same before calling this.
    // Finamp: `lib/components/print_duration.dart`, `printDuration`
    static func duration(_ seconds: Double, padded: Bool = true) -> String {
        let whole = seconds.isFinite ? max(seconds.rounded(.down), 0) : 0
        let total = whole < Double(Int.max) ? Int(whole) : Int.max
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        let first = padded ? "%02d" : "%d"
        return h > 0 ? String(format: first + ":%02d:%02d", h, m, s) : String(format: first + ":%02d", m, s)
    }
}

// Finamp's favourite heart (Material's favorite / favorite_border), not the SF Symbol.
// Finamp: `lib/components/favorite_button.dart`, `_FavoriteButtonState.build`
struct FavoriteHeart: View {
    let filled: Bool
    let size: CGFloat

    // VoiceOver's name for a heart button.
    // Finamp: `lib/menus/components/menuEntries/toggle_favorite_menu_entry.dart`, `ToggleFavoriteMenuEntry.build`
    static func label(_ favorite: Bool) -> String {
        favorite ? String(localized: "Remove Favorite") : String(localized: "Add Favorite")
    }

    var body: some View {
        Image(filled ? "material-favorite" : "material-favorite-border")
            .icon(size)
            // Its button's label says it (`label`); the asset's name would be read too.
            .accessibilityHidden(true)
    }
}

// Playback's heart: a tap and a long press both like or unlike the playing track (a native button runs on release, after
// a hold too). Finamp's heart there is an IconButton, so it presses with Material's halo round the heart
// (`inkHaloCentre`, InkPress.swift).
// Finamp: `lib/components/PlayerScreen/track_name_content.dart`, `TrackNameContent.getContent`
extension View {
    func trackHeart(like: @escaping () -> Void) -> some View {
        Button(action: like) { self }
            .iconPress(halo: true)
    }
}

// A page's status icon (the output, a page that couldn't load, nothing playing): a Tabler icon as large as the text style
// it stands beside, at Large, in the text colour.
struct StatusIcon: View {
    let asset: String
    let style: Font.TextStyle

    var body: some View {
        Image(asset)
            .icon(TextSize.atLarge(style))
            .foregroundStyle(Color.fgPrimary)
    }
}

// Tabler icons used where they differ from SF Symbols.
struct FinampIcon: View {
    let systemName: String
    let size: CGFloat

    // Finamp: `lib/models/finamp_models.dart`, `FinampQuickActions.getIcon`
    private static let tabler = [
        "shuffle": "tabler-arrows-shuffle",
        // Finamp: `lib/models/finamp_models.dart`, `FinampQuickActions.getIcon`
        "dice": "tabler-help-hexagon",
        "heart.circle": "tabler-heart-question",
        "clock.arrow.circlepath": "tabler-restore",
        "sparkles": "tabler-radio",
        // Finamp: `lib/components/PlayerScreen/player_buttons_loop_mode.dart`, `PlayerButtonsLoopMode.getRepeatingIcon`
        "repeat": "tabler-repeat",
        "repeat.1": "tabler-repeat-once",
        "repeat.off": "tabler-repeat-off",
        "arrow.right": "tabler-arrows-right",
        "radio": "tabler-radio",
        "radio.off": "tabler-radio-off",
        "list.bullet": "tabler-playlist",
        // Finamp: `lib/menus/output_menu.dart`, `OutputSelectorTile.build`
        "hifispeaker": "tabler-device-speaker",
        // Choose Output: cast, as the AirPlay route's icon
        "airplayaudio": "tabler-cast",
        // Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
        "magnifyingglass": "tabler-search",
        // The artist page's counts, as on Finamp's artist screen
        // Finamp: `lib/components/ArtistScreen/artist_item_info.dart`, `ArtistItemInfo.build`
        "music.note": "material-music-note",
        "opticaldisc": "tabler-disc",
        "person": "tabler-user",
        "calendar": "material-event",
        // The status sign's iPhone (reconnecting): Finamp's own device icon, not Apple's
        "iphone": "tabler-device-mobile",
        "applewatch": "tabler-device-watch",
    ]

    var body: some View {
        // An app image by its own name (`tabler-…`, `material-…`), or the one standing for an SF Symbol's name.
        if let asset = Self.isAsset(systemName) ? systemName : Self.tabler[systemName] {
            Image(asset)
                .icon(size)
        } else {
            Image(systemName: systemName)
        }
    }

    static func isAsset(_ name: String) -> Bool { name.hasPrefix("tabler-") || name.hasPrefix("material-") }
}

// MARK: - A choice

// A choice in a list: an icon and its name, a line under it saying what it does where the name isn't enough, and
// watchOS's check on the chosen one.
struct ChoiceRow: View {
    let icon: String
    let label: Text
    var detail: Text?
    var lines = 1
    let chosen: Bool
    var dimmed = false
    let choose: () -> Void
    @ScaledMetric(relativeTo: .body) private var iconSize = ChoiceRows.iconSize

    var body: some View {
        Button(action: choose) {
            HStack(spacing: ChoiceRows.iconToText) {
                Image(icon)
                    .icon(iconSize)
                VStack(alignment: .leading, spacing: TrackRows.titleToSubtitle) {
                    // The check on the name's line: the line under it keeps its width, so choosing never changes a
                    // row's height.
                    HStack(spacing: 0) {
                        label
                            .lineLimit(lines)
                        Spacer(minLength: ChoiceRows.textToCheck)
                        if chosen {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.finampBlue)
                        }
                    }
                    detail?
                        .font(.footnote)
                        .foregroundStyle(Color.fgSecondary)
                }
                .padding(.vertical, detail == nil ? 0 : ChoiceRows.detailPadding)
            }
            .foregroundStyle(dimmed ? Color.fgSecondary : Color.fgPrimary)
        }
        .card(.listRow(), keepsTouches: true)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// The rows of the watch's sheets of choices and switches.
enum ChoiceRows {
    static let iconSize: CGFloat = 18
    // A row: its icon, its text, then the check of the chosen one.
    static let iconToText: CGFloat = 8
    static let textToCheck: CGFloat = 4
    // Above and below a name with its line, which are taller than watchOS's row.
    static let detailPadding: CGFloat = 6
    // Under the rows: a heading that opens, and between its paragraphs.
    static let detailsSpacing: CGFloat = 6
}

// The chevron beside a heading that opens and closes, pointing up while it's open.
struct ExpandChevron: View {
    let open: Bool
    @Environment(\.fontResolutionContext) private var fontContext
    // Against the heading's text, a footnote.
    private static let textScale: CGFloat = 1.3
    private var size: CGFloat { TextSize.current(.footnote, in: fontContext) * Self.textScale }

    var body: some View {
        TablerChevronDown()
            .stroke(style: StrokeStyle(lineWidth: size / 12, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(open ? 180 : 0))
    }
}

// Tabler's chevron-down, the one Finamp's "Previous Tracks" has: 6,9 to 12,15 to 18,9 on its 24-point grid, drawn
// with a round line a twelfth of its size.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `PreviousTracksSectionHeader.build`
private struct TablerChevronDown: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        path.move(to: point(6, 9))
        path.addLine(to: point(12, 15))
        path.addLine(to: point(18, 9))
        return path
    }
}
