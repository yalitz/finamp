import SwiftUI
import UIKit
import WidgetKit

// Finamp's complications: the launcher, and Finamp's quick actions.
@main
struct FinampComplications: WidgetBundle {
    var body: some Widget {
        FinampComplication()
        ProgressComplication()
        QueueRingComplication()
        TitleComplication()
        NowPlayingComplication()
        QueueComplication()
        QuickActionComplication<ShuffleTracks>()
        QuickActionComplication<RandomFavorite>()
        QuickActionComplication<SurpriseMe>()
    }
}

struct FinampComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinampLauncher", provider: LauncherProvider()) { _ in
            LauncherView()
        }
        .configurationDisplayName("Finamp")
        .description("Opens Finamp.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
        // Remove WidgetKit's default inset so the icon fills the circle.
        .contentMarginsDisabled()
    }
}

// The launcher shows nothing that changes: one entry, never reloaded.
struct LauncherProvider: TimelineProvider {
    func placeholder(in context: Context) -> SimpleEntry { SimpleEntry() }

    func getSnapshot(in context: Context, completion: @escaping (SimpleEntry) -> Void) {
        completion(SimpleEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SimpleEntry>) -> Void) {
        completion(Timeline(entries: [SimpleEntry()], policy: .never))
    }
}

struct SimpleEntry: TimelineEntry {
    let date = Date()
}

struct LauncherView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Label("Finamp", systemImage: "music.note")
            case .accessoryCorner:
                FinampLogo()
                    .padding(3)
                    .widgetLabel { Text("Finamp") }
            case .accessoryRectangular:
                LauncherCard()
            default:
                RoundLauncher()
                    // Drawn shapes only: the name for VoiceOver, as the other families' labels give it.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Finamp"))
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }
}

// The rectangular launcher: Finamp's mark big, no circle, the name in the logo's blue-to-purple, and a row of
// equaliser bars in the same colours under it.
private struct LauncherCard: View {
    // The bars' heights, as shares of their row, kept within a narrow range: a still equaliser shaped like a moment of
    // music, rising, busy in the middle, easing off on the right. Still, because a complication redraws too seldom for
    // moving bars to look smooth.
    private static let bars: [CGFloat] = [
        0.55, 0.71, 0.63, 0.84, 0.94, 0.77, 0.9, 1, 0.83, 0.71, 0.84, 0.84, 0.61, 0.71, 0.79,
    ]
    private static let gradient = LinearGradient(colors: [Complication.logoBlue, Complication.logoPurple],
                                                 startPoint: .leading, endPoint: .trailing)

