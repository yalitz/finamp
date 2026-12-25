// A favourite card's heart, cut into its cover as a heart-shaped cutout:
// Finamp's red heart in the cover's bottom-right corner, the cover cut away around it at an even gap, so the heart
// stands on the background and reads on any cover.
// SwiftUI can't cut a shape out of a picture, so the cover is masked with its own outline minus the cut (Path's set
// operations, watchOS 10), and every corner the cut leaves on the cover is rounded.
// Remove this layer to put the heart back at the row's end (`RowSigns`), where Finamp's own tiles have it.
//
// Plugged in at: `.favoriteCut(…)` on the `CoverView` of every cover card and page header: `CoverRow` (Rows.swift),
// `HomeCard` (Home), `CollectionView` and `ArtistView`. Settings: `CoverRows.favorite…`.

import SwiftUI

// MARK: - Finamp's heart

// Finamp's favourite icon (`Icons.favorite`, Material's "favorite"), on its 24-point grid, so the cut can follow it.
// Finamp: `lib/components/favorite_button.dart`, `_FavoriteButtonState.build`
struct FinampHeart: Shape {
    // The drawing inside its 24-point grid.
    static let ink = CGRect(x: 2, y: 3, width: 20, height: 18.35)
    // The smallest circle around the drawing: through its two sides and its tip.
    static let enclosingCentre = CGPoint(x: 12, y: 11.03)
    static let enclosingRadius: CGFloat = 10.32

    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        path.move(to: at(12, 21.35))
        path.addLine(to: at(10.55, 20.03))
        path.addCurve(to: at(2, 8.5), control1: at(5.4, 15.36), control2: at(2, 12.28))
        path.addCurve(to: at(7.5, 3), control1: at(2, 5.42), control2: at(4.42, 3))
        path.addCurve(to: at(12, 5.09), control1: at(9.24, 3), control2: at(10.91, 3.81))
        path.addCurve(to: at(16.5, 3), control1: at(13.09, 3.81), control2: at(14.76, 3))
        path.addCurve(to: at(22, 8.5), control1: at(19.58, 3), control2: at(22, 5.42))
        path.addCurve(to: at(13.45, 20.04), control1: at(22, 12.28), control2: at(18.6, 15.36))
        path.closeSubpath()
        return path
    }
}

// MARK: - The cut

// Where the heart goes on a cover of this side and what is cut away (the heart's outline, a gap wide), in the cover's
// own coordinates.
struct FavoriteCut {
    let side: CGFloat
    let circular: Bool

    // The heart's drawing is `favoriteHeartShare` of the cover wide; its grid is a little larger.
    private var heartWidth: CGFloat { side * CoverRows.favoriteHeartShare }
    private var unit: CGFloat { heartWidth / FinampHeart.ink.width }
    // The room between the heart and the cut, and how round the cut's corners on the cover are.
    private var padding: CGFloat { heartWidth * CoverRows.favoriteCutPadding }
    private var rounding: CGFloat { heartWidth * CoverRows.favoriteCutRounding }

    // The heart's 24-point grid on the cover. A square cover: the drawing's right side and tip on the cover's edges.
    // A round one: its enclosing circle inside the cover's circle and touching it, down and to the right.
    var heartGrid: CGRect {
        let grid = 24 * unit
        if circular {
            let reach = side / 2 - FinampHeart.enclosingRadius * unit
            let centre = side / 2 + reach / 2.squareRoot()
            return CGRect(x: centre - FinampHeart.enclosingCentre.x * unit, y: centre - FinampHeart.enclosingCentre.y * unit,
                          width: grid, height: grid)
        }
        return CGRect(x: side - FinampHeart.ink.maxX * unit, y: side - FinampHeart.ink.maxY * unit, width: grid, height: grid)
    }

    // What is cut away (the heart and its gap), grown by `extra` all round.
    private func cut(growing extra: CGFloat) -> Path {
        FinampHeart().path(in: heartGrid).grown(by: padding + extra)
    }

    // The cover that stays: its outline minus the cut, the corners the cut leaves rounded by `rounding` (shrink the
    // cover, take the grown cut away, grow it back: only the cut's sharp corners change).
    var cover: Path {
        let bounds = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: rounding, dy: rounding)
        let shrunk = circular ? Path(ellipseIn: bounds) : Path(bounds)
        return shrunk.subtracting(cut(growing: rounding)).grown(by: rounding)
    }
}

private extension Path {
    // This shape and everything within `distance` of it.
    func grown(by distance: CGFloat) -> Path {
        guard distance > 0 else { return self }
        return union(strokedPath(StrokeStyle(lineWidth: 2 * distance, lineJoin: .round)))
    }
}

// The cover that stays, and the heart, as shapes: each reads the cover's size from its own frame.
private struct CutCover: Shape {
    let circular: Bool

    func path(in rect: CGRect) -> Path {
        FavoriteCut(side: rect.width, circular: circular).cover
            .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

private struct CutHeart: Shape {
    let circular: Bool

    func path(in rect: CGRect) -> Path {
        let grid = FavoriteCut(side: rect.width, circular: circular).heartGrid
        return FinampHeart().path(in: grid.offsetBy(dx: rect.minX, dy: rect.minY))
    }
}

extension View {
    // A cover with a favourite's heart cut into its corner; unchanged when `favorite` is false.
    @ViewBuilder
    func favoriteCut(_ favorite: Bool, circular: Bool) -> some View {
        if favorite {
            mask(CutCover(circular: circular))
                .overlay {
                    CutHeart(circular: circular)
                        .fill(Color.favoriteRed)
                        .accessibilityLabel("Favorite")
                }
        } else {
            self
        }
    }
}
