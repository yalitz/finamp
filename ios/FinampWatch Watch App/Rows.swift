import SwiftUI

// The Downloads tab's rows: the same cards as every list's, inheriting everything, with two
// differences turned on by the tab (`showsDownloadInfo`): three rows, the title on one line, then the download's size
// and its format ("AAC@256") on a grey line each, and no downloaded mark, since everything listed
// there is downloaded.
extension EnvironmentValues {
    @Entry var showsDownloadInfo = false
}

extension LibraryItem {
    // "54 MB": the download's size; "Downloading…" until it is whole ("Failed" when a track of it failed); empty
    // without one.
    var downloadInfo: String {
        if downloadFailed { return String(localized: "Failed") }
        if downloading { return String(localized: "Downloading…") }
        return downloadSize > 0 ? ByteCountFormatter.string(fromByteCount: downloadSize, countStyle: .file) : ""
    }
}

// A cover and its title and subtitle (`CoverRows`), then the card's signs (`RowSigns`): the cover a share of the
// screen's width and the row as tall as the cover (`CoverShareLayout`). `subtitle` replaces the item's own (a playlist's track
// count).
// Finamp: `lib/components/MusicScreen/item_collection_list_tile.dart`, `ItemCollectionListTile.build`
struct CoverRow: View {
    let item: LibraryItem
    var circular = false
    var subtitle: String? = nil
    // Downloaded (or part of a larger download): the SD card at the start of the second line, as a track's (for albums
    // and playlists).
    var downloadMark = false
    // A favourite: Finamp's red heart cut into the cover's corner (`favoriteCut`, CustomDesign/FavoriteCut.swift).
    var favorite = false
    // A genre's download mark, at the row's end (`RowSigns`) instead of on the second line.
    var downloadSign = false

    @Environment(\.showsDownloadInfo) private var showsDownloadInfo
    @Environment(\.fontResolutionContext) private var fontContext
    // The grey line's size, for the SD mark and the signs beside it.
    private var subtitleSize: CGFloat { TextSize.current(RowText.subtitleStyle, in: fontContext) }

