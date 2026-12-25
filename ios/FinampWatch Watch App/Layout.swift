import SwiftUI
import WatchKit

// The watch app's layout hub holds the design rules, shared settings, components, modifiers and custom layouts.
// The CustomDesign folder holds the custom watchOS components and explains the reason for each one.
// Read the rules before changing how anything looks.
//
// Design rules
// 1. One place per setting. Shared settings live here. Settings used by one feature can live in its file.
//    Make design changes at the setting. Update a rule here with its reason when the design changes it.
// 2. watchOS first. Use native placement for top buttons, titles, the clock, page dots, List rows and sheets.
//    WatchMetrics reads the system's sizes while the app runs (the top buttons' frame among them). PlaybackLayout.bottomGap
//    in PlaybackPage.swift and OutputLayout.compact in OutputSheet.swift account for measured differences between watch
//    sizes. WatchClock works out watchOS's clock from these values (one measured gap, checked on seven watch sizes).
// 3. Margins. m1 is watchOS's side margin, the line of its top buttons, titles and clock. It also matches scenePadding
//    and the List content inset. Text, icons, covers and controls sit on m1. Card, Home tile and page button strip
//    backgrounds reach the card edge. Margins.cardEdge gets that edge from the native List row width.
// 4. Text. Apple's text styles, following Text Size on Apple's own curve; every card's text is two of them (`RowText`).
//    The app's one size of its own, scaled on Apple's curve: `SmallText`, the smallest text. Icons inside a line follow
//    that line's text. Icons alone stay at their size at Large with fixedIconSize(). TouchTargets.swift gives each control one shared margin with touchMargin()
//    and claims the surrounding space for the row or page with touchOwner(). Two controls closer together than two
//    margins take the margin only on their free sides (`inLine`) or half the gap between them, so two touch shapes
//    never overlap.
// 5. Cards. Card.swift draws the card surfaces. In lists, cards use native row placement and insets, with content on
//    m1. Cards restore the standard row height in lists that allow shorter cover rows.
// 6. Button strips. One component, `ButtonStrip`: equal parts out to the card edge with gaps between, each button
//    centred in its part, one label size on every page. A strip stays one row at every watch size and Text Size. Its
//    icons never shrink or drop. A label that doesn't fit its part wraps between its words onto its lines, and a word
//    too wide for its line is cut (`WordRows`).
// 7. Lists. Cards and cover rows are watchOS List rows, so they keep watchOS's scrolling and the shrinking at the top
//    and bottom of the screen: `cardList()` for cards, `coverList()` and `coverListRow()` for covers. A heading over
//    part of a list is watchOS's List section header (`HeadedSection`), the same distance from its first row on every
//    page (`SectionHeadings`). Placeholders (Skeleton.swift) are the real rows with their text redacted, so they follow
//    the same settings.
// 8. Measuring. Sizes are read as layout sizes, and nothing measured is fed back into the size it was measured from
//    (that loops and pins the CPU). Where a size depends on a measurement, the comment says why it can't loop. A screen
//    position places drawings that cover the screen and take no part in layout. PlaybackPage.swift uses the title's
//    bottom edge for the cover shade and the chip's position to align and clip the blurred cover behind it.
// 9. Presses. InkPress.swift draws every press of Finamp's own: the ripple on every card (Card.swift asks for it, so a
//    card needs nothing of its own) and Material's halo where Finamp has an IconButton (`iconPress(halo:)`,
//    `iconButtonsHalo()`, centred on `inkHaloCentre()`). Everything else keeps watchOS's own press.

// MARK: - Margins

enum Margins {
    static let screenSize = WKInterfaceDevice.current().screenBounds.size

    // The card edge's distance from the screen: where watchOS draws its own List rows (`WatchMetrics.listRowEdge`).
    static var cardEdge: CGFloat { WatchMetrics.shared.listRowEdge }

    // How far a card, tile grid or button strip reaches past content on m1: from m1 out to the card edge. m1 is read
    // from the width the content gets, (screen − width) / 2, since pages are centred.
    static func cardBleed(contentWidth width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let m1 = max(0, (screenSize.width - width) / 2)
        return max(0, m1 - cardEdge)
    }
}

// watchOS's minimum List row height, from the environment at the app's root.
private struct MinRowHeightReader: ViewModifier {
    @Environment(\.defaultMinListRowHeight) private var minimum

    func body(content: Content) -> some View {
        content.onChange(of: minimum, initial: true) { _, new in WatchMetrics.shared.minRowHeight = new }
    }
}

// watchOS's values the layout builds on, read once at the app's root (`measuresWatchMetrics()` on the TabView) from
// probes nothing else depends on. 0 until read.
@Observable
final class WatchMetrics {
    static let shared = WatchMetrics()
    // m1, watchOS's side margin.
    var margin: CGFloat = 0
    // SwiftUI's `padding()` with no length.
    var standardPadding: CGFloat = 0
    // How far from the screen's edge watchOS draws its List rows, (screen − row width) / 2, reported by rows whose width
    // nothing in the app changes (`clearListRowReportingEdge()`, track cards).
    var listRowEdge: CGFloat = 0
    // The top inset watchOS gives the app's root (the line of the pages' top buttons' bottom), read at the root
    // (`measuresTopInset()`).
    var topInset: CGFloat = 0
    // The pages' top buttons, from the screen's top, read from a top button itself (`upperButtonStyle`): watchOS puts
    // them on the clock's row, the same on every page of a watch. Zero until a top button has been on screen.
    var topButtonTop: CGFloat = 0
    var topButtonBottom: CGFloat = 0

    // Only a button standing in its place counts: watchOS ends the top buttons exactly on the safe area's top
    // (`topInset`; 40 on the 40 mm, 51 on the 45 mm, 56.5 on the 49 mm), on the screen's pixel grid. watchOS's glass
    // animates its buttons (pressed, appearing: 19.21–56.79, 20.35–55.65 on the 49 mm), a button can slide in with a
    // page, or be measured in another frame of reference (0–36 on the 45 mm); none of those lands exactly there. Every
    // top button on every kept page reports, so taking those frames redrew the status sign's layer many times a second:
    // only the settled frame is taken, once per launch in practice.
    static func reportTopButton(_ frame: CGRect) {
        let inset = shared.topInset
        guard inset > 0, frame.height > 0, abs(frame.maxY - inset) < 0.01, onPixel(frame.minY) else { return }
        guard shared.topButtonTop != frame.minY || shared.topButtonBottom != frame.maxY else { return }
        shared.topButtonTop = frame.minY
        shared.topButtonBottom = frame.maxY
    }

