import SwiftUI
import WatchKit

// Finamp: `lib/screens/player_screen.dart`, `_PlayerScreenContent.build`
struct PlaybackPage: View {
    let isActive: Bool
    // Counts playback started from another page (`ContentView.showPlayer`): each one closes whatever page Playback had
    // open, so the player shows what was just started. Coming here by swiping leaves the open page as it was.
    let playStarted: Int
    // The queue's "From" All Tracks: the Tracks tab, once the queue has closed.
    let onShowTracks: () -> Void
    @State private var showTracksAfterQueue = false

    @State private var store = NowPlayingStore.shared
    @State private var showOutput = false
    @State private var startHint = TouchHint<Bool>()
    @State private var showQueue = false
    // The bar's position (0…1) while it's being dragged.
    @State private var scrub: Double?
    // The cover shade's middle (`PlaybackLayout.coverShadeStops`): the bottom of the title's line on the screen. The
    // shade takes no part in the layout, so this can't loop.
    @State private var shadeMiddle: CGFloat = 0.5
    // Finamp's "Use High Contrast Colors": the darker cover shade.
    // Finamp: `lib/services/theme_provider.dart`, `colorSchemeFromRawTheme`
    private var highContrast: Bool { WatchSettings.shared.highContrast }
    @State private var showVolume = false
    @State private var hideVolume: Task<Void, Never>?

    @Environment(\.fontResolutionContext) private var fontContext
    // The track menu's host over the pages (`ContentView`).
    @Environment(\.openTrackMenu) private var openTrackMenu
    private var titleSize: CGFloat { TextSize.current(.title3, in: fontContext) * PlaybackLayout.titleScale }
    @ScaledMetric(relativeTo: .caption2) private var smallSize = SmallText.atLarge

    private var nowPlaying: NowPlaying { store.nowPlaying }
    // Playback's own screen is what shows: not another page, nor the Output sheet, the queue or a page pushed over it.
    private var onScreen: Bool { isActive && !showOutput && !showQueue && path.isEmpty }

    @State private var path: [LibraryDestination] = []
    // The queue sheet's own pages (an artist, the album), so Back from them returns to the queue.
    @State private var queuePath: [LibraryDestination] = []

    var body: some View {
        // Playback's own screen has buttons on both sides (clock centred); pages opened from it say where theirs is.
        LibraryNavigationStack(path: $path) {
            page
                // The page as it slides to another tab, its cover and chips together (`ChipCoverBlur`); inside the
                // stack, where the chips can see it.
                .coordinateSpace(.named(PlaybackLayout.pageSpace))
                .libraryDestinations(onPlay: { path = [] })
                .onChange(of: playStarted) { path = [] }
                // A page opened from Playback, or in the queue sheet, belongs to the account or source before.
                .onChange(of: AccountStore.shared.source) {
                    path = []
                    queuePath = []
                }
                .themedBackground()
        }
        // Attach sheets to the stack: page redraws on playback updates would present them again.
        // Finamp's background instead of watchOS's own sheet background.
        .sheet(isPresented: $showOutput) {
            OutputSheet()
                // Its two top buttons centre the clock, as on Playback: the status sign goes under it.
                .watchSheetChrome(appBackground: true)
        }
        .sheet(isPresented: $showQueue, onDismiss: {
            queuePath = []
            if showTracksAfterQueue {
                showTracksAfterQueue = false
                onShowTracks()
            }
        }) {
            LibraryNavigationStack(path: $queuePath) {
                QueueView(onOpenSource: openQueueSource)
                // Playing something from a page opened here closes the queue onto Playback.
                .libraryDestinations(onPlay: { showQueue = false })
            }
                // A queue track's menu, over the queue; its Play closes the queue onto Playback.
                .trackMenuHost(onPlay: { showQueue = false })
                // Filter & Sort and the other library sheets of a page opened from the queue, as the pages' own at the
                // root (`ContentView`).
                .librarySheetHost()
                .watchSheetChrome()
                // A sheet's list doesn't set the card edge the pages read, as the other sheets' (`reportsListRowEdge`).
                .environment(\.reportsListRowEdge, false)
                // The playing track's cover blurred behind the queue, as the item menu has its; it follows the track.
                .presentationBackground { BlurredCover(track: NowPlayingStore.shared.nowPlaying.trackItem) }
        }
    }

