import AVFoundation
import SwiftUI
import WatchKit

// The device's own volume on the crown (as Spotify's watch app does): the Output sheet's switch
// only changes which volume the crown sets, the device's or Finamp's; everything looks and behaves as with Finamp's
// (the bar beside the crown, 1% a click, the sheet's bar, Playback's "volume N%" line).
// - Remote mode, the iPhone's system volume: the crown works as for Finamp's volume and sends the newest value
//   (`setSystemVolume`, which the phone's bridge sets); the phone pushes the volume it has (`systemVolume`).
// - Watch Mode, the watch's own volume: watchOS gives no call to set it, so watchOS's volume control does, invisible
//   at rest and shown under the clock while it holds the crown (public WatchKit API, watchOS 6); the level is read
//   from the watch's audio session.

// Which volume the crown sets. Watch Mode has only the watch's own (watchOS's control): on a real watch the player's
// own volume (`AVPlayer.volume`, and a gain in its audio mix) changes nothing you hear.
enum CrownVolume {
    static let key = "crownSetsDeviceVolume"
    static var device: Bool { WatchMode.shared.isOn || UserDefaults.standard.bool(forKey: key) }
}

// The device's volume as last known: the iPhone's as the phone pushes it, the watch's from its audio session.
@Observable
final class DeviceVolume {
    static let shared = DeviceVolume()
    private(set) var phone: Double?
    private(set) var watch: Double? {
        didSet { if let oldValue, let watch, oldValue != watch { markChanging() } }
    }
    // watchOS's volume control holds the crown and shows under the clock, the Watch Mode sign beside the clock: from
    // our listener's first tick until `holdFor` after the last volume step (handing the crown back
    // after each turn flickered, so it stays with the control for `holdFor`).
    private(set) var changing = false
    @ObservationIgnored private var settle: Task<Void, Never>?
    // Pages showing watchOS's control; while there is one the level is read a few times a second as well as observed:
    // a change notice alone left the Output sheet's bar frozen on the old level.
    @ObservationIgnored private var readers = 0
    @ObservationIgnored private var reading: Task<Void, Never>?
    // When the phone last set a crown's value: its pushes just after may still be earlier values on their way.
    @ObservationIgnored private var setAt = Date.distantPast
    // The crown's newest iPhone volume the phone hasn't set yet.
    private(set) var wanted: Double?
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var observation: NSKeyValueObservation?

