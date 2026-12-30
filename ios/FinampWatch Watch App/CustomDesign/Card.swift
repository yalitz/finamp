// This replaces the default watchOS List and Form row backgrounds with Finamp card surfaces.
// Default rows nearly disappeared on black, so all lists share one card surface while keeping the system grid.
// All cards share one implementation, using the system margins chosen by Erik and Chaphasilor.
// Native List and Form still lay out the rows, but their default backgrounds lack the required contrast and card styling.
// Remove this layer when native row styling can preserve the fill, card edges and ink bounds on that grid.

import SwiftUI

// MARK: - The one card

// Every card on the watch is drawn here, and only here, so all cards share the same code: its shape, fill, padding,
// how far it reaches past its content (out to the card edge, `Margins.cardEdge`), and its press: a card that takes a
// tap draws Finamp's ripple from where the finger lands, over the whole card (`inkPress`, InkPress.swift), and runs a
// long press when the card's item has one (`cardLongPress`: a track's menu; other cards' long press is
// their tap). A card can carry one control at its trailing end that a feature gives it (`cardTrailingControl`: the
// queue's drag handle): the card lays it out inside itself, after the content, so the card, its ink and its size are
// the same as every other card's; and a list-row card can carry one swipe action a feature gives it (`cardSwipeAction`:
// the queue's Remove), as watchOS's own swipe on its row. What a card only draws takes no
// touches, so a touch reaches the ink's grid; a card that holds its own controls (a toggle) keeps its touches, and so
// does its trailing control. Shared card and margin settings live in Layout.swift.
enum CardKind {
    // A List row (tracks, the queue, Settings): watchOS's row and its height, the card at the card edge in
    // `Cards.trackCornerRadius`; the playing track's in `playingColor` at `Cards.playingFillOpacity`,
    // plain until that colour is known.
    case listRow(playing: Bool = false, playingColor: Color? = nil)
    // A Home or search card: watchOS's standard padding above and below, the card at the card edge in
    // `Cards.homeCornerRadius`, in a clear List row that reports the row edge, with nothing above or below the card on
    // watchOS 26, in a `homeCardList()`.
    case home
    // A cover row: no card drawn, so the press covers only the content, on the pages' margin (m1, the top buttons'), not
    // out to the card edge, where it would show a card that isn't there; in a clear List row with
    // the cover lists' spacing.
    case cover
}

extension View {
    // `onTap` nil: a card that is only drawn (a placeholder, or one whose own controls take the touches).
    // `keepsTouches`: the card holds controls of its own; see above.
    func card(_ kind: CardKind, keepsTouches: Bool = false,
              listRowContentInset: Binding<CGFloat>? = nil, onTap: (() -> Void)? = nil) -> some View {
        modifier(CardSurface(kind: kind, keepsTouches: keepsTouches,
                             listRowContentInset: listRowContentInset, onTap: onTap))
    }
}

private struct CardSurface: ViewModifier {
    let kind: CardKind
    let keepsTouches: Bool
    let listRowContentInset: Binding<CGFloat>?
    let onTap: (() -> Void)?
    @Environment(\.defaultMinListRowHeight) private var listMinimum
    @Environment(\.reportsListRowEdge) private var reportsEdge
    @Environment(\.cardLongPress) private var longPress
    @Environment(\.cardTrailingControl) private var trailing
    @Environment(\.cardSwipeAction) private var swipeAction
    @Environment(\.cardMarked) private var marked
    // A List row's own size (its background's) and its content's: the card reaches past the content by the difference.
    @State private var rowSize: CGSize = .zero
    @State private var contentSize: CGSize = .zero

    // From m1 out to the card edge, on each side.
    private var outward: CGFloat { max(0, WatchMetrics.shared.margin - Margins.cardEdge) }

