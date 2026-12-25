// This replaces native watchOS press feedback on Finamp cards and on the buttons that are Material IconButtons in Finamp.
// Gestures that read the touch origin directly blocked List scroll swipes, so an invisible grid locates the touch
// instead, preserving Material's ripple and halo feedback while keeping List scrolling intact.
// A native ButtonStyle reports that a button is pressed but not where, and watchOS's own press is a dimming, not Material's ink.
// Remove this layer when native controls can draw Material's ink from the touch point while keeping List scrolling.
//
// Plugged in at: `Card.swift` (every card's press, `inkPress`), and the halo where Finamp has an IconButton
// (`LabeledIconButton` in a strip marked `iconButtonsHalo()`, the queue bar's Play / Pause, Playback's heart in
// `trackHeart`). Unplugged, those go back to `.buttonStyle(.plain)` and the card's native button. Layout.swift's rule 9.

import SwiftUI

// MARK: - The card's ripple

extension View {
    // The card draws Material's pressed highlight and ripple from the cell where the finger lands; the ink moves toward
    // the card's centre as it grows and fills the content plus `insets` (out to the card's edge). The invisible grid
    // keeps List scrolling while locating the touch origin through an invisible grid of cells. A long press, when there is one,
    // runs `onLongPress` instead of the tap. Without `onTap` (a card only held, the queue's playing bar) a tap does
    // nothing and the card isn't a button.
    // Flutter: `material/ink_well.dart`, `material/ink_ripple.dart:241`
    // Finamp: `lib/components/AlbumScreen/track_list_tile.dart`, `TrackListItemTile.build`,
    // `lib/components/MusicScreen/item_collection_list_tile.dart`, `ItemCollectionListTile.build`
    func inkPress(cornerRadius: CGFloat, insets: EdgeInsets, onTap: (() -> Void)?,
                  onLongPress: (() -> Void)? = nil) -> some View {
        modifier(InkPress(cornerRadius: cornerRadius, insets: insets, onTap: onTap, onLongPress: onLongPress))
    }
}

private struct InkPress: ViewModifier {
    let cornerRadius: CGFloat
    let insets: EdgeInsets
    let onTap: (() -> Void)?
    let onLongPress: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    private struct Contact {
        enum Phase { case pressed, released, confirmed }

        let id = UUID()
        let origin: UnitPoint
        var phase = Phase.pressed
    }

