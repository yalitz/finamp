import SwiftUI

// What a library tab can be narrowed to, in the order names sort: "#" for names that sort before "A" (digits,
// most punctuation), A to Z as Finamp's letter filter, then `other` for names that sort after "Z" (another
// alphabet), drawn as a globe.
enum LetterFilter {
    static let other = "*"
    static let otherIcon = "tabler-world"
    // Finamp: `lib/components/MusicScreen/alphabet_item_list.dart`, `_AlphabetListState`
    static let letters = ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init) + [other]

    // What a name is listed under, by its first character.
    // Finamp: `lib/services/music_screen_provider.dart`, `letterBucketOf` (the "other" bucket is the watch's own, for
    // the names
    // that `_fetchMusicScreenPageOnline` says "#" misses)
    static func letter(of name: String?) -> String {
        guard let first = name?.unicodeScalars.first else { return "#" }
        if first.value > 0x7A { return other }
        let letter = String(first).uppercased()
        return letters.contains(letter) && letter != other ? letter : "#"
    }

    static func spoken(_ letter: String) -> String { letter == other ? String(localized: "Other") : letter }
}

// Where the wheel's slices are for a position: a whole number is that letter chosen, at the top and `grow` times as
// wide as the others; between two numbers the wheel is turning from one to the next, the one shrinking as the other
// grows. Angles are in radians, clockwise from the top. The dial draws from it and a tap is placed with it.
struct LetterWheelLayout {
    static let count = LetterFilter.letters.count
    // The chosen slice against the others: its width, and how far it reaches (the others stop at `restReach` of it).
    static let grow = 2.6
    static let restReach = 0.86
    // The hole in the middle, as a share of the wheel's radius, and the gap between slices in points.
    static let hole = 0.5
    static let gap = 1.5
    // A letter against its slice: its width and its depth.
    static let letterToWidth = 0.9
    static let letterToDepth = 0.6
    // The crown. `turnPerLetter` of its turn is a letter (1 is a letter for each of the crown's own steps; more is
    // slower). Each letter holds the top for `play` of that turn before the wheel starts to move on, so an unsteady
    // hand doesn't lose the letter; past it the wheel catches up, and the next letter takes the top half-way.
    static let turnPerLetter = 1.5
    static let play = 0.35
    // A drag of this angle round the wheel is one letter (the wheel's angle shared out with the chosen slice
    // counted `grow` times), and the points a finger moves before it is a drag, so a tap stays a tap.
    static let anglePerLetter = 2 * Double.pi / (Double(count) + grow - 1)
    static let dragStart: CGFloat = 8
    // The arc (Filter and Sort page): the wheel this many times the page's width, so only its top shows.
    static let arcWidthShare: CGFloat = 1.8
    // The arc's letter at the top while browsing: Finamp's blue at this share; the applied letter has it in full.
    static let browseShare = 0.4
    // A tap's press of the letter at the top: how much of its slice's depth and of its letter shrink, how long the
    // press takes, and how long it springs back (kept subtle and quick: half the initial 0.35 / 0.3 shrink and 40 %
    // faster than 0.1 s / 0.35 s).
    static let pressShrink = 0.175
    static let pressLetterShrink = 0.15
    static let pressIn = 0.06
    static let pressOut = 0.21
    // The wheel turning to a tapped letter, settling after the crown or a drag, and the applied letter's colour: 40 %
    // faster than SwiftUI's snappy 0.5 s, as is all of the wheel's motion.
    static let moveTime = 0.3

    // Where the wheel is for a turn of the crown.
    static func position(turned: Double) -> Double {
        let letters = turned / turnPerLetter
        let nearest = letters.rounded()
        let away = letters - nearest
        let moving = max(0, abs(away) - play / 2) / (0.5 - play / 2) * 0.5
        return nearest + (away < 0 ? -moving : moving)
    }

    // Where the crown comes to rest: on the nearest letter.
    static func rest(_ turned: Double) -> Double { (turned / turnPerLetter).rounded() * turnPerLetter }

    let position: Double
    private let starts: [Double]
    private let widths: [Double]

