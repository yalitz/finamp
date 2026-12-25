import SwiftUI

// Finamp's accent colour on the watch: the phone pushes Finamp's dark
// scheme (`accent`, `watch_accent.dart`); with Settings → Layout → Accent Colors on, the watch's colours follow it
// (`Theme.swift`: the accent, backgrounds and text); off, the original fixed design. The logo follows Finamp's
// Monochrome Icon either way: Finamp's own icon setting, with no switch on the watch.
@Observable
// Finamp: `lib/color_schemes.g.dart`, `getColorScheme`
final class ThemeStore {
    static let shared = ThemeStore()

    // Finamp's accent colours and tinted backgrounds instead of the default design.
    var accentColors = UserDefaults.standard.bool(forKey: "accentColors") {
        didSet { UserDefaults.standard.set(accentColors, forKey: "accentColors") }
    }

    private(set) var useMonochromeIcon = UserDefaults.standard.bool(forKey: "useMonochromeIcon") {
        didSet { UserDefaults.standard.set(useMonochromeIcon, forKey: "useMonochromeIcon") }
    }

    private(set) var usesCustomAccent = UserDefaults.standard.bool(forKey: "usesCustomAccent") {
        didSet { UserDefaults.standard.set(usesCustomAccent, forKey: "usesCustomAccent") }
    }

    // The accent chosen in Finamp (ARGB), kept for Watch Mode; nil for Finamp's default.
    private(set) var accentColor = UserDefaults.standard.object(forKey: "accentColor") as? Int {
        didSet { UserDefaults.standard.set(accentColor, forKey: "accentColor") }
    }

    // Finamp's dark scheme as ARGB, kept for launches before the phone replies.
    private var schemes = UserDefaults.standard.dictionary(forKey: "accentSchemes") as? [String: [String: Int]] ?? [:] {
        didSet {
            UserDefaults.standard.set(schemes, forKey: "accentSchemes")
            phoneScheme = schemes["dark"].flatMap { AccentScheme($0) }
        }
    }

    // The logo follows Finamp's own colours even when the rest of the watch uses its default design.
    private(set) var phoneScheme: AccentScheme?
    // The accent as Finamp's settings show it: its colour, its code ("#RRGGBB") and whether it is light; nil for
    // Finamp's default.
    var chosenAccent: (color: Color, code: String, light: Bool)? {
        guard usesCustomAccent, let argb = accentColor ?? schemes["dark"]?["primary"] else { return nil }
        let (r, g, b) = (Double((argb >> 16) & 0xFF), Double((argb >> 8) & 0xFF), Double(argb & 0xFF))
        return (Color(argb: argb), String(format: "#%06X", argb & 0xFFFFFF), (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.6)
    }
    var scheme: AccentScheme? { accentColors && !paused ? phoneScheme : nil }
    // The queue page has none of Accent Colors: paused while it is the page shown (`accentPaused`), the pages
    // behind its sheet hidden under it; a sheet over it with them (a track's menu, `accentResumed`) lifts the pause
    // while it shows. Counted, so it holds whichever of the two goes first (a menu that opens a page over the queue).
    private var pausing = 0
    private var resuming = 0
    var paused: Bool { pausing > 0 && resuming == 0 }
    fileprivate func pause(_ on: Bool) { pausing = max(0, pausing + (on ? 1 : -1)) }
    fileprivate func resume(_ on: Bool) { resuming = max(0, resuming + (on ? 1 : -1)) }

    private init() {
        phoneScheme = schemes["dark"].flatMap { AccentScheme($0) }
    }

    func applyAccent(_ value: Any?) {
        guard let value = value as? [String: Any] else { return }
        if let mono = value["useMonochromeIcon"] as? Bool, mono != useMonochromeIcon { useMonochromeIcon = mono }
        if let custom = value["usesCustomAccent"] as? Bool, custom != usesCustomAccent { usesCustomAccent = custom }
        let chosen = (value["accentColor"] as? NSNumber)?.intValue
        if chosen != accentColor { accentColor = chosen }
        let parsed = value.compactMapValues { colors in
            (colors as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.intValue }
        }
        if parsed != schemes { schemes = parsed }
    }
}

// The colours of Finamp's scheme the watch draws with, used in the same Material pairs as Finamp's screens.
// Finamp: `lib/color_schemes.g.dart`, `darkColorScheme`
struct AccentScheme {
    let primary, onPrimary, surface, onSurface, onSurfaceVariant: Color
    // Finamp's floating buttons; absent from a phone that doesn't send them yet.
    let primaryContainer, onPrimaryContainer: Color?