    var body: some View {
        CoverShareLayout(share: CoverRows.coverShare, spacing: CoverRows.coverToText, trailingSpacing: TrackRows.artistToDuration,
                         spread: CoverRows.textSpread) {
            CoverView(item: item, circular: circular)
                .favoriteCut(favorite, circular: circular)
            // As many lines as fit, in this order: two title lines at normal spacing, centred on the
            // cover and free to reach the row's edges (`CoverRows.textSpread`); else the font's own tight leading, which
            // never cuts a letter; else one title line. SwiftUI's `ViewThatFits` takes the first that fits. Every card
            // stays as tall as its cover. (`.lineHeight(.tight)` was tried and cut descenders: never.)
            ViewThatFits(in: .vertical) {
                texts(titleLines: 2)
                texts(titleLines: 2, tight: true)
                texts(titleLines: 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RowSigns(downloaded: downloadSign, iconSize: subtitleSize * TrackRows.downloadedMarkScale)
        }
        .contentShape(Rectangle())
    }

    // The title and the grey lines under it, as every card's (`RowText`: Caption 1 medium over Footnote). `titleLines`:
    // how many lines the title may take (one on a Downloads card with its size and format); `tight`: the fonts' own
    // tight leading.
    private func texts(titleLines: Int, tight: Bool = false) -> some View {
        let leading: Font.Leading = tight ? .tight : .standard
        return VStack(alignment: .leading, spacing: 0) {
            Text(item.name)
                .font(RowText.title.leading(leading))
                .lineLimit(showsDownloadInfo && !item.downloadInfo.isEmpty ? 1 : titleLines)
            let line = showsDownloadInfo && !item.downloadInfo.isEmpty ? item.downloadInfo : subtitle ?? item.subtitle
            if !line.isEmpty || downloadMark {
                HStack(alignment: .firstTextBaseline, spacing: TrackRows.artistToDuration) {
                    if downloadMark {
                        InlineIcon(asset: "tabler-device-sd-card", textSize: subtitleSize).accessibilityLabel("Downloaded")
                    }
                    Text(line)
                        .lineLimit(1)
                }
                .font(RowText.subtitle.leading(leading))
                .foregroundStyle(Color.fgSecondary)
            }
            if showsDownloadInfo && !item.downloadInfo.isEmpty && !item.downloadFormat.isEmpty {
                Text(item.downloadFormat)
                    .font(RowText.subtitle.leading(leading))
                    .foregroundStyle(Color.fgSecondary)
                    .lineLimit(1)
            }
        }
    }
}

struct CollectionLink: View {
    let item: LibraryItem
    let kind: LibraryKind
    // A tap that asks first instead of opening the page (This Watch's downloads in Remote Mode, `ThisWatchTap`).
    var onTapInstead: (() -> Void)? = nil
    // The artist whose Appears On lists the album (`LibraryDestination.tracks`).
    var performerID = ""
    @Environment(\.openLibraryDestination) private var open
    @Environment(\.showsDownloadInfo) private var showsDownloadInfo

    private var row: some View {
        CoverRow(
            item: item,
            circular: kind == .artists,
            // A playlist's track count under its name, as in its page and the playlist menu.
            // Finamp: `lib/services/generate_subtitle.dart`, `generateSubtitle`
            subtitle: kind == .playlists ? FinampFormat.tracks(item.trackCount) : nil,
            // An artist's download mark sits on the line under its name, matching album and playlist cards; it gets
            // its own line, since an artist has no subtitle.
            downloadMark: marksDownload && (kind == .albums || kind == .playlists || kind == .artists),
            // A genre's download mark at the row's end.
            // Finamp: `lib/components/MusicScreen/item_collection_list_tile.dart`, `ItemCollectionListTile.build`
            favorite: item.liveFavorite,
            downloadSign: marksDownload && kind == .genres
        )
    }

    // Finamp marks downloads; not on the Downloads tab, where everything is.
    private var marksDownload: Bool { (item.downloaded || item.downloadLocked) && !showsDownloadInfo }

    var body: some View {
        row
        // A tap opens the page in the list's own stack; a long press does too (only tracks open a menu), and
        // downloading is done via the page's Download button.
        .card(.cover) {
            if let onTapInstead {
                onTapInstead()
            } else if !performerID.isEmpty {
                open(.tracks(item, type: kind.type, performerID: performerID))
            } else {
                open(.collection(item, kind: kind))
            }
        }
    }
}

// Finamp's artist chip: a rounded rectangle with the artist's image, if it has one, square on the left. The defaults
// are Finamp's own (theme text on 10% white); Playback passes the colours it draws over the cover.
// Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `_ArtistChipContent.build`
// The artist's picture always shows (Finamp's own "show artist chip image" setting doesn't reach the watch).
struct ArtistChip: View {
    let artist: LibraryItem
    // White, whatever Accent Colors does to text, so chips keep their neutral styling.
    var textColor = Color.white
    var background = Color.white.opacity(ArtistChips.fillOpacity)
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = ArtistChips.height
    @Environment(\.displayScale) private var displayScale
    var body: some View {
        let size = ArtworkStore.coverPixels(height * displayScale)
        let entry = ArtworkStore.shared.displayed(artist)
        HStack(spacing: 0) {
            if let image = entry.image(size) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: height, height: height)
                    .clipped()
                    // The chip's name says it.
                    .accessibilityHidden(true)
            }
            Text(artist.name)
                .font(.footnote)
                .foregroundStyle(textColor)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, ArtistChips.textPadding)
        }
        .frame(height: height)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: ArtistChips.cornerRadius))
        .task(id: artist.artworkTaskID + String(size)) {
            await ArtworkStore.shared.keep(artist, size: size)
        }
    }
}

// A track: title, artist and duration, and the playing bars while it plays (`TrackRows`).
// Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`
struct TrackRow: View {
    let track: LibraryItem
    // Plays the track as this list plays it; nil on placeholders. `onPlayed` runs once the phone accepts it.
    var play: (() async throws -> Void)? = nil
    var onPlayed: (() -> Void)? = nil
    // A tap that asks first instead of playing (This Watch's downloads in Remote Mode, `ThisWatchTap`).
    var onTapInstead: (() -> Void)? = nil
    // Off in the queue: its rows are entries still to play, and the playing song may be queued again.
    var marksPlaying = true