    @State private var contact: Contact?
    @State private var highlighted = false
    @State private var splash: InkSplash?
    @State private var splashContact: UUID?

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    (colorScheme == .dark ? InkRippleLayout.darkHighlight : InkRippleLayout.lightHighlight)
                        .opacity(highlighted ? 1 : 0)
                        .animation(.linear(duration: InkRippleLayout.highlightFade), value: highlighted)
                        .allowsHitTesting(false)
                    // With Reduce Motion, the highlight alone.
                    if let splash, !reduceMotion {
                        InkRipple(splash: splash, color: InkRippleLayout.color(colorScheme))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .overlay { grid }
                .padding(EdgeInsets(top: -insets.top, leading: -insets.leading, bottom: -insets.bottom,
                                    trailing: -insets.trailing))
            }
            // Gone once faded (a cancelled one sooner), so its frames stop.
            .task(id: splash) {
                guard let splash, splash.end != nil else { return }
                let fade = splash.cancelled ? InkRippleLayout.cancelFade : InkRippleLayout.fadeOut
                do { try await Task.sleep(for: .seconds(fade)) } catch { return }
                if self.splash == splash { self.splash = nil }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled, let active = contact, active.phase != .confirmed {
                    endInk(for: active, cancelled: true)
                    contact = nil
                }
            }
            .modifier(InkPressAccessibility(onTap: onTap, onLongPress: onLongPress, isEnabled: isEnabled))
    }

    private var grid: some View {
        let rows = InkRippleLayout.gridRows, columns = InkRippleLayout.gridColumns
        return VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(UnitPoint(x: (Double(column) + 0.5) / Double(columns), y: (Double(row) + 0.5) / Double(rows)))
                    }
                }
            }
        }
        // The cells' order matches the ripple's coordinates in a right-to-left language too.
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(isEnabled)
        .accessibilityHidden(true)
    }

    // Each press has its own identity, so rapid taps can't leave an older ripple running.
    private func pressingChanged(_ pressed: Bool, at origin: UnitPoint) {
        if pressed {
            guard isEnabled else { return }
            if let previous = contact, previous.phase != .confirmed {
                endInk(for: previous, cancelled: true)
            }
            let started = Contact(origin: origin)
            contact = started
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(InkRippleLayout.pressTimeout))
                guard contact?.id == started.id, contact?.phase == .pressed else { return }
                highlighted = true
                splash = InkSplash(origin: started.origin)
                splashContact = started.id
            }
        } else {
            guard let released = contact, released.origin == origin, released.phase == .pressed else { return }
            contact?.phase = .released
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(InkRippleLayout.cancelGrace))
                guard contact?.id == released.id, contact?.phase == .released else { return }
                endInk(for: released, cancelled: true)
                contact = nil
            }
        }
    }

    private func endInk(for touch: Contact, cancelled: Bool) {
        highlighted = false
        if splashContact == touch.id, var active = splash, active.end == nil {
            active.end = .now
            active.cancelled = cancelled
            splash = active
        } else if !cancelled {
            splash = InkSplash(origin: touch.origin, end: .now)
            splashContact = touch.id
        }
    }

    private func confirm(at origin: UnitPoint, action: () -> Void) {
        guard isEnabled else { return }
        if let previous = contact, previous.origin != origin {
            if previous.phase != .confirmed { endInk(for: previous, cancelled: true) }
            contact = nil
        }
        var confirmed = contact ?? Contact(origin: origin)
        guard confirmed.phase != .confirmed else { return }
        confirmed.phase = .confirmed
        // Kept for a card with a long press, so its other recognizer can't also run this touch.
        contact = onLongPress == nil ? nil : confirmed
        endInk(for: confirmed, cancelled: false)
        action()
    }

    @ViewBuilder
    private func cell(_ origin: UnitPoint) -> some View {
        if let onLongPress {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { if let onTap { confirm(at: origin, action: onTap) } }
                .onLongPressGesture(minimumDuration: InkRippleLayout.longPress) {
                    confirm(at: origin, action: onLongPress)
                } onPressingChanged: { pressed in
                    pressingChanged(pressed, at: origin)
                }
        } else {
            // A native button runs on release, even after a still hold.
            Button {
                if let onTap { confirm(at: origin, action: onTap) }
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(InkCellButtonStyle { pressingChanged($0, at: origin) })
        }
    }
}

private struct InkCellButtonStyle: ButtonStyle {
    let pressingChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in pressingChanged(pressed) }
    }
}

// MARK: - The icon buttons' halo

// Material's IconButton halo: the same ink in a circle round the icon, 40 points for a 24-point icon, while the button
// is pressed. The button stays a native one (its touches, its accessibility); only the drawing is Material's. The
// circle is centred on the view marked `inkHaloCentre()` inside the button's label.
// Flutter: `material/icon_button.dart` (Material 3: a 40-point state layer round a 24-point icon)
// Finamp: `lib/components/PlayerScreen/queue_list.dart`, `_CurrentTrackState.build`
struct InkHaloStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.inkHaloPressed, configuration.isPressed)
    }
}

extension Button {
    // A button's press: Material's halo round its `inkHaloCentre()` where `halo` is on, watchOS's plain press elsewhere.
    @ViewBuilder func iconPress(halo: Bool) -> some View {
        if halo { buttonStyle(InkHaloStyle()) } else { buttonStyle(.plain) }
    }
}

extension View {
    // Where a halo button's halo is centred and how big it is: this view's size, at Material's share.
    func inkHaloCentre() -> some View { modifier(InkHaloCentre()) }

    // The page buttons inside (`LabeledIconButton`) press with the halo: where Finamp draws IconButtons (the queue's
    // order, loop and radio), not its page buttons.
    func iconButtonsHalo() -> some View { environment(\.iconButtonHalo, true) }
}