    init?(_ argb: [String: Int]) {
        func color(_ name: String) -> Color? { argb[name].map { Color(argb: $0) } }
        guard let primary = color("primary"), let surface = color("surface"), let onSurface = color("onSurface"),
              let onSurfaceVariant = color("onSurfaceVariant") else { return nil }
        (self.primary, self.surface, self.onSurface) = (primary, surface, onSurface)
        onPrimary = color("onPrimary") ?? .white
        primaryContainer = color("primaryContainer")
        onPrimaryContainer = color("onPrimaryContainer")
        self.onSurfaceVariant = onSurfaceVariant
    }
}

extension View {
    // A page drawn without Accent Colors while it is on screen (the queue page).
    func accentPaused() -> some View {
        onAppear { ThemeStore.shared.pause(true) }
            .onDisappear { ThemeStore.shared.pause(false) }
    }

    // A sheet with Accent Colors over a page without them (a track's menu over the queue): the queue page stays on
    // screen under it, so its pause is lifted while the sheet shows.
    func accentResumed() -> some View {
        onAppear { ThemeStore.shared.resume(true) }
            .onDisappear { ThemeStore.shared.resume(false) }
    }
}

// Settings → Layout's switch; while it is on, a card of its own under it shows the accent as Finamp's settings do,
// kept on this watch for Watch Mode: a pill in that colour with a watch and its code, or an empty one saying Default.
// It opens and closes as Short Track Info does under Advanced Track Info.
// Finamp: `lib/components/LayoutSettingsScreen/accent_color_selector.dart`, `AccentColorSelector.build`
struct AccentColorsSection: View {
    @Bindable private var theme = ThemeStore.shared
    @ScaledMetric(relativeTo: .footnote) private var iconSize = TextSize.atLarge(.footnote)

    var body: some View {
        Section {
            Toggle("Accent Colors", isOn: $theme.accentColors.animation())
                .card(.listRow(), keepsTouches: true)
            if theme.accentColors {
                pill(theme.chosenAccent)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .card(.listRow())
            }
        } footer: {
            Text("Finamp's accent and backgrounds. Watch Mode keeps the last one from your iPhone.")
                .foregroundStyle(Color.fgSecondary)
        }
    }

    private func pill(_ chosen: (color: Color, code: String, light: Bool)?) -> some View {
        HStack(spacing: AccentPill.iconToText) {
            Image("tabler-device-watch").icon(iconSize)
            if let chosen {
                Text(verbatim: chosen.code).font(.footnote.monospaced().weight(.semibold))
            } else {
                Text("Default").font(.footnote.weight(.semibold))
            }
        }
        // Dark text on a light accent, white on a dark one.
        .foregroundStyle(chosen.map { $0.light ? Color.black : Color.white } ?? Color.fgSecondary)
        .padding(.horizontal, AccentPill.sidePadding)
        .padding(.vertical, AccentPill.verticalPadding)
        .background {
            if let chosen {
                Capsule().fill(chosen.color)
            } else {
                Capsule().strokeBorder(Color.fgSecondary, lineWidth: AccentPill.outline)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Accent: \(chosen?.code ?? String(localized: "Default"))"))
    }
}

private enum AccentPill {
    static let iconToText: CGFloat = 4
    static let sidePadding: CGFloat = 8
    static let verticalPadding: CGFloat = 3
    static let outline: CGFloat = 1.5
}