    // Open from the push immediately. The destination fills in its header beside the rows.
    // Finamp: `lib/components/PlayerScreen/queue_source_helper.dart`, `navigateToSource`
    private func openQueueSource() {
        if nowPlaying.fromAllTracks {
            showTracksAfterQueue = true
            showQueue = false
            return
        }
        let id = nowPlaying.queueSourceID
        guard !id.isEmpty, let kind = LibraryKind(rawValue: nowPlaying.queueSourceType) else { return }
        let item = LibraryItem(id: id, name: nowPlaying.queueSource, subtitle: "", artworkKey: "", needsDetails: true)
        queuePath = LibraryPath.opening(.collection(item, kind: kind), in: queuePath)
    }

    private var page: some View {
        ZStack {
            background
                .allowsHitTesting(false)
            // The crown sets the volume with or without a track, as in the Output sheet: one container takes it, so a
            // track starting or ending keeps the crown where it is.
            ZStack {
                if nowPlaying.hasTrack {
                    controls
                } else {
                    VStack(spacing: StatusPages.spacing) {
                        StatusIcon(asset: "tabler-music", style: .largeTitle)
                        Text("Nothing playing")
                            .font(.headline)
                        // Watch Mode: a first turn of the crown with nothing playing says the volume shows once playback
                        // starts (the watch can't read its volume before), here for a moment (`TouchHints`).
                        Text(startHint.isShown ? "Start playback to see the volume" : "Pick something on the other pages")
                            .font(.caption2)
                            .foregroundStyle(Color.fgSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .scenePadding(.horizontal)
                }
            }
            .onChange(of: DeviceVolume.shared.changing) { _, turning in
                guard turning, WatchMode.shared.isOn, !nowPlaying.hasTrack, isActive else { return }
                startHint.show(true)
            }
            .touchHint($startHint)
            // Not while the Output sheet, the queue or a pushed page covers it: that one's own crown (or its list)
            // takes it, and two of watchOS's volume controls would each take the crown back.
            .phoneVolumeCrown(enabled: onScreen) {
                if !showVolume { showVolume = true }
                hideVolume?.cancel()
                hideVolume = Task {
                    try? await Task.sleep(for: .seconds(PlaybackLayout.volumeLineShownFor))
                    if !Task.isCancelled { showVolume = false }
                }
            }
        }
        // The background absorbs stray taps.
        .touchOwner()
        // Toolbar items on both sides make watchOS centre the clock.
        // A top-right button: the status sign finds the clock centred (`TopBarKey`).
        .topBarTrailingButton()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showOutput = true
                } label: {
                    UpperIcon(systemName: "hifispeaker", color: controlTint)
                }
                .upperButtonStyle()
                .accessibilityLabel("Output and Volume")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showQueue = true
                } label: {
                    UpperIcon(systemName: "list.bullet", color: controlTint)
                }
                .upperButtonStyle()
                .accessibilityLabel("Queue")
                .disabled(!nowPlaying.hasTrack)
            }
        }
        .task(id: nowPlaying.trackItem.artworkTaskID + String(isActive)) {
            guard isActive else { return }
            await ArtworkStore.shared.keep(nowPlaying.trackItem, size: ArtworkStore.screenPixels)
        }
        .task(id: isActive ? nowPlaying.upNext.map(\.artworkTaskID) : []) {
            guard isActive else { return }
            for next in nowPlaying.upNext {
                ArtworkStore.shared.show(next, size: ArtworkStore.screenPixels, priority: .ahead)
            }
        }
        .onChange(of: isActive, initial: true) { _, active in
            // Resting: no ticking or polling while dimmed, wrist down or on another page.
            WatchLog.fine(active ? "playback awake" : "playback resting")
            if active {
                Task { try? await PhoneConnection.shared.refreshNowPlaying() }
            }
        }
        // Pushes are the normal path; if none arrive, ask, so the page can't go stale while it's on screen
        .task(id: isActive) {
            guard isActive else { return }
            let every = ConnectionPolicy.Playback.refreshEvery
            while !Task.isCancelled {
                // Cancelled when the page rests: no request on the way out.
                do { try await Task.sleep(for: .seconds(every)) } catch { return }
                if Date.now.timeIntervalSince(store.receivedAt) >= every {
                    try? await PhoneConnection.shared.refreshNowPlaying()
                }
            }
        }
    }

    private var shownArtwork: UIImage? {
        ArtworkStore.shared.displayed(nowPlaying.trackItem).image(ArtworkStore.screenPixels)
    }

    @ViewBuilder
    // Finamp: `lib/screens/blurred_player_screen_background.dart`, `BlurredPlayerScreenBackground.placeholderBuilder`
    private var background: some View {
        if let artwork = shownArtwork {
            ShadedCover(artwork: artwork, shadeMiddle: shadeMiddle, highContrast: highContrast)
                .animation(.easeIn(duration: Covers.fadeIn), value: artwork)
                .ignoresSafeArea()
        } else {
            // No cover: the page's own background, as Finamp's player draws nothing behind it then.
            // Finamp: `lib/screens/blurred_player_screen_background.dart`,
            // `BlurredPlayerScreenBackground.placeholderBuilder`
            Color.appBackground
            .ignoresSafeArea()
        }
    }

    // One rule for every watch and text size: the gaps shrink (`PlaybackLayout.gapMax` to `gapMin`) when the screen is
    // short, and when even that doesn't fit, the feature chips are dropped first and the gaps stay at their smallest.
    // Finamp: `lib/screens/player_screen.dart`, `PlayerHideableController.verticalHideOrder`
    private var controls: some View {
        ViewThatFits(in: .vertical) {
            controlsStack(showChips: true)
            controlsStack(showChips: false)
        }
        // Not a list: watchOS's margin, in line with the top buttons.
        .scenePadding(.horizontal)
        // White text over the darkened cover, whatever the accent
        .foregroundStyle(.white)
        .padding(.bottom, PlaybackLayout.bottomGap)
        .ignoresSafeArea(edges: .bottom)
    }

    // The dot moves at once and stays there until the phone shows the seek applied (`NowPlayingStore.seek`).
    private func seek(toFraction fraction: Double) {
        scrub = nil
        store.seek(to: fraction * nowPlaying.duration)
    }

    // When the chips had to go, the screen is tight: every gap stays at its smallest, the gap above the Play button
    // too, and the room the chips leave goes above the title, so no gap grows back while the others are squeezed.
    // `share`: this gap against the others (`PlaybackLayout.timesToControlsShare`).
    @ViewBuilder
    private func gap(tight: Bool, share: CGFloat = 1) -> some View {
        if tight {
            Spacer(minLength: PlaybackLayout.gapMin * share).frame(height: PlaybackLayout.gapMin * share)
        } else {
            Spacer(minLength: PlaybackLayout.gapMin * share).frame(maxHeight: PlaybackLayout.gapMax * share)
        }
    }

    // `PlaybackLayout.heartToChip`
    @ScaledMetric(relativeTo: .footnote) private var heartSize = ArtistChips.height * PlaybackLayout.heartToChip

    // Finamp: `lib/components/PlayerScreen/track_name_content.dart`, `TrackNameContent.getContent`
    private var heartButton: some View {
        FavoriteHeart(filled: nowPlaying.favorite, size: heartSize)
            .foregroundStyle(controlTint)
            .inkHaloCentre()
            .touchMargin()
            .trackHeart { store.toggleFavorite() }
            // Finamp keeps the hearts: Watch Mode shows them only.
            .disabled(WatchMode.shared.isOn)
            .accessibilityLabel(FavoriteHeart.label(nowPlaying.favorite))
    }

    // Finamp: `lib/components/PlayerScreen/track_name_content.dart`, `TrackNameContent.getContent`,
    // `lib/components/PlayerScreen/progress_slider.dart`, `_ProgressSliderDuration.build`,
    // `lib/components/PlayerScreen/player_buttons.dart`, `PlayerButtons.build`
    private func controlsStack(showChips: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            // Title and artist are direct members of this stack, so their gap and the next one share space evenly.
            Marquee {
                Text(nowPlaying.title)
                    .font(.system(size: titleSize, weight: PlaybackLayout.titleWeight))
                    .lineLimit(1)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                shadeMiddle = $0 / Margins.screenSize.height
            }
            // A long press on the title opens the playing track's menu, with Finamp's ink, as a long press on a track
            // card or on the queue's playing bar does; its chips open their pages here. A tap does nothing.
            .inkPress(cornerRadius: Cards.trackCornerRadius, insets: EdgeInsets(), onTap: nil,
                      onLongPress: openTrackMenu.map { openMenu in
                          {
                              Haptics.click()
                              openMenu(TrackMenuRequest(track: nowPlaying.trackItem,
                                                        open: { path = LibraryPath.opening($0, in: path) }))
                          }
                      })
            gap(tight: !showChips)
            // The artist row (`PlaybackLayout.artistToHeart`).
            HStack(spacing: PlaybackLayout.artistToHeart) {
                artistLine
                    .frame(maxWidth: .infinity, alignment: .leading)
                heartButton
            }

            gap(tight: !showChips)
            // Finamp's player order: feature chips, then the bar, then the times under it.
            VStack(spacing: PlaybackLayout.chipsToBar) {
                // The volume line takes the place and size of a row that is already there: the chips, or without
                // them the times. A row of its own lifted the title and the artist chips, and even in the layout
                // without chips it changed how `ViewThatFits` shares out the gaps of the one shown.
                let chipsRow = showChips && showTrackInfo
                    && (shortChips ? !nowPlaying.shortChips.isEmpty : !nowPlaying.features.isEmpty)
                if chipsRow {
                    Group {
                        if shortChips { shortFeatureChips } else { featureChips }
                    }
                    .opacity(showVolume ? 0 : 1)
                    .overlay {
                        if showVolume { PlaybackVolumeLabel(size: smallSize) }
                    }
                }
                // Ticks every second only while the times and the bar move: Playback's own screen shows (the watch
                // raised, no sheet or page over it) and the track advances. Paused, its position stays where it is.
                // A change of either starts a new timeline, which draws at once.
                TimelineView(.periodic(from: .now, by: onScreen && nowPlaying.advancing ? 1 : 60)) { context in
                    // While dragging, the times show where the release will seek to, as in Finamp.
                    let position = scrub.map { $0 * nowPlaying.duration } ?? nowPlaying.position(at: context.date)
                    // Finamp's "Allow Seeking on Media Notification" is about the phone's notification, not this bar.
                    let canSeek = nowPlaying.duration > 0
                    ProgressLine(
                        fraction: nowPlaying.duration > 0 ? position / nowPlaying.duration : 0,
                        duration: nowPlaying.duration,
                        dragging: scrub != nil,
                        onScrub: canSeek ? { scrub = $0 } : nil,
                        onSeek: canSeek ? { seek(toFraction: $0) } : nil,
                        tint: controlTint
                    ) {
                        HStack {
                            // As Finamp's player: both rounded to the second, then subtracted, with leading zeros.
                            // Finamp: `lib/components/PlayerScreen/progress_slider.dart`,
                            // `_ProgressSliderDuration.build`
                            Text(FinampFormat.duration(position.rounded()))
                            Spacer(minLength: 0)
                            Text("-" + FinampFormat.duration(nowPlaying.duration.rounded() - position.rounded()))
                        }
                        .font(.system(size: smallSize).monospacedDigit())
                        .foregroundStyle(.white.opacity(PlaybackLayout.textOpacity))
                        .opacity(showVolume && !chipsRow ? 0 : 1)
                        .overlay {
                            if showVolume && !chipsRow { PlaybackVolumeLabel(size: smallSize) }
                        }
                    }
                    // A new track ends a drag begun on the one before, so its release can't seek the new one.
                    .id(nowPlaying.queueEntryID)
                    .onChange(of: nowPlaying.queueEntryID) { scrub = nil }
                }
            }

            gap(tight: !showChips, share: PlaybackLayout.timesToControlsShare)
            // Flexible gaps let transport controls fit on 40 mm watches.
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                transportButton("tabler-player-skip-back", label: "Previous", action: "previous")
                Spacer(minLength: 0).frame(maxWidth: PlaybackLayout.transportGapMax)
                Button {
                    store.togglePlayback()
                } label: {
                    Image(nowPlaying.showsPause ? "tabler-player-pause" : "tabler-player-play")
                        .icon(PlaybackLayout.playIconSize)
                        .foregroundStyle(controlTint)
                        // Finamp's drop shadow on its player's icons: its colour at 25 %, 2 down, blurred 2.
                        // Finamp: `lib/components/PlayerScreen/player_buttons.dart`,
                        // `_RoundedIconButton._addDropShadow`
                        .shadow(color: controlTint.opacity(0.25), radius: 1, x: 0, y: 2)
                        .frame(width: PlaybackLayout.playSize, height: PlaybackLayout.playSize)
                        .background(
                            controlTint.opacity(PlaybackLayout.playFillOpacity),
                            in: RoundedRectangle(cornerRadius: PlaybackLayout.playCornerRadius, style: .continuous)
                        )
                        .overlay {
                            // Not under a sheet, where it kept running behind the queue's own ring.
                            if onScreen {
                                FadeRing(nowPlaying: nowPlaying, color: controlTint.opacity(PlaybackLayout.fadeRingOpacity),
                                         cornerRadius: PlaybackLayout.playCornerRadius, lineWidth: PlaybackLayout.fadeRingWidth)
                            }
                        }
                        .touchMargin()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(nowPlaying.showsPause ? String(localized: "Pause") : String(localized: "Play"))
                .doubleTapPlays(onScreen)
                Spacer(minLength: 0).frame(maxWidth: PlaybackLayout.transportGapMax)
                transportButton("tabler-player-skip-forward", label: "Next", action: "next")
                Spacer(minLength: 0)
            }
        }
        .touchOwner()
    }

    // Finamp's feature chips have no background: light text, spaced as Finamp's chip padding and spacing add up.
    // One line that scrolls when it doesn't fit, as Finamp's chip row scrolls sideways.
    // Finamp: `lib/components/PlayerScreen/feature_chips.dart`, `FeatureChips.build`
    private var featureChips: some View {
        Marquee(centered: true) {
            HStack(spacing: PlaybackLayout.chipGap) {
                ForEach(Array(nowPlaying.features.enumerated()), id: \.offset) { _, feature in
                    if feature == "E" {
                        Image("tabler-explicit")
                            .icon(smallSize + PlaybackLayout.chipIconGrowth)
                            .accessibilityLabel("Explicit")
                    } else {
                        Text(feature)
                    }
                }
            }
            .font(.system(size: smallSize, weight: .light))
            .foregroundStyle(.white.opacity(PlaybackLayout.textOpacity))
        }
    }

    // Settings → Advanced Track Info (`TrackInfo`): the chips, or with Short Track Info only the explicit icon, the play
    // count, how the track plays (Finamp's icon) and codec@bitrate as in "OPUS@128", in the order of Finamp's chips.
    @AppStorage(TrackInfo.showKey) private var showTrackInfo = TrackInfo.showDefault
    @AppStorage(TrackInfo.shortKey) private var shortChips = TrackInfo.shortDefault

    // One rule for every watch and text size, as the controls' gaps: the gaps between chips shrink (`chipGap` to
    // `chipGapMin`) when the line is short of room, and when even that doesn't fit, the line scrolls like the full chips.
    private var shortFeatureChips: some View {
        ViewThatFits(in: .horizontal) {
            shortChipsRow(flexible: true)
            Marquee(centered: true) { shortChipsRow(flexible: false) }
        }
        .font(.system(size: smallSize, weight: .light))
        .foregroundStyle(.white.opacity(PlaybackLayout.textOpacity))
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    private func shortChipsRow(flexible: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(nowPlaying.shortChips.enumerated()), id: \.offset) { index, chip in
                if index > 0 {
                    if flexible {
                        Spacer(minLength: PlaybackLayout.chipGapMin).frame(maxWidth: PlaybackLayout.chipGap)
                    } else {
                        Color.clear.frame(width: PlaybackLayout.chipGap)
                    }
                }
                switch chip {
                case .explicit:
                    chipIcon("tabler-explicit").accessibilityLabel("Explicit")
                case .plays(let text), .format(let text):
                    Text(verbatim: text).fixedSize()
                case .mode(let mode):
                    if let icon = Self.modeIcons[mode] {
                        chipIcon(icon.asset).accessibilityLabel(Text(icon.label))
                    }
                }
            }
        }
    }

    // How the track plays, with the icons Finamp's developers chose: cloud, SD card, compress.
    // Finamp: `lib/components/PlayerScreen/feature_chips.dart`, `FeatureState.features`
    private static let modeIcons: [String: (asset: String, label: LocalizedStringKey)] = [
        "direct": ("tabler-cloud", "Direct Playing"),
        "local": ("tabler-device-sd-card", "Local"),
        "transcoding": ("material-compress", "Transcoding"),
    ]

    private func chipIcon(_ asset: String) -> some View {
        Image(asset)
            .icon(smallSize + PlaybackLayout.shortChipIconGrowth)
    }

    // The controls in the cover's colour, as in Finamp's player.
    // Finamp: `lib/extensions/color_extensions.dart`, `WithColorScheme.withColorScheme`
    private var controlTint: Color { nowPlaying.coverColor ?? .white }

    private func transportButton(_ image: String, label: LocalizedStringKey, action: String) -> some View {
        Button {
            Task { await PhoneMessage.attempt { try await PhoneConnection.shared.control(action) } }
        } label: {
            Image(image)
                .icon(PlaybackLayout.skipIconSize)
                .foregroundStyle(controlTint)
                .touchMargin()
                .frame(maxWidth: PlaybackLayout.skipMaxWidth)
                .frame(height: PlaybackLayout.playSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    // Finamp: `lib/components/PlayerScreen/artist_chip.dart`, `ArtistChips.build`
    private var artistLine: some View {
        if nowPlaying.artists.isEmpty {
            Text(nowPlaying.artist)
                .font(.footnote)
                .foregroundStyle(.white.opacity(PlaybackLayout.textOpacity))
                .lineLimit(1)
        } else {
            PlaybackArtistChips(
                artists: nowPlaying.artists, artwork: shownArtwork, shadeMiddle: shadeMiddle,
                highContrast: highContrast, path: $path
            )
            .equatable()
        }
    }
}

private extension View {
    // Double Tap (watchOS 11, on the watches that have it) plays and pauses, as in Apple's Now Playing: a watch-only
    // gesture. Only while Playback shows, as Apple's primary action off screen makes the system scroll towards it.
    @ViewBuilder
    func doubleTapPlays(_ enabled: Bool) -> some View {
        if #available(watchOS 11.0, *) {
            handGestureShortcut(.primaryAction, isEnabled: enabled)
        } else {
            self
        }
    }
}

// Only the readout needs the changing percentage. Its height stays the same as the number gains digits.
private struct PlaybackVolumeLabel: View {
    let size: CGFloat

    var body: some View {
        // The volume the crown sets (the Output sheet's switch), named: Finamp's, the iPhone's or the watch's; Tabler's
        // volume icon, as the Output sheet's.
        Label {
            if CrownVolume.device {
                Text("\(DeviceVolume.label) \(FinampFormat.percent(DeviceVolume.shared.level ?? 0))%")
            } else {
                Text("Finamp volume \(FinampFormat.percent(PhoneVolume.shared.shown))%")
            }
        } icon: {
            Image("tabler-volume").icon(size)
        }
            .font(.system(size: size))
            .foregroundStyle(.white.opacity(PlaybackLayout.volumeOpacity))
            .frame(maxWidth: .infinity)
            .lineLimit(1)
    }
}

// A volume change can bring a new now-playing snapshot with the same artists and cover.
// The marquee keeps its own clock while those inputs stay the same.
private struct PlaybackArtistChips: View, Equatable {
    let artists: [LibraryItem]
    let artwork: UIImage?
    let shadeMiddle: CGFloat
    let highContrast: Bool
    @Binding var path: [LibraryDestination]

    // The button reads the page's live navigation path only when tapped.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.artists == rhs.artists && lhs.artwork === rhs.artwork &&
            lhs.shadeMiddle == rhs.shadeMiddle && lhs.highContrast == rhs.highContrast
    }

    var body: some View {
        Marquee {
            HStack(spacing: PlaybackLayout.artistChipSpacing) {
                ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
                    Button {
                        path = LibraryPath.opening(.artistAlbums(artist), in: path)
                    } label: {
                        ArtistChip(
                            artist: artist,
                            textColor: .white.opacity(PlaybackLayout.chipTextOpacity),
                            background: .white.opacity(PlaybackLayout.chipFillOpacity)
                        )
                        .background { ChipCoverBlur(artwork: artwork, shadeMiddle: shadeMiddle, highContrast: highContrast) }
                        .clipShape(RoundedRectangle(cornerRadius: ArtistChips.cornerRadius))
                        // The gap between two chips is the page's (`inLine`).
                        .touchMargin(Edge.Set.all.inLine(at: index, of: artists.count))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Artist \(artist.name)")
                }
            }
        }
    }
}