    init(position: Double) {
        self.position = position
        let emphasis = (0..<Self.count).map { Self.emphasis($0, at: position) }
        let weights = emphasis.map { 1 + (Self.grow - 1) * $0 }
        let unit = 2 * Double.pi / weights.reduce(0, +)
        var start = 0.0
        var starts: [Double] = []
        for weight in weights {
            starts.append(start)
            start += weight * unit
        }
        func centre(_ index: Int) -> Double { starts[index] + weights[index] * unit / 2 }
        // The top is the middle of the chosen slice; turning, it moves from one slice's middle to the next's.
        let whole = position.rounded(.down)
        let from = Self.wrapped(Int(whole))
        let next = from + 1 < Self.count ? centre(from + 1) : centre(0) + 2 * .pi
        let top = centre(from) + (position - whole) * (next - centre(from))
        self.starts = starts.map { $0 - top }
        widths = weights.map { $0 * unit }
    }

    // The letter chosen: the one nearest the top.
    var chosen: Int { Self.wrapped(Int(position.rounded())) }

    // 1 for the slice at the position, falling to 0 a slice away.
    func emphasis(_ index: Int) -> Double { Self.emphasis(index, at: position) }

    func angles(_ index: Int) -> (start: Double, end: Double) { (starts[index], starts[index] + widths[index]) }

    // A slice's outer edge, for a wheel of this radius.
    func reach(_ index: Int, radius: Double) -> Double {
        radius * (Self.restReach + (1 - Self.restReach) * emphasis(index))
    }

    // The slice under a point, in a wheel of this radius centred on `centre`: nil outside the wheel, -1 in its hole.
    func slice(at point: CGPoint, centre: CGPoint, radius: Double) -> Int? {
        let (x, y) = (Double(point.x - centre.x), Double(point.y - centre.y))
        let distance = (x * x + y * y).squareRoot()
        if distance < radius * Self.hole { return -1 }
        guard distance <= radius else { return nil }
        let angle = atan2(x, -y)
        return (0..<Self.count).first { index in
            let past = (angle - starts[index]).truncatingRemainder(dividingBy: 2 * .pi)
            return (past < 0 ? past + 2 * .pi : past) < widths[index]
        }
    }

    // The shortest way round from the chosen letter to another, in slices.
    func steps(to index: Int) -> Double {
        let steps = index - chosen
        let half = Self.count / 2
        return Double(steps > half ? steps - Self.count : steps < -half ? steps + Self.count : steps)
    }

    private static func wrapped(_ index: Int) -> Int { (index % count + count) % count }

    private static func emphasis(_ index: Int, at position: Double) -> Double {
        let count = Double(Self.count)
        let away = (Double(index) - position).truncatingRemainder(dividingBy: count)
        return max(0, 1 - min(abs(away), count - abs(away)))
    }
}