    @State private var store = NowPlayingStore.shared
    @State private var measuredCardInset: CGFloat = 0
    @Environment(\.showsDownloadInfo) private var showsDownloadInfo
    @Environment(\.fontResolutionContext) private var fontContext
    // The grey line's size, for the SD mark and the signs beside it.
    private var subtitleSize: CGFloat { TextSize.current(RowText.subtitleStyle, in: fontContext) }

    // Only what a row shows of now playing (`PlayingTrack`), so a new position or poll doesn't redraw every row.
    private var playingTrack: PlayingTrack { store.playingTrack }
    private var isPlaying: Bool { marksPlaying && playingTrack.hasTrack && playingTrack.id == track.id }
    // The playing track's card as Finamp's tile in the cover's theme (`PlayerScreenTheme`): its fill the cover's
    // primary at `Cards.playingFillOpacity`, its title the text colour with `TrackRows.playingTitleTint` of the cover's
    // secondary blended in, its bars the secondary; the plain card and text colour until the cover's colours are known.
    // Every row passes the fill, playing or not: the card fades its fill when this colour changes, so the playing fill
    // moves between two tracks of one cover without a fade.
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItem.build`, `TrackListItemTile.build`
    private var playingFill: Color? { playingTrack.coverPrimary.map { Color(argb: $0) } }
    private var playingSecondary: Color { playingTrack.coverSecondary.map { Color(argb: $0) } ?? Color.fgPrimary }
    private var playingTitle: Color {
        playingTrack.coverSecondary.map { Color.fgPrimary.blended(with: Color(argb: $0), share: TrackRows.playingTitleTint) }
            ?? Color.fgPrimary
    }

    private var showsBars: Bool { isPlaying && playingTrack.playing }
    // Measure the playing bars against this card so another row cannot change their inset. It can't loop: the inset
    // moves the text inside a full-width frame, so the card's content size it is measured from stays the same.
    private var barsInset: CGFloat {
        let inset = TrackRows.barsInsetRange.contains(measuredCardInset) ? measuredCardInset : TrackRows.barsFallbackInset
        return inset - TrackRows.barsGap
    }
    // Against the title's size, so they follow Text Size.
    private var barsHeight: CGFloat { TextSize.current(RowText.titleStyle, in: fontContext) * TrackRows.barsHeightScale }

    private var titleFont: Font { RowText.title }

    private var text: some View {
        // The signs (`RowSigns`) sit vertically centred in the card's height on every card, matching multi-line
        // Downloads cards.
        HStack(alignment: .center, spacing: TrackRows.artistToDuration) {
            VStack(alignment: .leading, spacing: TrackRows.titleToSubtitle) {
                Text(track.name)
                    .font(titleFont)
                    .foregroundStyle(isPlaying ? playingTitle : Color.fgPrimary)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: TrackRows.artistToDuration) {
                    if track.onDevice && !showsDownloadInfo {
                        InlineIcon(asset: "tabler-device-sd-card", textSize: subtitleSize)
                            .accessibilityLabel("Downloaded")
                    }
                    Text(showsDownloadInfo && !track.downloadInfo.isEmpty ? track.downloadInfo : track.subtitle)
                        .lineLimit(1)
                }
                if showsDownloadInfo && !track.downloadInfo.isEmpty && !track.downloadFormat.isEmpty {
                    Text(track.downloadFormat)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A favourite's heart and the time: grey like the SD card, signs and not buttons (the playing track's
            // heart, on Playback, is the one to tap).
            RowSigns(favorite: track.liveFavorite, duration: track.duration,
                     iconSize: subtitleSize * TrackRows.downloadedMarkScale)
        }
        .font(RowText.subtitle)
        .foregroundStyle(Color.fgSecondary)
        // Finamp's playing indicator while the track plays: the bars reach a little into the row's margin, and the
        // title and artist move right to make room, on this row only.
        .padding(.leading, showsBars ? PlayingBars.width(barsHeight) - barsInset + TrackRows.barsGap : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            if showsBars {
                PlayingBars(color: playingSecondary, height: barsHeight)
                    .offset(x: -barsInset)
            }
        }
    }

    // The whole card is the button.
    var body: some View {
        text
        .card(
            .listRow(playing: isPlaying, playingColor: playingFill),
            listRowContentInset: $measuredCardInset,
            onTap: onTapInstead ?? play.map { play -> () -> Void in
                { Task { await playThenShowPlayback(onPlayed ?? {}, play) } }
            }
        )
        // A long press opens the track's menu (Features/TrackMenu), with Add to Queue in it.
        .trackMenuOnLongPress(track, enabled: play != nil)
        // Queue and track rows have no CoverView to start the palette lane.
        .task(id: track.artworkTaskID) {
            await ArtworkStore.shared.keep(track, size: ArtworkStore.screenPixels, colorsOnly: true)
        }
    }
}

// A card's signs at its trailing end, in one column: a favourite's heart, then a download mark,
// then a track's time. The column is as wide as its widest sign (the time, when there is one), each sign centred in it,
// and the column sits in the middle of the card's height (the card's row centres it). Only a favourite has a heart: an
// empty outline meant nothing where it can't be tapped. Signs, not buttons; nothing at all when there are none. The time takes the row's text size; the icons
// `iconSize`.
struct RowSigns: View {
    var favorite = false
    var downloaded = false
    var duration: Double = 0
    let iconSize: CGFloat

    var body: some View {
        if favorite || downloaded || duration > 0 {
            VStack(alignment: .center, spacing: TrackRows.titleToSubtitle) {
                if favorite {
                    Image("tabler-heart-filled")
                        .icon(iconSize)
                        .accessibilityLabel("Favorite")
                }
                if downloaded {
                    Image("tabler-device-sd-card")
                        .icon(iconSize)
                        .accessibilityLabel("Downloaded")
                }
                if duration > 0 {
                    // Never wraps or shortens; the row's other text is cut instead.
                    Text(FinampFormat.duration(duration, padded: false))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .fixedSize()
            .foregroundStyle(Color.fgSecondary)
        }
    }
}

// Finamp's album chip: the album's name in the artist chip's style (size, font, fill, corners), without a picture.
// Finamp: `lib/components/PlayerScreen/album_chip.dart`, `_AlbumChipContent.build`
struct AlbumChip: View {
    let name: String
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = ArtistChips.height

    var body: some View {
        // Finamp: `lib/components/PlayerScreen/album_chip.dart`, `_AlbumChipContent.build`
        Text(name.isEmpty ? String(localized: "No Album") : name)
            .font(.footnote)
            // White, as the artist chip's (not touched by Accent Colors).
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, ArtistChips.albumTextPadding)
            .frame(height: height)
            .background(Color.white.opacity(ArtistChips.fillOpacity))
            .clipShape(RoundedRectangle(cornerRadius: ArtistChips.cornerRadius))
    }
}

// Finamp: `lib/components/PlayerScreen/genre_chip.dart`, `GenreIconAndText.build`
// Finamp: `lib/components/PlayerScreen/genre_chip.dart`, `_GenreChipContent._handleGenreTap`
// On album and artist pages and in their item menus (and a track's), the genre strip sits beside the cover as a plain
// stat line below the other stats. The chips scroll when they don't fit; with none, Finamp's plain
// "No Genres" text beside the icon.
@MainActor @ViewBuilder func genreStrip(_ genres: [LibraryItem],
                                        open: @escaping (LibraryDestination) -> Void) -> some View {
    if !genres.isEmpty {
        // Finamp's genre icon stays at the leading edge. Only the chips beside it move, so the icon keeps
        // the same alignment as the track count and release date even on a narrow watch.
        let line = StatLine(symbol: "tabler-color-swatch",
                            text: genres.count == 1 ? String(localized: "Genre") : String(localized: "Genres"),
                            genres: genres) { open(.genre($0)) }
        line.touchOwner()
    } else {
        // Finamp: `lib/components/PlayerScreen/genre_chip.dart`, `GenreIconAndText.build`
        StatLine(symbol: "tabler-color-swatch", text: String(localized: "No Genres"))
    }
}

// A page header's artists (an album, the queue): their chips in one scrolling line, each opening its artist.
// Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `ArtistChips.build`
struct ArtistChipsLine: View {
    let artists: [LibraryItem]
    var genres = false
    // The sides each chip takes touches past its edge (`touchMargin`), but never towards its neighbours (`inLine`).
    var touchEdges: Edge.Set = .all
    let open: (LibraryItem) -> Void

    // As Finamp's line: each artist once by ID, in its own order; without any, one "Unknown Artist" chip.
    // Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `ArtistChips.build`
    private var shown: [LibraryItem] {
        var seen = Set<String>()
        return artists.filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        let artists = genres ? self.artists : shown
        if !artists.isEmpty {
            // Plain buttons take only their chip's tap (a NavigationLink here would make the entire header row
            // tappable).
            Marquee {
                HStack(spacing: PageHeader.artistChipSpacing) {
                    ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
                        Button { open(artist) } label: {
                            Group {
                                if genres { AlbumChip(name: artist.name) }
                                else { ArtistChip(artist: artist) }
                            }
                            .touchMargin(touchEdges.inLine(at: index, of: artists.count))
                        }
                            .buttonStyle(.plain)
                            .accessibilityLabel(genres ? Text("Genre \(artist.name)") : Text("Artist \(artist.name)"))
                    }
                }
            }
        } else {
            Marquee {
                AlbumChip(name: String(localized: "Unknown Artist"))
            }
        }
    }
}

// Finamp's playing indicator (its mini_music_visualizer): three bottom-aligned bars, 4 × 15 with radius 2 in Finamp
// (scaled to the row's text here), each bouncing between 2 and full height with the bounce-out curve, back and forth,
// over 0.9, 0.8 and 0.7 s. Still while the watch is dimmed, and with Reduce Motion on, as the scrolling text.
// Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`
struct PlayingBars: View {
    let color: Color
    let height: CGFloat
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // The three bars and the two gaps between them
    static func width(_ height: CGFloat) -> CGFloat { height * TrackRows.barWidthShare * 4 }

