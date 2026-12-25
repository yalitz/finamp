import SwiftUI

// The queue page's queue info, as Finamp's queue has it: Previous Tracks above the playing bar, and "From" the
// queue's source with the playing track's place and the time left. The phone sends the summary with now playing
// (`watch_queue_info.dart`); the queue page places the two parts (`QueueView`).

extension PhoneConnection {
    // Finamp's "Previous Tracks": the latest tracks already played, in Finamp's order (the last one played last).
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_PreviousTracksListState.build`
    func previousTracks(quiet: Bool = false) async throws -> [LibraryItem] {
        Self.items(from: try await request("previousTracks", [:], quiet: quiet)["result"])
    }

    // Finamp's "Clear Next Up" button: the phone empties its Next Up.
    // Finamp: `lib/components/PlayerScreen/queue_list.dart`, `NextUpSectionHeader.build`
    func clearNextUp() async throws {
        _ = try await request("clearNextUp", [:])
    }
}

// The queue's source, its kind and ID (to open its page), and the playing track's place and the time after it.
extension NowPlaying {
    var queueSource: String { raw["queueSource"] as? String ?? "" }
    var queueSourceID: String { raw["queueSourceId"] as? String ?? "" }
    var queueSourceType: String { raw["queueSourceType"] as? String ?? "" }
    // All Tracks opens a tab. Only albums, playlists, artists and genres have an item ID to open.
    var fromAllTracks: Bool { queueSourceType == "allTracks" }
    var queueIndex: Int { raw["queueIndex"] as? Int ?? 0 }
    var queueCount: Int { raw["queueCount"] as? Int ?? 0 }
    var queueRemaining: Double { raw["queueRemaining"] as? Double ?? 0 }
    // The previous tracks' queue entries the `previousTracks` request lists: Previous Tracks reloads when they change.
    var previousEntryIDs: [String] { raw["previousEntryIds"] as? [String] ?? [] }
}

// "From" the queue's source in its words (a tap opens its page, or the Tracks tab for All Tracks), then the playing
// track's place in the queue ("5 / 141") and the time of the tracks after it ("1:23:45 remaining"), each cut short
// at its end if too long.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `QueueSectionHeader.build`
struct QueueSummary: View {
    let nowPlaying: NowPlaying
    let onOpenSource: () -> Void

    private var sourceLine: some View {
        Text("From \(Text(verbatim: nowPlaying.queueSource).fontWeight(.semibold))")
            .font(.footnote)
            .lineLimit(1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: QueueInfoLayout.summarySpacing) {
            if !nowPlaying.queueSource.isEmpty {
                if nowPlaying.queueSourceID.isEmpty && !nowPlaying.fromAllTracks {
                    sourceLine
                } else {
                    Button(action: onOpenSource) { sourceLine.touchMargin() }
                        .buttonStyle(.plain)
                }
            }
            Group {
                Text(verbatim: "\(nowPlaying.queueIndex) / \(nowPlaying.queueCount)")
                Text("\(FinampFormat.duration(nowPlaying.queueRemaining, padded: false)) remaining")
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(Color.fgSecondary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The gap round the text is the row's: a touch beside it runs nothing.
        .touchOwner()
    }
}

// Finamp's "Previous Tracks": its heading right above the playing bar, with Finamp's chevron, closed each time the
// queue opens; only a tap opens it. Open, the tracks open above the heading, as in Finamp's queue: how many more Finamp has, then
// the latest ten tracks already played as cards like every track list's, oldest first so the last played sits right
// above the heading; or a note when the playing track is the queue's first. Opening keeps the heading in place and
// shows the latest of them just above it (`onOpened`), as Finamp's queue moves up a little when it opens them. A tap
// on one goes back to it, as in Finamp's queue. Each is a List row of its own (its card draws its fill only as a row).
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_QueueListState.build`
struct PreviousTracks: View {
    // Closes the queue after a skip, with the queue's own `dismiss`.
    let onSkipped: () -> Void
    // Shows the latest previous track at the top (the queue's `ScrollViewReader`), once its row is there.
    let onOpened: () -> Void
    // Closed by a tap: the queue goes back to its start (the heading is its first row then).
    let onClosed: () -> Void
    // Closed whenever the queue opens; only a tap opens it (the queue's own state, nothing kept between openings).
    @Binding var open: Bool
    static let latestID = "previousTracksLatest"
    static let headingID = "previousTracksHeading"
    @Environment(\.fontResolutionContext) private var fontContext
    // nil until the phone has answered; a later load keeps the rows shown.
    @State private var tracks: [LibraryItem]?
    // Opened by a tap: the latest track is brought into view once it is listed, and only then (a heading coming back
    // into view, as on a pull past the top, scrolls nothing).
    @State private var showLatest = false
    @State private var failed: String?
    // Bumped by Retry: the task below asks again.
    @State private var retryID = 0
    // What the rows shown were asked for (`loadKey`). The heading coming back into view restarts its task; with nothing
    // changed it asks nothing and redraws nothing, which stopped a scroll dead as it passed the section.
    @State private var loadedKey: String?
    private var loadKey: String {
        "\(AccountStore.shared.source)-\(open)-\(nowPlaying.queueEntryID)-\(count)-\(nowPlaying.queueEntryIDs.hashValue)-"
            + "\(nowPlaying.previousEntryIDs.hashValue)-\(retryID)"
    }
    private var nowPlaying: NowPlaying { NowPlayingStore.shared.nowPlaying }
    // How many tracks sit before the playing one in the queue.
    private var count: Int { max(nowPlaying.queueIndex - 1, 0) }