private struct InkHaloCentre: ViewModifier {
    // Nil outside a halo button: nothing is drawn.
    @Environment(\.inkHaloPressed) private var pressed

    func body(content: Content) -> some View {
        content.background {
            if let pressed {
                GeometryReader { proxy in
                    let diameter = max(proxy.size.width, proxy.size.height) * InkHaloLayout.diameterShare
                    InkHalo(pressed: pressed)
                        .frame(width: diameter, height: diameter)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
            }
        }
    }
}

// One button's halo: the highlight and a ripple from its centre, in a circle.
private struct InkHalo: View {
    let pressed: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var splash: InkSplash?

    var body: some View {
        ZStack {
            (colorScheme == .dark ? InkRippleLayout.darkHighlight : InkRippleLayout.lightHighlight)
                .opacity(pressed ? 1 : 0)
                .animation(.linear(duration: InkRippleLayout.highlightFade), value: pressed)
            if let splash, !reduceMotion {
                InkRipple(splash: splash, color: InkRippleLayout.color(colorScheme))
            }
        }
        .clipShape(Circle())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: pressed) { _, down in
            if down {
                splash = InkSplash()
            } else if var active = splash, active.end == nil {
                active.end = .now
                splash = active
            }
        }
        // Gone once faded, so its frames stop.
        .task(id: splash) {
            guard let splash, splash.end != nil else { return }
            do { try await Task.sleep(for: .seconds(InkRippleLayout.fadeOut)) } catch { return }
            if self.splash == splash { self.splash = nil }
        }
    }
}

extension EnvironmentValues {
    // Whether the halo button round this view is pressed; nil outside one.
    @Entry var inkHaloPressed: Bool? = nil
    // Whether the page buttons here press with the halo (`iconButtonsHalo`).
    @Entry var iconButtonHalo = false
}

// MARK: - The ink itself

// Material's ink ripple (`InkRippleLayout`): one press's circle; `origin` where the finger came down, as a share of the
// box, `start` when it went down, `end` when the press ended, `cancelled` when a scroll took the touch. On watchOS any
// reading of where the finger came down (spatial events or a simultaneous drag gesture) keeps a swipe that
// begins on the card from scrolling the page (seen with real clicks both times): `origin` is the centre of the cell of
// `inkPress`'s grid that took the press.
struct InkSplash: Equatable {
    var origin = UnitPoint.center
    var start = Date.now
    var end: Date?
    var cancelled = false
}

// The splash drawn in a box of `size`, as Flutter's `InkRipple.paintFeature` does at each frame.
struct InkRipple: View {
    let splash: InkSplash
    let color: Color