    private static func onPixel(_ value: CGFloat) -> Bool {
        let pixels = value * WKInterfaceDevice.current().screenScale
        return abs(pixels - pixels.rounded()) < 0.01
    }

    var topButtonMiddle: CGFloat? {
        topButtonBottom > topButtonTop ? (topButtonTop + topButtonBottom) / 2 : nil
    }
    var topButtonHalf: CGFloat? {
        topButtonBottom > topButtonTop ? (topButtonBottom - topButtonTop) / 2 : nil
    }

    static func reportRowWidth(_ width: CGFloat) {
        let edge = max(0, (Margins.screenSize.width - width) / 2)
        if width > 0, shared.listRowEdge != edge { shared.listRowEdge = edge }
    }

    // watchOS's own minimum row height, read at the app's root (`measuresWatchMetrics()`), where no list has changed
    // it. A card in a List that lets its rows be shorter (the cover lists) takes it as its own minimum (`card(.listRow)`, Card.swift),
    // so a card is the same height in every list.
    var minRowHeight: CGFloat = 0
}

extension View {
    func measuresWatchMetrics() -> some View {
        modifier(MinRowHeightReader()).background {
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    WatchMetrics.shared.margin = max(0, (Margins.screenSize.width - width) / 2)
                }
                .scenePadding(.horizontal)
            Color.clear
                .frame(width: 0, height: 0)
                .padding()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { WatchMetrics.shared.standardPadding = $0 / 2 }
        }
    }

    func measuresTopInset() -> some View {
        background(GeometryReader { proxy in
            Color.clear
                .onAppear { WatchMetrics.shared.topInset = proxy.safeAreaInsets.top }
                .onChange(of: proxy.safeAreaInsets.top) { _, top in WatchMetrics.shared.topInset = top }
        })
    }
}

// MARK: - Cards (track, queue, Settings, Home and search cards)

enum Cards {
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.albumCoverBorderRadius`
    static let trackCornerRadius: CGFloat = 8
    // Home and search cards: the cover's share of the screen's width (`containerRelativeFrame` measures the list's
    // scroll view, as wide as the screen), and its gap to the title.
    static let homeCoverShare: CGFloat = 0.2
    static let homeCoverToTitle: CGFloat = 8
    // The title at the headline size and in its own bold (semibold) weight.
    static let homeTitleWeight: Font.Weight = .semibold
    // The playing track's row: the accent at this opacity.
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItem.build`
    static let playingFillOpacity: Double = 0.35
}

// MARK: - Cover colours (the playing track's card, the queue's bar and buttons)

enum CoverColorChange {
    // A cover's colours come a moment after its track, once the phone has analysed the cover.
    // Until then what they colour is drawn plain, and they fade in over this time.
    static let fade: Double = 0.2
}

// MARK: - Track rows (Rows.swift `TrackRow`)

enum TrackRows {
    // The playing track's title: this share of the cover's secondary blended into the text colour (dark theme).
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItem.build`
    static let playingTitleTint: Double = 0.1
    // Finamp's downloaded mark: one point over its 14-point subtitle text, as a share of the subtitle's size.
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`
    static let downloadedMarkScale: CGFloat = 15.0 / 14
    static let titleToSubtitle: CGFloat = 1
    static let artistToDuration: CGFloat = 4

    // Finamp's playing bars: centred in the room left of the title, this far from the row's edge and from the title,
    // and 15 pt tall against Finamp's 16 pt titles.
    static let barsGap: CGFloat = 12
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`
    static let barsHeightScale: CGFloat = 0.9
    // The row inset the bars assume until it is measured (watchOS's own on the 49 mm).
    static let barsFallbackInset: CGFloat = 14.5
    // Finamp's playing bars: each bar 4/15 of their height wide, at least 2 pt tall, each bouncing at its own speed.
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`
    static let barWidthShare: CGFloat = 4.0 / 15
    static let barMinHeight: CGFloat = 2
    static let barDurations: [Double] = [0.9, 0.8, 0.7]
    // A measured inset outside this range is a measurement gone wrong (`barsFallbackInset` is used instead).
    static let barsInsetRange: ClosedRange<CGFloat> = 2...30
}

// MARK: - Artist chips (Rows.swift `ArtistChip`: Playback, the album page, the queue)

enum ArtistChips {
    // Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `_radius`
    static let cornerRadius: CGFloat = 4
    // Finamp's 24 pt is for its phone text; scaled to the watch's smaller chip text.
    // Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `_height`
    static let height: CGFloat = 20
    // Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `_ArtistChipContent.build`
    static let textPadding: CGFloat = 6
    // Finamp: `lib/components/PlayerScreen/album_chip.dart`, `_AlbumChipContent.build`
    static let albumTextPadding: CGFloat = 4
    // Finamp's chip: the theme's text on 10 % white.
    // Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `_defaultBackgroundColour`
    static let fillOpacity: Double = 0.1
}

// MARK: - Favorites cover (HomePage.swift `FavoritesLogo`)

enum FavoritesCover {
    // Finamp's Favorites tile: the accent colour at 30 %, the heart 36 pt in its 56 pt tile.
    // Finamp: `lib/menus/playlist_actions_menu.dart`, `showPlaylistActionsMenu`
    static let fillOpacity: Double = 0.3
    // Finamp: `lib/menus/playlist_actions_menu.dart`, `showPlaylistActionsMenu`
    static let iconShare: CGFloat = 36.0 / 56
}

// MARK: - Covers (Artwork.swift `CoverView`, HomePage.swift `FavoritesLogo`)

