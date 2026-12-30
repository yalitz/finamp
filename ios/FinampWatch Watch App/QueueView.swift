import SwiftUI

// The queue, preloaded ahead of the queue page: asked for again (quietly) whenever the phone's now playing says the
// queue's entries changed, while the app is open, so the page opens on rows already there instead of placeholders.
// Shown only while it is the queue the phone has now.
@MainActor @Observable
final class QueueCache {
    static let shared = QueueCache()
    private(set) var queue: LoadedQueue?
    @ObservationIgnored private var key: [String] = []
    @ObservationIgnored private var preload: Task<Void, Never>?
    @ObservationIgnored private var fetching: [String]?
    // Set from the scene phase (`ContentView`): no requests while the app is in the background.
    @ObservationIgnored var appActive = false {
        didSet { refresh() }
    }

    // The entries the phone says the queue has now (it pushes them with now playing), its two sections' lengths, and
    // its count of queue changes: a change past the entries pushed (the first 30) shows in the last.
    static var currentKey: [String] {
        let playing = NowPlayingStore.shared.nowPlaying
        return [String(AccountStore.shared.source), playing.queueEntryID, String(playing.queueNextUp),
                String(playing.queueRest), String(playing.queueRevision)] + playing.queueEntryIDs
    }

    // The kept queue when it is still the phone's.
    var current: LoadedQueue? { key == Self.currentKey ? queue : nil }

    func keep(_ queue: LoadedQueue, for key: [String]) {
        self.queue = queue
        self.key = key
    }

    // Asks for the queue when the kept one is out of date (one request at a time for one queue).
    func refresh() {
        let wanted = Self.currentKey
        let playing = NowPlayingStore.shared.nowPlaying
        let (nextUp, rest) = (playing.queueNextUp, playing.queueRest)
        guard appActive, playing.hasTrack, wanted != key else {
            preload?.cancel()
            fetching = nil
            return
        }
        guard wanted != fetching else { return }
        preload?.cancel()
        fetching = wanted
        preload = Task {
            defer { if !Task.isCancelled, fetching == wanted { fetching = nil } }
            guard let tracks = try? await PhoneConnection.shared.queue(quiet: true, preload: true), wanted == Self.currentKey else { return }
            keep(LoadedQueue(tracks: tracks, nextUp: nextUp, rest: rest), for: wanted)
        }
    }
}

// The queue's rows with the Next Up and queue counts now playing had when they were asked for: the page splits the rows
// and counts the rest by these, not by now playing's newer counts, which can arrive before the rows that go with them.
struct LoadedQueue {
    let tracks: [LibraryItem]
    let nextUp: Int
    let rest: Int
}

private enum QueueState {
    case loading
    case loaded(LoadedQueue)
    case failed(String)
}

// The queue page: the playing track's bar, Finamp's Next Up, then the order, loop and radio buttons with "From", then
// the rest of the queue: the first ten of each, and a line saying how many more Finamp has on the iPhone.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_QueueListState.build`
struct QueueView: View {
    // "From" the queue's source (`QueueSummary`): its page, or the Tracks tab for All Tracks.
    let onOpenSource: () -> Void
    @Environment(\.dismiss) private var dismiss
    // Opens on the kept queue when it is the phone's current one (`QueueCache`).
    @State private var state: QueueState = QueueCache.shared.current.map { .loaded($0) } ?? .loading
    // The queue after a Next Up too long for the first reply to reach it (`load`).
    @State private var laterRows: [LibraryItem]?
    @State private var reloadID = 0
    // Previous Tracks starts closed every time the queue opens.
    @State private var previousOpen = false

    private var nowPlaying: NowPlaying { NowPlayingStore.shared.nowPlaying }

