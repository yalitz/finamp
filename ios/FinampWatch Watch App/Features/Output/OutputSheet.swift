import SwiftUI

// The Output sheet: where the music plays and its volume on the crown, and the mode (Remote or Watch Mode). The output
// itself is chosen in watchOS's Now Playing or on the iPhone (Choose Output's page): watchOS gives apps no picker.
// Finamp: `lib/menus/output_menu.dart`, `showOutputMenu`
struct OutputSheet: View {
    @State private var output: (route: String, routeType: String)?
    @State private var retryID = 0
    @State private var error: String?
    // The mode: Remote (the watch controls Finamp on the iPhone) or Watch Mode (the watch plays by itself).
    @State private var showSource = false
    @Environment(\.scenePhase) private var scenePhase
    // Choose Output's page: where the output is chosen (Remote: Apple's Now Playing or the iPhone; Watch Mode: Now Playing or
    // Control Center), as watchOS gives apps no output picker of their own.
    @State private var showOutputHelp = false
    // The iPhone's answer to "Open on iPhone", in watchOS's alert once Choose Output's page has closed.
    @State private var pickerMessage: LocalizedStringKey?
    @State private var showPickerMessage = false
    private var watchMode: WatchMode { .shared }
    // The button's icon follows its label's text.
    @ScaledMetric(relativeTo: .footnote) private var castSize = TextSize.atLarge(.footnote) * OutputLayout.castToText