    private var chevronSize: CGFloat { TextSize.current(.footnote, in: fontContext) * QueueInfoLayout.chevronScale }

    var body: some View {
        if open {
            if count == 0 {
                EmptyNote(text: String(localized: "No previous tracks"), inList: true)
                    .clearListRow()
            } else if let tracks {
                let latest = Array(tracks.suffix(QueueInfoLayout.shown))
                MoreInFinamp(count: count - latest.count)
                ForEach(Array(latest.enumerated()), id: \.offset) { index, track in
                    let isLatest = index == latest.count - 1
                    TrackRow(
                        track: track,
                        play: { try await PhoneConnection.shared.skipTo(id: track.queueEntryID) },
                        onPlayed: onSkipped,
                        marksPlaying: false
                    )
                    .id(isLatest ? Self.latestID : "previousTrack\(index)")
                }
            } else if let failed {
                RetryView(message: failed, inList: true) { retryID += 1 }
                    .clearListRow()
            } else {
                ProgressView()
                    .tint(Color.finampBlue)
                    .frame(maxWidth: .infinity)
                    .clearListRow()
            }
        }
        heading
            .clearListRow()
            .id(Self.headingID)
            // Asked for when opened, and again while it is open when another track plays, the playing one moves in
            // the queue (shuffle), the queue after it changes (an edit on the iPhone) or the previous tracks
            // themselves change (a drag among them on the iPhone; Watch Mode sends none of these).
            .task(id: loadKey) {
                let key = loadKey
                // None to show, or not asked for: the rows of another queue or source must not come back later.
                guard open, count > 0 else {
                    tracks = nil
                    failed = nil
                    loadedKey = nil
                    return
                }
                if tracks != nil, loadedKey == key { return }
                // Asked again: the spinner while it loads, not the last failure.
                if tracks == nil { failed = nil }
                do {
                    let loaded = try await PhoneConnection.shared.previousTracks(quiet: tracks != nil)
                    if loaded != tracks { tracks = loaded }
                    loadedKey = key
                    failed = nil
                    if showLatest {
                        showLatest = false
                        onOpened()
                    }
                } catch {
                    // A load cancelled (the task starting over, a change of source) is not a failure to show.
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    if tracks == nil { failed = error.localizedDescription }
                }
            }
    }