    var body: some View {
        ScrollViewReader { proxy in
        List {
            if nowPlaying.hasTrack {
                // Finamp's queue order: Previous Tracks above the playing track.
                // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_QueueListState.build`
                // Its own rows (its heading, its cards, its note), so each card draws its own fill.
                PreviousTracks(onSkipped: { dismiss() }, onOpened: {
                    // Once the rows are laid out (the next turn), and again after the List settles their heights.
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo(PreviousTracks.latestID, anchor: .top)
                        try? await Task.sleep(for: .milliseconds(100))
                        proxy.scrollTo(PreviousTracks.latestID, anchor: .top)
                    }
                }, onClosed: {
                    // Closed, the heading is the list's first row: the list goes back to its start once the rows are
                    // gone. It kept its scroll otherwise, and the playing track jumped up under the clock.
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo(PreviousTracks.headingID, anchor: .top)
                    }
                }, open: $previousOpen)
                QueueHeader()
                    .clearListRow()
            }
            switch state {
            case .loading:
                // Laid out as the loaded queue will be, so the buttons don't jump when the rows arrive: Next Up's rows,
                // the buttons, then the rest's.
                let nextUp = min(nowPlaying.queueNextUp, QueueLayout.shown)
                let rest = min(nowPlaying.queueRest, QueueLayout.shown)
                // Both counts known empty (a track is playing): the loaded queue's note, not a row that won't come.
                if nowPlaying.hasTrack && nextUp == 0 && rest == 0 {
                    EmptyNote(text: String(localized: "Nothing up next"), inList: true)
                        .clearListRow()
                }
                if nextUp > 0 {
                    NextUpSection(clear: { await clearNextUp() }) {
                        SkeletonTrackRows(count: nextUp)
                        MoreInFinamp(count: nowPlaying.queueNextUp - nextUp)
                    }
                }
                if nowPlaying.hasTrack { controls }
                if rest > 0 || (nextUp == 0 && !nowPlaying.hasTrack) {
                    Section {
                        SkeletonTrackRows(count: max(1, rest))
                        MoreInFinamp(count: nowPlaying.queueRest - rest)
                    }
                }
            case .failed(let message):
                if nowPlaying.hasTrack { controls }
                RetryView(message: message, inList: true) { reloadID += 1 }
                    .clearListRow()
            case .loaded(let loaded):
                // Split and counted by the counts the rows came with (`LoadedQueue`).
                let nextUp = Array(loaded.tracks.prefix(min(loaded.nextUp, QueueLayout.shown)))
                let rest = Array((laterRows ?? Array(loaded.tracks.dropFirst(loaded.nextUp))).prefix(QueueLayout.shown))
                if nextUp.isEmpty && rest.isEmpty {
                    EmptyNote(text: String(localized: "Nothing up next"), inList: true)
                        .clearListRow()
                }
                if !nextUp.isEmpty {
                    NextUpSection(clear: { await clearNextUp() }) {
                        rows(nextUp, total: loaded.nextUp)
                    }
                }
                // Where the queue plays from, under Next Up and over the rest of the queue, as Finamp's queue has it.
                if nowPlaying.hasTrack { controls }
                // No heading of its own: "From" above it is the queue's header, as Finamp's "Playing from".
                if !rest.isEmpty {
                    Section { rows(rest, total: loaded.rest) }
                }
            }
        }
        .cardList()
        .environment(\.defaultMinListRowHeight, Lists.minimumRowHeight)
        .navigationTitle("Queue")
        // White, not the accent: the queue page has none of Accent Colors, paused while it is the page shown; a page
        // opened from it (its source, a track's page) has them, as anywhere else.
        .toolbarForegroundStyle(.white, for: .navigationBar)
        // The status sign in the queue's colour, the playing track's cover's, as its controls.
        .activitySignTint(nowPlaying.coverColor)
        .accentPaused()
        // Again whenever the playing entry or the entries it lists change (a skip, shuffle, a reorder or removal on
        // the phone), as Finamp's own queue follows its queue; the phone pushes both with now playing.
        .task(id: QueueCache.currentKey + [String(reloadID)]) { await load() }
        }
    }

    // "From" and the order, loop and radio buttons: a block of its own (`SectionHeadings.betweenSections` above and
    // below it), after Next Up, as Finamp's queue section header.
    private var controls: some View {
        Section {
            QueueControls(onOpenSource: onOpenSource)
                .clearListRow()
        }
    }

    // A section's rows, each card with Finamp's drag handle and swipe to remove (`QueueEditRows`, Features/QueueEdit),
    // then, past them, how many more Finamp has: a note, not a button.
    @ViewBuilder private func rows(_ rows: [LibraryItem], total: Int) -> some View {
        QueueEditRows(tracks: rows) { nextRow($0) }
        MoreInFinamp(count: total - rows.count)
    }

    // Finamp's "Clear Next Up": the phone clears its Next Up, then the rows are shown without it, and the queue is
    // asked for again. The count and the rows change together, so no row of the old Next Up shows in the rest of the queue
    // while the new queue is on its way.
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `NextUpSectionHeader.build`
    private func clearNextUp() async {
        await PhoneMessage.attempt {
            try await PhoneConnection.shared.clearNextUp()
            if case .loaded(let loaded) = state {
                state = .loaded(LoadedQueue(tracks: Array(loaded.tracks.dropFirst(min(loaded.nextUp, loaded.tracks.count))),
                                            nextUp: 0, rest: loaded.rest))
            }
            NowPlayingStore.shared.nowPlaying.queueNextUp = 0
            reloadID += 1
        }
    }

    // A tap skips to that entry and closes the queue.
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_QueueTracksListState.build` (`skipByOffset`)
    private func nextRow(_ track: LibraryItem) -> some View {
        TrackRow(
            track: track,
            play: { try await PhoneConnection.shared.skipTo(id: track.queueEntryID) },
            onPlayed: { dismiss() },
            marksPlaying: false
        )
        .id(track.queueEntryID)
    }

    private func load() async {
        if case .failed = state { state = .loading }
        do {
            let key = QueueCache.currentKey
            // The counts of the queue being asked for, kept with its rows (`LoadedQueue`).
            let (nextUp, rest) = (nowPlaying.queueNextUp, nowPlaying.queueRest)
            let cached: Bool
            if case .loaded = state { cached = true } else { cached = false }
            let tracks = try await PhoneConnection.shared.queue(quiet: cached)
            // A Next Up longer than the reply leaves the queue after it out: that part is asked for from its start.
            var later: [LibraryItem]?
            if rest > 0, tracks.count < nextUp + min(rest, QueueLayout.shown) {
                later = try await PhoneConnection.shared.queue(quiet: true, offset: nextUp)
            }
            guard key == QueueCache.currentKey else { return }
            let loaded = LoadedQueue(tracks: tracks, nextUp: nextUp, rest: rest)
            QueueCache.shared.keep(loaded, for: key)
            laterRows = later
            state = .loaded(loaded)
        } catch {
            // A failed refresh keeps the row already shown.
            if case .loaded = state { return }
            // A load cancelled by its own view (navigating, the task starting over) or by a change of source is not a
            // failure to show.
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            state = .failed(error.localizedDescription)
        }
    }
}

// The playing track at the top of the queue page, as Finamp's playing card: its cover at the start, as tall as the bar
// and square where it meets the title (the bar rounds its outer corners), with Finamp's Play / Pause on it; then its
// title, then the artist with the time left at its end, on a bar that fills after the cover as the track plays. The bar
// is always two rows tall and spans the page's content, the width from the close button's edge to the clock's. It has
// no heart (Finamp's card has none, and a heart's column cut the title short on the 40 mm); a long press beside the
// cover opens the track's menu. Text sizes follow Text Size.
// Finamp's colours for its playing card (`queue_list.dart`): the played part in the cover's theme primary, the rest in
// it at 70 % over black, and the text white or black, tinted with their mix, whichever reads better on it.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_CurrentTrackState.build`
private struct PlayingCardColors {
    let played: Color
    let rest: Color
    let text: Color