enum Covers {
    // Finamp: `lib/components/album_image.dart`, `AlbumImage.defaultBorderRadius`
    static let cornerRadius: CGFloat = 4
    // A missing cover's icon: Finamp's 24 pt in a list tile's 56 pt cover.
    // Finamp: `lib/components/album_image.dart`, `_AlbumImageErrorPlaceholder.build`
    static let missingIconShare: CGFloat = 0.43
    // Finamp: `lib/components/album_image.dart`, `BareAlbumImage.build`
    static let fadeIn: Double = 0.7
    // Blurred cover behind sheets (the queue and item menu), matching Finamp's sigma 85 on a 393 pt screen and 67.5 % shade.
    // Finamp: `lib/screens/blurred_player_screen_background.dart`, `BlurredPlayerScreenBackground.build`
    static let blurShare: CGFloat = 85.0 / 393
    static let blurShade: Double = 0.675
}

extension View {
    // A cover's shape: round for artists, rounded corners for the rest.
    func coverClip(circular: Bool) -> some View {
        clipShape(circular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: Covers.cornerRadius)))
    }
}

extension Shape {
    // A cover's shape: a circle, or the covers' rounded square.
    func coverShape(circular: Bool) -> AnyShape {
        circular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: Covers.cornerRadius))
    }
}

extension Image {
    // An icon in a square of this side, scaled to fit.
    func icon(_ size: CGFloat) -> some View {
        resizable().scaledToFit().frame(width: size, height: size)
    }
}

// An icon inside a line of text (the downloaded mark): its drawing as tall as the line's capitals and standing on its
// baseline, as a letter does (rule 4: icons inside a line follow that text). Its line is an `HStack` aligned on
// `.firstTextBaseline`. Tabler draws on a 24-point grid with its ink 2 points in from each side, so the icon is 24/20 of
// the capitals and its frame reaches 2/24 below the baseline. `textSize`: the line's font size.
struct InlineIcon: View {
    let asset: String
    let textSize: CGFloat

    var body: some View {
        Image(asset)
            .icon(UIFont.systemFont(ofSize: textSize).capHeight * InlineIcons.sideToInk)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - $0.height * InlineIcons.inkInset }
    }
}

private enum InlineIcons {
    // Tabler's grid: 24 points, the ink 20 of them, 2 in from each edge.
    static let sideToInk: CGFloat = 24.0 / 20
    static let inkInset: CGFloat = 2.0 / 24
}

// An icon centred in a square tile, at a share of its width.
struct CentredIcon: View {
    let asset: String
    let share: CGFloat