    private init() {
        observation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) { [weak self] session, _ in
            let volume = Double(session.outputVolume)
            DispatchQueue.main.async { self?.watch = volume }
        }
    }

    var level: Double? { WatchMode.shared.isOn ? watch : wanted ?? phone }

    @MainActor
    func startReading() {
        readers += 1
        guard reading == nil else { return }
        reading = Task { @MainActor in
            while !Task.isCancelled {
                let volume = Double(AVAudioSession.sharedInstance().outputVolume)
                if volume != watch { watch = volume }
                try? await Task.sleep(for: DeviceVolumeTiming.readEvery)
            }
        }
    }

    @MainActor
    func stopReading() {
        readers = max(readers - 1, 0)
        guard readers == 0 else { return }
        reading?.cancel()
        reading = nil
    }

    // Our crown listener felt the crown move (`WatchModeCrown`): a turn has begun, before any volume step.
    @MainActor
    func crownTouched() { markChanging() }

    @MainActor
    private func markChanging() {
        changing = true
        settle?.cancel()
        settle = Task { @MainActor in
            try? await Task.sleep(for: DeviceVolumeTiming.holdFor)
            if !Task.isCancelled { changing = false }
        }
    }

    // The phone's push of its volume. While the crown's values are on their way, and just after, a push may be an
    // earlier one arriving late: it would set the level back 1 or 2% under the crown, so the
    // crown's own value stands. Later pushes (the iPhone's buttons) are taken.
    @MainActor
    func pushed(_ volume: Double) {
        guard wanted == nil, Date.now.timeIntervalSince(setAt) >= ConnectionPolicy.Volume.olderPushWindow else {
            WatchLog.fine("iPhone volume \(FinampFormat.percent(volume))% pushed, ignored: the crown's \(FinampFormat.percent(level ?? 0))% stands")
            return
        }
        WatchLog.fine("iPhone volume \(FinampFormat.percent(volume))% pushed, taken")
        phone = volume
    }

    // The crown's iPhone volume: shown at once, sent as Finamp's volume is: one request at a time, the newest value next.
    @MainActor
    func setPhone(_ volume: Double) {
        wanted = volume
        guard !sending else { return }
        sending = true
        // Remote's iPhone volume, for the source it was turned in (dropped when Watch Mode comes on meanwhile).
        let source = AccountStore.shared.source
        Task { @MainActor in
            while let next = wanted {
                guard !WatchMode.shared.isOn, AccountStore.shared.source == source else {
                    wanted = nil
                    break
                }
                do {
                    let set = try await PhoneConnection.shared.setSystemVolume(next)
                    WatchLog.fine("iPhone volume: crown sent \(FinampFormat.percent(next))%, iPhone set \(FinampFormat.percent(set))%")
                    setAt = .now
                    if wanted == next {
                        phone = set
                        wanted = nil
                    }
                } catch {
                    // A newer crown turn made meanwhile is still sent.
                    if wanted == next { wanted = nil }
                    PhoneMessage.show(error)
                }
            }
            sending = false
        }
    }

    // Its name on the volume lines: "iPhone volume" or "Watch volume".
    static var label: String {
        WatchMode.shared.isOn ? String(localized: "Watch volume") : String(localized: "iPhone volume")
    }
}

extension PhoneConnection {
    // Sets the iPhone's system volume; answers the slider's accepted value (current system volume if no slider exists).
    // Observed volume arrives through `systemVolume`. Quiet and quick, as Finamp's volume (`setVolume`): a crown step
    // shows no waiting sign, and a failure still shows its message (`setPhone`).
    func setSystemVolume(_ volume: Double) async throws -> Double {
        let reply = try await request("setSystemVolume", ["volume": volume], replyTimeout: ConnectionPolicy.Volume.noAnswerAfter,
                                      quiet: true)
        guard let set = reply["result"] as? Double else { throw PhoneError.unexpectedReply }
        return set
    }
}

extension View {
    // Watch Mode: the watch's own volume, which only watchOS's own control can set (`WatchModeCrown`). `onTurn` runs
    // when the volume changes (Playback's volume line).
    func deviceVolumeCrown(enabled: Bool, onTurn: @escaping () -> Void) -> some View {
        modifier(WatchModeCrown(enabled: enabled, onTurn: onTurn))
    }
}

// The crown goes to one thing at a time, so two take turns with it. At rest our listener holds it: its first tick
// (`DeviceVolume.crownTouched`) hands it to watchOS's own control (the only way to set the watch's volume), which comes
// in sight under the clock while the Watch Mode sign moves beside the clock. The control keeps the crown, every turn
// setting the volume, until 5 s after the last volume step (`DeviceVolumeTiming.holdFor`); each step shows the
// level (the Output sheet's bar, Playback's line). Then the control fades, the sign returns under the clock and our
// listener takes the crown again. The control stays on screen throughout: putting it on screen at each turn, and
// handing the crown back after each one, flickered.
private struct WatchModeCrown: ViewModifier {
    let enabled: Bool
    let onTurn: () -> Void
    @State private var crown = WatchModeCrownLayout.start
    @FocusState private var listening: Bool
    private var volume: DeviceVolume { .shared }
    private var turning: Bool { enabled && volume.changing }