    var body: some View {
        // Centred in the slot.
        HStack(spacing: Complication.cardGap) {
            FinampLogo().frame(width: Complication.launcherMarkWidth, height: Complication.launcherMarkHeight)
            VStack(alignment: .leading, spacing: Complication.cardLineGap * 2) {
                Text(verbatim: "Finamp")
                    .font(.system(size: Complication.launcherNameSize, weight: .bold, design: .rounded))
                    .foregroundStyle(Self.gradient)
                    .widgetAccentable()
                // As wide as the name: the bars spread under it (the column takes the name's width).
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(Self.bars.enumerated()), id: \.offset) { index, height in
                        if index > 0 { Spacer(minLength: 1) }
                        Capsule()
                            .fill(Self.gradient)
                            .frame(width: Complication.barWidth, height: Complication.barsHeight * height)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: Complication.barsHeight, alignment: .bottom)
                .widgetAccentable()
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Finamp"))
    }
}

// The round launcher: Finamp's logo on its plain navy circle, no glow or rim, as the app icon. Tinted faces use the
// system background.
private struct RoundLauncher: View {
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        ZStack {
            if renderingMode == .fullColor {
                Circle().fill(Complication.navy)
            } else {
                AccessoryWidgetBackground()
            }
            GeometryReader { geometry in
                // Placed as in every round frame (`RoundLogo`, FinampLogoMark.swift).
                FinampLogo()
                    .inRoundFrame(diameter: geometry.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private enum Complication {
    // The launcher's circle: the app icon's navy.
    static let navy = Color(red: 0x00 / 255, green: 0x0B / 255, blue: 0x25 / 255)
    // The rectangular launcher: the logo's two colours (FinampLogoMark.swift), the mark's size, the name's size, and
    // the bars' width and row height.
    static let logoBlue = Color(red: 0x03 / 255, green: 0xA2 / 255, blue: 0xDB / 255)
    static let logoPurple = Color(red: 0xAC / 255, green: 0x5F / 255, blue: 0xC8 / 255)
    static let launcherMarkWidth: CGFloat = 40
    static let launcherMarkHeight: CGFloat = 48
    static let launcherNameSize: CGFloat = 27
    static let barWidth: CGFloat = 4
    static let barsHeight: CGFloat = 16
    // A round quick action: the logo's height share of the circle and how far it rises, the icon's size and the height
    // of its centre, all as shares of the circle.
    static let sharedLogoShare: CGFloat = 0.46
    static let sharedLogoRaise: CGFloat = 0.17
    static let sharedIconShare: CGFloat = 0.22
    static let sharedIconCentre: CGFloat = 0.8
    // The corner slot's icon.
    static let cornerIcon: CGFloat = 20
    // The logo's height share of the circle inside the progress ring, the ring's inset from the edge, and its colour:
    // Finamp's accent (Jellyfin blue).
    static let ringLogoShare: CGFloat = 0.5
    static let ringInset: CGFloat = 0.04
    // The queue ring: its line width (share of the circle) and the gap between segments (share of the ring).
    static let ringLine: CGFloat = 0.07
    static let ringSegmentGap: Double = 0.025
    static let ringColour = Color(red: 0x00 / 255, green: 0xA4 / 255, blue: 0xDC / 255)
    // The corner's arc moves in steps of this many seconds, at most this many per track.
    static let arcStep: Double = 5
    static let maxArcSteps = 400
    // The rectangular cards' gap between lines.
    static let cardLineGap: CGFloat = 2
    // The fill behind an empty segment, as the watch's Home tiles have it (`HomeTiles.fillOpacity`).
    static let tileFill: Double = 0.15
    // The cards: the gap between a row's parts, and the queue's segments (up to how many, their gap and height).
    static let cardGap: CGFloat = 7
    static let maxSegments = 24
    static let shareSegments = 12
    static let segmentGap: CGFloat = 2
    static let segmentHeight: CGFloat = 4
    // The now-playing card's bar's height share.
    static let thinBar: CGFloat = 0.4
    // The now-playing card's logo (two lines tall) and its time's size.
    static let cardLogoSide: CGFloat = 32
    static let cardTimeSize: CGFloat = 12
    // The width of each time beside the bar: "-12:34" at that size.
    // The room the thin bar takes, and between it and the times under it.
    static let barHeight: CGFloat = 4
    // How far the now-playing card sits in from the slot's sides.
    static let cardInset: CGFloat = 11
    static let barToTimes: CGFloat = 3
    // The now-playing card's artist: its size, and its gap below the title.
    static let artistSize: CGFloat = 15
    // The now-playing card's gaps, set so the title, the artist and the bar look evenly apart: the title's line is
    // taller than its letters.
    static let titleToArtist: CGFloat = -2
    static let artistToBar: CGFloat = 7
    // How far the queue card's first line may shrink before it is cut short.
    static let headingShrink: CGFloat = 0.8
}

// Finamp's logo (FinampLogoMark.swift, shared with the watch app), in one colour on tinted faces.
private struct FinampLogo: View {
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        FinampLogoMark(monochrome: renderingMode != .fullColor).widgetAccentable()
    }
}

// MARK: Progress

// The launcher's logo inside a ring that fills with the playing track; in the corner, the logo with the track's
// progress as an arc along the edge, and "Finamp" there while nothing plays.
// The watch app writes the track's place when it changes (`ComplicationProgress`, in the watch app); while it plays the
// ring runs from its start and end times by itself. A tap opens the app on Playback, as the launcher opens it.
struct ProgressComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinampProgress", provider: ProgressProvider()) { ProgressRing(entry: $0) }
            .configurationDisplayName("Finamp Progress")
            .description("The playing track's progress around Finamp's logo.")
            .supportedFamilies([.accessoryCircular, .accessoryCorner])
            .contentMarginsDisabled()
    }
}

// The queue as a ring around the logo (the round slot): one segment per track, those played in Finamp's blue, or equal
// shares for a long queue, as the queue card's segments (`QueueCard`).
struct QueueRingComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinampQueueRing", provider: ProgressProvider()) { QueueRing(entry: $0) }
            .configurationDisplayName("Finamp Queue")
            .description("Where the playing track is in the queue.")
            .supportedFamilies([.accessoryCircular, .accessoryCorner])
            .contentMarginsDisabled()
    }
}