    var body: some View {
        GeometryReader { proxy in
            Image(asset)
                .resizable()
                .scaledToFit()
                .frame(width: proxy.size.width * share)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Status pages (a message with its icon: Retry, nothing playing, not logged in)

enum StatusPages {
    static let spacing: CGFloat = 8
    static let logoSize: CGFloat = 44
}

// MARK: - Placeholders (Skeleton.swift)

enum Placeholders {
    static let fillOpacity: Double = 0.14
    // The pulse: down to this opacity and back, at this pace.
    static let dimmedOpacity: Double = 0.45
    // Finamp: `lib/components/HomeScreen/home_screen_content.dart`,
    // `HomeScreenSectionContent._buildHorizontalSkeletonLoader`
    static let pulseTime: Double = 0.7
}

// MARK: - Finamp's logo tile (Theme.swift `FinampLogoTile`)

enum LogoTile {
    // With Finamp's own icon colours: the tile is the scheme's surface with this share of its primary.
    static let primaryShare: Double = 0.1
    // The tile's colour in the watch's original look (Accent Colors off, Offline and Watch Mode).
    static let originalTile = Color(red: 0x0F / 255, green: 0x21 / 255, blue: 0x29 / 255)
    // The tile with Accent Colors on and a custom accent, Offline or Watch Mode included.
    static let accentTile = Color(red: 0x00 / 255, green: 0x0E / 255, blue: 0x2E / 255)
    // The logo placed exactly as in the watch app's icon so the Home logo matches it:
    // `AppIcon-1024.png` holds it in the box x 225-799, y 190-896 of its 1024 square, so these are that box's margins.
    static let insetTop: CGFloat = 190.0 / 1024
    static let insetSides: CGFloat = 225.0 / 1024
    static let insetBottom: CGFloat = 128.0 / 1024
    // Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
    static let cornerShare: CGFloat = 12.0 / 43
    // Finamp's outline for its logo button (dark theme): its theme's outline colour at 30 %, half a pixel wide on a
    // 43-pixel button (the 35-pixel logo and its padding), as a share of the tile's side.
    // Finamp: `lib/color_schemes.g.dart`, `darkColorScheme`
    static let outline = Color(red: 0x80 / 255, green: 0x87 / 255, blue: 0x8C / 255).opacity(0.3)
    // Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
    // Twice Finamp's half pixel: at the watch's size Finamp's would be under one screen pixel and vanish, whereas the
    // outline should stay visible as on the app's icon.
    static let outlineShare: CGFloat = 1.0 / 43
    // Offline Mode, in Finamp's proportions (its 35 px logo at 60 % of the text colour, with a 16 px sign at the bottom
    // right that hangs 1 px below its button and stops 1 px short of its right edge), as shares of the tile's side.
    // Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
    static let offlineLogoOpacity = 0.6
    // Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
    static let offlineSignShare: CGFloat = 0.38
    static let offlineSignInset: CGFloat = 0.02
    static let offlineSignDrop: CGFloat = 0.02
}

// MARK: - Cover rows (Albums, Artists, Playlists, Downloads; the artist page and favourite albums and artists)

enum CoverRows {
    // A favourite's heart cut into the cover's corner (`favoriteCut`, CustomDesign/FavoriteCut.swift): Finamp's heart
    // this share of the cover wide, so it follows the cover; the cut this share of the heart away
    // from it, and the corners the cut leaves on the cover rounded by this share of the heart. On the 45 mm: a 12 pt
    // heart and a 2.4 pt gap. The rounding as low as leaves no hairline of cover at the heart's tip (0.04 and 0 did),
    // so the cut follows the heart's dip and curves (0.15 filled the dip).
    static let favoriteHeartShare: CGFloat = 0.22
    static let favoriteCutPadding: CGFloat = 0.2
    static let favoriteCutRounding: CGFloat = 0.08
    // A cover card's cover: this share of the screen's width (`Margins.screenSize`, via `CoverShareLayout`), 11/40 in
    // lists against a third in a page's header (`PageHeader.coverShare`; by eye, a quarter looked
    // a little small). The screen and
    // not the width between the top buttons: the screen is known at launch, so nothing is measured (rule 8), and the
    // same share looks the same on every watch, where m1 is a different share of each screen (45 mm 6.3 %, 40 mm 5.9 %).
    // A card is as tall as its cover, so changing this changes the room for the text too: the title gives up its second
    // line first, the subtitle keeps its line.
    // Every cover card's cover, an artist's round one too: its diameter is an album's side, as in Finamp's list tile.
    // Finamp: `lib/components/MusicScreen/item_collection_list_tile.dart`, `ItemCollectionListTile.build`
    static let coverShare: CGFloat = 11.0 / 40
    static let coverToText: CGFloat = 10
    // Cover rows are this far from each other's covers, top and bottom, instead of watchOS's ~13 pt gap, in every cover
    // list (watchOS 26 and later; earlier versions keep watchOS's). Home's card rows have nothing above or below their
    // cards (`CardKind.home`), so the cards are watchOS's gap between rows apart, as track cards.
    static let verticalInset: CGFloat = 1.5
    // How far a card's text may reach past its cover, above and below together: up to the row's edges, its two insets
    // (using the extra space before tightening line spacing). Before watchOS 26 the rows keep watchOS's own insets,
    // and the text keeps to the cover.
    static var textSpread: CGFloat {
        if #available(watchOS 26.0, *) { 2 * verticalInset } else { 0 }
    }
}

// MARK: - The library tabs' top rows (LibraryPages.swift `topRows`)

// The one gap of a library tab's top: between the filter row and the Artists tab's pills, and from them to the first
// item below (one shared setting for a uniform gap, slightly wider so a pill isn't pressed by mistake).
// System dialogs and alerts.
enum LibraryTopRows {
    // The gap as seen, from what one row draws to what the next draws.
    static let gap: CGFloat = 15
    // Measured on the 45 mm watch (watchOS 26), to turn that seen gap into layout values: watchOS's own
    // gap between two List rows; how far the filter row's frame reaches below what it draws; how far the pills' frame
    // reaches above their capsules. A cover row's own inset above its cover is `CoverRows.verticalInset`; a card row
    // draws from its top.
    static let listRowGap: CGFloat = 6
    // Measured on the 40 mm watch at XXL: the three gaps were 13.5, 14.5 and 17 pt, so these offsets equalise them.
    // The filter row's frame reaches 0.5 pt below what it draws, the pills' 2 pt.
    static let filterRowBelowInk: CGFloat = 0.5
    static let pillsAboveInk: CGFloat = 1
    static let pillsBelowInk: CGFloat = 2
    // With no pills, the first cover sat 1 pt nearer the filter row than the rule above gives (measured 14 pt, Albums
    // and Playlists, same watch); this puts it at `gap` too.
    static let firstRowUnderFilterRow: CGFloat = 1

    // Between the filter row and the Artists tab's pills.
    static let spacing = gap - filterRowBelowInk - pillsAboveInk

    // Under the block, so the first cover or card is `gap` below what the block draws last.
    static func bottomPadding(endsWithPills: Bool, coverList: Bool) -> CGFloat {
        gap - listRowGap - (endsWithPills ? pillsBelowInk : filterRowBelowInk - firstRowUnderFilterRow)
            - (coverList ? CoverRows.verticalInset : 0)
    }
}

// MARK: - The Artists tab's pills (LibraryPages.swift `ArtistTypePills`)

enum ArtistPills {
    // Shares of the pills' text size, so the pair scales as one with Text Size: the text's inset from its pill's ends
    // and from its top and bottom, and the gap between the two pills. The outline of the pill not chosen.
    // The pills' text against Text Size's footnote. At 0.84 the pair was 59 % of a 49 mm screen: too small to read
    // and to tap; at 1.2 it filled the page at the default size, so Text Size could no longer grow it. At 1 it is
    // about 70 % of a 49 mm screen at the default size and grows with Text Size up to the
    // page's width; on the small watches it reaches that width sooner.
    static let textScale: CGFloat = 1
    static func textSize(in context: Font.Context) -> CGFloat { TextSize.current(.footnote, in: context) * textScale }
    static let horizontalShare: CGFloat = 0.6
    static let verticalShare: CGFloat = 0.45
    static let gapShare: CGFloat = 0.45
    static let outline: CGFloat = 1
}

// A short hint a touch brings up (the queue bar's "Hold for menu", the Output sheet's line under the volume): how long
// it stays after the last touch, and its fade in and out. One setting for every such hint.
enum TouchHints {
    static let shown: Duration = .seconds(2)
    static let fade = 0.2
}

// A hint's state: `show` brings it up (or swaps its text); `.touchHint($hint)` fades it in and out, and takes it away
// `TouchHints.shown` after the last `show`, so each touch starts its time again.
struct TouchHint<Value: Equatable>: Equatable {
    fileprivate(set) var value: Value?
    fileprivate private(set) var shows = 0
    var isShown: Bool { value != nil }

    mutating func show(_ new: Value) {
        shows += 1
        value = new
    }
}

extension View {
    func touchHint<Value: Equatable>(_ hint: Binding<TouchHint<Value>>) -> some View {
        animation(.easeOut(duration: TouchHints.fade), value: hint.wrappedValue.value)
            .task(id: hint.wrappedValue.shows) {
                guard hint.wrappedValue.shows > 0 else { return }
                do { try await Task.sleep(for: TouchHints.shown) } catch { return }
                hint.wrappedValue.value = nil
            }
    }
}

// MARK: - Section headings (Home, search, Downloads, the artist page, the favourites pages, the queue)

enum SectionHeadings {
    // The one space between two blocks of a page (a card list, a button strip, a block of text): every block's frame is
    // what it draws, and only this separates them (a block without a heading is a `Section` of its own, as the queue's
    // "From"). The space between sections, set on the list (`cardList()` / `coverList()`); the heading then sits on watchOS's own
    // space under a section header. About half of watchOS's defaults, which are generous on a watch: about 16 pt from a
    // section's last row to the next heading, 9 pt from the heading to its row. No space of the heading's own above it,
    // so a heading first on a page sits the same gap under the top buttons as any first element (`Lists.topGap`).
    static let betweenSections: CGFloat = 12
    static let toRow: CGFloat = 1
}

// Every heading over part of a List ("RECENTLY PLAYED", "ALBUMS", "UP NEXT"): watchOS's own section header, so watchOS
// places it on m1 and spaces the sections. `placeholder` redacts it, for loading placeholders.
// Finamp: `lib/components/finamp_section_header.dart`, `FinampSectionHeader.build`
struct HeadedSection<Content: View>: View {
    let title: String
    var placeholder = false
    @ViewBuilder let content: Content

    var body: some View {
        Section { content } header: {
            if placeholder { heading.placeholderRow() } else { heading }
        }
    }

    // Left-aligned as Finamp's headings, in line with the rows below.
    private var heading: some View {
        SectionHeadingText(title: title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, SectionHeadings.toRow)
    }
}

// A section heading's words, in every heading's style (`HeadedSection`, and Next Up's with its Clear button).
struct SectionHeadingText: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundStyle(Color.fgSecondary)
    }
}

// MARK: - Page headers (album, playlist, artist, favourites and queue pages)

enum PageHeader {
    // Between the cover row and the button strip.
    static let spacing: CGFloat = 10
    // A title word too wide for its line is shrunk to this share of the line, so rounding never tips it back into a
    // hyphenated split (the queue's playing bar, the Artists tab's pills).
    static let longWordFit: CGFloat = 0.97
    // A page's header cover (`PageCoverRow`: album, playlist, artist and favourites pages, the track menu): this share of
    // the screen's width (`Margins.screenSize`, via `CoverShareLayout`), a third against 11/40 for a list's cover
    // cards (`CoverRows.coverShare`; why the screen: there). The stats take the rest of the row, `coverToStats`
    // away, centred on the cover; unlike a card, the row grows when the stats run taller than the cover. A larger share
    // gives the cover more weight and the stats less width.
    static let coverShare: CGFloat = 1.0 / 3
    static let coverToStats: CGFloat = 8
    static let statSpacing: CGFloat = 3
    static let artistChipSpacing: CGFloat = 8
    static let statIconSize: CGFloat = 16
    static let statIconToText: CGFloat = 4
    // The genre page's count tiles (three in a row): "Albums" and "Album Artists" must fit a 40 mm third.
    static let countTileLabelScale: CGFloat = 0.6
    // Finamp: `lib/components/icon_and_text.dart`, `IconAndText.build`
    static let statIconOpacity: Double = 0.5
}

extension View {
    // A stat line that swaps what it shows on a tap (the track total: count, total time): the old text fades into the
    // new one, with SwiftUI's standard animation. A plain button.
    @ViewBuilder
    func statTap(enabled: Bool, _ action: @escaping () -> Void) -> some View {
        if enabled {
            // The line's icon and text take the touches (`StatLine`), not the blank rest of the column.
            Button { withAnimation { action() } } label: {
                contentTransition(.opacity)
            }
            .buttonStyle(.plain)
        } else {
            self
        }
    }
}

// The cover row of the album, playlist, artist and favourites pages and the track menu: the cover at
// `PageHeader.coverShare` of the screen's width (`CoverShareLayout`), its stats beside it in the rest of the row, both centred on each other; the stats may run taller than the cover (a small watch, a large Text Size), and the
// row is then as tall as the stats.
struct PageCoverRow<Cover: View, Info: View>: View {
    @ViewBuilder let cover: Cover
    @ViewBuilder let info: Info