    func body(content: Content) -> some View {
        content
            .focusable(enabled && !turning)
            .focused($listening)
            .digitalCrownRotation($crown, from: WatchModeCrownLayout.range.lowerBound, through: WatchModeCrownLayout.range.upperBound,
                                  by: 1, sensitivity: .low, isContinuous: true, isHapticFeedbackEnabled: false)
            .digitalCrownAccessory(.hidden)
            .onChange(of: crown) { if enabled, !turning { volume.crownTouched() } }
            .onChange(of: turning) { _, now in if !now, enabled { listening = true } }
            // Back from a sheet or another page: the page stays mounted, so `onAppear` doesn't run again.
            .onChange(of: enabled) { _, now in if now, !turning { listening = true } }
            .onChange(of: volume.watch) { old, new in if enabled, old != nil, new != nil { onTurn() } }
            .onAppear { if enabled { listening = true } }
            .overlay {
                if enabled {
                    GeometryReader { proxy in
                        let origin = proxy.frame(in: .global).origin
                        let place = DeviceVolumeLayout.place(screenWidth: Margins.screenSize.width)
                        DeviceVolumeControl(holdsCrown: turning)
                            .frame(width: DeviceVolumeLayout.side, height: DeviceVolumeLayout.side)
                            .scaleEffect(place.side / DeviceVolumeLayout.side)
                            .frame(width: place.side, height: place.side)
                            .opacity(turning ? 1 : DeviceVolumeLayout.atRest)
                            .position(x: place.centre.x - origin.x, y: place.centre.y - origin.y)
                            .accessibilityHidden(!turning)
                    }
                    .onAppear { volume.startReading() }
                    .onDisappear { volume.stopReading() }
                }
            }
    }
}

private enum WatchModeCrownLayout {
    // Our listener's value: only its moves count, from the middle of a wide range.
    static let range: ClosedRange<Double> = 0...100_000
    static let start: Double = 50_000
}

// watchOS's control: it holds the crown only during a turn (`WatchModeCrown`), our listener the rest of the time.
private struct DeviceVolumeControl: WKInterfaceObjectRepresentable {
    let holdsCrown: Bool

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        WKInterfaceVolumeControl(origin: .local)
    }

    // Focus asked on the next turn of the run loop: asked while the view is being updated, it is lost.
    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        let holds = holdsCrown
        DispatchQueue.main.async { if holds { control.focus() } else { control.resignFocus() } }
    }

    static func dismantleWKInterfaceObject(_ control: WKInterfaceVolumeControl, coordinator: ()) {
        control.resignFocus()
    }
}

private enum DeviceVolumeTiming {
    // How often the level is read while watchOS's control is on screen.
    static let readEvery: Duration = .milliseconds(250)
    // How long watchOS's control keeps the crown after the last volume step.
    static let holdFor: Duration = .seconds(5)
}

private enum DeviceVolumeLayout {
    // The control's own size (it draws at this whatever its frame; a scale shrinks it).
    static let side: CGFloat = 36
    // At rest watchOS draws the control's circle at this share of its frame (measured on the 45 mm simulator: a 21.4 pt
    // frame drew a 22.5 pt circle); turning, its green ring grows past it.
    static let restingShare: CGFloat = 1.05
    // The resting circle this share of the top button.
    static let shareOfButton: CGFloat = 0.56
    // At rest: on screen but not seen (at 0 a view takes no part in hit testing).
    static let atRest: Double = 0.001

    // The control's frame side and centre on screen (global): centred across the screen, under the clock where the
    // Watch Mode sign is, its middle on the top buttons' bottom line.
    static func place(screenWidth: CGFloat) -> (side: CGFloat, centre: CGPoint) {
        let metrics = WatchMetrics.shared
        let button = metrics.topButtonHalf.map { $0 * 2 } ?? side
        let bottom = metrics.topButtonBottom > 0 ? metrics.topButtonBottom : metrics.topInset
        let circle = button * shareOfButton
        return (circle / restingShare, CGPoint(x: screenWidth / 2, y: bottom))
    }
}