// The wheel itself: every letter a slice of a ring, the chosen one at the top, wider, reaching further and in the
// accent colour, and in the middle the chosen letter again, large. `position` animates, so a turn shows the slices
// passing the top, each growing as it arrives and shrinking as it leaves.
struct LetterWheelDial: View, Animatable {
    var position: Double
    let fill: Color
    let chosenFill: Color
    let text: Color
    let chosenText: Color
    // The letter applied (the arc), in Finamp's full blue wherever it is on the wheel.
    var applied: Int? = nil
    // On the arc's light hover tint the letter stays white; only the applied one takes the
    // on-accent text colour.
    // A press of the letter at the top, 0 to 1: its slice and its letter shrink (`LetterWheelLayout.pressShrink`).
    var press: Double = 0

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(position, press) }
        set { position = newValue.first; press = newValue.second }
    }

    var body: some View {
        Canvas { context, size in
            let layout = LetterWheelLayout(position: position)
            let radius = Double(min(size.width, size.height)) / 2
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let hole = radius * LetterWheelLayout.hole
            for index in 0..<LetterWheelLayout.count {
                let emphasis = layout.emphasis(index)
                let pressed = index == layout.chosen ? press : 0
                let reach = layout.reach(index, radius: radius) - (layout.reach(index, radius: radius) - hole)
                    * LetterWheelLayout.pressShrink * pressed
                let middle = (hole + reach) / 2
                // Half the gap off each side, as an angle at the slice's middle.
                let inset = LetterWheelLayout.gap / 2 / middle
                let (start, end) = layout.angles(index)
                var slice = Path()
                slice.addArc(center: centre, radius: reach, startAngle: .radians(start + inset - .pi / 2),
                             endAngle: .radians(end - inset - .pi / 2), clockwise: false)
                slice.addArc(center: centre, radius: hole, startAngle: .radians(end - inset - .pi / 2),
                             endAngle: .radians(start + inset - .pi / 2), clockwise: true)
                slice.closeSubpath()
                context.fill(slice, with: .color(fill))
                if index == applied {
                    context.fill(slice, with: .color(.finampBlue))
                } else if emphasis > 0 {
                    context.fill(slice, with: .color(chosenFill.opacity(emphasis)))
                }
                let along = (start + end) / 2
                let letterSize = min((end - start) * middle * LetterWheelLayout.letterToWidth,
                                     (reach - hole) * LetterWheelLayout.letterToDepth / (1 - LetterWheelLayout.pressShrink * pressed))
                    * (1 - LetterWheelLayout.pressLetterShrink * pressed)
                draw(LetterFilter.letters[index], size: letterSize,
                     color: index == applied ? chosenText : text,
                     at: CGPoint(x: centre.x + middle * sin(along), y: centre.y - middle * cos(along)), in: &context)
            }
            draw(LetterFilter.letters[layout.chosen], size: hole, color: text, at: centre, in: &context)
        }
    }

    // A letter, or the globe of the names after "Z" at the same size.
    private func draw(_ letter: String, size: Double, color: Color, at point: CGPoint, in context: inout GraphicsContext) {
        guard letter == LetterFilter.other else {
            context.draw(
                Text(verbatim: letter).font(.system(size: size, weight: .semibold)).foregroundStyle(color), at: point
            )
            return
        }
        var globe = context.resolve(Image(LetterFilter.otherIcon))
        globe.shading = .color(color)
        context.draw(globe, in: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size))
    }
}

// The Filter & Sort page's letter arc: the wheel, wider than the screen with only its top showing, turned with the
// Digital Crown (a click as each letter takes the top; each letter holds it for a little play), by dragging a finger
// round it, or by a tap on a letter, which comes round to the top.
// Finamp: `lib/components/MusicScreen/alphabet_item_list.dart`, `_AlphabetListState.build`
struct LetterWheel: View {
    let onPick: (String) -> Void
    // Turning only browses, the letter at the top in a lighter blue; a tap on it applies it (`onPick`), and a tap on
    // the applied letter takes it off (`onClear`). The applied letter keeps Finamp's full blue wherever it is.
    var applied: String? = nil
    var onClear: (() -> Void)? = nil
    // The arc's press of the letter at the top: in, then back with a spring (`LetterWheelDial.press`).
    @State private var press: Double = 0
    // How far the crown has turned, in its own units (`LetterWheelLayout.turnPerLetter` of them a letter).
    @State private var turned: Double
    // A finger drag in progress: the last angle read, `turned` when the drag began, and the signed angle travelled.
    @State private var drag: (last: Double, turnedAtStart: Double, total: Double)?

    // The crown never reaches an end: the wheel goes round.
    private static let furthest = Double(LetterWheelLayout.count * 1000)

    init(current: String?, applied: String? = nil, onClear: (() -> Void)? = nil,
         onPick: @escaping (String) -> Void) {
        self.onPick = onPick
        self.applied = applied
        self.onClear = onClear
        let start = Double(current.flatMap { LetterFilter.letters.firstIndex(of: $0) } ?? 0)
        _turned = State(initialValue: start * LetterWheelLayout.turnPerLetter)
    }

    // Where the wheel is drawn, and the letter at its top.
    private var position: Double { LetterWheelLayout.position(turned: turned) }
    private var chosenIndex: Int { LetterWheelLayout(position: position).chosen }
    private var chosen: String { LetterFilter.letters[chosenIndex] }