struct QueueRing: View {
    let entry: ProgressEntry
    @Environment(\.widgetRenderingMode) private var renderingMode

    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryCorner { corner } else { round }
    }

    // In the corner, the edge is watchOS's own: a plain gauge of the queue (no segments there) with "4/12" at its end.
    private var corner: some View {
        FinampLogo()
            .padding(3)
            .widgetLabel {
                if entry.start != nil, entry.queueCount > 0 {
                    Gauge(value: Double(entry.queueIndex), in: 0...Double(entry.queueCount)) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    } minimumValueLabel: {
                        Text(verbatim: "")
                    } maximumValueLabel: {
                        Text(verbatim: "\(entry.queueIndex)/\(entry.queueCount)")
                    }
                    .tint(Complication.ringColour)
                } else {
                    Text("Finamp")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Finamp"))
            .containerBackground(for: .widget) { Color.clear }
    }

    private var round: some View {
        let segments = QueueSegments(entry: entry)
        return GeometryReader { geometry in
            let side = geometry.size.height
            ZStack {
                if renderingMode == .fullColor {
                    Circle().fill(Complication.navy)
                } else {
                    AccessoryWidgetBackground()
                }
                FinampLogo()
                    .inRoundFrame(diameter: side, heightShare: Complication.ringLogoShare)
                    .frame(width: side, height: side)
                ForEach(0..<segments.count, id: \.self) { index in
                    let gap = segments.count > 1 ? Complication.ringSegmentGap : 0
                    Circle()
                        .trim(from: Double(index) / Double(segments.count) + gap / 2,
                              to: Double(index + 1) / Double(segments.count) - gap / 2)
                        .stroke(QueueSegments.colour(played: index < segments.filled),
                                style: StrokeStyle(lineWidth: side * Complication.ringLine, lineCap: .butt))
                        .rotationEffect(.degrees(-90))
                        .padding(side * (Complication.ringInset + Complication.ringLine / 2))
                }
                .widgetAccentable()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Finamp"))
        .containerBackground(for: .widget) { Color.clear }
    }
}

// How many segments a queue shows and how many are filled: one per track up to `Complication.maxSegments`, else
// `Complication.shareSegments` equal shares filled as far as it has played (at least one once a track plays).
struct QueueSegments {
    let count: Int
    let filled: Int

    // A played segment in Finamp's blue, one still to play faint.
    static func colour(played: Bool) -> Color {
        played ? Complication.ringColour : Color.white.opacity(Complication.tileFill * 2)
    }

    init(entry: ProgressEntry) {
        guard entry.start != nil, entry.queueCount > 0 else {
            count = 1
            filled = 0
            return
        }
        let perTrack = entry.queueCount <= Complication.maxSegments
        count = perTrack ? entry.queueCount : Complication.shareSegments
        filled = perTrack ? entry.queueIndex
            : max(Int((Double(entry.queueIndex) / Double(entry.queueCount) * Double(count)).rounded()), 1)
    }
}

// The playing track's title along the corner's edge, beside the logo ("Finamp" while nothing plays). The watch app
// writes it with the track's place (`ComplicationProgress`).
struct TitleComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinampTitle", provider: ProgressProvider()) { entry in
            FinampLogo()
                .padding(3)
                .widgetLabel { Text(entry.title ?? "Finamp") }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(entry.title.map { "Finamp, \($0)" } ?? "Finamp"))
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Finamp Title")
        .description("The playing track's title beside Finamp's logo.")
        .supportedFamilies([.accessoryCorner])
        .contentMarginsDisabled()
    }
}

struct ProgressEntry: TimelineEntry {
    var date: Date
    // nil: nothing playing.
    let start: Date?
    let end: Date?
    let fraction: Double
    let playing: Bool
    var title: String? = nil
    var queueIndex = 0
    var queueCount = 0
    // The cover's main colour, for the now-playing card's bar; nil before the phone has sent it.
    var tint: Color? = nil
    var artist: String? = nil
    // Where the queue plays from ("AM"), and the seconds of the tracks after this one.
    var source: String? = nil
    var after: Double = 0
    // The playing speed and the song's length in its own seconds (Playback's times are in those).
    var speed: Double = 1
    var duration: Double = 0