    var body: some View {
        // The task belongs to the sheet so switching between loading, controls and errors leaves it running.
        ZStack {
            if let output {
                OutputControls(route: output.route, routeType: output.routeType, crownEnabled: !showSource && scenePhase == .active)
            } else if let error {
                // A phone error can fill the screen, so Choose Output follows it (`ScrollingActionPage`).
                ScrollingActionPage {
                    RetryView(message: error, inList: true) { retryID += 1 }
                } action: {
                    chooseOutput
                }
            } else {
                VStack(spacing: OutputLayout.loadingSpacing) {
                    Circle().fill(Color.listFill).frame(width: OutputLayout.loadingIcon, height: OutputLayout.loadingIcon)
                    SkeletonBar(widthFraction: 0.3, height: 8)
                    SkeletonBar(widthFraction: 0.45, height: 12)
                    SkeletonBar(widthFraction: 0.7, height: 6)
                }
                .skeletonPulse()
            }
        }
        // The whole screen in every state: the status sign (`watchSheetChrome`) is placed from the sheet's top, and
        // the loading placeholder alone put it in the middle of the page.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if output != nil || error == nil { chooseOutput }
        }
        .alert(Text(pickerMessage ?? ""), isPresented: $showPickerMessage) {
            Button("OK", role: .cancel) {}
        }
        // A page, not watchOS's alert: an alert drops the Now Playing icon from its text.
        .sheet(isPresented: $showOutputHelp) {
            NavigationStack { OutputHelpPage(watchMode: watchMode.isOn, openOnPhone: openPicker) }
                .watchSheetChrome(appBackground: true)
        }
        // The top corner leaves room for the mode switch even on small watches.
        // A top-right button: the status sign finds the clock centred (`TopBarKey`).
        .topBarTrailingButton()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSource = true
                } label: {
                    UpperIcon(systemName: watchMode.isOn ? "applewatch" : "iphone")
                }
                .upperButtonStyle()
                .accessibilityLabel(watchMode.isOn ? "Watch Mode" : "Remote Mode")
            }
        }
        .sheet(isPresented: $showSource) {
            NavigationStack {
                ModeSheet(onSwitch: switchSource)
            }
            .environment(\.reportsListRowEdge, false)
            .watchSheetChrome()
            .presentationBackground(Color.appBackground)
        }
        // The other source has its own output and volume.
        .onChange(of: AccountStore.shared.source) {
            output = nil
            retryID += 1
        }
        .task(id: retryID) { if output == nil { await load() } }
        // The phone pushes every route change, so the sheet follows headphones connected or removed while it's open.
        .onChange(of: PhoneVolume.shared.route.map { "\($0.name)|\($0.type)" }) {
            if output != nil, let route = PhoneVolume.shared.route { output = (route.name, route.type) }
        }
    }

    // In both modes: it opens Choose Output's page (where the output is chosen).
    private var chooseOutput: some View {
        SheetBottomButton(action: { showOutputHelp = true }) {
            Label {
                Text("Choose Output")
            } icon: {
                FinampIcon(systemName: "airplayaudio", size: castSize)
            }
        }
    }

    private func load() async {
        error = nil
        do {
            output = try await PhoneConnection.shared.output()
        } catch is CancellationError {
            // The sheet closed or its task started over: nothing to show.
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func switchSource() {
        if watchMode.isOn {
            watchMode.turnOff()
        } else {
            watchMode.turnOn()
        }
    }

    // Remote: the iPhone is asked to show its output picker (from Choose Output's page, which closes at once); its
    // answer then shows on this sheet in watchOS's alert, as before the page. A locked iPhone shows the picker once
    // Finamp is in front again (within two minutes, `WatchBridge`).
    private func openPicker() {
        Task {
            do {
                switch try await PhoneConnection.shared.showOutputPicker() {
                case .shown: pickerMessage = "Choose the output on your iPhone"
                case .pending: pickerMessage = "Open Finamp on your iPhone to choose the output"
                case .unavailable: pickerMessage = "Choose the output in Control Center on your iPhone"
                }
            } catch {
                pickerMessage = "iPhone not reachable"
            }
            showPickerMessage = true
        }
    }
}

// Choose Output's page: where the output is chosen, as watchOS gives apps no output picker of their own. Remote: Apple's
// Now Playing on this watch (it picks the iPhone's output too) or the iPhone, which "Open on iPhone" asks to show its
// picker and closes the page. Watch Mode: Now Playing or Control Center. The Now Playing symbol is
// drawn for recognition only.
private struct OutputHelpPage: View {
    let watchMode: Bool
    let openOnPhone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    // The icon in the text's line, as tall as the text's capitals and a little more.
    @ScaledMetric(relativeTo: .footnote) private var iconSize = OutputLayout.nowPlayingInlineSize

    // Apple's Now Playing icon inside the sentence: drawn once into an image, which a line of text can hold, on the line's
    // baseline and a little under it, as an emoji sits.
    private var nowPlayingIcon: Text {
        let renderer = ImageRenderer(content: NowPlayingIcon().frame(width: iconSize, height: iconSize))
        renderer.scale = displayScale
        guard let image = renderer.uiImage else { return Text(verbatim: "") }
        return Text(Image(uiImage: image)).baselineOffset(-iconSize * OutputLayout.nowPlayingBelowBaseline)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OutputLayout.helpSpacing) {
                Group {
                    if watchMode {
                        Text("For now, the output can only be changed in \(nowPlayingIcon) Now Playing or in Control Center.")
                    } else {
                        Text("For now, the output can only be changed in \(nowPlayingIcon) Now Playing on this watch, or on your iPhone.")
                    }
                }
                .font(.footnote)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                if !watchMode {
                    SheetBottomButton(padded: false, action: {
                        openOnPhone()
                        dismiss()
                    }) {
                        Label {
                            Text("Open on iPhone")
                        } icon: {
                            FinampIcon(systemName: "iphone", size: OutputLayout.switchIconSize)
                        }
                    }
                }
                SheetBottomButton(fill: Color.listFill, padded: false, action: { dismiss() }) {
                    Text(watchMode ? "OK" : "Cancel")
                        .foregroundStyle(Color.fgPrimary)
                }
            }
            .scenePadding(.horizontal)
        }
        .navigationTitle("Choose Output")
        .accentTitle()
    }
}

// Apple's Now Playing app's icon, drawn for recognition only: a white disc and bars from pink to orange, shortening to
// the right as a play sign (watchOS has no symbol for it).
private struct NowPlayingIcon: View {
    private static let bars: [CGFloat] = [1, 0.84, 0.68, 0.52, 0.38, 0.26]

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                Circle().fill(.white)
                HStack(alignment: .center, spacing: side * 0.045) {
                    ForEach(Array(Self.bars.enumerated()), id: \.offset) { _, height in
                        Capsule().frame(width: side * 0.06, height: side * 0.5 * height)
                    }
                }
                .foregroundStyle(LinearGradient(colors: [Color(red: 1, green: 0.24, blue: 0.55), Color(red: 1, green: 0.45, blue: 0.2)],
                                                startPoint: .leading, endPoint: .trailing))
                .offset(x: side * 0.03)
            }
            .frame(width: side, height: side)
        }
    }
}

