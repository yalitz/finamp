import SwiftUI

extension Color {
    // Finamp's accent with Accent Colors on (`ThemeStore`); the original fixed blue otherwise.
    // Finamp: `lib/color_schemes.g.dart`, `darkColorScheme`
    static var finampBlue: Color { ThemeStore.shared.scheme?.primary ?? jellyfinBlue }
    // Finamp: `lib/color_schemes.g.dart`, `jellyfinBlueColor`
    static let jellyfinBlue = Color(red: 0x00 / 255, green: 0xA4 / 255, blue: 0xDC / 255)
    // Switches: with Accent Colors on, the accent is darkened so the white knob stands out on a light accent (Finamp's
    // darker scheme colours can still be as light as the accent); the original blue otherwise.
    static var finampSwitch: Color {
        guard let accent = ThemeStore.shared.scheme?.primary else { return jellyfinBlue }
        var (hue, saturation, brightness, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard UIColor(accent).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return accent }
        return Color(hue: hue, saturation: saturation, brightness: brightness * switchBrightness, opacity: alpha)
    }
    // The share of the accent's brightness a switch keeps.
    private static let switchBrightness: CGFloat = 0.55
    // Finamp's floating buttons (Shuffle): its dark scheme's primary container and the colour on it.
    // Finamp: `lib/color_schemes.g.dart`, `darkColorScheme`, `lib/screens/music_screen.dart`,
    // `_MusicScreenState.getFloatingActionButton`
    static var finampButton: Color {
        ThemeStore.shared.scheme?.primaryContainer ?? Color(red: 0x00 / 255, green: 0x4C / 255, blue: 0x68 / 255)
    }
    static var onFinampButton: Color {
        ThemeStore.shared.scheme?.onPrimaryContainer ?? Color(red: 0xC3 / 255, green: 0xE7 / 255, blue: 0xFF / 255)
    }
}

// Every switch in the app: watchOS's own, in `Color.finampSwitch`. Set once at the app's root, so no switch sets its
// own colour.
struct FinampSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .tint(.finampSwitch)
    }
}

// Whose library the pages show: the phone's account, and the source (the iPhone, or the watch itself).
@Observable
final class AccountStore {
    static let shared = AccountStore()

    // nil until reported; empty means logged out.
    private(set) var account = UserDefaults.standard.string(forKey: "account")

    var isLoggedOut: Bool { account == "" }

    // Counts changes of what the pages show: another account, or another source (the iPhone, or the watch itself).
    // Each page starts over in place when it changes: back to its first screen, loading afresh, nothing of the one
    // before kept. The pages are never rebuilt for it: a change often comes from a sheet over them (Settings, the
    // sign-in, the Output sheet), and rebuilding the pages under a sheet closes it and leaves Home's list laid out
    // under its top buttons.
    private(set) var source = 0

    func sourceChanged() {
        PhoneConnection.shared.sourceChanged()
        QuickAction.cached = nil
        FavoriteState.shared.reset()
        NowPlayingStore.shared.sourceChanged()
        source += 1
    }

    func apply(_ value: Any?) {
        guard let new = value as? String, new != account else { return }
        let hadAccount = account != nil
        account = new
        UserDefaults.standard.set(new, forKey: "account")
        // Preserve data on first account discovery, but always clear on logout.
        guard hadAccount || new.isEmpty else { return }
        ArtworkStore.shared.removeAll()
        sourceChanged()
    }
}

extension Color {
    // Flutter's ARGB; the watch draws these opaque.
    init(argb: Int) {
        self.init(red: Double((argb >> 16) & 0xFF) / 255, green: Double((argb >> 8) & 0xFF) / 255, blue: Double(argb & 0xFF) / 255)
    }

    // Finamp: `lib/extensions/color_extensions.dart`, `WithColorScheme.withColorScheme`
    // The watch is always dark, like watchOS itself, in Finamp's original colours.
    static var appBackground: Color { ThemeStore.shared.scheme?.surface ?? .black }
    static var fgPrimary: Color { ThemeStore.shared.scheme?.onSurface ?? .white }
    // Finamp's favourite heart: Flutter's `Colors.red` (`lib/components/favorite_button.dart`,
    // `_FavoriteButtonState.build`).
    static let favoriteRed = Color(red: 0xF4 / 255, green: 0x43 / 255, blue: 0x36 / 255)
    static var fgSecondary: Color { ThemeStore.shared.scheme?.onSurfaceVariant ?? Color(white: 0.62) }
    static var listFill: Color { .white.opacity(0.09) }
}

// Home's logo button. In Offline Mode it looks as Finamp's own logo button does then: the logo in one muted colour,
// and Finamp's cloud-off sign at its bottom right corner. In Watch Mode (the watch playing its own downloads) the same
// muted logo, with a watch sign in that corner instead.
// Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
// Finamp's logo as a top button: a real top button, so watchOS gives it the size of its other top buttons on every
// watch, with the logo tile filling it instead of using a fixed 34 pt size, in the top buttons' shape: watchOS's
// circle, set on the button too so the glass under it is the
// same circle.
struct FinampLogoButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Color.clear.frame(width: IconButtons.upperIconSize, height: IconButtons.upperIconSize)
        }
        .buttonBorderShape(.circle)
        .upperButtonStyle()
        .overlay {
            GeometryReader { proxy in
                FinampLogoTile(size: min(proxy.size.width, proxy.size.height), round: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .allowsHitTesting(false)
        }
    }
}