    var body: some View {
        CoverShareLayout(share: PageHeader.coverShare, spacing: PageHeader.coverToStats, fitsCover: false) {
            cover
            info.frame(maxWidth: .infinity, alignment: .leading)
        }
        .touchOwner()
    }
}

// MARK: - Settings (Settings.swift)

extension View {
    // An option that belongs to the one above it: shown only while that one is on, its content indented by watchOS's
    // standard padding.
    func subOption() -> some View { padding(.leading, WatchMetrics.shared.standardPadding) }
}

// MARK: - Icon buttons

enum IconButtons {
    // An icon in the top buttons' row.
    static let upperIconSize: CGFloat = 20
}

// MARK: - watchOS's clock

// Where watchOS draws its clock, worked out from what watchOS gives the app; it gives no position or size for the clock
// itself. Checked on screenshots of the 40, 41, 42, 44, 45, 46 and 49 mm simulators (watchOS 26.5),
// each within about 1 pt, with a centred clock.
// - Font: the system font, Semibold, at the headline style's size for the watch at the default Text Size (16 pt on
//   the 40–42 mm, 17 pt on the larger watches), so the wearer's Text Size can't move it.
//   Its cap height is the digits' height: 10.66 / 11.33 pt, measured 10.5 / 11.5.
// - Height: the digits sit in the top buttons' upper half (never lower), their bottom `aboveButtonMiddle`
//   above the buttons' middle (4 pt on all seven).
// - Width: the time as watchOS writes it, drawn in that font: a "1" is narrow, so it follows the digits, not their
//   count ("3:34" 33.5 pt at 17 pt, measured 33; "10:08", the widest, about 41).
// - Across: a centred clock is centred on the screen (within 0.25 pt on all seven).
enum WatchClock {
    // The only measured number: from the digits' bottom up to the top buttons' middle.
    static let aboveButtonMiddle: CGFloat = 4

    // The headline style's size for this watch at the default Text Size: watchOS's size for the wearer's Text Size,
    // divided by how much that Text Size scales the headline (`UIFontMetrics`), so the setting can't move it.
    static let font: UIFont = {
        let current = UIFont.preferredFont(forTextStyle: .headline).pointSize
        let scale = UIFontMetrics(forTextStyle: .headline).scaledValue(for: 100) / 100
        return .systemFont(ofSize: current / max(scale, 0.01), weight: .semibold)
    }()

    // The digits' height, never more than the top buttons' upper half.
    static var digitHeight: CGFloat {
        let capHeight = font.capHeight
        guard let half = WatchMetrics.shared.topButtonHalf else { return capHeight }
        return min(capHeight, half)
    }