// The last action scrolls with an explanation. Only the short volume controls keep it in a fixed place.
private struct SheetBottomButton<Content: View>: View {
    // Finamp's floating button (its primary container and the colour on it), as Finamp's own.
    var fill = Color.finampButton
    // A Home tile's outline round it, when it has a tile's fill.
    var outlined = false
    // Off for a button inside a page that has the scene's padding already (Choose Output's page).
    var padded = true
    let action: () -> Void
    @ViewBuilder let label: Content

    var body: some View {
        Button(action: action) {
            label
                .font(.footnote.weight(.semibold))
                // On the accent's fill, Finamp's colour on it; on a tile's light fill, the text colour.
                .foregroundStyle(outlined ? Color.fgPrimary : Color.onFinampButton)
                .lineLimit(1)
                .minimumScaleFactor(OutputLayout.minimumTextScale)
                .padding(.horizontal, OutputLayout.buttonLabelInset)
                .frame(maxWidth: .infinity)
                .padding(.vertical, OutputLayout.buttonPadding)
                .background(fill, in: RoundedRectangle(cornerRadius: HomeTiles.cornerRadius, style: .continuous))
                .overlay {
                    if outlined {
                        RoundedRectangle(cornerRadius: HomeTiles.cornerRadius, style: .continuous)
                            .strokeBorder(Color.finampBlue.opacity(OutputLayout.outline), lineWidth: OutputLayout.outlineWidth)
                    }
                }
                .touchMargin()
        }
        .buttonStyle(.plain)
        .modifier(ScenePaddingIf(padded))
    }
}

private struct ScenePaddingIf: ViewModifier {
    let on: Bool
    init(_ on: Bool) { self.on = on }
    func body(content: Content) -> some View {
        if on { content.scenePadding(.horizontal) } else { content }
    }
}

// The mode page: the switch, then what the mode is; the description shows whole at every Text Size, scrolling.
private struct ModeSheet: View {
    let onSwitch: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var watchMode: Bool { WatchMode.shared.isOn }

    private var explanation: LocalizedStringKey {
        watchMode
            ? "The watch plays its own downloads, no iPhone needed. To add music, switch to Remote, then tap Download on a page or hold a track in a list."
            : "The watch controls Finamp on your iPhone, which plays the music."
    }

