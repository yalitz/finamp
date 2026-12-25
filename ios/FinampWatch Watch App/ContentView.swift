import SwiftUI

// Finamp: `lib/models/finamp_models.dart`, `DefaultSettings.tabOrder`
enum WatchPage: String, Hashable {
    case home, playback, hub

    static let initial = WatchPage.playback
}

struct ContentView: View {
    @State private var page = WatchPage.initial
    // Dimmed or wrist down: nothing on screen needs live updates.
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    // The phone's account stays intact while the watch plays its own downloads.
    private var needsPhoneLogin: Bool { !WatchMode.shared.isOn && AccountStore.shared.isLoggedOut }

    var body: some View {
        content
            // On the login screen too: a logout's own message shows there.
            .phoneMessageAlert()
            // For the log and the connection, on the login screen too: watchOS limits what the app may do while
            // dimmed, wrist down or in the background.
            .onChange(of: scenePhase, initial: true) { _, phase in
                PhoneConnection.shared.noteScene("\(phase)")
                QueueCache.shared.appActive = phase == .active
                StatCycle.shared.appActive = phase == .active
                WatchLog.fine("scene \(phase)")
                if phase == .active { DownloadStore.shared.logStatus("on screen") }
                if phase != .active {
                    WatchLog.shared.flush()
                    // Before watchOS may suspend the app: the last change of the downloads is on disk.
                    DownloadStore.flushIndex()
                }
            }
            .onChange(of: isLuminanceReduced, initial: true) { _, dimmed in
                WatchLog.fine("dimmed \(dimmed)")
                PhoneConnection.shared.noteDimmed(dimmed)
            }
            .measuresTopInset()
            // Above the login screen too: an action started before a logout can still be waiting.
            .phoneActivityIndicator()
    }

    @ViewBuilder
    private var content: some View {
        if needsPhoneLogin {
            LoggedOutView()
        } else {
            pages
                .onChange(of: page) { _, page in WatchLog.fine("page \(page.rawValue)") }
        }
    }

    // Playback started from another page: go to the player itself, also when Playback still had an album or artist
    // page open from before (it keeps its own stack of pages).
    @State private var playStarted = 0
    // A library tab to open on the Library page (`LibraryHub`).
    @State private var hubTab: LibraryKind?

    private func showPlayer() {
        playStarted += 1
        page = .playback
    }

    private var pages: some View {
        TabView(selection: $page) {
            HomePage(isActive: page == .home, onPlay: showPlayer)
                .inFront(page == .home)
                .tag(WatchPage.home)
            // Inactive while dimmed: no polling or ticking, and one refresh when the screen is raised
            PlaybackPage(isActive: page == .playback && scenePhase == .active, playStarted: playStarted,
                         onShowTracks: { hubTab = .tracks; page = .hub })
                .inFront(page == .playback)
                .tag(WatchPage.playback)
            // The library's tabs on one page, each pushed from it.
            LibraryHub(onPlay: showPlayer, request: $hubTab)
                .inFront(page == .hub)
                .tag(WatchPage.hub)
        }
        .tabViewStyle(.page)

        .measuresWatchMetrics()
        .containerBackground(Color.appBackground, for: .tabView)
        .foregroundStyle(Color.fgPrimary)
        .librarySheetHost()
        // A track's menu over the pages; its Play shows Playback.
        .trackMenuHost(onPlay: showPlayer)
        // watchOS brought the app to the front because Finamp plays on the iPhone: its player. Not in Watch Mode, whose
        // Playback is the watch's own player, not what the iPhone plays.
        .onChange(of: RemoteNowPlaying.shared.broughtToFront) {
            if !WatchMode.shared.isOn { showPlayer() }
        }
        // A quick action tapped on the watch face (`finamp-watch://quick-action/<action>`): run, then its player.
        .onOpenURL { url in
            guard url.scheme == "finamp-watch", url.host == "quick-action", let action = url.pathComponents.last,
                  action != "/" else { return }
            Task { await playThenShowPlayback(showPlayer) { try await PhoneConnection.shared.runQuickAction(named: action) } }
        }
    }
}