    var body: some View {
        TimelineView(.animation) { context in
            Canvas { canvas, size in
                let (center, radius, strength) = Self.circle(splash, at: context.date, in: size)
                guard strength > 0 else { return }
                canvas.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
                            with: .color(color.opacity(strength)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func circle(_ splash: InkSplash, at date: Date, in size: CGSize) -> (CGPoint, CGFloat, Double) {
        let l = InkRippleLayout.self
        let since = date.timeIntervalSince(splash.start)
        // Fading in as the press starts, growing slowly while the finger is down, then the rest of the way in `growth`.
        let fadeIn = min(since / l.fadeIn, 1)
        var grown = min(since / l.slowGrowth, 1)
        var strength = fadeIn
        if let end = splash.end {
            let after = date.timeIntervalSince(end)
            let atEnd = min(end.timeIntervalSince(splash.start) / l.slowGrowth, 1)
            if splash.cancelled {
                // Flutter's `cancel`: no more growth, out in `cancelFade` from the strength reached.
                grown = atEnd
                strength = min(end.timeIntervalSince(splash.start) / l.fadeIn, 1) * max(0, 1 - after / l.cancelFade)
            } else {
                grown = min(atEnd + after / l.growth, 1)
                if since >= l.fadeIn {
                    strength = 1 - max(0, (min(after / l.fadeOut, 1) - l.fadeOutStart) / (1 - l.fadeOutStart))
                }
            }
        }
        let eased = FlutterCurve.ease(grown)
        let target = hypot(size.width, size.height) / 2
        let radius = target * l.startShare + (target + l.endPast - target * l.startShare) * eased
        // From where the finger came down to the box's centre, as the circle grows.
        let from = CGPoint(x: splash.origin.x * size.width, y: splash.origin.y * size.height)
        let center = CGPoint(x: from.x + (size.width / 2 - from.x) * eased, y: from.y + (size.height / 2 - from.y) * eased)
        return (center, radius, max(0, min(strength, 1)))
    }
}

extension FlutterCurve {
    // `Curves.ease`, the curve Flutter's ink ripple grows by.
    static func ease(_ t: Double) -> Double { cubic(0.25, 0.1, 0.25, 1, t) }
}

// Flutter's `InkRipple` (material/ink_ripple.dart), the splash Finamp's ink wells draw on iOS. A touch fades a circle in
// growing slowly while the finger is down; the press ending grows it past the box's corners, and it fades out once grown.
// Drawn from the cell of `inkPress`'s grid the finger came down on (`InkSplash` says why a grid), moving to the box's
// centre as it grows; a scroll taking the touch cancels it.
// Flutter: `material/ink_ripple.dart`, `material/ink_well.dart` (the pressed highlight), `material/theme_data.dart:501`.
private enum InkRippleLayout {
    static let fadeIn: Double = 0.075
    // How long a finger stays before the ink starts (Flutter's tap down after `kPressTimeout`, gestures/constants.dart).
    static let pressTimeout: Double = 0.1
    static let cancelFade: Double = 0.075
    // Give the cell's activation callback time to confirm a released press before treating it as a cancellation.
    static let cancelGrace: Double = 0.05
    // Material's pressed highlight over the whole ink well, in and out in 200 ms (`getFadeDurationForType`).
    static let highlightFade: Double = 0.2
    static let darkHighlight = Color(white: 0.8, opacity: 0.25)
    static let lightHighlight = Color(white: 0.737, opacity: 0.4)
    static let slowGrowth: Double = 1
    static let growth: Double = 0.225
    static let fadeOut: Double = 0.375
    static let fadeOutStart: Double = 225.0 / 375
    // The circle's radius, from this share of half the box's diagonal to this much past it.
    static let startShare: CGFloat = 0.3
    static let endPast: CGFloat = 5
    // Material's splash colour (`ThemeData.splashColor`), in the dark and the light theme.
    static func color(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.8, opacity: 0.25) : Color(white: 0.784, opacity: 0.4)
    }
    // `inkPress`'s invisible grid under a card: where the ripple can start. One row of three (left, centre, right)
    // keeps the gesture views per row few on older watches while keeping where the tap began.
    static let gridRows = 1
    static let gridColumns = 3
    // How long a press runs a card's long press: Flutter's long press, Finamp's.
    // Flutter: `gestures/constants.dart:29` (`kLongPressTimeout`)
    static let longPress: Double = 0.5
}

private enum InkHaloLayout {
    // Material 3's IconButton: a 40-point circle round a 24-point icon.
    static let diameterShare: CGFloat = 40.0 / 24
}

// VoiceOver: one element per card, named by its texts ("Abbey Road, The Beatles"), a button with its tap; a card only
// held offers its long press as "More" instead, never an empty action. Its texts aren't separate stops: a card's
// content takes no touches of its own (the ink's grid does), so there is nothing inside to reach.
private struct InkPressAccessibility: ViewModifier {
    let onTap: (() -> Void)?
    let onLongPress: (() -> Void)?
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if let onTap, let onLongPress {
            // A card with both: the tap as its default action, the long press's menu as "More".
            content
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if isEnabled { onTap() } }
                .accessibilityAction(named: Text("More")) { if isEnabled { onLongPress() } }
        } else if let onTap {
            content
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if isEnabled { onTap() } }
        } else if let onLongPress {
            content
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: Text("More")) { if isEnabled { onLongPress() } }
        } else {
            content
        }
    }
}