    var body: some View {
        // The switch first, with the Tabler device it switches to; the explanation, larger, under it. Scrolls when the
        // explanation is long.
        ScrollView {
            VStack(spacing: OutputLayout.modeButtonToText) {
                // Styled as a Home tile with an outline (a solid blue fill like Choose Output was too bright).
                SheetBottomButton(fill: Color.finampBlue.opacity(HomeTiles.fillOpacity), outlined: true, action: {
                    dismiss()
                    onSwitch()
                }) {
                    // The Tabler device, centred, its label, larger, under it; the label up to two lines. The button
                    // is always as high as the icon over two lines, so it keeps one size in both modes (as the genre
                    // page's count tiles), and a one-line label sits with its icon in the middle of that height.
                    ZStack {
                        modeButtonContent(Text(verbatim: " \n "))
                            .hidden()
                        modeButtonContent(Text(watchMode ? "Switch to Remote" : "Switch to Watch Mode"))
                    }
                }
                // The size of the app's other notes (`EmptyNote`, `RetryView`).
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(Color.fgSecondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scenePadding(.horizontal)
            }
        }
        .activityTitle(watchMode ? "Watch Mode" : "Remote Mode")
        .themedBackground()
    }

    private func modeButtonContent(_ label: Text) -> some View {
        VStack(spacing: OutputLayout.modeIconToLabel) {
            FinampIcon(systemName: watchMode ? "tabler-device-mobile" : "tabler-device-watch",
                       size: OutputLayout.modeIconSize)
                .foregroundStyle(Color.finampBlue)
            label
                .font(.body.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
    }
}

// Finamp volume multiplies with iPhone volume and has no effect during AirPlay.
@Observable
// Finamp: `lib/services/music_player_background_task.dart`, `PlayerVolumeController._updateVolume`
final class PhoneVolume {
    static let shared = PhoneVolume()
    // The phone's Finamp volume as last observed: its pushes, a fresh read, or its acceptance of a change.
    private(set) var value: Double?
    // The crown's newest value the phone hasn't confirmed yet (`PhoneConnection.sendVolumes`). One value for every
    // screen with the crown (Playback, the Output sheet), so a turn on one carries on from the other.
    var wanted: Double?
    var airPlay = false
    // The phone's audio route, pushed on every change.
    var route: (name: String, type: String)?
    @ObservationIgnored private var acceptedAt = Date.distantPast
    @ObservationIgnored private var recheck: Task<Void, Never>?

    // What the crown and the volume labels show: the change on its way, else the phone's volume.
    var shown: Double { known ?? 1 }
    // The same, nil while the phone hasn't told it: the crown stays off until then.
    var known: Double? { wanted ?? value }

    // A push or context from the phone. Just after the phone accepted a change, a different pushed value may be an
    // older one still on its way, or a real change made on the phone: rather than take or drop it, ask the phone.
    func pushed(_ volume: Double) {
        let maybeOlder = Date.now.timeIntervalSince(acceptedAt) < ConnectionPolicy.Volume.olderPushWindow && abs(volume - (value ?? -1)) > 0.005
        guard maybeOlder else {
            value = volume
            return
        }
        recheck?.cancel()
        recheck = Task { await PhoneConnection.shared.recheckVolume() }
    }

    // A fresh read of the phone's volume, or (`accepted`) the phone's acceptance of a change to it.
    func observed(_ volume: Double, accepted: Bool = false) {
        value = volume
        if accepted { acceptedAt = .now }
    }

}

// The volume shown is the shared one (`PhoneVolume.shown`), the same as Playback's, or the device's own (`DeviceVolume`):
// the switch at the bar's left end picks which the crown and the bar set; Watch Mode has only the watch's. In Remote the
// bar can be dragged too.
private struct OutputControls: View {
    let route: String
    let routeType: String
    // Off while the mode sheet covers it, as Playback's is under its sheets: two of watchOS's crown users take the crown
    // from each other.
    var crownEnabled = true
    private var phoneVolume: PhoneVolume { .shared }
    @AppStorage(CrownVolume.key) private var deviceChosen = false
    private var watchMode: Bool { WatchMode.shared.isOn }
    // Watch Mode has only the watch's own volume (`CrownVolume`).
    private var device: Bool { watchMode || deviceChosen }
    // AirPlay leaves Finamp's volume to the receiver (Remote only: the watch doesn't AirPlay).
    private var airPlay: Bool { !device && !watchMode && phoneVolume.airPlay }

    // Watch Mode: a hint in the volume line's place for a moment (`TouchHints`): "Can't drag in this mode" on a touch on
    // the bar, and, with nothing playing (the watch then can't read its volume), "Start playback to see the volume" on
    // the first turn of the crown.
    @State private var hint = TouchHint<LocalizedStringKey>()

    // The bar's level: the device's or Finamp's, whichever the crown sets.
    private var level: Double { device ? DeviceVolume.shared.level ?? 0 : phoneVolume.shown }
    // Watch Mode with nothing in Playback: Finamp's audio session isn't active, and watchOS then doesn't keep the level it
    // gives (`AVAudioSession.outputVolume`) up to date, so even a first reading may be an old one. The bar shows that
    // last reading in grey, and the level "?", until a track is in Playback; the crown still sets the volume.
    private var levelUnknown: Bool { watchMode && !NowPlayingStore.shared.nowPlaying.hasTrack }
    private var levelText: String { levelUnknown ? "?" : String(FinampFormat.percent(level)) }

    var body: some View {
        controls.phoneVolumeCrown(enabled: crownEnabled, showsBar: false)
            .touchHint($hint)
            .onChange(of: DeviceVolume.shared.changing) { _, turning in
                if turning, !NowPlayingStore.shared.nowPlaying.hasTrack { show("Start playback to see the volume") }
            }
    }

    private var controls: some View {
        // No scrolling here (the crown sets the volume), so everything fits on 40 mm too: the route's icon on the line of
        // its name, and the crown hint only where it fits on the volume's line.
        VStack(spacing: 0) {
            gap
            VStack(spacing: OutputLayout.spacing) {
                Text("Playing on")
                    .font(.caption2)
                    .foregroundStyle(Color.fgSecondary)
                Label {
                    Text(routeName)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                } icon: {
                    FinampIcon(systemName: routeIcon, size: OutputLayout.routeIconSize)
                        .foregroundStyle(Color.finampBlue)
                }
                .font(.headline)
            }
            gap
            VStack(spacing: OutputLayout.spacing) {
                HStack(spacing: OutputLayout.volumeRowSpacing) {
                    volumeSwitch
                    VolumeBar(level: airPlay ? 1 : level, enabled: draggable, unknown: levelUnknown,
                              set: setVolume, onLockedTouch: showCrownHint)
                    // Tabler's volume, as Playback's volume line.
                    Image("tabler-volume").icon(OutputLayout.switchIconSize)
                        .foregroundStyle(levelUnknown ? Color.fgSecondary : Color.finampBlue)
            }
                .foregroundStyle(Color.fgSecondary)
                Group {
                    if device, watchMode, let hint = hint.value {
                        // In this line's place, so the sheet is laid out as Remote's.
                        Text(hint)
                            .lineLimit(1)
                            .minimumScaleFactor(OutputLayout.minimumTextScale)
                    } else if device {
                        ViewThatFits(in: .horizontal) {
                            Text("\(DeviceVolume.label) \(levelText)% · turn the crown")
                                .lineLimit(1)
                            Text("\(DeviceVolume.label) \(levelText)%")
                                .lineLimit(1)
                                .minimumScaleFactor(OutputLayout.minimumTextScale)
                        }
                    } else if airPlay {
                        Text("AirPlay sets the volume on the receiving device")
                    } else {
                        ViewThatFits(in: .horizontal) {
                            Text("Finamp volume \(FinampFormat.percent(phoneVolume.shown))% · turn the crown")
                                .lineLimit(1)
                            Text("Finamp volume \(FinampFormat.percent(phoneVolume.shown))%")
                                .lineLimit(1)
                                .minimumScaleFactor(OutputLayout.minimumTextScale)
                        }
                    }
            }
                    .font(.caption2)
                    .foregroundStyle(Color.fgSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            gap
        }
        // Spread over the page as Playback's rows are, the same gaps on every watch.
        .frame(maxHeight: .infinity)
        .scenePadding(.horizontal)
    }

    // Playback's gap between rows: grows to `gapMax` where there is room, down to `gapMin` on small watches.
    private var gap: some View {
        Spacer(minLength: PlaybackLayout.gapMin).frame(maxHeight: PlaybackLayout.gapMax)
    }

    // A finger on the bar sets the volume where it is, 1 % steps, as the crown would. Not the watch's own volume in
    // Watch Mode (only watchOS's control sets that, from the crown), nor Finamp's during AirPlay, nor a volume not
    // known yet.
    private var draggable: Bool {
        if device { return !watchMode && DeviceVolume.shared.level != nil }
        return !airPlay && phoneVolume.known != nil
    }

    // Only the crown changes the watch's volume (watchOS's own control), with or without a track.
    private func showCrownHint() { show("Can't drag in this mode") }

    private func show(_ text: LocalizedStringKey) {
        guard watchMode && device else { return }
        hint.show(text)
    }

    private func setVolume(_ volume: Double) {
        if device {
            DeviceVolume.shared.setPhone(volume)
        } else {
            PhoneConnection.shared.setVolume(volume)
        }
    }

    // In place of the bar's quiet speaker, at its left end: which volume the crown sets, the
    // device's (the iPhone's or the watch's) or Finamp's (its logo); a tap switches. Locked to the watch's in Watch Mode.
    private var volumeSwitch: some View {
        Button {
            withAnimation(.snappy) { deviceChosen.toggle() }
        } label: {
            Group {
                if device {
                    // Finamp's own Tabler devices, as the status sign's.
                    FinampIcon(systemName: watchMode ? "applewatch" : "iphone", size: OutputLayout.switchIconSize)
                } else {
                    FinampLogoMark(monochrome: true)
                        .frame(width: OutputLayout.switchIconSize, height: OutputLayout.switchIconSize)
                }
            }
                .foregroundStyle(Color.finampBlue)
                // A small chip the bar's height: a tinted fill and an outline say it can be tapped (watchOS's standard
                // round button was too large here).
                .frame(width: OutputLayout.switchSize, height: OutputLayout.switchSize)
                .background(Color.finampBlue.opacity(HomeTiles.fillOpacity), in: Circle())
                .overlay { Circle().strokeBorder(Color.finampBlue.opacity(OutputLayout.outline), lineWidth: OutputLayout.outlineWidth) }
                .touchMargin()
        }
        .buttonStyle(.plain)
        // Locked in Watch Mode, greyed out as disabled: the watch's own volume only.
        .disabled(watchMode)
        .accessibilityLabel(device ? "Crown sets the device volume" : "Crown sets Finamp volume")
    }

    // The watch's own speaker is "This Watch" (the system only calls it "Speaker"); headphones keep their name.
    private var routeName: String {
        if WatchMode.shared.isOn, route.isEmpty || routeType == "speaker" { return String(localized: "This Watch") }
        return route.isEmpty ? "iPhone" : route
    }

    // The route types are the names of `audio_session`'s `AVAudioSessionPort` the phone sends.
    private var routeIcon: String {
        // The watch's own speaker shows as the watch, as its name does.
        if WatchMode.shared.isOn, route.isEmpty || routeType == "speaker" { return "tabler-device-watch" }
        switch routeType {
        case "airPlay": return "tabler-cast"
        case "bluetoothA2dp", "bluetoothLe", "bluetoothHfp": return "tabler-bluetooth"
        case "headphones": return "tabler-headphones"
        case "carAudio": return "tabler-car"
        default: return "tabler-device-mobile"
        }
    }
}

// The Output sheet's volume bar: watchOS's own bar, as it was; dragged or tapped, it sets the volume under the finger.
// Its touch area is the bar plus `TouchMargin.controls`, as Playback's bar (`ProgressLine`). A touch where it can't set
// the volume (Watch Mode) calls `onLockedTouch`.
private struct VolumeBar: View {
    let level: Double
    let enabled: Bool
    // The level isn't known (Watch Mode with nothing playing): its last reading, in grey.
    var unknown = false
    let set: (Double) -> Void
    let onLockedTouch: () -> Void
    // The bar's width, read only to turn a touch into a level (never fed back into the layout); 0 until measured.
    @State private var width: CGFloat = 0

    var body: some View {
        ProgressView(value: min(max(level, 0), 1))
            .tint(unknown ? Color.fgSecondary : Color.finampBlue)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .touchMargin()
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled else { return onLockedTouch() }
                guard width > 0 else { return }
                let fraction = min(max(drag.location.x / width, 0), 1)
                set((fraction * 100).rounded() / 100)
            })
            .accessibilityElement()
            .accessibilityLabel("Volume")
            .accessibilityValue(unknown ? "?" : "\(FinampFormat.percent(level))%")
            // VoiceOver sets it in 5% steps by swiping up or down, where a finger could set it.
            .accessibilityAdjustableAction { direction in
                guard enabled else { return }
                switch direction {
                case .increment: set(min(level + OutputLayout.volumeAdjustStep, 1))
                case .decrement: set(max(level - OutputLayout.volumeAdjustStep, 0))
                @unknown default: break
                }
            }
    }
}

private enum OutputLayout {
    // The loading placeholder: the output's icon, then its lines.
    static let loadingSpacing: CGFloat = 10
    static let loadingIcon: CGFloat = 28
    // The cast icon is larger than its label because Tabler leaves a margin inside the glyph's box.
    static let castToText: CGFloat = 1.3
    static let volumeRowSpacing: CGFloat = 6
    // VoiceOver's step on the volume bar, as on Playback's progress line.
    static let volumeAdjustStep: Double = 0.05
    // The switch beside the bar: the chip and its icon (its fill and outline a Home tile's, as the mode button's).
    static let switchSize: CGFloat = 30
    static let switchIconSize: CGFloat = 16
    // The 40 and 41 mm watches (under 220 pt tall): the sheet's rows closer together, Choose Output's button lower, so
    // the sheet fits without scrolling.
    static let compact = Margins.screenSize.height < 220
    static var spacing: CGFloat { compact ? 4 : 8 }
    // Room inside the button around its label and icon (tighter padding looked too cramped).
    static var buttonPadding: CGFloat { compact ? 8 : 10 }
    static let buttonLabelInset: CGFloat = 10
    // Choose Output's page: between its text and its buttons.
    static let helpSpacing: CGFloat = 10
    // Apple's Now Playing icon in Choose Output's text: its side at Large, and how much of it sits under the baseline.
    static let nowPlayingInlineSize: CGFloat = 16
    static let nowPlayingBelowBaseline: CGFloat = 0.2
    static let routeIconSize: CGFloat = 18
    // The mode page: the icon in its switch button, and the gap to the explanation under it.
    static let modeIconSize: CGFloat = 24
    static let modeIconToLabel: CGFloat = 4
    // The outline round the mode button and the volume chip.
    static let outline: Double = 0.6
    static let outlineWidth: CGFloat = 1
    static let modeButtonToText: CGFloat = 10
    // One line for the button's label and the volume line, smaller rather than cut on 40 mm.
    static let minimumTextScale: CGFloat = 0.75
}