extension View {
    // Present phone messages from the visible screen so a sheet can show its own result.
    func phoneMessageAlert() -> some View {
        alert(
            Text(verbatim: PhoneMessage.shared.text ?? ""),
            isPresented: Binding(get: { PhoneMessage.shared.text != nil }, set: { if !$0 { PhoneMessage.shared.text = nil } })
        ) {
            Button("OK") {}
        }
    }
}

extension View {
    // The status of requests you made (`PhoneActivity`), above everything on the page, beside the clock wherever the
    // page on screen has it (`TopBarKey` → `ActivityPlace`). One view for every place, so a page change moves it
    // smoothly. Every page and sheet shows it, the same everywhere.
    func phoneActivityIndicator() -> some View {
        overlayPreferenceValue(TopBarKey.self, alignment: .top) { bar in
            // While watchOS's volume control holds the crown under the clock (Watch Mode, `WatchModeCrown`), the sign
            // makes room for it beside the clock.
            let natural = ActivityPlace(bar)
            let place = natural == .underCentredClock && WatchMode.shared.isOn && DeviceVolume.shared.changing
                ? .besideCentredClock : natural
            // The time's width changes with its digits: checked each minute.
            TimelineView(.everyMinute) { context in
                PhoneActivityIndicator(tint: bar.signTint)
                    // Right next to the clock, on its left, wherever the clock is on its row.
                    .offset(x: place.offsetFromMiddle(screenWidth: Margins.screenSize.width,
                                                       margin: WatchMetrics.shared.margin,
                                                       clockWidth: WatchClock.width(at: context.date)))
                    .frame(maxWidth: .infinity)
                    .modifier(SignLine(place: place))
            }
            .ignoresSafeArea(edges: .top)
            .animation(.easeInOut(duration: ActivityStatus.moveTime), value: place)
        }
    }

    // Shared overlay chrome for watchOS sheets (presented outside the root TabView's overlay hierarchy):
    // phone error alert, activity indicator under the clock, the app's switches (a sheet doesn't take the root's
    // `toggleStyle`), and optionally Finamp's app background.
    func watchSheetChrome(appBackground: Bool = false) -> some View {
        phoneMessageAlert()
            .phoneActivityIndicator()
            .toggleStyle(FinampSwitchStyle())
            .modifier(SheetAppBackground(enabled: appBackground))
    }
}

private struct SheetAppBackground: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.presentationBackground(Color.appBackground)
        } else {
            content
        }
    }
}

// What the page on screen has at its top, which is where watchOS puts the clock: a page reports it itself, so the
// status sign finds the clock on every page without anyone placing it. A top-right button
// centres watchOS's clock (`topBarTrailingButton`); a title sits under it (`activityTitle`).
struct TopBar: Equatable {
    var trailingButton = false
    var title = false
    // How deep in its navigation stack the reporting page is: the stack's first page 0, each page pushed over it one
    // more, a page being popped -1 (`LibraryDestinationPage`).
    var depth = 0
    // The sign's colour on this page, when not Finamp's blue (`activitySignTint`: the queue's cover colour).
    var signTint: Color?
}

struct TopBarKey: PreferenceKey {
    static let defaultValue = TopBar()
    // The deepest page wins: the page on top of a stack, never one under it. A pushed page takes
    // over when it appears, so until then the page under it still counts and the sign stays where it is; parts of one
    // page (its title, its top-right button) are merged.
    static func reduce(value: inout TopBar, nextValue: () -> TopBar) {
        let next = nextValue()
        if next.depth > value.depth {
            value = next
        } else if next.depth == value.depth {
            value.trailingButton = value.trailingButton || next.trailingButton
            value.title = value.title || next.title
            value.signTint = value.signTint ?? next.signTint
        }
    }
}

