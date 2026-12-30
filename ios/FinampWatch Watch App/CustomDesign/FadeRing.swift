import SwiftUI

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
