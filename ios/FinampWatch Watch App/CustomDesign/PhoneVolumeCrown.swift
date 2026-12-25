// This replaces the default watchOS Crown adjustment and feedback with control of the phone's Finamp volume.
// Keeps Finamp's own volume available on the Crown without watchOS's scroll indicator moving downward as volume rises.
// The Playback volume readout disappears when Crown rotation stops.
// System Now Playing controls system output volume. A direct Crown binding moves the indicator the wrong way, and automatic visibility shows it on screen touches.
// Remove this layer when native Crown feedback can adjust Finamp's gain and show the correct level only while turning, with adjustment disabled during AirPlay.

import SwiftUI

extension View {
    // The crown sets the phone's volume (`PhoneVolume`); disabled during AirPlay.
    func phoneVolumeCrown(enabled: Bool = true, showsBar: Bool = true, onTurn: @escaping () -> Void = {}) -> some View {
        modifier(PhoneVolumeCrown(enabled: enabled, showsBar: showsBar, onTurn: onTurn))
    }
}

private struct PhoneVolumeCrown: ViewModifier {
    let enabled: Bool
    let showsBar: Bool
    let onTurn: () -> Void
    // Use crown deltas; binding volume directly makes the scroll bar move downward as volume rises.
    @State private var crown = VolumeCrown.start
    // Shown only while the crown turns: with .automatic, watchOS also shows it when the screen is touched.
    @State private var turning = false
    @State private var hideBar: Task<Void, Never>?
    @State private var endTurn: Task<Void, Never>?
    // A turn changes the volume only once it has gone `VolumeCrown.startAfter` one way: the clicks
    // held until then, and whether this turn has started. Both start over when the crown rests or turns back first.
    @State private var held: Double = 0
    @State private var started = false
    // At 0% or 100% with the crown still turning that way: nothing changes, so the crown gives no clicks.
    @State private var pinned = false
    private var phoneVolume: PhoneVolume { .shared }
    // The Output sheet's switch: the crown sets the device's own volume instead (`DeviceVolume`), as it looks here.
    @AppStorage(CrownVolume.key) private var deviceChosen = false

    // The iPhone's system volume instead of Finamp's (`DeviceVolume`): the same crown, bar and steps.
    private var systemVolume: Bool { deviceChosen }
    // What the crown starts from and the bar shows; nil while the watch doesn't know it yet, and the crown is off.
    private var current: Double? { systemVolume ? DeviceVolume.shared.level : phoneVolume.known }
    private var shown: Double { current ?? 0 }

    func body(content: Content) -> some View {
        // Watch Mode: the watch's own volume, which only watchOS's control can set (`CrownVolume`).
        if WatchMode.shared.isOn {
            content.deviceVolumeCrown(enabled: enabled, onTurn: onTurn)
        } else {
            crownVolume(content)
        }
    }

    private func crownVolume(_ content: Content) -> some View {
        content
            // AirPlay sets Finamp's volume on the receiver; the iPhone's own volume still applies.
            .focusable(enabled && current != nil && (systemVolume || !phoneVolume.airPlay))
            .digitalCrownRotation($crown, from: VolumeCrown.range.lowerBound, through: VolumeCrown.range.upperBound, by: VolumeCrown.step, sensitivity: .low, isContinuous: true,
                                  // Finamp: `lib/services/feedback_helper.dart`, `FeedbackHelper.feedback`
                                  // Clicks only while the volume moves: not before the start, not at an end.
                                  isHapticFeedbackEnabled: Haptics.enabled && started && !pinned)
            .onChange(of: crown) { old, new in
                let step = new - old
                guard abs(step) < VolumeCrown.wrapGuard else { return }
                // Every click keeps the turn alive: a short rest ends it (the start counts again); the bar stays as
                // long as Playback's volume line.
                endTurn?.cancel()
                endTurn = Task {
                    try? await Task.sleep(for: .seconds(PlaybackLayout.volumeShownFor))
                    if !Task.isCancelled {
                        started = false
                        held = 0
                        pinned = false
                    }
                }
                hideBar?.cancel()
                hideBar = Task {
                    try? await Task.sleep(for: .seconds(PlaybackLayout.volumeLineShownFor))
                    if !Task.isCancelled { turning = false }
                }
                // The bar shows from the first click.
                turning = true
                if !started {
                    // Turning back before the start counts afresh.
                    if held != 0, (held > 0) != (step > 0) { held = 0 }
                    held += step
                    guard abs(held) >= VolumeCrown.startAfter - VolumeCrown.rounding else { return }
                    // The clicks before only start it: the volume moves from this one on, 1% a click.
                    started = true
                    held = 0
                }
                // From what's shown: the change still on its way, else the phone's volume.
                let from = shown
                let next = min(1, max(0, from + step))
                pinned = next == from
                guard !pinned else { return }
                onTurn()
                if systemVolume {
                    DeviceVolume.shared.setPhone(next)
                } else {
                    PhoneConnection.shared.setVolume(next)
                }
            }
            .digitalCrownAccessory {
                // Plain from the first click: a fade through the 3 starting clicks only flickered.
                Capsule()
                    .fill(Color.white.opacity(VolumeCrown.trackOpacity))
                    .frame(width: VolumeCrown.barWidth, height: VolumeCrown.barHeight)
                    .overlay(alignment: .bottom) {
                        Capsule()
                            .fill(Color.finampBlue)
                            .frame(width: VolumeCrown.barWidth, height: max(VolumeCrown.barWidth, VolumeCrown.barHeight * shown))
                    }
            }
            .digitalCrownAccessory(showsBar && turning ? .visible : .hidden)
    }
}

private enum VolumeCrown {
    // The crown turns a value in this range, from its middle; only its steps are used (`step` per crown click), and a
    // jump of `wrapGuard` or more is the value wrapping at an end.
    static let range: ClosedRange<Double> = 0...1000
    static let start: Double = 500
    // 1% per Crown click.
    static let step: Double = 0.01
    static let wrapGuard: Double = 1
    // How far one turn goes before the volume moves: 3 clicks one way, so a brush of the crown
    // changes nothing. `rounding` absorbs the sums' floating-point error.
    static let startAfter: Double = 0.03
    static let rounding: Double = 0.000_1
    // The bar beside the crown.
    static let barWidth: CGFloat = 5
    static let barHeight: CGFloat = 40
    static let trackOpacity: Double = 0.25
}