    var body: some View {
        GeometryReader { proxy in
            let side = proxy.size.width * LetterWheelLayout.arcWidthShare
            LetterWheelDial(
                position: position, fill: .listFill,
                chosenFill: Color.finampBlue.opacity(LetterWheelLayout.browseShare),
                text: .fgPrimary, chosenText: ThemeStore.shared.scheme?.onPrimary ?? .white,
                applied: applied.flatMap { LetterFilter.letters.firstIndex(of: $0) },
                press: press
            )
            .frame(width: side, height: side)
            .contentShape(Circle())
            .gesture(
                dragGesture(side: side)
                    .exclusively(before: SpatialTapGesture().onEnded { tapped($0.location, side: side) })
            )
            // The arc: the wheel's top centred on the page, the rest below its edge.
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .clipped()
        .contentShape(Rectangle())
        .focusable()
        .digitalCrownRotation(
            $turned, from: -Self.furthest, through: Self.furthest, sensitivity: .medium, isContinuous: false,
            isHapticFeedbackEnabled: false,
            onIdle: { withAnimation(.snappy(duration: LetterWheelLayout.moveTime)) { turned = LetterWheelLayout.rest(turned) } }
        )
        .digitalCrownAccessory(.hidden)
        // A click as each letter takes the top: the crown's own clicks would come at its steps, not the letters'.
        // Finamp: `lib/services/feedback_helper.dart`, `FeedbackHelper.feedback`
        .onChange(of: chosenIndex) {
            Haptics.click()
        }
        .accessibilityElement()
        .accessibilityLabel("Letter")
        .accessibilityValue(LetterFilter.spoken(chosen))
        .accessibilityAdjustableAction { direction in
            turned = LetterWheelLayout.rest(turned)
                + (direction == .increment ? 1 : -1) * LetterWheelLayout.turnPerLetter
        }
        .accessibilityAction { pick() }
    }

    private func dragGesture(side: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: LetterWheelLayout.dragStart)
            .onChanged { dragged($0, side: side) }
            .onEnded { _ in endDrag() }
    }

    // A clockwise drag carries the letters clockwise with the finger, so earlier letters come to the top.
    private func dragged(_ value: DragGesture.Value, side: CGFloat) {
        var state: (last: Double, turnedAtStart: Double, total: Double)
        if let current = drag {
            state = current
        } else {
            let centre = CGPoint(x: side / 2, y: side / 2)
            let layout = LetterWheelLayout(position: position)
            guard let slice = layout.slice(at: value.startLocation, centre: centre, radius: side / 2),
                  slice >= 0 else { return }
            state = (angle(of: value.startLocation, side: side), turned, 0)
        }
        let now = angle(of: value.location, side: side)
        var step = now - state.last
        if step > .pi { step -= 2 * .pi } else if step < -.pi { step += 2 * .pi }
        state.total += step
        state.last = now
        drag = state
        turned = state.turnedAtStart
            - state.total / LetterWheelLayout.anglePerLetter * LetterWheelLayout.turnPerLetter
    }

    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        withAnimation(.snappy(duration: LetterWheelLayout.moveTime)) { turned = LetterWheelLayout.rest(turned) }
    }

    // Radians clockwise from the top of the wheel, matching `LetterWheelLayout.slice(at:)`.
    private func angle(of point: CGPoint, side: CGFloat) -> Double {
        atan2(Double(point.x - side / 2), -Double(point.y - side / 2))
    }

    private func tapped(_ point: CGPoint, side: CGFloat) {
        let layout = LetterWheelLayout(position: position)
        let centre = CGPoint(x: side / 2, y: side / 2)
        guard let slice = layout.slice(at: point, centre: centre, radius: side / 2) else { return }
        if slice < 0 || slice == layout.chosen { return pick() }
        let target = (position.rounded() + layout.steps(to: slice)) * LetterWheelLayout.turnPerLetter
        withAnimation(.snappy(duration: LetterWheelLayout.moveTime)) { turned = target }
    }

    // The letter at the top: a tap applies it, or takes it off when it is the applied one.
    private func pick() {
        withAnimation(.easeOut(duration: LetterWheelLayout.pressIn)) { press = 1 }
        Task {
            try? await Task.sleep(for: .seconds(LetterWheelLayout.pressIn))
            withAnimation(.spring(duration: LetterWheelLayout.pressOut, bounce: 0.45)) { press = 0 }
        }
        if applied == chosen { onClear?() } else { onPick(chosen) }
    }
}