    var body: some View {
        let barWidth = height * TrackRows.barWidthShare
        let animating = scenePhase == .active && !reduceMotion
        Group {
            if animating {
                // 30 fps halves bar animation redraws on weaker watches while staying smooth at watch scale.
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { context in
                    bars(at: context.date.timeIntervalSinceReferenceDate, barWidth: barWidth)
                }
            } else {
                bars(at: 0, barWidth: barWidth)
            }
        }
        .accessibilityLabel("Playing")
    }

    private func bars(at time: TimeInterval, barWidth: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: barWidth / 2) {
            ForEach(0..<3, id: \.self) { index in
                let duration = TrackRows.barDurations[index]
                let phase = time.truncatingRemainder(dividingBy: 2 * duration) / duration
                let barHeight = TrackRows.barMinHeight + (height - TrackRows.barMinHeight) * Self.bounceOut(phase <= 1 ? phase : 2 - phase)
                RoundedRectangle(cornerRadius: min(barWidth / 2, barHeight / 2))
                    .fill(color)
                    .frame(width: barWidth, height: barHeight)
            }
        }
        .frame(height: height, alignment: .bottom)
    }

    // Flutter's Curves.bounceOut
    private static func bounceOut(_ x: Double) -> Double {
        var t = x
        if t < 1 / 2.75 { return 7.5625 * t * t }
        if t < 2 / 2.75 { t -= 1.5 / 2.75; return 7.5625 * t * t + 0.75 }
        if t < 2.5 / 2.75 { t -= 2.25 / 2.75; return 7.5625 * t * t + 0.9375 }
        t -= 2.625 / 2.75
        return 7.5625 * t * t + 0.984375
    }
}