extension View {
    // A page with a button in its top-right corner says so, next to its toolbar.
    func topBarTrailingButton() -> some View {
        transformPreference(TopBarKey.self) { $0.trailingButton = true }
    }
    // The page draws in other colours than Finamp's blue (the queue, in its cover's): the sign takes them too.
    func activitySignTint(_ tint: Color?) -> some View { transformPreference(TopBarKey.self) { $0.signTint = tint } }
    // Only the tab in front reports its top.
    func inFront(_ front: Bool) -> some View { transformPreference(TopBarKey.self) { if !front { $0 = TopBar() } } }
}

// Where the status sign sits, by where watchOS puts the clock. Titles are watchOS's own (`activityTitle`), so the
// sign is never in one: it is the clock's neighbour.
enum ActivityPlace {
    // From what the page has at its top: watchOS centres the clock when there is a top-right button; with no title
    // under it the sign goes under the clock, with one beside it.
    init(_ bar: TopBar) {
        self = bar.trailingButton ? (bar.title ? .besideCentredClock : .underCentredClock) : .besideClockOnRight
    }

    // Playback and Home: buttons on both sides, a page without a title; the sign under the clock.
    case underCentredClock
    // Sheets, and pages with buttons on both sides (a genre's list): the clock in the middle; the sign left of it.
    case besideCentredClock
    // Library and pushed pages, the login screen: the clock on the right; the sign left of it.
    case besideClockOnRight

    // The icon's centre across the screen, from its middle, for a time `clockWidth` wide (`WatchClock.width`). Beside
    // the clock, `clockToSign` left of its first digit: a centred clock is centred on the screen; a clock on the right
    // ends the top buttons' margin from the screen's right edge, as the left button starts from the left (10 pt on the
    // 40 mm, 13 pt on the 45 mm).
    func offsetFromMiddle(screenWidth: CGFloat, margin: CGFloat, clockWidth: CGFloat) -> CGFloat {
        let besideLeftEdge = ActivityStatus.clockToSign + ActivityStatus.iconSize / 2
        switch self {
        case .underCentredClock: return 0
        case .besideCentredClock: return -(clockWidth / 2 + besideLeftEdge)
        case .besideClockOnRight: return screenWidth / 2 - margin - clockWidth - besideLeftEdge
        }
    }
}

struct PhoneActivityIndicator: View {
    // Finamp's blue, or the page's own colour (`TopBar.signTint`).
    private let tint: Color
    private var activity = PhoneActivity.shared
    private var watchMode: Bool { WatchMode.shared.isOn }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(tint: Color? = nil) { self.tint = tint ?? Color.finampBlue }

    // While the watch plays by itself the link to the iPhone says nothing: its signs give way to the watch's own.
    private var state: PhoneActivity.State {
        if watchMode && activity.state != .waiting { return .idle }
        return activity.state
    }

    var body: some View {
        Group {
            switch state {
            case .idle where watchMode:
                // Watch Mode's sign, always there in Watch Mode, in the loading sign's blue. While
                // the watch's player or library is busy, the same spinning sign as Remote's (below).
                // Apple's watch symbol, in the same font as the other signs, so all are one size.
                Image(systemName: "applewatch")
                    .foregroundStyle(tint)
                    .accessibilityLabel("Watch Mode")
            case .idle:
                EmptyView()
            case .waiting:
                // In the accent colour, as the rest of the watch.
                // Turns only while shown, and stops at once when Reduce Motion is switched on. Turned frame by frame:
                // watchOS's own symbol spin turned in the simulator but not on a real watch.
                TimelineView(.animation(paused: reduceMotion)) { context in
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .rotationEffect(.degrees(reduceMotion ? 0 : Self.angle(at: context.date)))
                }
                .foregroundStyle(tint)
                .accessibilityLabel("Waiting for your iPhone")
            case .failed:
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Couldn't reach your iPhone")
            case .reconnecting, .reconnected:
                // One symbol view for both, so the iPhone turns into the tick. An iPhone fading in and out: the watch
                // is trying to reach it; a plain tick: it did. Finamp's blue, as the waiting arrows.
                let done = state == .reconnected
                Image(systemName: done ? "checkmark" : "iphone")
                    .symbolEffect(.pulse, options: .repeating, isActive: !done && !reduceMotion)
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(tint)
                    .accessibilityLabel(done ? "Your iPhone answers again" : "Reconnecting to your iPhone")
            }
        }
        .font(.system(size: ActivityStatus.iconSize, weight: .semibold))
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: ActivityStatus.fadeTime), value: state)
    }

    private static func angle(at date: Date) -> Double {
        let turn = ActivityStatus.turnTime
        return date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: turn) / turn * 360
    }
}

