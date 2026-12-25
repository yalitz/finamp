// This replaces watchOS hit testing for the space around adjacent controls.
// Touches on blank space or text could otherwise reach a nearby control, so each control uses one shared margin.
// Erik asked for tap targets sized independently of their glyphs.
// Native button targets and contentShape alone let neighbouring gestures steal touches in simulator tests.
// Remove this layer when native hit testing keeps those touches with the intended control and passes finger tests on supported watch sizes.

import SwiftUI

enum TouchMargin {
    // How far past what it draws a control takes touches. The touch owners around it take everything beyond, so this
    // never reaches a neighbouring control and is the same on every watch.
    static let controls: CGFloat = 5
}

extension View {
    // A control's touch shape: what it draws plus `TouchMargin.controls` on the given sides (all by default), without
    // moving the layout.
    func touchMargin(_ edges: Edge.Set = .all) -> some View {
        padding(edges, TouchMargin.controls).contentShape(Rectangle()).padding(edges, -TouchMargin.controls)
    }

    // The same with a length per axis, for controls that sit closer together than two margins (a strip's buttons):
    // towards a neighbour the margin is at most half the gap between them, so two touch shapes never overlap.
    func touchMargin(horizontal: CGFloat, vertical: CGFloat) -> some View {
        touchMargin(EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal))
    }

    // The same with a length per side, for a row whose small controls take more than the shared margin on their free
    // sides and less towards a neighbour (the library tabs' filter row).
    func touchMargin(_ reach: EdgeInsets) -> some View {
        padding(reach).contentShape(Rectangle())
            .padding(EdgeInsets(top: -reach.top, leading: -reach.leading, bottom: -reach.bottom, trailing: -reach.trailing))
    }

    // This view's whole frame keeps the touches that land on it, so watchOS can't hand a touch on empty space or plain
    // text to the nearest control. Behind the content, so the controls stay on top; a plain tap, so swipes and scrolling
    // still pass through.
    func touchOwner() -> some View {
        background { Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true) }
    }
}

extension Edge.Set {
    // A control in a line of its kind (the artist chips) takes the margin only on the sides with no neighbour in the
    // line: the gap between two belongs to the line's touch owner, so neither takes the other's touches.
    func inLine(at index: Int, of count: Int) -> Edge.Set {
        var edges = self
        if index > 0 { edges.remove(.leading) }
        if index < count - 1 { edges.remove(.trailing) }
        return edges
    }
}

// A touch shape reaching `TouchMargin.controls` past the view on the given sides, for a control that can't take
// `touchMargin()`'s padding (it would move a `Marquee`). Only the touch shape grows; the layout doesn't move.
struct TouchMarginShape: Shape {
    var edges: Edge.Set

    func path(in rect: CGRect) -> Path {
        let m = TouchMargin.controls
        var r = rect
        if edges.contains(.leading) { r.origin.x -= m; r.size.width += m }
        if edges.contains(.trailing) { r.size.width += m }
        if edges.contains(.top) { r.origin.y -= m; r.size.height += m }
        if edges.contains(.bottom) { r.size.height += m }
        return Path(r)
    }
}