    // `primary`: ARGB; a neutral grey until the cover's colour is known.
    init(primary: Int?) {
        let argb = primary ?? 0x808080
        let main = [argb >> 16 & 0xFF, argb >> 8 & 0xFF, argb & 0xFF].map { Double($0) / 255 }
        // Half the primary over the rest: what Finamp measures its text against.
        let mix = main.map { $0 * 0.85 }
        let white = mix.map { $0 * 0.05 + 0.95 }
        let black = mix.map { $0 * 0.3 }
        func luminance(_ color: [Double]) -> Double {
            let linear = color.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        func contrast(_ a: [Double], _ b: [Double]) -> Double {
            let (x, y) = (luminance(a) + 0.05, luminance(b) + 0.05)
            return max(x, y) / min(x, y)
        }
        func color(_ parts: [Double]) -> Color { Color(red: parts[0], green: parts[1], blue: parts[2]) }
        played = color(main)
        rest = color(main.map { $0 * 0.7 })
        text = color(contrast(white, mix) >= contrast(black, mix) ? white : black)
    }
}

// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_CurrentTrackState.build`
private struct QueueTitleBar: View {
    let nowPlaying: NowPlaying
    let onPlayPause: () -> Void
    @Environment(\.fontResolutionContext) private var fontContext
    @Environment(\.openTrackMenu) private var openTrackMenu
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.openLibraryDestination) private var open
    // The artist line and the time: Apple's Footnote 2 (`QueueLayout.barLineAtLarge`).
    @ScaledMetric(relativeTo: .footnote) private var lineSize = QueueLayout.barLineAtLarge
    // A tap only says what a hold does: the artist line reads "Hold for menu" for a moment (`TouchHints`).
    @State private var hint = TouchHint<Bool>()