    func body(content: Content) -> some View {
        // The ink's grid under the content takes the card's touches. The content reports where its row is
        // (`RowFrameReport`) from inside the card, so nothing wraps the row.
        let label = withTrailing(content.allowsHitTesting(keepsTouches)).background(RowFrameReport())
        switch kind {
        case let .listRow(playing, playingColor):
            listRow(label, playing: playing, playingColor: playingColor, fill: .listFill)
        case .home:
            // The card is drawn on its content in a clear row, so nothing of the row may lie above or below it: the
            // row's own space there grows with Text Size and showed as more gap between Home cards than between track
            // cards, whose fill covers that space. On watchOS 26 the row has none (here) and may
            // be shorter than watchOS's minimum (`homeCardList()`), so two cards are watchOS's gap between rows apart.
            inline(label.padding(.vertical), fill: AnyShapeStyle(Color.listFill), cornerRadius: Cards.homeCornerRadius)
                .modifier(RowInsets(vertical: 0))
                .listRowBackground(Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if reportsEdge { WatchMetrics.reportRowWidth(width) }
                })
        case .cover:
            press(label, cornerRadius: Cards.trackCornerRadius, insets: EdgeInsets())
                .coverListRow()
        }
    }

    // The card's trailing control after its content, in Finamp's gap before a tile's drag handle.
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`
    @ViewBuilder
    private func withTrailing(_ view: some View) -> some View {
        if let trailing {
            HStack(spacing: Cards.trailingControlGap) {
                view
                trailing
            }
        } else {
            view
        }
    }

    // A card that takes a tap: Finamp's ink over the card, `insets` past the content out to the card's edge.
    @ViewBuilder
    private func press(_ view: some View, cornerRadius: CGFloat, insets: EdgeInsets) -> some View {
        if let onTap {
            view.inkPress(cornerRadius: cornerRadius, insets: insets, onTap: onTap, onLongPress: longPress)
        } else {
            view
        }
    }

    // A card that draws itself: the content on m1, the card out to the card edge, the ink between its fill and the
    // content.
    private func inline(_ view: some View, fill: AnyShapeStyle, cornerRadius: CGFloat) -> some View {
        press(view.padding(.horizontal, outward), cornerRadius: cornerRadius, insets: EdgeInsets())
            .background(RoundedRectangle(cornerRadius: cornerRadius).fill(fill))
            .padding(.horizontal, -outward)
    }

    // MARK: List rows

    private var rowEdge: CGFloat { (Margins.screenSize.width - rowSize.width) / 2 }

    // The card's background inside watchOS's row, to the card edge.
    private var backgroundInset: CGFloat {
        guard rowSize.width > 0, WatchMetrics.shared.margin > 0 else { return 0 }
        return max(0, Margins.cardEdge - rowEdge)
    }

    // In a List that lets its rows be shorter than watchOS's minimum (the cover lists: Downloads, the artist page)
    // the card keeps that minimum itself, so it is as tall as in every other list. A row adds nothing above or below
    // its content (a one-line track card is 32.5 pt of content in a 50 pt row at 45 mm), so the
    // content takes the whole minimum.
    private var ownMinimum: CGFloat { listMinimum == Lists.minimumRowHeight ? WatchMetrics.shared.minRowHeight : 0 }

    // The card, centred on the content: the row's height, its width less the background's inset on both sides.
    private var rowInkInsets: EdgeInsets {
        guard rowSize.width > 0, contentSize.width > 0 else { return EdgeInsets() }
        let card = CGSize(width: rowSize.width - 2 * backgroundInset, height: rowSize.height)
        let x = max(0, (card.width - contentSize.width) / 2), y = max(0, (card.height - contentSize.height) / 2)
        return EdgeInsets(top: y, leading: x, bottom: y, trailing: x)
    }

    // A swipe from the row's trailing edge shows the card's swipe action, and a full swipe runs it: watchOS's own
    // swipe, Finamp's actions.
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `EditListTile.build` (a queue row's)
    @ViewBuilder
    private func swipe(_ view: some View) -> some View {
        if let swipeAction {
            view.swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(action: swipeAction.action) {
                    Label(swipeAction.title, image: swipeAction.image)
                }
                // The icon alone, without watchOS's coloured circle behind it.
                .tint(.clear)
            }
        } else {
            view
        }
    }

    private func listRow(_ view: some View, playing: Bool, playingColor: Color?, fill: Color) -> some View {
        swipe(press(view, cornerRadius: Cards.trackCornerRadius, insets: rowInkInsets))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
            .onChange(of: rowInkInsets.leading, initial: true) { _, inset in
                listRowContentInset?.wrappedValue = inset
            }
            .frame(minHeight: ownMinimum)
            .listRowInsets(nil)
            .listRowBackground(
                RoundedRectangle(cornerRadius: Cards.trackCornerRadius)
                    .fill((playing ? playingColor : nil)?.opacity(Cards.playingFillOpacity) ?? fill)
                    .animation(.easeOut(duration: CoverColorChange.fade), value: playingColor)
                    .overlay(RoundedRectangle(cornerRadius: Cards.trackCornerRadius)
                        .fill(.white.opacity(marked ? Cards.markedOpacity : 0))
                        .animation(.easeInOut(duration: Cards.markedFade), value: marked))
                    .padding(.horizontal, backgroundInset)
                    .background(Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        rowSize = size
                        if reportsEdge { WatchMetrics.reportRowWidth(size.width) }
                    })
            )
    }
}

// watchOS's row insets sideways, `vertical` above and below (watchOS 26 and later; before, watchOS's all round).
private struct RowInsets: ViewModifier {
    let vertical: CGFloat?

    func body(content: Content) -> some View {
        if let vertical, #available(watchOS 26.0, *) {
            content.listRowInsets(.vertical, vertical)
        } else {
            content.listRowInsets(nil)
        }
    }
}

private extension Cards {
    static let homeCornerRadius: CGFloat = 12
    static let trailingControlGap: CGFloat = 4
}

// One swipe action on a list-row card: its name, its icon (an app image, Finamp's Tabler icon) and what it does.
struct CardSwipeAction {
    let title: LocalizedStringKey
    let image: String
    let action: () -> Void
}

// Where a list's rows are, for a list that puts its place back (`LibraryPage`) or moves its rows (the queue's reorder,
// `QueueEditRows`): the list keeps one and sets it in the environment; each row's card reports its frame into it, keyed by `listRowKey`, from inside the card. Nothing may wrap a
// List row from outside: a reader wrapped round each cover row hid its clear background, and watchOS drew its own card
// behind every album. Frames and the scroll view's height and insets are in its own space
// (`.scrollView`). A plain object: rows moving while scrolling don't redraw anything.
final class ListRowFrames {
    var frames: [Int: CGRect] = [:]
    var height: CGFloat = 0
    var insets = EdgeInsets()
}

struct RowFrameReport: View {
    @Environment(\.listRowFrames) private var rows
    @Environment(\.listRowKey) private var key

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView(axis: .vertical)) } action: { frame in
                if let rows, let key { rows.frames[key] = frame }
            }
            // A row that leaves the screen is reused without reporting again: its last place would stay and could be
            // taken for where the list is, and send the list back near its top.
            .onDisappear { if let rows, let key { rows.frames[key] = nil } }
    }
}

extension EnvironmentValues {
    // A list's row frames (`ListRowFrames`), and a row's key in them (its index in the list).
    @Entry var listRowFrames: ListRowFrames? = nil
    @Entry var listRowKey: Int? = nil
    // Whether a List-row card tells `WatchMetrics` where watchOS draws its rows (the card edge every card reads). Only a
    // page's own list may: a sheet's list can sit at another width, and two lists reporting different edges re-laid each
    // other out without end (the library tabs' sort and filter sheets looped).
    @Entry var reportsListRowEdge = true
    // What a long press on a card does; nil, none.
    @Entry var cardLongPress: (() -> Void)? = nil
    // A control the card lays out at its trailing end, inside the card; nil, none.
    @Entry var cardTrailingControl: AnyView? = nil
    // What a swipe from a list-row card's trailing edge offers; nil, none.
    @Entry var cardSwipeAction: CardSwipeAction? = nil
    // A list-row card lit white, to point it out.
    @Entry var cardMarked = false
}
