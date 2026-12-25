// This replaces the native watchOS playback scrubber with Finamp's progress line and seek handle.
// Seeking is restricted to the dot handle so horizontal page swipes do not trigger unintended seeks.
// Erik asked for the dot to act as a handle. Chaphasilor reported that swipes could seek by accident.
// A native slider or system scrubber owns the track gesture and cannot provide this interaction.
// Remove this layer when a native control can seek from the dot alone, pass swipes elsewhere to the page and stay adjustable with VoiceOver.

import SwiftUI

// The bar and what sits under it (the times) as one block, and the block is the touch area: as tall as the layout makes
// them on each watch and Text Size, plus `TouchMargin.controls`; the touch owner around it (`controlsStack`) takes the
// rest.
// Finamp: `lib/components/PlayerScreen/progress_slider.dart`, `__PlaybackProgressSliderState.build`
struct ProgressLine<Below: View>: View {
    let fraction: Double
    // The track's length in seconds, for VoiceOver's reading of the position.
    let duration: Double
    // Only the dot drags, preventing accidental seeks on page swipes: a drag from the dot and its touch margin moves
    // the position by how far the finger goes (no jump to the finger), and releasing it seeks. A touch anywhere else
    // on the block only thickens the line and lets a swipe go on to the page. nil keeps it display-only.
    var dragging = false
    // The drag's target while it's shown (nil when the preview ends: a release, a tap, a cancelled touch).
    var onScrub: ((Double?) -> Void)? = nil
    var onSeek: ((Double) -> Void)? = nil
    // The played part; the rest at 30%, as Finamp's slider (its inactive track is 35% of the same colour), and the dot.
    var tint: Color = .white
    @ViewBuilder let below: Below
    // A finger is on the block (a tap too): the line thickens. The system clears it when the touch ends or is
    // cancelled.
    @GestureState private var touched = false
    // This touch: the fraction it started at.
    @State private var start: Double?
    // The drag's last shown target, sought on release (the release reports a location up to 20 pt from it); nil
    // until the touch has moved `progressDragStart` (a tap).
    @State private var lastScrub: Double?
    // The block's width, read only to turn a drag into a fraction (never fed back into the layout); 0 until measured.
    @State private var width: CGFloat = 0
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: PlaybackLayout.barToTimes) {
            bar
            below
        }
        // It ends with the times row: no margin below it.
        .touchMargin([.top, .horizontal])
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Any touch on the block shows itself; it takes nothing from the page's own gestures.
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($touched) { _, touched, _ in touched = true },
                             including: onSeek == nil ? .none : .all)
        // A touch the system cancels never reaches `onEnded`: end it once `onEnded` has had its turn.
        .onChange(of: touched) { _, isTouched in
            guard !isTouched else { return }
            Task { @MainActor in
                await Task.yield()
                if start != nil, !touched { finish(seek: false) }
            }
        }
    }

    private var bar: some View {
        GeometryReader { geometry in
            // Whole screen pixels: an end drawn between pixels is smoothed differently at each position and seems to
            // pulse.
            let pixel = { (points: CGFloat) in (points * displayScale).rounded() / displayScale }
            let active = touched || dragging
            let line = pixel(active ? PlaybackLayout.progressLineTouched : PlaybackLayout.progressLine)
            let x = pixel(geometry.size.width * min(max(fraction, 0), 1))
            let dot = PlaybackLayout.progressDot
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(PlaybackLayout.progressRestOpacity)).frame(height: line)
                Capsule().fill(tint).frame(width: x, height: line)
                if onSeek != nil {
                    // The dot, and its touch area: what it draws plus `TouchMargin.controls` above and below, and a
                    // little less to the sides (`progressDotSideMargin`) (design rule 4), the only place a drag starts.
                    Circle().fill(tint)
                        .frame(width: dot, height: dot)
                        .touchMargin(horizontal: PlaybackLayout.progressDotSideMargin, vertical: TouchMargin.controls)
                        .highPriorityGesture(drag)
                        .offset(x: x - dot / 2)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(.easeOut(duration: PlaybackLayout.progressTouchAnimation), value: active)
        }
        .frame(height: PlaybackLayout.progressHeight)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(Self.spokenPosition(min(max(fraction, 0), 1) * duration, of: duration))
        // VoiceOver seeks in 5% steps by swiping up or down
        .accessibilityAdjustableAction { direction in
            guard let onSeek else { return }
            switch direction {
            case .increment: onSeek(min(fraction + PlaybackLayout.progressAdjustStep, 1))
            case .decrement: onSeek(max(fraction - PlaybackLayout.progressAdjustStep, 0))
            @unknown default: break
            }
        }
    }

    // Distance 0 so a touch shows at once; it becomes a drag only after `progressDragStart`, then follows the finger
    // from where the touch started. Measured on the screen: the dot it sits on moves with the drag, and in the dot's
    // own space each move changed the finger's position, so the dot shook and jumped.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($touched) { _, touched, _ in touched = true }
            .onChanged { drag in
                let start = self.start ?? fraction
                self.start = start
                guard width > 0, lastScrub != nil || abs(drag.translation.width) >= PlaybackLayout.progressDragStart
                else { return }
                let target = min(max(start + drag.translation.width / width, 0), 1)
                lastScrub = target
                onScrub?(target)
            }
            .onEnded { _ in finish(seek: true) }
    }

    // VoiceOver reads the position as Finamp's slider does: "2 Minutes 5 Seconds of 3 Minutes 40 Seconds", hours and
    // minutes only when there are any, part seconds cut off, the position kept within the track.
    // Finamp: `lib/components/PlayerScreen/progress_slider.dart`, `__PlaybackProgressSliderState.build`
    private static func spokenPosition(_ position: Double, of duration: Double) -> String {
        func spoken(_ seconds: Double) -> String {
            let whole = seconds.isFinite ? max(seconds.rounded(.down), 0) : 0
            let total = whole < Double(Int.max) ? Int(whole) : Int.max
            let h = total / 3600, m = total % 3600 / 60, s = total % 60
            return (h > 0 ? "\(h) \(String(localized: "Hours")) " : "")
                + (m > 0 ? "\(m) \(String(localized: "Minutes")) " : "")
                + "\(s) \(String(localized: "Seconds"))"
        }
        // Finamp: `lib/l10n/app_en.arb`, `timeFractionTooltip`
        return String(localized: "\(spoken(position)) of \(spoken(duration))")
    }

    // A drag's release seeks its last shown target; a tap or a cancelled touch seeks nothing. Either way the preview
    // ends and the next touch starts fresh.
    private func finish(seek: Bool) {
        if seek, let lastScrub { onSeek?(lastScrub) } else { onScrub?(nil) }
        start = nil
        lastScrub = nil
    }
}

private extension PlaybackLayout {
    static let progressLine: CGFloat = 3.6
    // Under a finger the line thickens (Apple's bars do too), still inside `progressHeight`.
    static let progressLineTouched: CGFloat = 6
    static let progressHeight: CGFloat = 10
    // The dot, the bar's handle: Finamp's ratio, its 7-radius dot on a 3.5 line, so four times the line.
    // Finamp: `lib/components/PlayerScreen/progress_slider.dart`, `__PlaybackProgressSliderState.build`
    static let progressDot: CGFloat = 14
    // The dot's touch area reaches less far to the sides than the shared margin: narrowed to 22 pt by eye, since at 24
    // the area felt too wide on the wrist. Above and below it keeps `TouchMargin.controls`.
    static let progressDotSideMargin: CGFloat = 4

    // The progress bar: the part still to play, how far a finger moves before it drags (a shorter move is a tap, which
    // never seeks), the touch's ease in and out, and VoiceOver's step.
    static let progressRestOpacity: Double = 0.3
    static let progressDragStart: CGFloat = 4
    static let progressTouchAnimation: Double = 0.15
    static let progressAdjustStep: Double = 0.05
}