    // The digits' bottom, from the screen's top. Before a top button has been on screen, the buttons' middle is taken
    // from the safe area's top (the buttons' bottom) less half a button, a button being about twice the font's size
    // (30–37 pt for 16–17 pt on the seven watches).
    static var bottom: CGFloat {
        let metrics = WatchMetrics.shared
        let middle = metrics.topButtonMiddle ?? (metrics.topInset - font.pointSize)
        return max(digitHeight, middle - aboveButtonMiddle)
    }
    static var centre: CGFloat { bottom - digitHeight / 2 }

    // The time as the clock shows it now: the wearer's 12 or 24 hour format, without AM/PM. One formatter, made once:
    // making one is slow, and the status sign asks on every redraw.
    private static let formatter: DateFormatter = {
        let format = DateFormatter.dateFormat(fromTemplate: "jmm", options: 0, locale: .current) ?? "h:mm"
        let formatter = DateFormatter()
        formatter.dateFormat = format.replacingOccurrences(of: "a", with: "").trimmingCharacters(in: .whitespaces)
        return formatter
    }()
    static func text(at date: Date) -> String {
        formatter.string(from: date).trimmingCharacters(in: .whitespaces)
    }

    // The time's drawn width, ink to ink.
    static func width(at date: Date) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text(at: date), attributes: [.font: font]))
        return CTLineGetImageBounds(line, nil).width
    }
}

// MARK: - Request status under the clock (ContentView.swift `phoneActivityIndicator`, PhoneActions.swift `PhoneActivity`)

enum ActivityStatus {
    // Every sign the same size, a little shorter than the clock's digits (11 pt drew as tall as the time): the digits'
    // height (`WatchClock.digitHeight`) less this. A symbol draws about 5 % taller than its size, so
    // the sign ends about 1 pt below the digits' height (9.2 pt on the 40–42 mm, 9.8 pt on the larger watches).
    static let smallerThanDigits: CGFloat = 1.5
    static var iconSize: CGFloat { WatchClock.digitHeight - smallerThanDigits }
    // Under a centred clock: the sign's bottom this far above the page's top line (watchOS's top inset, the floor of the
    // top buttons' row): the height at which it sits clear of the clock and level with the top buttons. Lowered
    // toward that line, never below it, when its top would come within `clearUnderClock` of the clock's digits.
    static let liftAboveContent: CGFloat = 5
    // Air between the clock's digits (`WatchClock.bottom`) and the sign's top.
    static let clearUnderClock: CGFloat = 2
    // From the clock's left edge to the sign.
    static let clockToSign: CGFloat = 6
    // The waiting arrows' speed: one turn in this many seconds.
    static let turnTime: Double = 1.2
    // Four signs, one at a time. Turning arrows in Finamp's blue: waiting for an answer or a page. An orange warning
    // triangle: a request failed. A blue iPhone fading in and out: the phone is in reach and not answering, and the watch
    // is reconnecting. A plain blue tick: that reconnection worked (never shown after ordinary waiting).
    // When each shows and how long it stays: `ConnectionPolicy.Status`.
    // Moving between its places, and appearing or going.
    static let moveTime: Double = 0.3
    static let fadeTime: Double = 0.2
}

// MARK: - Page buttons (Play / Shuffle strips and the genre counts; Components.swift `LabeledIconButton`)

// Page buttons sit in a `ButtonStrip` across the content (m1 to m1), spaced by its rule. Labels are the app's smallest
// text (`SmallText`): the icons carry the meaning, the labels help the first few times.
enum PageButtons {
    static let iconSize: CGFloat = 22
    static let iconToLabel: CGFloat = 2
    static let verticalPadding: CGFloat = 4
    // Tabler draws each icon inside a 2-unit margin of its 24-unit box.
    static let iconMargin: CGFloat = 2.0 / 24
    // From a strip's top to the top of what its icons draw: the button's padding, then the icon's own margin. A strip
    // under another element is pulled up by this, so the gap to it is the same as any gap on the page, counted to the
    // icons, not to the strip's frame.
    static let iconInkTop: CGFloat = verticalPadding + iconSize * iconMargin
    // The buttons a little apart from what's above and below them: the page's gap and this share more on each side
    //.
    static let roomShare: CGFloat = 0.4
    // The least space between two buttons.
    static let labelGap: CGFloat = 6
    // Above Large, labels follow Text Size more strongly than Apple's curve, whose steps on watchOS are small: Apple's
    // growth from Large raised to this power (2: where Apple's curve grows by a share, the labels grow by it twice).
    // At Large and below they follow Apple's curve as it is.
    static let labelGrowthAboveLarge: Double = 2
    // The label size from `SmallText` on Apple's curve (`@ScaledMetric(relativeTo: .caption2)` of `SmallText.atLarge`;
    // scaled from the real size, since a scaled metric is rounded to the screen's pixels).
    static func labelSize(appleScaled: CGFloat) -> CGFloat {
        let growth = appleScaled / SmallText.atLarge
        let small = growth > 1 ? SmallText.atLarge * CGFloat(pow(Double(growth), labelGrowthAboveLarge)) : appleScaled
        return small * labelShare
    }
    // The labels against the app's small text, at every Text Size; one size on every page.
    static let labelShare: CGFloat = 1.15
}

// MARK: - Home (HomePage.swift)

enum HomeTiles {
    static let gap: CGFloat = 8
    static let minHeight: CGFloat = 54
    static let padding: CGFloat = 6
    // Finamp: `lib/components/HomeScreen/home_screen_quick_action_button.dart`, `HomeScreenQuickActionButton.build`
    static let cornerRadius: CGFloat = 12
    static let iconSize: CGFloat = 19
    static let iconToLabel: CGFloat = 3
    // Finamp: `lib/components/HomeScreen/home_screen_quick_action_button.dart`, `HomeScreenQuickActionButton.build`
    static let fillOpacity: Double = 0.15
    // Before any quick actions are known: four quiet tiles where they'll be.
    static let placeholderCount = 4
    static let placeholderFillOpacity: Double = 0.08
    static let minimumLabelScale: CGFloat = 0.8
}

// MARK: - A card's text (track cards and cover cards)