    // Whether the wall clock is the song's clock (1×): only then can the system's own timers show its times.
    var normalSpeed: Bool { abs(speed - 1) < 0.001 }

    // Where the song is, in its own seconds, at this entry's date.
    var position: Double {
        guard let start, playing else { return fraction * duration }
        return min(max(date.timeIntervalSince(start) * speed, 0), duration)
    }

    // Where the track is at this entry's date (the corner's arc moves in steps, one entry each; the ring runs itself).
    var fractionNow: Double {
        guard playing, let start, let end, end > start else { return fraction }
        return min(max(date.timeIntervalSince(start) / end.timeIntervalSince(start), 0), 1)
    }
}

struct ProgressProvider: TimelineProvider {
    // The watch app's group, worked out the same way from this complication's own bundle id
    // (`ComplicationProgress.group` in the watch app).
    private static let group = "group."
        + (Bundle.main.bundleIdentifier ?? "").components(separatedBy: ".watchkitapp")[0] + ".watch"

    func placeholder(in context: Context) -> ProgressEntry {
        ProgressEntry(date: .now, start: nil, end: nil, fraction: 0.35, playing: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (ProgressEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : current())
    }

    // Playing, one entry every `Complication.arcStep` seconds until the track's end, for the corner's arc (the ring and
    // the counters run by themselves); a timeline's entries cost nothing of the reload budget.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ProgressEntry>) -> Void) {
        let now = current()
        guard now.playing, let end = now.end, end > .now else {
            completion(Timeline(entries: [now], policy: .never))
            return
        }
        // At another speed the times step once a second from these entries (the system's timers run on the wall clock).
        let step = now.normalSpeed ? Complication.arcStep : 1
        let steps = min(Int(end.timeIntervalSinceNow / step), Complication.maxArcSteps)
        let entries = (0...steps).map { index in
            var entry = now
            entry.date = Date.now.addingTimeInterval(Double(index) * step)
            return entry
        }
        // A track longer than the entries reach is asked again at their end.
        completion(Timeline(entries: entries, policy: steps == Complication.maxArcSteps ? .atEnd : .never))
    }

    private func current() -> ProgressEntry {
        guard let state = UserDefaults(suiteName: Self.group)?.dictionary(forKey: "progress"),
              let start = state["start"] as? Double, let length = state["length"] as? Double, length > 0 else {
            return ProgressEntry(date: .now, start: nil, end: nil, fraction: 0, playing: false)
        }
        let begin = Date(timeIntervalSince1970: start)
        let argb = state["tint"] as? Int ?? 0
        let tint = argb == 0 ? nil : Color(red: Double(argb >> 16 & 0xFF) / 255, green: Double(argb >> 8 & 0xFF) / 255,
                                           blue: Double(argb & 0xFF) / 255)
        return ProgressEntry(date: .now, start: begin, end: begin.addingTimeInterval(length),
                             fraction: min(max(state["fraction"] as? Double ?? 0, 0), 1),
                             playing: state["playing"] as? Double == 1, title: state["title"] as? String,
                             queueIndex: state["queueIndex"] as? Int ?? 0, queueCount: state["queueCount"] as? Int ?? 0,
                             tint: tint, artist: state["artist"] as? String, source: state["source"] as? String,
                             after: state["after"] as? Double ?? 0, speed: state["speed"] as? Double ?? 1,
                             duration: state["duration"] as? Double ?? length)
    }
}

