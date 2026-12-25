// This replaces native watchOS overflow handling for titles, stats and chip rows.
// Playback keeps Finamp's player and chip settings, and overflowing content would otherwise widen the page.
// The intrinsic height also lets ViewThatFits recover the chip row after Text Size shrinks.
// Native Text wraps or truncates, and a horizontal ScrollView needs a gesture to reveal overflow.
// Remove this layer when native overflow can keep the line height, loop automatically and stay still with Reduce Motion or while dimmed.

import SwiftUI

// Finamp: `lib/services/scrolling_text_helper.dart`, `ScrollingTextHelper.build`
struct Marquee<Content: View>: View {
    // Centre content that fits instead of leading-aligning it.
    var centered = false
    @ViewBuilder let content: Content

    @State private var contentSize: CGSize = .zero
    @State private var containerWidth: CGFloat = 0
    // Still while dimmed, with Reduce Motion on (Settings → Accessibility), and with VoiceOver on (it reads the whole
    // text, and moving items are hard to touch): then text that doesn't fit stays at its start, cut at the edge.
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var overflows: Bool { contentSize.width > containerWidth + 1 }
    // One rest and one pass of the line, in seconds.
    private var cycle: Double { Double((contentSize.width + MarqueeLayout.gap) / MarqueeLayout.speed) + MarqueeLayout.pause }

    var body: some View {
        // Only the content's height counts in the layout (its width would widen the page). The height comes straight
        // from the content, not from a size measured on screen: a layout that is measured but not shown (Playback's
        // `ViewThatFits`) must see the current Text Size, or it keeps the info line hidden after Text Size shrinks.
        content
            .fixedSize()
            .hidden()
            .frame(width: 0, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
            .overlay(alignment: .leading) {
                ZStack(alignment: .leading) {
                    content
                        .fixedSize()
                        .hidden()
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
                    if overflows, scenePhase == .active, !reduceMotion, !voiceOver {
                        // Single 30 fps timeline drives both scroll offset and edge-fade mask (instead of two 60 fps timelines).
                        // It draws nothing new while the line rests at its start (see `MarqueeSchedule`).
                        TimelineView(MarqueeSchedule(cycle: cycle)) { context in
                            let time = MarqueeLayout.time(at: context.date, cycle: cycle)
                            let moving = time >= MarqueeLayout.pause
                            HStack(spacing: MarqueeLayout.gap) {
                                content
                                // The copy that scrolls in behind it: VoiceOver reads the content once.
                                content.accessibilityHidden(true)
                            }
                            .fixedSize()
                            .offset(x: moving ? -CGFloat(time - MarqueeLayout.pause) * MarqueeLayout.speed : 0)
                            .frame(width: containerWidth, alignment: .leading)
                            .mask { edgeMask(leadingFade: moving) }
                        }
                    } else if overflows {
                        content.fixedSize()
                            .frame(width: containerWidth, alignment: .leading)
                            .mask { edgeMask(leadingFade: false) }
                    } else {
                        content.fixedSize()
                            .frame(width: centered ? max(containerWidth, contentSize.width) : nil)
                    }
                }
            }
            .clipped()
    }

    // The play pills' scroll shade on every line that overflows: the end fades while there
    // is more to come, the start while the line is moving past it.
    private func edgeMask(leadingFade: Bool) -> some View {
        HStack(spacing: 0) {
            if leadingFade {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: MarqueeLayout.edgeFade)
            }
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: MarqueeLayout.edgeFade)
        }
    }
}

// The marquee's frame times: every `frameInterval` while the line moves, and one frame at the start of each cycle,
// which then stays on screen through the whole rest. During the rest every frame would draw that same picture
// (offset 0, no leading fade), so the 3 s rest costs one frame instead of 90.
// Each time is worked out with `MarqueeLayout.time`, the formula the marquee draws with, so the two always agree.
private struct MarqueeSchedule: TimelineSchedule {
    let cycle: Double

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> some Sequence<Date> {
        sequence(first: startDate) { date in
            let time = MarqueeLayout.time(at: date, cycle: cycle)
            // Resting: the next frame is the first one that moves.
            if time < MarqueeLayout.pause { return date + (MarqueeLayout.pause - time) + MarqueeLayout.phaseNudge }
            // Moving: the next step, or the start of the next cycle (its rest frame) if that comes first.
            let cycleEnd = date + (cycle - time)
            let step = date + MarqueeLayout.frameInterval
            return step < cycleEnd ? step : cycleEnd + MarqueeLayout.phaseNudge
        }
    }
}

// Finamp: `lib/components/one_line_marquee_helper.dart`, `OneLineMarqueeHelper.build`
private enum MarqueeLayout {
    // The gap before the text repeats is half the gap in Finamp's player.
    // Finamp: `lib/services/scrolling_text_helper.dart`, `ScrollingTextHelper.build`
    static let gap: CGFloat = 30
    // Finamp: `lib/services/scrolling_text_helper.dart`, `ScrollingTextHelper.build`
    static let speed: CGFloat = 40
    // Finamp's 1 s plus 2 s, so a line rests longer before it scrolls again.
    // Finamp: `lib/services/scrolling_text_helper.dart`, `ScrollingTextHelper.build`
    static let pause: Double = 3
    // The fade at an edge the line runs past.
    static let edgeFade: CGFloat = 14
    // 30 fps halves marquee CPU/GPU load on older watches while keeping 40 pt/s motion smooth.
    static let frameInterval: TimeInterval = 1.0 / 30
    // A frame at the start of a rest or of the movement is placed this much after it, so rounding in the time
    // arithmetic can't land it just before and draw the phase that ended. 1 ms, far below one frame.
    static let phaseNudge: TimeInterval = 0.001

    // Where the line is in its cycle at a date: the first `pause` seconds it rests, then it moves.
    // Taken from the clock, so every marquee with the same width is in step and a redraw never restarts it.
    static func time(at date: Date, cycle: Double) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
    }
}