    // A share of the screen's width (`QueueLayout.barHeightShare`), the same at every Text Size; never shorter than its
    // title and artist lines, so the largest Text Sizes on the smallest watches still show both at their size.
    private var height: CGFloat {
        let title = UIFont.systemFont(ofSize: TextSize.current(QueueLayout.barTitleStyle, in: fontContext), weight: .semibold)
        let artist = UIFont.systemFont(ofSize: lineSize, weight: .medium)
        let lines = (title.lineHeight + TrackRows.titleToSubtitle + artist.lineHeight).rounded(.up)
        return max((Margins.screenSize.width * QueueLayout.barHeightShare).rounded(), lines + 2 * QueueLayout.barVerticalInset)
    }

    var body: some View {
        let colors = PlayingCardColors(primary: nowPlaying.coverPrimary)
        // One schedule for the time and the fill, so they tick together.
        let ticks = progressTicks
        HStack(spacing: 0) {
            Button(action: onPlayPause) {
                CoverView(item: nowPlaying.trackItem, square: true)
                    .frame(width: height, height: height)
                    .overlay {
                        Image(showsPause ? "tabler-player-pause" : "tabler-player-play")
                            .icon(height * QueueLayout.barPlayIconShare)
                            .foregroundStyle(.white)
                            .shadow(color: .black, radius: height * QueueLayout.barPlayShadowShare)
                    }
                    // The cover and its blurred icon drawn once into one image, so the fade ring below, redrawn every
                    // frame, doesn't redraw the blur with it (the queue's fade lagged behind Playback's, whose
                    // icon shadow is tiny).
                    .drawingGroup()
                    .overlay {
                        FadeRing(nowPlaying: nowPlaying, color: .white.opacity(QueueLayout.barFadeRingOpacity),
                                 cornerRadius: Cards.trackCornerRadius,
                                 lineWidth: height * QueueLayout.barFadeRingShare, squareTrailing: true)
                    }
                    // Material's halo round the icon, as Finamp's IconButton there: outside the drawn-once cover, so
                    // the halo's frames don't redraw the blurred icon.
                    .overlay {
                        Color.clear
                            .frame(width: height * QueueLayout.barPlayIconShare, height: height * QueueLayout.barPlayIconShare)
                            .inkHaloCentre()
                    }
                    // Play / Pause takes the cover's square, nothing past it.
                    .contentShape(Rectangle())
            }
            .iconPress(halo: true)
            .accessibilityLabel(showsPause ? String(localized: "Pause") : String(localized: "Play"))
            // Caption 2 semibold over Footnote 2 medium,
            // laid out as Finamp's playing card: the title across, then the artist with the time at its end, here
            // the time left, as Playback shows it, in the artist line's size as a track card's time is.
            // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_CurrentTrackState.build`
            VStack(alignment: .leading, spacing: TrackRows.titleToSubtitle) {
                Text(nowPlaying.title)
                    .font(Font.system(QueueLayout.barTitleStyle).weight(.semibold))
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: TrackRows.artistToDuration) {
                    Text(hint.isShown ? String(localized: "Hold for menu") : nowPlaying.artist)
                        .font(.system(size: lineSize, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentTransition(.opacity)
                    // The hint takes the whole line.
                    if nowPlaying.duration > 0, !hint.isShown {
                        TimelineView(ticks) { context in
                            // As Playback's: both rounded to the second, then subtracted, so the two never differ.
                            Text("-" + FinampFormat.duration(nowPlaying.duration.rounded() - nowPlaying.position(at: context.date).rounded(),
                                                             padded: false))
                                .font(.system(size: lineSize))
                                .monospacedDigit()
                                .fixedSize()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(colors.text)
            .padding(.leading, QueueLayout.barCoverToTitle)
            .padding(.trailing, QueueLayout.barInset)
            .frame(maxHeight: .infinity)
            // A long press opens the playing track's menu, with Finamp's ink, as a track card's does; a tap shows
            // the short ripple and the hint. Play / Pause stays on the cover.
            // VoiceOver: one element named by the track, whose action opens the menu (the hint is for sight).
            .accessibilityElement(children: .combine)
            .inkPress(cornerRadius: Cards.trackCornerRadius, insets: EdgeInsets(),
                      onTap: openTrackMenu.map { openMenu in
                          {
                              if voiceOver {
                                  openMenu(TrackMenuRequest(track: nowPlaying.trackItem, open: open))
                              } else {
                                  hint.show(true)
                              }
                          }
                      },
                      onLongPress: openTrackMenu.map { openMenu in
                          {
                              Haptics.click()
                              openMenu(TrackMenuRequest(track: nowPlaying.trackItem, open: open))
                          }
                      })
        }
        .frame(height: height)
        .background {
            // Finamp's colours, from the cover's end on. Nothing is drawn under the cover: at the bar's rounded
            // edge a colour under it would show as a fringe round the cover.
            GeometryReader { proxy in
                TimelineView(ticks) { context in
                    let played = nowPlaying.duration > 0
                        ? min(max(nowPlaying.position(at: context.date) / nowPlaying.duration, 0), 1) : 0
                    ZStack(alignment: .leading) {
                        colors.rest
                        colors.played
                            .frame(width: proxy.size.width * played)
                    }
                }
            }
            .animation(.easeOut(duration: CoverColorChange.fade), value: nowPlaying.coverPrimary)
            .padding(.leading, height)
        }
        // The space round the bar is the header's (`touchOwner`), so a touch beside it reaches neither the bar
        // nor a chip.
        .clipShape(RoundedRectangle(cornerRadius: Cards.trackCornerRadius))
        .touchHint($hint)
    }

    // What moves with the playing position, the time left and the played fill, ticks once a second, as Finamp's fill
    // moves, while the track advances; paused, the position stays where it is. Only those two redraw on a tick, not
    // the cover, its button or the title.
    private var progressTicks: PeriodicTimelineSchedule { .periodic(from: .now, by: nowPlaying.advancing ? 1 : 60) }

    // As on Finamp's current-track card, Pause shows while the player plays, through a fade-out too (Playback's button
    // turns to Play as the fade-out starts, `NowPlaying.showsPause`).
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_CurrentTrackState.build`
    private var showsPause: Bool { nowPlaying.playing }

}


// The playing track's bar. Previous Tracks sits above it and Next Up (when it has tracks) right under it; the order,
// loop and radio buttons come after Next Up, with "From" (`QueueControls`), as Finamp's queue has them. The artist and
// album chips live in the track's menu (`Features/TrackMenu`) rather than on the queue page.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_QueueListState.CurrentTrack`
private struct QueueHeader: View {
    private var store: NowPlayingStore { .shared }
    private var nowPlaying: NowPlaying { store.nowPlaying }

    var body: some View {
        QueueTitleBar(nowPlaying: nowPlaying) { store.togglePlayback() }
            // The space round the bar is the row's: a touch beside it runs nothing.
            .touchOwner()
    }
}

// Finamp's queue section header: where the queue plays from (`QueueSummary`) and the order, loop and radio buttons,
// after Next Up and before the rest of the queue. Finamp has the buttons beside "Playing from"; the watch is too narrow,
// so they come above it, a page header's gap apart.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_QueueListState.build` (`QueueSectionHeader`, controls)
private struct QueueControls: View {
    let onOpenSource: () -> Void
    private var nowPlaying: NowPlaying { NowPlayingStore.shared.nowPlaying }

    var body: some View {
        VStack(alignment: .leading, spacing: PageHeader.spacing) {
            QueueModeButtons(nowPlaying: nowPlaying)
            if nowPlaying.queueCount > 0 {
                QueueSummary(nowPlaying: nowPlaying, onOpenSource: onOpenSource)
            }
        }
        // Every gap of the block is its own: a touch between "From" and the buttons runs neither.
        .touchOwner()
    }
}

// After Next Up: Finamp's order, loop and radio buttons, coloured by state as Finamp's queue has them. Each changes
// it on the phone; radio turns on in the mode chosen there, and while on shows that mode's icon. On but unavailable
// for this queue (its source, or offline), it says "Radio Paused", Finamp's own title for that state, over the mode's
// icon struck through as Radio Off's.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
private struct QueueModeButtons: View {
    let nowPlaying: NowPlaying
    private var store: NowPlayingStore { .shared }

    var body: some View {
        // Finamp's IconButtons here, so they press with Material's halo.
        // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
        ButtonStrip(alignsIconTops: false) {
            LabeledIconButton(title: orderTitle, systemImage: orderIcon, tint: orderTint, titleLines: 2) {
                await change(\.shuffled, to: !nowPlaying.shuffled, action: "togglePlaybackOrder")
            }
            LabeledIconButton(title: loop.title, systemImage: loop.icon, tint: loopTint, titleLines: 2) {
                // Finamp says why a tap changes nothing while radio is on.
                // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
                guard !nowPlaying.radio else { PhoneMessage.shared.text = String(localized: Self.loopUnavailable); return }
                await change(\.loop, to: Self.nextLoop[nowPlaying.loop] ?? "all", action: "toggleLoop")
            }
            .accessibilityHint(nowPlaying.radio ? Text(Self.loopUnavailable) : Text(""))
            LabeledIconButton(title: radio.title, systemImage: radio.icon,
                              tint: nowPlaying.radio && nowPlaying.radioAvailable ? active : Self.inactive, titleLines: 2) {
                await change(\.radio, to: !nowPlaying.radio, action: "toggleRadio")
            }
            // Finamp's radio runs on the iPhone.
            .disabled(WatchMode.shared.isOn)
            .opacity(WatchMode.shared.isOn ? 0.3 : 1)
        }
        .iconButtonsHalo()
    }

    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build` (the radio tile's title)
    private var radio: (title: LocalizedStringResource, icon: String) {
        guard nowPlaying.radio else { return ("Radio Off", "radio.off") }
        return nowPlaying.radioAvailable ? ("Radio On", Self.radioIcon(nowPlaying.radioMode))
            : ("Radio Paused", Self.radioPausedIcon(nowPlaying.radioMode))
    }

    // Finamp's icon for each radio mode; its radio icon for one it doesn't know.
    // Finamp: `lib/services/radio_service_helper.dart`, `getRadioModeIcon`
    private static func radioIcon(_ mode: String) -> String {
        ["reshuffle": "tabler-arrows-shuffle", "random": "tabler-help-hexagon", "similar": "tabler-ear",
         "continuous": "tabler-route", "albumMix": "tabler-album"][mode] ?? "radio"
    }

    // The same, struck through: Tabler's own ear-off, route-off and album-off; Tabler has none for the shuffle and the
    // hexagon, so those two follow its rule for an "-off" icon (the slash M3 3l18 18, each line cut from the slash's
    // centre to 4 units up and right of it; the hexagon keeps help-off's question mark).
    private static func radioPausedIcon(_ mode: String) -> String {
        ["reshuffle": "tabler-arrows-shuffle-off", "random": "tabler-help-hexagon-off", "similar": "tabler-ear-off",
         "continuous": "tabler-route-off", "albumMix": "tabler-album-off"][mode] ?? "radio.off"
    }

    // Finamp: `lib/l10n/app_en.arb`, `loopingUnavailableWhileRadioActiveWarning`
    private static let loopUnavailable: LocalizedStringResource =
        "Changing the loop mode is not available while radio is active, as the queue will continue endlessly."

    // Finamp: `lib/services/queue_service.dart`, `QueueService.toggleLoopMode`
    private static let nextLoop = ["all": "one", "one": "none", "none": "all"]

    // Each control's newest tap, by its action.
    @MainActor private static var taps: [String: Int] = [:]

    // Shown at once; put back if the phone refuses, unless a newer tap or another source (Watch Mode, another
    // account) has changed it since; a request cancelled by a change of source puts nothing back.
    private func change<Value: Equatable>(_ field: WritableKeyPath<NowPlaying, Value>, to value: Value, action: String) async {
        let before = store.nowPlaying[keyPath: field]
        let source = AccountStore.shared.source
        // This control's newest tap: an older one's failure can't undo it, even when the values match.
        let tap = (Self.taps[action] ?? 0) &+ 1
        Self.taps[action] = tap
        store.nowPlaying[keyPath: field] = value
        do {
            try await PhoneConnection.shared.control(action)
        } catch is CancellationError {
        } catch {
            if Self.taps[action] == tap, AccountStore.shared.source == source, store.nowPlaying[keyPath: field] == value {
                store.nowPlaying[keyPath: field] = before
            }
            PhoneMessage.show(error)
        }
    }

    // Off while radio is on, as Finamp.
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
    private var loop: (title: LocalizedStringResource, icon: String) {
        switch nowPlaying.radio ? "none" : nowPlaying.loop {
        case "all": ("Loop All", "repeat")
        case "one": ("Loop One", "repeat.1")
        default: ("No Loop", "repeat.off")
        }
    }

    private static var inactive: Color { Color.fgPrimary.opacity(0.85) }
    // The track's cover colour, as in Finamp's queue; the text colour until the phone has sent it.
    private var active: Color { nowPlaying.coverColor ?? Color.fgPrimary }
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
    private var loopTint: Color {
        if nowPlaying.radio { return Color.fgPrimary.opacity(0.3) }
        return nowPlaying.loop == "none" ? Self.inactive : active
    }

    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
    private var orderTitle: LocalizedStringResource { nowPlaying.shuffled ? "Shuffled" : "In Order" }
    private var orderIcon: String { nowPlaying.shuffled ? "shuffle" : "arrow.right" }
    private var orderTint: Color { nowPlaying.shuffled ? active : Self.inactive }
}

private enum QueueLayout {
    // Each section's rows; past them, a line says how many more Finamp has.
    static let shown = 10
    // The playing track's bar, and so its cover's side: this share of the screen's width, whatever the Text Size, so
    // the cover grows with the watch (44 pt on 40 mm, 57 on the Ultra 3). Only text too tall for it (the title and
    // artist lines at large Text Sizes on small watches) makes the bar taller (`QueueTitleBar.height`).
    static let barHeightShare: CGFloat = 0.27
    // Its title in from the cover and from the bar's end, and from its top and bottom.
    static let barCoverToTitle: CGFloat = 8
    static let barInset: CGFloat = 8
    static let barVerticalInset: CGFloat = 5
    // Its text: the title in Caption 2, the artist line and
    // the time in Apple's Footnote 2, the smaller of watchOS's two footnotes, which SwiftUI doesn't name: 12 pt at
    // Large on Footnote's curve (`@ScaledMetric(relativeTo: .footnote)`).
    static let barTitleStyle = Font.TextStyle.caption2
    static let barLineAtLarge: CGFloat = 12
    // Play / Pause on the cover: Finamp's 32-pixel icon on a 70-pixel cover, scaled to 105 % (95 % looked too
    // small on the watch), white, with Finamp's dark shade round it: a black shadow
    // blurred 10 pixels on that 70-pixel cover (`queue_list.dart`, its current-track card).
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_CurrentTrackState.Icon`
    static let barPlayIconShare: CGFloat = 32.0 / 70 * 1.05
    // Flutter's `blurRadius` is not SwiftUI's radius: Flutter blurs by sigma = blurRadius × 0.57735 + 0.5
    // (`Shadow.convertRadiusToSigma`), and SwiftUI's radius is about that sigma; 10 as SwiftUI's radius spread the black
    // 1.6 times wider and left it faint compared to Finamp's shade.
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_CurrentTrackState.Icon`
    static let barPlayShadowShare: CGFloat = (10.0 * 0.57735 + 0.5) / 70
    // While the phone fades the music in or out, Finamp's fade ring runs round the cover: 4 pixels on its 70-pixel
    // cover, in a white that lets a little of the cover through (Playback's ring round its button is the button's
    // colour at half strength).
    // Finamp: `lib/components/audio_fade_progress_visualizer_container.dart`,
    // `_AudioFadeProgressVisualizerContainerState.build`
    static let barFadeRingShare: CGFloat = 4.0 / 70
    static let barFadeRingOpacity: Double = 0.8
}