extension View {
    // The page's title, with the status sign before the name while there is one: under the time, wherever the
    // page's buttons put it.
    // Every page's title, so every page shows the sign: names (and words already translated) `verbatim`, literal words
    // translated.
    func activityTitle(verbatim title: String) -> some View { modifier(ActivityTitle(title: Text(verbatim: title))) }
    func activityTitle(_ title: LocalizedStringKey) -> some View { modifier(ActivityTitle(title: Text(title))) }
}

private struct ActivityTitle: ViewModifier {
    let title: Text

    // watchOS's own title, not a view of ours: watchOS scrolls a title too long for its room and sizes it with Text
    // Size (a custom title view was cut short with "…"). The turning status sign sits on the
    // clock's row, left of the clock (`phoneActivityIndicator`), where it can turn: anything inside a native title is
    // text.
    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .accentTitle()
            // A title sits under the clock: the status sign goes beside it (`TopBarKey`).
            .transformPreference(TopBarKey.self) { $0.title = true }
    }
}

// Finamp: `lib/l10n/app_en.arb`, `loginFlowServerSelectionHeading`
struct LoggedOutView: View {

    var body: some View {
        // On a short screen the page doesn't fit: it scrolls rather than cutting its text, centred when it fits.
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: StatusPages.spacing) {
                    FinampLogoTile(size: StatusPages.logoSize)
                    Text("Connect to Jellyfin")
                        .font(.headline)
                        .foregroundStyle(Color.fgPrimary)
                    Text("Log in to your server in Finamp on your iPhone.")
                        .font(.footnote)
                        .foregroundStyle(Color.fgSecondary)
                        .multilineTextAlignment(.center)
                    // The watch can play its downloads even when Finamp on the iPhone is logged out.
                    Button("Use Watch Mode") { WatchMode.shared.turnOn() }
                        .tint(Color.finampBlue)
                }
                .scenePadding(.horizontal)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .background(Color.appBackground)
    }
}

#Preview {
    ContentView()
}


// The sign's height on the screen, by its centre, so every symbol sits alike whatever its drawn height. Beside the
// clock: the middle of the clock's digits (`WatchClock.centre`). Under a centred clock: its
// bottom `liftAboveContent` above the page's top line, lowered toward that line (never below it) if its top would come
// within `clearUnderClock` of the clock's digits (`WatchClock.bottom`).
struct SignLine: ViewModifier {
    let place: ActivityPlace

    static func centre(_ place: ActivityPlace) -> CGFloat {
        let half = ActivityStatus.iconSize / 2
        switch place {
        case .besideCentredClock, .besideClockOnRight:
            return WatchClock.centre
        case .underCentredClock:
            let floor = WatchMetrics.shared.topInset
            let lowest = floor - half
            let wanted = floor - ActivityStatus.liftAboveContent - half
            let clear = WatchClock.bottom + ActivityStatus.clearUnderClock + half
            return min(lowest, max(wanted, clear))
        }
    }

    func body(content: Content) -> some View {
        content.frame(height: max(ActivityStatus.iconSize, Self.centre(place) * 2))
    }
}