    private var heading: some View {
        Button {
            let opening = !open
            guard opening else {
                // Closing moves nothing below the heading: the rows above it go at once (a scroll during an
                // animation is undone) and the queue goes back to its start.
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { open = false }
                showLatest = false
                onClosed()
                return
            }
            // Rows already loaded come in with the opening animation, and a scroll during it is undone: scrolled once
            // it ends. Rows still to load are scrolled to when they arrive (the task above).
            showLatest = tracks == nil
            withAnimation { open = true } completion: {
                if open, tracks != nil { onOpened() }
            }
        } label: {
            HStack(spacing: QueueInfoLayout.chevronGap) {
                Text("Previous Tracks")
                    .font(.footnote)
                TablerChevronDown()
                    .stroke(style: StrokeStyle(lineWidth: chevronSize / 12, lineCap: .round, lineJoin: .round))
                    .frame(width: chevronSize, height: chevronSize)
                    .rotationEffect(.degrees(open ? 180 : 0))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.fgPrimary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? Text("Expanded") : Text("Collapsed"))
    }
}

// How many more tracks Finamp has than a queue section lists: a note, not a button. Nothing when there are none. In
// Watch Mode the queue is the watch's own, so the note doesn't send you to Finamp.
struct MoreInFinamp: View {
    let count: Int

    var body: some View {
        if count > 0 {
            // Two keys, so each line is translated (a choice between two strings would show untranslated).
            (WatchMode.shared.isOn ? Text("… \(count) more") : Text("… \(count) more in Finamp"))
                .font(.footnote)
                .foregroundStyle(Color.fgSecondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .clearListRow()
        }
    }
}

// Finamp's Next Up section: its heading with "Clear Next Up" at its trailing end, then the queued tracks.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `NextUpSectionHeader.build`
struct NextUpSection<Content: View>: View {
    let clear: () async -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Section { content } header: {
            HStack(spacing: 0) {
                Text("Next Up")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.fgSecondary)
                    .layoutPriority(1)
                Spacer(minLength: QueueInfoLayout.titleToClear)
                ClearNextUpButton(action: clear)
            }
            .padding(.bottom, SectionHeadings.toRow)
        }
    }
}

// Finamp's "Clear Next Up": its text with a cross after it, at the trailing end of the Next Up heading, in the
// heading's own size. It clears Next Up on the phone.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `NextUpSectionHeader.build`
private struct ClearNextUpButton: View {
    let action: () async -> Void
    @Environment(\.fontResolutionContext) private var fontContext
    private var textSize: CGFloat { TextSize.current(.caption2, in: fontContext) }

    var body: some View {
        Button { Task { await action() } } label: {
            HStack(spacing: QueueInfoLayout.clearGap) {
                Text("Clear Next Up")
                    .font(.caption2)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                Image("tabler-x")
                    .icon(textSize * QueueInfoLayout.clearIconScale)
            }
            .foregroundStyle(Color.fgPrimary)
            .touchMargin()
        }
        .buttonStyle(.plain)
    }
}

// Tabler's chevron-down, the one Finamp's "Previous Tracks" has: 6,9 to 12,15 to 18,9 on its 24-point grid, drawn
// with a round line a twelfth of its size.
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `PreviousTracksSectionHeader.build`
private struct TablerChevronDown: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        path.move(to: point(6, 9))
        path.addLine(to: point(12, 15))
        path.addLine(to: point(18, 9))
        return path
    }
}

private enum QueueInfoLayout {
    static let summarySpacing: CGFloat = 1
    static let chevronScale: CGFloat = 1.3
    static let chevronGap: CGFloat = 2
    // Previous Tracks' rows, as the queue's other sections.
    static let shown = 10
    static let titleToClear: CGFloat = 6
    static let clearGap: CGFloat = 6
    static let clearIconScale: CGFloat = 1.3
}