// Every card's title and the grey line under it, one design for tracks, albums, playlists, artists and genres.
// Apple's own styles, no sizes of ours: the title Caption 1, medium, Finamp's weight
// (`lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`),
// over the grey line in Footnote. On
// watchOS Caption 1 is a step bigger than Footnote, so the title is set apart by size, weight and colour, as Finamp's
// tiles are (15.5 pt medium over 13 pt).
enum RowText {
    static let titleStyle = Font.TextStyle.caption
    static let title = Font.system(titleStyle).weight(.medium)
    static let subtitleStyle = Font.TextStyle.footnote
    static let subtitle = Font.system(subtitleStyle)
}

// MARK: - Small text (Playback's times, info chips and volume; the page buttons' labels)

enum SmallText {
    // The app's smallest text, its size at Large; it follows Text Size as `.caption2` does (`@ScaledMetric(relativeTo:
    // .caption2)`, on every watchOS version).
    static let atLarge: CGFloat = 10
}

// Playback settings shared by the player and its custom controls.
enum PlaybackLayout {
    // The gap from the progress line to the times also sets the gap above the line.
    static let barToTimes: CGFloat = 3

    // A turn of the crown ends this long after it stops.
    static let volumeShownFor: Double = 1.5
    // Playback's volume line and the crown's bar stay longer, to read the new volume (2 s: longer than 1.5 s, while
    // 3 s felt too long).
    static let volumeLineShownFor: Double = 2

    // The gaps between Playback's rows (title, artist row, chips, bar, controls), and the Output sheet's, so both
    // spread alike on every watch: 9 pt, down to 3 pt on short screens.
    static let gapMax: CGFloat = 9
    static let gapMin: CGFloat = 3
}

// MARK: - The track menu's header (Features/TrackMenu), matching Finamp's item menu

enum ItemMenuLayout {
    // Finamp's header card: black at 25 % (dark theme), rounded 12.
    // Finamp: `lib/menus/components/menu_item_info_header.dart`, `_getGenericMenuInfo`
    static let cardShade: Double = 0.25
    static let cardCornerRadius: CGFloat = 12
    static let coverToText: CGFloat = 8
}

extension View {
    // Finamp's header card behind the cover and what is beside it.
    func itemMenuCard() -> some View {
        background(Color.black.opacity(ItemMenuLayout.cardShade))
            .clipShape(RoundedRectangle(cornerRadius: ItemMenuLayout.cardCornerRadius))
    }
}

// MARK: - Shared modifiers and layouts

enum Lists {
    // The minimum row height card and cover lists set so rows can be shorter than watchOS's own minimum. Not 0: watchOS
    // then draws nothing at all for a List with a single row (a library with one playlist showed an empty Playlists
    // tab), while any small positive value works.
    static let minimumRowHeight: CGFloat = 1
    // The gap between the top buttons and whatever a page shows first, the same on every page: set once on the list
    // (`cardList()` / `coverList()`), so taking an element off the top of a page never changes it.
    // It comes on top of watchOS's own space under the top buttons (8.5 pt to a row's top on the 45 mm watch), and is
    // set so the first thing drawn sits `LibraryTopRows.gap` under the buttons: the same gap as
    // from the Artists tab's pills down to the first artist. 0 sets the pages closer.
    static let topGap: CGFloat = LibraryTopRows.gap - 8.5 - LibraryTopRows.pillsAboveInk
}

extension View {
    // What waits for the phone's answer: a grey pulsing placeholder of itself (not tappable) until it comes, as the
    // lists' skeleton rows, so the page isn't missing pieces while it loads and every button whose state depends on
    // the phone shows a placeholder until the real state arrives.
    func loadedFromPhone(_ loaded: Bool) -> some View {
        modifier(PhonePlaceholder(loaded: loaded))
    }

    // A List row with no background of its own (covers, page headers, Home's rows).
    func clearListRow() -> some View { listRowBackground(Color.clear) }

    // A row without a background that also reports watchOS's row edge (`WatchMetrics.listRowEdge`) from its background's
    // width. Only for rows whose width nothing can change: cover rows and Home's cards. Never a row with content widened to
    // the card edge (a button strip, Home's tiles): the card edge depends on this measurement, so that would loop.
    func clearListRowReportingEdge() -> some View {
        listRowBackground(Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { WatchMetrics.reportRowWidth($0) })
    }

    // A List of cards, with the app's gap under the top buttons and between sections.
    func cardList() -> some View {
        listSectionSpacing(SectionHeadings.betweenSections).contentMargins(.top, Lists.topGap, for: .scrollContent)
    }

    // A List of Home cards (Home, the search results): on watchOS 26 a Home card's row is as tall as the card, nothing
    // above or below it (`CardKind.home`), so the rows may be shorter than watchOS's minimum; track cards among them
    // keep that minimum themselves (`ownMinimum`).
    @ViewBuilder
    func homeCardList() -> some View {
        if #available(watchOS 26.0, *) {
            environment(\.defaultMinListRowHeight, Lists.minimumRowHeight).cardList()
        } else {
            cardList()
        }
    }

    // Widens content on m1 out to the card edge: Home's tile grid and the page-button strips.
    func widenToCardEdge() -> some View { WidenToCardEdge { self } }

    @ViewBuilder
    fileprivate func widenedToCardEdge(_ widens: Bool) -> some View {
        if widens { widenToCardEdge() } else { self }
    }

    // A List of cover rows (the cover tabs, favourite albums and artists, the artist page): rows may be shorter than
    // watchOS's minimum row height, which is taller than the 49 mm cover, so every row is exactly its cover's height.
    func coverList() -> some View {
        environment(\.defaultMinListRowHeight, Lists.minimumRowHeight).cardList()
    }

    // A cover row in a cover list: no background and `CoverRows.verticalInset` between covers. Every cover list uses it,
    // so the spacing is set in one place.
    func coverListRow() -> some View { clearListRowReportingEdge().coverRowSpacing() }

    @ViewBuilder
    private func coverRowSpacing() -> some View {
        if #available(watchOS 26.0, *) {
            listRowInsets(.vertical, CoverRows.verticalInset)
        } else {
            self
        }
    }
}

private struct WidenToCardEdge: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        guard let width = proposal.width else { return child.sizeThatFits(proposal) }
        let wide = width + 2 * Margins.cardBleed(contentWidth: width)
        return CGSize(width: width, height: child.sizeThatFits(ProposedViewSize(width: wide, height: proposal.height)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let bleed = Margins.cardBleed(contentWidth: bounds.width)
        child.place(at: CGPoint(x: bounds.minX - bleed, y: bounds.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width + 2 * bleed, height: bounds.height))
    }
}