struct FinampLogoTile: View {
    var size: CGFloat = 34
    // Finamp's rounded square, or the top buttons' circle (the logo button).
    var round = false
    private var tileShape: AnyShape {
        round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size * LogoTile.cornerShare))
    }
    private var watchMode: Bool { WatchMode.shared.isOn }
    private var offline: Bool { watchMode || (PhoneSettings.shared.offline ?? false) }

    // Finamp: `lib/components/finamp_icon.dart`, `FinampIcon.build`
    // Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
    private var theme: ThemeStore { .shared }
    // Finamp's accent shows only with Accent Colors on. Off is the watch's original look: the
    // original tile, and the full-colour logo, or with Finamp's Monochrome Icon (followed either way) one colour in
    // the original Jellyfin blue.
    private var phoneScheme: AccentScheme? { theme.accentColors ? theme.phoneScheme : nil }
    private var logoColor: Color {
        offline ? Color.fgPrimary.opacity(LogoTile.offlineLogoOpacity) : phoneScheme?.primary ?? .jellyfinBlue
    }

    // Finamp: `lib/components/HomeScreen/finamp_music_screen_header.dart`, `FinampMusicScreenHeader.build`
    private var tileColor: Color {
        guard !offline, let scheme = phoneScheme else {
            return theme.accentColors ? LogoTile.accentTile : LogoTile.originalTile
        }
        if theme.useMonochromeIcon || !theme.usesCustomAccent {
            return scheme.surface.blended(with: scheme.primary, share: LogoTile.primaryShare)
        }
        return LogoTile.accentTile
    }

    // Finamp's place for the Offline / Watch Mode badge is the tile's bottom-right corner. A round tile has no corner:
    // the badge's centre goes on its edge at the lower right (45°), hanging out by Finamp's share as on the square.
    private var badgeOffset: CGSize {
        guard round else {
            return CGSize(width: -size * LogoTile.offlineSignInset, height: size * LogoTile.offlineSignDrop)
        }
        let edge = size / 2 * (1 + 0.5.squareRoot())
        let centre = size - size * LogoTile.offlineSignShare / 2
        return CGSize(width: edge - centre, height: edge - centre + size * LogoTile.offlineSignDrop)
    }

    var body: some View {
        // Finamp's Monochrome Icon (its own setting, no switch on the watch).
        FinampLogoMark(monochrome: offline || theme.useMonochromeIcon)
            .foregroundStyle(logoColor)
            .modifier(TileLogoPlace(size: size, round: round))
            .background(tileColor, in: tileShape)
            // The outline Finamp's own logo button has in its dark theme, inside the edge as there.
            .overlay {
                tileShape
                    .stroke(LogoTile.outline, lineWidth: size * LogoTile.outlineShare)
                    .padding(size * LogoTile.outlineShare / 2)
            }
            .overlay(alignment: .bottomTrailing) {
                if offline {
                    Image(watchMode ? "tabler-device-watch" : "tabler-cloud-off")
                        .icon(size * LogoTile.offlineSignShare)
                        .foregroundStyle(Color.fgPrimary)
                        .offset(badgeOffset)
                        .accessibilityLabel(watchMode ? "Watch Mode" : "Offline Mode")
                }
            }
    }
}

extension View {
    // Avoid watchOS's default black navigation background.
    func themedBackground() -> some View {
        modifier(ThemedBackground())
    }
}

private struct ThemedBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .containerBackground(Color.appBackground, for: .navigation)
            .accentTitle()
    }
}

extension View {
    // Titles in the asset's fixed accent (Finamp's blue).
    func accentTitle() -> some View {
        toolbarForegroundStyle(ThemeStore.shared.scheme?.primary ?? Color("AccentColor"), for: .navigationBar)
    }
}

extension Color {
    // `top` at `share` over this colour, both opaque, as Flutter's `Color.alphaBlend` of a colour at that alpha.
    func blended(with top: Color, share: Double) -> Color {
        var (r1, g1, b1, a1, r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0, 0, 0, 0, 0)
        UIColor(self).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(top).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let mix = { (base: CGFloat, over: CGFloat) in Double(base) * (1 - share) + Double(over) * share }
        return Color(red: mix(r1, r2), green: mix(g1, g2), blue: mix(b1, b2))
    }
}

// The logo's place on its tile: on Finamp's square tile, where the app icon has it (`LogoTile` insets); on a round
// tile, as in every round frame (`RoundLogo`: 3 % below the centre), at the button's share (66 %).
private struct TileLogoPlace: ViewModifier {
    let size: CGFloat
    let round: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if round {
            content.inRoundFrame(diameter: size, heightShare: RoundLogo.buttonHeightShare)
        } else {
            content
                .padding(EdgeInsets(top: size * LogoTile.insetTop, leading: size * LogoTile.insetSides,
                                    bottom: size * LogoTile.insetBottom, trailing: size * LogoTile.insetSides))
                .frame(width: size, height: size)
        }
    }
}