struct ProgressRing: View {
    let entry: ProgressEntry
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryCorner { corner } else { round }
    }

    private var corner: some View {
        FinampLogo()
            .padding(3)
            .widgetLabel {
                if entry.start != nil {
                    arc
                } else {
                    Text("Finamp")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Finamp"))
            .containerBackground(for: .widget) { Color.clear }
    }

    private var round: some View {
        GeometryReader { geometry in
            let side = geometry.size.height
            ZStack {
                if renderingMode == .fullColor {
                    Circle().fill(Complication.navy)
                } else {
                    AccessoryWidgetBackground()
                }
                FinampLogo()
                    .inRoundFrame(diameter: side, heightShare: Complication.ringLogoShare)
                    .frame(width: side, height: side)
                progress
                    .progressViewStyle(.circular)
                    .tint(Complication.ringColour)
                    .widgetAccentable()
                    .padding(side * Complication.ringInset)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Finamp"))
        .containerBackground(for: .widget) { Color.clear }
    }

    // The corner's arc, with the exact time left at its end, as Playback shows it. Only that end: with both ends
    // labelled, a live time didn't fit the corner and was cut short.
    // Finamp: `lib/components/PlayerScreen/progress_slider.dart`, `__PlaybackProgressSliderState.build`
    private var arc: some View {
        Gauge(value: entry.fractionNow) {
            EmptyView()
        } currentValueLabel: {
            EmptyView()
        } minimumValueLabel: {
            Text(verbatim: "")
        } maximumValueLabel: {
            timeLeft
        }
        .tint(Complication.ringColour)
    }

    // The exact time left, as Playback shows it ("-3:28"), in the song's seconds (`CardTimes.timeLeft`).
    private var timeLeft: Text { CardTimes(entry: entry).timeLeft }

    // Playing, the ring runs by itself until the track's end; paused or ended, it stays where the track is.
    private var progress: some View { CardTimes(entry: entry).bar }
}

// MARK: Rectangular cards

// What plays: its title, artist, time left and a bar in its cover's colour. Nothing playing: the logo and "Finamp".
struct NowPlayingComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinampNowPlaying", provider: ProgressProvider()) { NowPlayingCard(entry: $0) }
            .configurationDisplayName("Finamp Now Playing")
            .description("The playing track and its progress.")
            .supportedFamilies([.accessoryRectangular])
    }
}

// Where the playing track is in the queue ("AM · track 4 of 12"), as segments.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
struct QueueComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinampQueue", provider: ProgressProvider()) { QueueCard(entry: $0) }
            .configurationDisplayName("Finamp Queue")
            .description("The playing track and its place in the queue.")
            .supportedFamilies([.accessoryRectangular])
            .contentMarginsDisabled()
    }
}


// What plays: Finamp's logo two lines tall with the title and the artist beside it, then a thin bar in the cover's
// colour that fills by itself while it plays, with the time played and the time left under its ends.
private struct NowPlayingCard: View {
    let entry: ProgressEntry