// Playback's cover under its shade (`PlaybackLayout.coverShadeStops`): the page's background, and the blurred copy
// behind each artist chip (`ChipCoverBlur`). An overlay clips the square cover without widening the page on taller
// screens.
// Finamp: `lib/screens/blurred_player_screen_background.dart`, `BlurredPlayerScreenBackground.build`
struct ShadedCover: View {
    let artwork: UIImage
    let shadeMiddle: CGFloat
    let highContrast: Bool

    var body: some View {
        Color.clear
            .overlay {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
            .overlay {
                LinearGradient(
                    stops: PlaybackLayout.coverShadeStops(middle: shadeMiddle, highContrast: highContrast),
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            // A backdrop: VoiceOver skips it, and a touch on a control over it finds the control, not a nameless image
            // covering the screen.
            .accessibilityHidden(true)
    }
}

// Behind an artist chip on Playback: the shaded cover blurred (`PlaybackLayout.chipCoverBlur`), screen-sized and placed
// where the page's cover is, cut to the chip, so the chip's white reads over a calm patch of the cover rather than its
// detail. Each chip draws its own, so it follows a scrolling line. The cover fills the screen, so the copy is placed
// from the screen's top (the cover's own measured frame can't be used: it's reported without the safe-area expansion)
// and from the page's left edge, so while the page slides to another tab the copy slides with the cover under it.
struct ChipCoverBlur: View {
    let artwork: UIImage?
    let shadeMiddle: CGFloat
    let highContrast: Bool

    var body: some View {
        GeometryReader { proxy in
            if let artwork {
                let chip = proxy.frame(in: .global)
                // Across, the place on the page, which slides as one; at rest the page's left edge is the screen's.
                let across = proxy.frame(in: .named(PlaybackLayout.pageSpace)).minX
                ShadedCover(artwork: artwork, shadeMiddle: shadeMiddle, highContrast: highContrast)
                    .frame(width: Margins.screenSize.width, height: Margins.screenSize.height)
                    // Not `opaque: true`: that draws the patch black.
                    .blur(radius: PlaybackLayout.chipCoverBlur)
                    .offset(x: -across, y: -chip.minY)
            }
        }
        // A drawing only: clipping doesn't limit where a view takes taps, and without this the chip's button took
        // taps on the whole screen. VoiceOver skips it the same way.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Finamp's fade ring (its `AudioFadeProgressVisualizerContainer`): while the phone fades the music in or out for a
// play or pause, a line runs round the play button (Playback) or the bar's cover (the queue) from the top, clockwise,
// as far as the fade has got; none with Reduce Motion, as on the phone. `squareTrailing`: the cover's end, square
// against the bar's title, as Finamp rounds only the cover's outer corners.
// Finamp: `lib/components/audio_fade_progress_visualizer_container.dart`,
// `_AudioFadeProgressVisualizerContainerState.build`
struct FadeRing: View {
    let nowPlaying: NowPlaying
    let color: Color
    let cornerRadius: CGFloat
    let lineWidth: CGFloat
    var squareTrailing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // The end of a ring that has passed (`NowPlaying.fadeRingEnd`): nothing is drawn after it, so its timeline stops
    // then, without waiting for the phone to say the fade ended (a push that can be late, or lost while out of reach).
    @State private var endedRing: Date?

    var body: some View {
        if let end = nowPlaying.fadeRingEnd, end != endedRing, !reduceMotion {
            TimelineView(.animation) { context in
                if let level = nowPlaying.drawnFadeLevel(at: context.date) {
                    FadeRingShape(cornerRadius: cornerRadius, lineWidth: lineWidth, squareTrailing: squareTrailing)
                        .trim(from: 0, to: FlutterCurve.easeInOut(level))
                        .stroke(color, lineWidth: lineWidth)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: end) {
                // Never before the end: a sleep can end early by the clock's measure, so it checks again.
                while Date.now < end {
                    do { try await Task.sleep(for: .seconds(max(end.timeIntervalSinceNow, 0))) } catch { return }
                }
                endedRing = end
            }
        }
    }
}

// The button's outline, inside its edge, starting at the top centre and running clockwise (as Finamp's border).
fileprivate struct FadeRingShape: Shape {
    let cornerRadius: CGFloat
    let lineWidth: CGFloat
    var squareTrailing = false

    func path(in rect: CGRect) -> Path {
        let edge = rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let radius = max(cornerRadius - lineWidth / 2, 0)
        let corners = [CGPoint(x: edge.maxX, y: edge.minY), CGPoint(x: edge.maxX, y: edge.maxY),
                       CGPoint(x: edge.minX, y: edge.maxY), CGPoint(x: edge.minX, y: edge.minY)]
        var path = Path()
        path.move(to: CGPoint(x: edge.midX, y: edge.minY))
        for (index, corner) in corners.enumerated() {
            path.addArc(tangent1End: corner, tangent2End: corners[(index + 1) % 4],
                        radius: squareTrailing && index < 2 ? 0 : radius)
        }
        path.closeSubpath()
        return path
    }
}

// Flutter's curves Finamp's animations follow: cubic Béziers from (0, 0) to (1, 1) (flutter/animation/curves.dart).
enum FlutterCurve {
    // `Curves.easeInOut`, the curve Finamp's fade ring follows the fade with.
    static func easeInOut(_ t: Double) -> Double { cubic(0.42, 0, 0.58, 1, t) }

    static func cubic(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ t: Double) -> Double {
        func point(_ a: Double, _ b: Double, _ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let s = (low + high) / 2
            if point(x1, x2, s) < t { low = s } else { high = s }
        }
        return point(y1, y2, (low + high) / 2)
    }
}

private extension PlaybackLayout {
    // Title: `.title3` at this scale, bold.
    static let titleScale: CGFloat = 0.9
    static let titleWeight: Font.Weight = .bold

    // Cover shade, black at the top, middle and bottom: the least that keeps the small text at 4.5:1 (WCAG AA) on
    // bright covers (40 and 49 mm). The middle stop is the bottom of the title's line (a share of the screen's height),
    // so the text gets the same shade on every watch and at every Text Size.
    // The watch's own stops; Finamp's player shades its cover with one even black at 0.675.
    // Finamp: `lib/screens/blurred_player_screen_background.dart`, `BlurredPlayerScreenBackground.build`
    static let coverShade: [Double] = [0.23, 0.63, 0.85]
    // With Finamp's "Use High Contrast Colors" (`WatchSettings.highContrast`): darker, the watch's own stops; Finamp's
    // setting raises its accent's contrast instead (8:1 against 5.5:1).
    // Finamp: `lib/services/theme_provider.dart`, `colorSchemeFromRawTheme`
    static let coverShadeHighContrast: [Double] = [0.38, 0.78, 1.0]
    static func coverShadeStops(middle: CGFloat, highContrast: Bool) -> [Gradient.Stop] {
        zip(highContrast ? coverShadeHighContrast : coverShade, [0, min(max(middle, 0), 1), 1])
            .map { Gradient.Stop(color: .black.opacity($0), location: $1) }
    }

    // The gap from the times to the controls is this share of the others (`gapMin`, `gapMax`).
    static let timesToControlsShare: CGFloat = 0.8

    // The progress line sits midway between the chips and the times.
    static let chipsToBar: CGFloat = barToTimes
    // Feature chips 12 pt apart (Finamp's 4 pt padding each side plus 4 pt spacing), down to `chipGapMin` before the
    // line scrolls.
    // Finamp: `lib/components/PlayerScreen/feature_chips.dart`, `Features.build`
    static let chipGap: CGFloat = 12
    static let chipGapMin: CGFloat = 4

    // Artist row: the chips, then the heart at `chipGap` from them, sized from the chip's height (`ArtistChips.height`)
    // so it follows Text Size as the chips do. The row is the heart's height, the chips centred in it.
    static let artistChipSpacing: CGFloat = 6
    static let heartToChip: CGFloat = 1.2
    static let artistToHeart: CGFloat = chipGap

    // Transport: the play button's square and icon, the skip icons and the width each one's place may take, the gap
    // between them.
    // Finamp: `lib/components/PlayerScreen/player_buttons.dart`, `PlayerButtons.build`
    static let playSize: CGFloat = 48
    static let playIconSize: CGFloat = 35
    // Finamp: `lib/components/PlayerScreen/player_buttons.dart`, `PlayerButtons.build`
    static let playCornerRadius: CGFloat = 12
    // Finamp's fade ring round the play button: its player's border in the icon's colour at half strength, scaled to
    // the watch's 48-point button from Finamp's 4 pt on its 62-point one: 3 pt.
    // Finamp: `lib/components/audio_fade_progress_visualizer_container.dart`,
    // `_AudioFadeProgressVisualizerContainerState.build`
    static let fadeRingWidth: CGFloat = 3
    // Finamp: `lib/components/PlayerScreen/player_buttons.dart`, `PlayerButtons.build`
    static let fadeRingOpacity: Double = 0.5
    static let skipIconSize: CGFloat = 31
    static let skipMaxWidth: CGFloat = 53
    static let transportGapMax: CGFloat = 14

    // Room under the Play button for the page dots, whose height differs by model.
    static let bottomGap: CGFloat = {
        switch Int(Margins.screenSize.height) {
        case 197: return 8       // 40 mm
        case 224: return 9       // 44 mm
        case 215, 223: return 11 // 41, 42 mm
        default: return 12       // 45, 46, 49 mm
        }
    }()

    // The volume line, secondary text and artist chips sit over the cover.
    static let volumeOpacity: Double = 0.9
    static let textOpacity: Double = 0.75
    static let chipTextOpacity: Double = 0.9
    static let chipFillOpacity: Double = 0.16
    // Behind each artist chip, the shaded cover blurred this much (`ChipCoverBlur`): the chip's white reads over a calm
    // patch instead of the cover's detail, while the cover still shows through.
    static let chipCoverBlur: CGFloat = 1.6
    // The Playback tab's coordinate space: the chips' cover copies are placed in it (`ChipCoverBlur`).
    static let pageSpace = "playbackPage"
    // Finamp: `lib/components/PlayerScreen/player_buttons.dart`, `_RoundedIconButton.build`
    static let playFillOpacity: Double = 0.15
    // The feature chips' icons, this much larger than their text (the full chips, then the short ones).
    static let chipIconGrowth: CGFloat = 3
    static let shortChipIconGrowth: CGFloat = 2
}
