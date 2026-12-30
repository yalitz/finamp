import SwiftUI

// Editing the queue, as Finamp's queue page does: moving a track by its handle (an experiment) and
// removing one with a swipe. Hold the grip at a Next Up or queue card's end, then drag up or down; the cards between
// make room, and on release the track moves there on the phone. A card moves only within its section, as in Finamp.
// A swipe from a card's trailing edge removes the track (watchOS's swipe, Finamp's action). A tap on the card still
// plays it. Phone side: `watch_queue_edit.dart`; in Watch Mode the same requests edit the watch's own player's queue
// (`WatchModeHelper`, `WatchPlayer`).
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_NextUpTracksListState.build` (Next Up),
// `_QueueTracksListState.build` (the queue),
// `lib/components/AlbumScreen/track_list_tile.dart`, `EditListTile.build` (a queue row's swipe)

extension PhoneConnection {
    // `to`: the entry's place among its section's tracks once moved (0 is the section's first).
    func moveInQueue(id: String, to: Int) async throws {
        _ = try await request("moveInQueue", ["id": id, "to": to])
    }

    // Finamp's Remove from Queue for one entry.
    func removeFromQueue(id: String) async throws {
        _ = try await request("removeFromQueue", ["id": id])
    }
}

// A drag: the rows it was picked up from and their middles on the screen (where it can land), the dragged one's place
// among them, and the place it would land now. Once the queue has other rows it means nothing.
private struct QueueDrag: Equatable {
    let rows: [String]
    let from: Int
    let centres: [CGFloat]
    var target: Int
    var id: String { rows[from] }
}

// A section's rows, each card with Finamp's drag handle: the feature hands the handle to the card
// (`cardTrailingControl`), which lays it out inside itself like any card's content, so a queue card is the same card
// as every other, ink and all. While a track is dragged the rows themselves change places (the list moves each whole
// card) as its middle passes another's; the drag lives only as long as the gesture, so a cancelled one leaves the rows as they were. On
// release the new order shows at once and goes to the phone; it holds until the phone's queue arrives with it (the
// queue page asks again when the phone's entries change), and a refusal puts the rows back.
struct QueueEditRows<Row: View>: View {
    let tracks: [LibraryItem]
    @ViewBuilder let row: (LibraryItem) -> Row
    @GestureState private var drag: QueueDrag?
    // The drag as picked up, kept for its release: by then the rows have moved, so their middles are no longer where
    // the drag measured them, and the gesture's own state is already reset.
    @State private var pickedUp = PickedUp()
    // Where the rows are: each card reports its frame from inside itself (`RowFrameReport`), keyed by its place as
    // shown, as a library page's rows do; nothing wraps a row.
    @State private var frames = ListRowFrames()
    // A move sent to the phone, shown until the rows change: the entries in their new order, for the rows it was made on.
    @State private var moved: (order: [String], on: [String])?
    // Entries removed on the watch, hidden until the rows change.
    @State private var removed: (ids: Set<String>, on: [String]) = ([], [])

    // The rows as the phone last sent them, with a move or a removal still on its way.
    private var rows: [LibraryItem] {
        let ids = tracks.map(\.queueEntryID)
        let hidden = removed.on == ids ? removed.ids : []
        let sent = tracks.filter { !hidden.contains($0.queueEntryID) }
        guard let moved, moved.on == ids else { return sent }
        return moved.order.compactMap { id in sent.first { $0.queueEntryID == id } }
    }

    // The rows in the order the drag shows them.
    private var shown: [LibraryItem] {
        let rows = rows
        guard let drag, drag.rows == rows.map(\.queueEntryID) else { return rows }
        var order = rows
        order.move(fromOffsets: [drag.from], toOffset: drag.target > drag.from ? drag.target + 1 : drag.target)
        return order
    }

    var body: some View {
        ForEach(Array(shown.enumerated()), id: \.element.queueEntryID) { place, track in
            row(track)
                .environment(\.cardTrailingControl, AnyView(grip(track)))
                .environment(\.listRowKey, place)
                .environment(\.listRowFrames, frames)
                .environment(\.cardSwipeAction, CardSwipeAction(title: "Remove from Queue", image: "tabler-playlist-x") {
                    remove(track)
                })
                // VoiceOver can't drag the grip: it moves the track one place at a time instead.
                .accessibilityAction(named: Text("Move Up")) { step(track, by: -1) }
                .accessibilityAction(named: Text("Move Down")) { step(track, by: 1) }
                // The phone's rows changed (the edit arrived, or another change): they are the order now.
                .onChange(of: tracks.map(\.queueEntryID)) {
                    moved = nil
                    removed = ([], [])
                }
        }
    }

    // The place whose middle, as measured at pick-up, is nearest the dragged row's middle now.
    private static func target(_ drag: QueueDrag, moved: CGFloat) -> Int {
        guard drag.centres.indices.contains(drag.from) else { return drag.from }
        let middle = drag.centres[drag.from] + moved
        return drag.centres.indices.min { abs(drag.centres[$0] - middle) < abs(drag.centres[$1] - middle) } ?? drag.from
    }

    private func grip(_ track: LibraryItem) -> some View {
        let held = drag?.id == track.queueEntryID
        return TablerMenuOrder()
            .stroke(style: StrokeStyle(lineWidth: QueueEditLayout.gripSize / 12, lineCap: .round, lineJoin: .round))
            .frame(width: QueueEditLayout.gripSize, height: QueueEditLayout.gripSize)
            // watchOS puts the frame's end on the card's content line (the top buttons' line); the drawing is moved
            // out by the icon's own empty margin so its lines end there too.
            .offset(x: QueueEditLayout.gripInkMargin)
            .foregroundStyle(held ? Color.fgPrimary : Color.fgSecondary)
            .scaleEffect(held ? QueueEditLayout.heldScale : 1)
            .padding(QueueEditLayout.gripReach)
            .contentShape(Rectangle())
            .padding(-QueueEditLayout.gripReach)
            .highPriorityGesture(
                // The row lifts as soon as the grip is touched (a 0.25 s hold felt too slow), as a reorder handle does
                // in watchOS's own lists; the list scrolls from the rest of the card.
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($drag) { value, state, transaction in
                        guard let from = rows.firstIndex(where: { $0.queueEntryID == track.queueEntryID }) else { return }
                        if state == nil {
                            Haptics.click()
                            let picked = QueueDrag(rows: rows.map(\.queueEntryID), from: from,
                                                   centres: rows.indices.map { frames.frames[$0]?.midY ?? .infinity }, target: from)
                            pickedUp.drag = picked
                            state = picked
                        }
                        guard var current = state else { return }
                        let landing = Self.target(current, moved: value.translation.height)
                        if landing != current.target {
                            Haptics.click()
                            current.target = landing
                            transaction.animation = .easeOut(duration: QueueEditLayout.makeRoom)
                            state = current
                        }
                    }
                    .onEnded { value in
                        defer { pickedUp.drag = nil }
                        guard let picked = pickedUp.drag, picked.id == track.queueEntryID,
                              picked.rows == rows.map(\.queueEntryID) else { return }
                        let landing = Self.target(picked, moved: value.translation.height)
                        if landing != picked.from { move(track, from: picked.from, to: landing) }
                    }
            )
            .accessibilityLabel("Drag to reorder")
    }

    // One place up (-1) or down (1) within the section, as a drag that far would.
    private func step(_ track: LibraryItem, by offset: Int) {
        guard let from = rows.firstIndex(where: { $0.queueEntryID == track.queueEntryID }),
              rows.indices.contains(from + offset) else { return }
        move(track, from: from, to: from + offset)
    }

    // Gone at once, then sent; a refusal shows the phone's message and brings the row back.
    private func remove(_ track: LibraryItem) {
        let id = track.queueEntryID
        let current = tracks.map(\.queueEntryID)
        if removed.on != current { removed = ([], current) }
        removed.ids.insert(id)
        Task {
            do {
                try await PhoneConnection.shared.removeFromQueue(id: id)
            } catch {
                PhoneMessage.show(error)
                if removed.on == current { removed.ids.remove(id) }
            }
        }
    }

    // Shown at once, then sent; a refusal shows the phone's message and puts the rows back.
    private func move(_ track: LibraryItem, from: Int, to place: Int) {
        var order = rows.map(\.queueEntryID)
        order.move(fromOffsets: [from], toOffset: place > from ? place + 1 : place)
        let made = (order: order, on: tracks.map(\.queueEntryID))
        moved = made
        Task {
            do {
                try await PhoneConnection.shared.moveInQueue(id: track.queueEntryID, to: place)
            } catch {
                PhoneMessage.show(error)
                if moved?.order == made.order { moved = nil }
            }
        }
    }
}

// Not observed: set as a drag starts, read as it ends, and never drawn.
private final class PickedUp {
    var drag: QueueDrag?
}

// Tabler's menu-order, Finamp's drag handle: two lines between an up and a down chevron, on its 24-point grid, drawn
// with a round line a twelfth of its size.
// Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`
private struct TablerMenuOrder: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        path.move(to: point(4, 10)); path.addLine(to: point(20, 10))
        path.move(to: point(4, 14)); path.addLine(to: point(20, 14))
        path.move(to: point(9, 18)); path.addLine(to: point(12, 21)); path.addLine(to: point(15, 18))
        path.move(to: point(9, 6)); path.addLine(to: point(12, 3)); path.addLine(to: point(15, 6))
        return path
    }
}

private enum QueueEditLayout {
    static let gripSize: CGFloat = 18
    // Tabler draws in a 24-unit box with its lines from 4 to 20, stroked 2 units wide: the empty space between the
    // box's edge and the ink, at `gripSize`.
    static let gripInkMargin: CGFloat = gripSize * (4 - 1) / 24
    // Touches this far round the grip still take it.
    static let gripReach: CGFloat = 6
    static let heldScale: CGFloat = 1.2
    static let makeRoom: Double = 0.2
}