    // Fixed sizes, no GeometryReader: the watch face's renderer crashed placing a GeometryReader's child.
    var body: some View {
        VStack(alignment: .leading, spacing: Complication.artistToBar) {
            // The logo two lines tall, the title and the artist beside it, aligned with each other.
            HStack(spacing: Complication.cardGap) {
                FinampLogo().frame(width: Complication.cardLogoSide, height: Complication.cardLogoSide)
                VStack(alignment: .leading, spacing: Complication.titleToArtist) {
                    Text(entry.title ?? "Finamp")
                        .font(.headline)
                        .lineLimit(1)
                        .widgetAccentable()
                    if let artist = entry.artist, !artist.isEmpty, entry.start != nil {
                        Text(artist)
                            .font(.system(size: Complication.artistSize, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            // Always the same bar and times, also with nothing playing or nothing known yet ("--:--" and an empty
            // bar), so the card keeps its shape. As on Playback: the bar the full width, in the
            // cover's colour (Finamp's blue until the phone has sent it), the time played under its start and the time
            // left under its end. Each time has half the row: a live timer's text takes all the width it is offered.
            VStack(spacing: Complication.barToTimes) {
                CardTimes(entry: entry).bar
                    .tint(entry.tint ?? Complication.ringColour)
                    .widgetAccentable()
                    // Thinner than the system bar, still filling by itself, and taking only its drawn height.
                    .scaleEffect(x: 1, y: Complication.thinBar)
                    .frame(height: Complication.barHeight)
                HStack(spacing: 0) {
                    time(CardTimes(entry: entry).played, alignment: .leading)
                    time(CardTimes(entry: entry).timeLeft, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(entry.title.map { "Finamp, \($0)" } ?? "Finamp"))
        .containerBackground(for: .widget) { Color.clear }
    }

    private func time(_ text: Text, alignment: Alignment) -> some View {
        text
            .font(.system(size: Complication.cardTimeSize, weight: .medium))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: alignment)
    }
}

// The track's place in what plays: "4 of 12" and where it plays from (blue), the title, one segment per track (those
// played filled), then the time played and the minutes left of the whole queue.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
private struct QueueCard: View {
    let entry: ProgressEntry

    var body: some View {
        VStack(alignment: .leading, spacing: Complication.cardLineGap) {
            Text(heading)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Complication.ringColour)
                .lineLimit(1)
                .minimumScaleFactor(Complication.headingShrink)
                .widgetAccentable()
            Text(entry.title ?? String(localized: "Nothing playing"))
                .font(.headline)
                .lineLimit(1)
            if entry.start != nil, entry.queueCount > 0 {
                segments
                (CardTimes(entry: entry).played + Text(verbatim: " in · ") + Text(left))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .containerBackground(for: .widget) { Color.clear }
    }

    private var heading: String {
        let place = entry.queueCount > 0 ? String(localized: "\(entry.queueIndex) of \(entry.queueCount)") : ""
        // The place first ("4 of 12", without "track" to save room), then where it plays from.
        let parts = [place, entry.source ?? ""].filter { !$0.isEmpty }
        return parts.isEmpty ? "Finamp" : parts.joined(separator: " · ")
    }

    // One segment per track up to `Complication.maxSegments`; a longer queue in `Complication.shareSegments` equal
    // shares, filled as far as it has played (at least one once a track plays).
    private var segments: some View {
        let segments = QueueSegments(entry: entry)
        return HStack(spacing: Complication.segmentGap) {
            ForEach(0..<segments.count, id: \.self) { index in
                Capsule()
                    .fill(QueueSegments.colour(played: index < segments.filled))
                    .frame(height: Complication.segmentHeight)
            }
        }
        .widgetAccentable()
    }

    // "41 min left", and over an hour "9 h 38 min left".
    private var left: String {
        let minutes = minutesLeft
        return minutes < 60 ? String(localized: "\(minutes) min left")
            : String(localized: "\(minutes / 60) h \(minutes % 60) min left")
    }

    // Of this track and the tracks after it, at this entry's time.
    private var minutesLeft: Int {
        guard let start = entry.start, let end = entry.end else { return 0 }
        let thisTrack = entry.playing ? max(end.timeIntervalSince(entry.date), 0)
            : (1 - entry.fraction) * end.timeIntervalSince(start)
        return Int((thisTrack + entry.after) / 60)
    }
}

// The bar and the times the cards share: playing, they count by themselves.
private struct CardTimes {
    let entry: ProgressEntry

    @ViewBuilder var bar: some View {
        if entry.playing, let start = entry.start, let end = entry.end, end > .now {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
        } else {
            // Where the song is by now, also when the phone's next update is late; empty with nothing known.
            ProgressView(value: entry.start == nil ? 0 : entry.fractionNow) { EmptyView() } currentValueLabel: {
                EmptyView()
            }
        }
    }

    // As Playback shows it ("-2:56"), in the song's seconds. At 1× the system counts it down by itself; at another
    // speed it steps with the timeline's entries, since the system's timers run on the wall clock.
    var timeLeft: Text {
        if entry.playing, entry.normalSpeed, let start = entry.start, let end = entry.end, end > .now {
            return Text(verbatim: "-") + Text(timerInterval: start...end, countsDown: true)
        }
        guard entry.start != nil, entry.duration > 0 else { return Text(verbatim: Self.unknown) }
        return Text(verbatim: "-" + Self.time(entry.duration - entry.position))
    }

    // The time played ("1:36"), the same way.
    var played: Text {
        if entry.playing, entry.normalSpeed, let start = entry.start, let end = entry.end, end > .now {
            return Text(timerInterval: start...end, countsDown: false)
        }
        guard entry.start != nil, entry.duration > 0 else { return Text(verbatim: Self.unknown) }
        return Text(verbatim: Self.time(entry.position))
    }

    // A time not known (nothing playing, or the phone hasn't said).
    static let unknown = "--:--"

    static func time(_ seconds: Double) -> String {
        let whole = Int(max(seconds, 0).rounded(.down))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

// MARK: Quick actions

// One of Finamp's quick actions (the tiles on Finamp's Home) on the watch face; a tap opens the watch app, which runs
// it as its Home does (`PhoneConnection.runQuickAction(named:)`). Each action is a complication of its own with its
// action fixed in it, so the face's picker lists them as separate Finamp entries. (One configurable complication with
// presets, `AppIntentConfiguration` and `recommendations()`, drew every preset with its default action on watchOS 26.)
struct QuickActionComplication<Action: QuickActionKind>: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinampQuickAction.\(Action.preset.rawValue)",
                            provider: QuickActionProvider<Action>()) {
            QuickActionView(action: $0.action)
        }
        .configurationDisplayName(Action.preset.name)
        .description("Finamp")
        // Not rectangular: one action alone would waste that slot.
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline])
        .contentMarginsDisabled()
    }
}

// Which action a quick-action complication runs.
protocol QuickActionKind {
    static var preset: QuickActionPreset { get }
}

enum ShuffleTracks: QuickActionKind { static let preset = QuickActionPreset.shuffleTracks }
enum RandomFavorite: QuickActionKind { static let preset = QuickActionPreset.playRandomFavoriteItem }
enum SurpriseMe: QuickActionKind { static let preset = QuickActionPreset.surpriseMe }

// Finamp's default Home actions except Previous Queue, with Finamp's names and the watch Home's icons
// (`QuickAction.systemImage`), Random Favorite as a plain heart.
// Finamp: `lib/models/finamp_models.dart`, `DefaultSettings.homeScreenConfiguration`
// Finamp: `lib/l10n/app_en.arb`, `shuffleTracksAction`, `randomFavoriteAction`, `surpriseMeAction`
enum QuickActionPreset: String {
    case shuffleTracks, playRandomFavoriteItem, surpriseMe

    var name: String {
        switch self {
        case .shuffleTracks: String(localized: "Shuffle Tracks")
        case .playRandomFavoriteItem: String(localized: "Random Favorite")
        case .surpriseMe: String(localized: "Surprise Me")
        }
    }

    var systemImage: String {
        switch self {
        case .shuffleTracks: "shuffle"
        case .playRandomFavoriteItem: "heart"
        case .surpriseMe: "sparkles"
        }
    }
}

struct QuickActionEntry: TimelineEntry {
    let date = Date()
    let action: QuickActionPreset
}

struct QuickActionProvider<Action: QuickActionKind>: TimelineProvider {
    func placeholder(in context: Context) -> QuickActionEntry { QuickActionEntry(action: Action.preset) }

    func getSnapshot(in context: Context, completion: @escaping (QuickActionEntry) -> Void) {
        completion(QuickActionEntry(action: Action.preset))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickActionEntry>) -> Void) {
        completion(Timeline(entries: [QuickActionEntry(action: Action.preset)], policy: .never))
    }
}

// A quick action in each slot: round, the logo and the action's icon sharing the launcher's circle; corner, the icon
// with the action's name along the edge; one line, the icon and the name.
struct QuickActionView: View {
    let action: QuickActionPreset
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Label(action.name, systemImage: action.systemImage)
            case .accessoryCorner:
                Image(systemName: action.systemImage)
                    .font(.system(size: Complication.cornerIcon, weight: .bold))
                    .widgetAccentable()
                    .widgetLabel { Text(action.name) }
            default:
                QuickActionBadge(action: action)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Finamp, \(action.name)"))
        .widgetURL(URL(string: "finamp-watch://quick-action/\(action.rawValue)"))
        .containerBackground(for: .widget) { Color.clear }
    }
}

// The round slot's quick action: on the launcher's circle, Finamp's logo smaller and higher, the icon below.
private struct QuickActionBadge: View {
    let action: QuickActionPreset

    var body: some View { LogoAndIcon(symbol: action.systemImage) }
}

private struct LogoAndIcon: View {
    let symbol: String
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        GeometryReader { geometry in
            let side = geometry.size.height
            ZStack {
                if renderingMode == .fullColor {
                    Circle().fill(Complication.navy)
                } else {
                    AccessoryWidgetBackground()
                }
                FinampLogo()
                    .inRoundFrame(diameter: side, heightShare: Complication.sharedLogoShare)
                    .frame(width: side, height: side)
                    .offset(y: -side * Complication.sharedLogoRaise)
                Image(systemName: symbol)
                    .font(.system(size: side * Complication.sharedIconShare, weight: .bold))
                    .foregroundStyle(Color.white)
                    .widgetAccentable()
                    .position(x: side / 2, y: side * Complication.sharedIconCentre)
            }
        }
    }
}