// A row led by a square cover a share of the screen's width (11/40 for a card, a third for a page header;
// `Margins.screenSize`, watchOS's own, so nothing is measured or fed back, rule 8). Then the text or stats in
// the rest of the width the row is given, `spacing` after the cover, and an optional third view at the end (a card's
// signs, `RowSigns`), `trailingSpacing` before it, centred in the row's height. The cover doesn't depend on what else
// is in the row, so a card with signs has the same cover as one without. `fitsCover`: the row is as tall as the cover and the
// text gets that height (a card); otherwise as tall as the cover or the stats, whichever is taller (a page's header).
struct CoverShareLayout: Layout {
    let share: CGFloat
    let spacing: CGFloat
    var trailingSpacing: CGFloat = 0
    var fitsCover = true
    // With `fitsCover`: how much taller than the cover the text may be, centred on it, into the row's own room above and
    // below (`CoverRows.textSpread`). The row stays as tall as the cover.
    var spread: CGFloat = 0

    private struct Parts {
        let side: CGFloat
        let infoWidth: CGFloat
        let trailing: CGSize
    }

    private func parts(width: CGFloat, subviews: Subviews) -> Parts {
        let side = Margins.screenSize.width * share
        let trailing = subviews.count > 2 ? subviews[2].sizeThatFits(.unspecified) : .zero
        let trailingRoom = trailing.width > 0 ? trailing.width + trailingSpacing : 0
        return Parts(side: side, infoWidth: max(0, width - side - spacing - trailingRoom), trailing: trailing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // A List row always proposes its width; the screen's only as a fallback.
        let width = proposal.width ?? Margins.screenSize.width
        let row = parts(width: width, subviews: subviews)
        // The signs, should they ever stand taller than the cover (a large Text Size on a small watch), get their room.
        let least = max(row.side, row.trailing.height)
        guard !fitsCover, subviews.count > 1 else { return CGSize(width: width, height: least) }
        let info = subviews[1].sizeThatFits(ProposedViewSize(width: row.infoWidth, height: nil))
        return CGSize(width: width, height: max(least, info.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let row = parts(width: bounds.width, subviews: subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: row.side, height: row.side))
        if subviews.count > 1 {
            subviews[1].place(at: CGPoint(x: bounds.minX + row.side + spacing, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: row.infoWidth, height: fitsCover ? bounds.height + spread : nil))
        }
        if subviews.count > 2 {
            subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                              proposal: ProposedViewSize(row.trailing))
        }
    }
}

// MARK: - Button strips (album, playlist and artist pages, the queue)

// The strip design: the strip reaches the card edge on both sides and is split into equal parts with
// `PageButtons.labelGap` between them, each button centred in its part. Every label is the same size on every page
// (`PageButtons.labelSize`); one that doesn't fit wraps within its lines (`WordRows`). `widens` false: the strip is
// inside something already widened to the card edge (the item menu's paged strips), so it fills what it is given.
struct ButtonStrip<Content: View>: View {
    var widens = true
    // Its gap above counted to the icons' tops (`PageButtons.iconInkTop`). Off for a strip of counts, with no icons.
    var alignsIconTops = true
    @ViewBuilder let content: Content

    var body: some View {
        EqualParts { content }
            // The gap between the buttons takes no button's tap; before the widening, so it widens with the strip.
            .touchOwner()
            .widenedToCardEdge(widens)
            .padding(.top, alignsIconTops ? PageHeader.spacing * PageButtons.roomShare - PageButtons.iconInkTop : 0)
            .padding(.bottom, alignsIconTops ? PageHeader.spacing * PageButtons.roomShare : 0)
    }
}

// Equal parts with `PageButtons.labelGap` between them, each subview given exactly its part; top-aligned, so a
// two-line label doesn't push its neighbours down.
private struct EqualParts: Layout {
    static func partWidth(_ width: CGFloat, count: Int) -> CGFloat {
        max(0, (width - CGFloat(max(count - 1, 0)) * PageButtons.labelGap) / CGFloat(max(count, 1)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let part = Self.partWidth(width, count: subviews.count)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: part, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let part = Self.partWidth(bounds.width, count: subviews.count)
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (part + PageButtons.labelGap)
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: part, height: nil))
        }
    }
}

// MARK: - Text sizes

// Point sizes of text styles, for sizes set relative to text. watchOS 26 resolves Text Size live; older versions read the
// system sizes when the view is created.
enum TextSize {
    // The largest Text Size the app follows (`FinampWatchApp`): two steps above Large; larger sizes cut most titles short.
    static let largest = DynamicTypeSize.xxLarge

    static func current(_ style: Font.TextStyle, in context: Font.Context) -> CGFloat {
        if #available(watchOS 26.0, *) {
            return Font.system(style).resolve(in: context).pointSize
        }
        return UIFont.preferredFont(forTextStyle: uiStyle(style)).pointSize
    }

    // At the largest Text Size the app follows (`largest`).
    static func atLargest(_ style: Font.TextStyle) -> CGFloat {
        if #available(watchOS 26.0, *) {
            var environment = EnvironmentValues()
            environment.dynamicTypeSize = largest
            return Font.system(style).resolve(in: environment.fontResolutionContext).pointSize
        }
        // Before watchOS 26 there is no way to ask for another Text Size's font: about a quarter above Large.
        return atLarge(style) * 1.25
    }

    // At Large, the baseline for sizes that shouldn't follow Text Size (icons).
    static func atLarge(_ style: Font.TextStyle) -> CGFloat {
        if #available(watchOS 26.0, *) {
            var environment = EnvironmentValues()
            environment.dynamicTypeSize = .large
            return Font.system(style).resolve(in: environment.fontResolutionContext).pointSize
        }
        return UIFont.preferredFont(forTextStyle: uiStyle(style)).pointSize
    }

    private static func uiStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .caption: .caption1
        case .caption2: .caption2
        default: .footnote
        }
    }
}

extension View {
    // Icons stay at Large so only text follows Text Size.
    func fixedIconSize() -> some View {
        dynamicTypeSize(.large)
    }
}
