import SwiftUI

// A track's menu, opened by a long press on a track's card: a compact version of Finamp's track
// menu, for tracks only. Over the track's blurred cover, the page header every album page has, on Finamp's dark header
// card: the cover flush on its leading edge, beside it the artist chips, the album chip and the genres; then one strip
// with Play, Add to Queue and Download. The artist and album chips live here instead of on the queue page.
// Finamp: `lib/menus/track_menu.dart`, `_TrackMenuState.menu`, `lib/menus/components/menu_item_info_header.dart`,
// `TrackInfo.build`
// (album chip, artist chips, genres)

// One opening: the track, and the opener of the pages of the list it came from (its chips open there).
struct TrackMenuRequest: Identifiable {
    let id = UUID()
    let track: LibraryItem
    let open: (LibraryDestination) -> Void
}

extension EnvironmentValues {
    // Opens a track's menu from the nearest `trackMenuHost`; nil where none is.
    @Entry var openTrackMenu: ((TrackMenuRequest) -> Void)? = nil
}

extension View {
    // Presents track menus over this view (the app's pages, the queue sheet); `onPlay` runs once the menu's Play has
    // started the track (to show Playback, or to close the queue onto it).
    func trackMenuHost(onPlay: @escaping () -> Void) -> some View { modifier(TrackMenuHost(onPlay: onPlay)) }

    // A long press on this track's card opens its menu (the card's `cardLongPress`). `enabled` false for a placeholder.
    func trackMenuOnLongPress(_ track: LibraryItem, enabled: Bool = true) -> some View {
        modifier(TrackMenuOnLongPress(track: track, enabled: enabled))
    }
}

private struct TrackMenuOnLongPress: ViewModifier {
    let track: LibraryItem
    let enabled: Bool
    @Environment(\.openTrackMenu) private var openMenu
    @Environment(\.openLibraryDestination) private var open

    func body(content: Content) -> some View {
        content.environment(\.cardLongPress, enabled ? openMenu.map { openMenu in
            {
                Haptics.click()
                openMenu(TrackMenuRequest(track: track, open: open))
            }
        } : nil)
    }
}

private struct TrackMenuHost: ViewModifier {
    let onPlay: () -> Void
    @State private var request: TrackMenuRequest?

    func body(content: Content) -> some View {
        content
            .environment(\.openTrackMenu) { request = $0 }
            .sheet(item: $request) { request in
                NavigationStack {
                    TrackMenu(request: request, onPlay: onPlay)
                }
                // A sheet's cards don't report the page's row edge (`reportsListRowEdge`).
                .environment(\.reportsListRowEdge, false)
                .watchSheetChrome()
            }
    }
}

private struct TrackMenu: View {
    let request: TrackMenuRequest
    let onPlay: () -> Void
    @Environment(\.dismiss) private var dismiss
    // The track's artists, album and genres, from the phone (`item`); the row's own fields until then.
    @State private var details: LibraryItem?
    // The details couldn't be had: the header shows what the row knew rather than its placeholder for good.
    @State private var detailsFailed = false

    private var track: LibraryItem { details ?? request.track }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: PageHeader.spacing) {
                card
                actions
            }
            .clearListRow()
        }
        .cardList()
        .navigationTitle(track.name)
        // White, not the accent, as the queue's title.
        .toolbarForegroundStyle(.white, for: .navigationBar)
        .presentationBackground { BlurredCover(track: track) }
        .accentResumed()
        .task {
            do {
                details = try await PhoneConnection.shared.item(request.track.id)
            } catch {
                if !(error is CancellationError) { detailsFailed = true }
            }
        }
        // The menu's colours and cover ahead of the list behind it.
        .task(id: track.artworkTaskID) {
            await ArtworkStore.shared.keep(track, size: ArtworkStore.screenPixels, colorsOnly: true)
        }
    }

    // The album page's header on Finamp's dark header card, matching Finamp's item menu: the cover flush on the card's
    // leading edge, with the artists, album and genres beside it.
    // Finamp: `lib/menus/components/menu_item_info_header.dart`, `_getGenericMenuInfo`, `ArtistInfo.build`
    private var card: some View {
        PageCoverRow {
            CoverView(item: track, square: true)
                .opensFullCover(track)
        } info: {
            info.padding(.trailing, ItemMenuLayout.coverToText)
        }
        .itemMenuCard()
    }

    // Beside the cover, as on an album page: the artists, the album, the genres.
    // Finamp: `lib/menus/components/menu_item_info_header.dart`, `TrackInfo.build` (artist chips, album chip, genres)
    private var info: some View {
        VStack(alignment: .leading, spacing: PageHeader.statSpacing) {
            ArtistChipsLine(artists: track.headerArtists) { open(.artistAlbums($0)) }
                .touchOwner()
            if !track.album.isEmpty {
                Marquee {
                    Button { if let album { open(album) } } label: {
                        AlbumChip(name: track.album).touchMargin()
                    }
                    .buttonStyle(.plain)
                    .disabled(album == nil)
                    .accessibilityLabel("Album \(track.album)")
                }
            }
            genreStrip(track.genreItems, open: open)
        }
        .loadedFromPhone(details != nil || detailsFailed)
    }

    // Finamp: `lib/menus/components/playbackActions/playback_actions.dart`, `getPlaybackActionPages` (Play),
    // `AddToQueuePlaybackAction.build` (Add to Queue)
    private var actions: some View {
        ButtonStrip {
            // Finamp: `lib/l10n/app_en.arb`, `playButtonLabel`
            // Labels may wrap onto a second line.
            LabeledIconButton(title: "Play", systemImage: "tabler-player-play", titleLines: 2) {
                await playThenShowPlayback({ dismiss(); onPlay() }) { try await PhoneConnection.shared.playMenuItem(track.id) }
            }
            if !WatchMode.shared.isOn {
                LabeledIconButton(title: "Add to Queue", systemImage: "tabler-playlist", titleLines: 2) {
                    // As Play: the menu closes once it worked; a failure's message shows over it.
                    if await addToQueue(track) { dismiss() }
                }
            }
            WatchDownloadButton(item: track, itemType: "track", titleLines: 2)
        }
        // White, whatever Accent Colors does to text.
        .environment(\.pageButtonColor, .white)
    }

    // The track's album page, as Playback's album chip opens it.
    // Finamp: `lib/components/PlayerScreen/album_chip.dart`, `_AlbumChipContent.build`
    private var album: LibraryDestination? {
        guard !track.albumID.isEmpty else { return nil }
        return .tracks(LibraryItem(id: track.albumID, name: track.album, subtitle: "", artworkKey: track.artworkKey,
                                   needsDetails: true, blurHash: track.blurHash), type: "albums")
    }

    // A chip's page opens in the list the menu came from, once the menu has gone.
    private func open(_ destination: LibraryDestination) {
        dismiss()
        request.open(destination)
    }
}
