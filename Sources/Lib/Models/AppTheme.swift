import SwiftUI
import AppKit

/// Whether the app follows the system light/dark setting or pins one.
enum AppearanceMode: String, CaseIterable {
    case system
    case light
    case dark

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light:  return "Light"
        case .dark:   return "Dark"
        }
    }

    /// `nil` lets AppKit track the system appearance live.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light:  return NSAppearance(named: .aqua)
        case .dark:   return NSAppearance(named: .darkAqua)
        }
    }
}

/// The window chrome theme: board, conductor, stats, history, and their sheets.
/// Every theme has a light and a dark variant; `Palette` resolves one of them
/// from the current color scheme.
enum AppTheme: String, CaseIterable {
    case classic
    case oneDark
    case dracula
    case solarized
    case gruvbox
    case catppuccin
    case nord
    case tokyoNight
    case rosePine
    case everforest
    case github

    var displayName: String {
        switch self {
        case .classic:    return "Classic"
        case .oneDark:    return "One Dark / One Light"
        case .dracula:    return "Dracula / Alucard"
        case .solarized:  return "Solarized"
        case .gruvbox:    return "Gruvbox"
        case .catppuccin: return "Catppuccin Mocha / Latte"
        case .nord:       return "Nord"
        case .tokyoNight: return "Tokyo Night / Day"
        case .rosePine:   return "Rosé Pine / Dawn"
        case .everforest: return "Everforest"
        case .github:     return "GitHub"
        }
    }

    /// The blob palette used when blob colors are set to match the theme.
    var blobTheme: ColorTheme {
        switch self {
        case .classic:    return .trafficLight
        case .oneDark:    return .oneDark
        case .dracula:    return .dracula
        case .solarized:  return .solarized
        case .gruvbox:    return .gruvbox
        case .catppuccin: return .catppuccin
        case .nord:       return .nord
        case .tokyoNight: return .tokyoNight
        case .rosePine:   return .rosePine
        case .everforest: return .everforest
        case .github:     return .github
        }
    }

    func palette(for scheme: ColorScheme) -> Palette {
        scheme == .dark ? dark : light
    }

    // MARK: - Variants

    var dark: Palette {
        switch self {
        case .classic:
            return Palette(isDark: true,
                bgTop: 0x1A1A1A, bgBottom: 0x0F0F0F, surface: 0x242424, surfaceHover: 0x2B2B2B, elevated: 0x1F1F1F,
                text: 0xEBEBEB, muted: 0x999999, accent: 0x4C8DFF,
                green: 0x199E70, blue: 0x3987E5, orange: 0xD95926, red: 0xE66767, purple: 0x9966FF)
        case .oneDark:
            return Palette(isDark: true,
                bgTop: 0x282C34, bgBottom: 0x21252B, surface: 0x2F343E, surfaceHover: 0x363C47, elevated: 0x2C313A,
                text: 0xABB2BF, muted: 0x7F848E, accent: 0x61AFEF,
                green: 0x98C379, blue: 0x61AFEF, orange: 0xD19A66, red: 0xE06C75, purple: 0xC678DD)
        case .dracula:
            return Palette(isDark: true,
                bgTop: 0x282A36, bgBottom: 0x21222C, surface: 0x343746, surfaceHover: 0x44475A, elevated: 0x2E303E,
                text: 0xF8F8F2, muted: 0x8B93BD, accent: 0xBD93F9,
                green: 0x50FA7B, blue: 0x8BE9FD, orange: 0xFFB86C, red: 0xFF5555, purple: 0xBD93F9)
        case .solarized:
            return Palette(isDark: true,
                bgTop: 0x04313D, bgBottom: 0x002B36, surface: 0x073642, surfaceHover: 0x0A3F4C, elevated: 0x073642,
                text: 0x93A1A1, muted: 0x6F858C, accent: 0x268BD2,
                green: 0x859900, blue: 0x268BD2, orange: 0xCB4B16, red: 0xDC322F, purple: 0x6C71C4)
        case .gruvbox:
            return Palette(isDark: true,
                bgTop: 0x282828, bgBottom: 0x1D2021, surface: 0x3C3836, surfaceHover: 0x504945, elevated: 0x32302F,
                text: 0xEBDBB2, muted: 0xA89984, accent: 0xFABD2F,
                green: 0xB8BB26, blue: 0x83A598, orange: 0xFE8019, red: 0xFB4934, purple: 0xD3869B)
        case .catppuccin:
            return Palette(isDark: true,
                bgTop: 0x1E1E2E, bgBottom: 0x181825, surface: 0x313244, surfaceHover: 0x45475A, elevated: 0x1E1E2E,
                text: 0xCDD6F4, muted: 0xA6ADC8, accent: 0xCBA6F7,
                green: 0xA6E3A1, blue: 0x89B4FA, orange: 0xFAB387, red: 0xF38BA8, purple: 0xCBA6F7)
        case .nord:
            return Palette(isDark: true,
                bgTop: 0x2E3440, bgBottom: 0x292E39, surface: 0x3B4252, surfaceHover: 0x434C5E, elevated: 0x3B4252,
                text: 0xECEFF4, muted: 0x9AA5B8, accent: 0x88C0D0,
                green: 0xA3BE8C, blue: 0x81A1C1, orange: 0xD08770, red: 0xBF616A, purple: 0xB48EAD)
        case .tokyoNight:
            return Palette(isDark: true,
                bgTop: 0x1A1B26, bgBottom: 0x16161E, surface: 0x24283B, surfaceHover: 0x292E42, elevated: 0x1F2335,
                text: 0xC0CAF5, muted: 0x7C83AB, accent: 0x7AA2F7,
                green: 0x9ECE6A, blue: 0x7AA2F7, orange: 0xFF9E64, red: 0xF7768E, purple: 0xBB9AF7)
        case .rosePine:
            return Palette(isDark: true,
                bgTop: 0x1F1D2E, bgBottom: 0x191724, surface: 0x26233A, surfaceHover: 0x2F2B45, elevated: 0x1F1D2E,
                text: 0xE0DEF4, muted: 0x908CAA, accent: 0xC4A7E7,
                green: 0x9CCFD8, blue: 0x3E8FB0, orange: 0xF6C177, red: 0xEB6F92, purple: 0xC4A7E7)
        case .everforest:
            return Palette(isDark: true,
                bgTop: 0x2D353B, bgBottom: 0x232A2E, surface: 0x343F44, surfaceHover: 0x3D484D, elevated: 0x2D353B,
                text: 0xD3C6AA, muted: 0x9DA9A0, accent: 0xA7C080,
                green: 0xA7C080, blue: 0x7FBBB3, orange: 0xE69875, red: 0xE67E80, purple: 0xD699B6)
        case .github:
            return Palette(isDark: true,
                bgTop: 0x0D1117, bgBottom: 0x010409, surface: 0x161B22, surfaceHover: 0x1C2128, elevated: 0x161B22,
                text: 0xE6EDF3, muted: 0x8D96A0, accent: 0x2F81F7,
                green: 0x3FB950, blue: 0x2F81F7, orange: 0xDB6D28, red: 0xF85149, purple: 0xA371F7)
        }
    }

    var light: Palette {
        switch self {
        case .classic:
            return Palette(isDark: false,
                bgTop: 0xF5F5F7, bgBottom: 0xEBEBEE, surface: 0xFFFFFF, surfaceHover: 0xF7F7F9, elevated: 0xFFFFFF,
                text: 0x1D1D1F, muted: 0x6E6E73, accent: 0x007AFF,
                green: 0x168A62, blue: 0x2F78D0, orange: 0xC8501F, red: 0xD14848, purple: 0x7D4FE0)
        case .oneDark:
            return Palette(isDark: false,
                bgTop: 0xFAFAFA, bgBottom: 0xF0F0F1, surface: 0xFFFFFF, surfaceHover: 0xF5F5F6, elevated: 0xFFFFFF,
                text: 0x383A42, muted: 0x696C77, accent: 0x4078F2,
                green: 0x50A14F, blue: 0x4078F2, orange: 0x986801, red: 0xE45649, purple: 0xA626A4)
        case .dracula:
            return Palette(isDark: false,
                bgTop: 0xFFFBEB, bgBottom: 0xF5F0DC, surface: 0xFFFFFF, surfaceHover: 0xFBF7E6, elevated: 0xFFFDF5,
                text: 0x1F1F1F, muted: 0x6C664B, accent: 0x644AC9,
                green: 0x14710A, blue: 0x036A96, orange: 0xA34D14, red: 0xCB3A2A, purple: 0x644AC9)
        case .solarized:
            return Palette(isDark: false,
                bgTop: 0xFDF6E3, bgBottom: 0xF3ECD7, surface: 0xFFFCF4, surfaceHover: 0xF7F0DC, elevated: 0xFDF6E3,
                text: 0x073642, muted: 0x5F7279, accent: 0x268BD2,
                green: 0x859900, blue: 0x268BD2, orange: 0xCB4B16, red: 0xDC322F, purple: 0x6C71C4)
        case .gruvbox:
            return Palette(isDark: false,
                bgTop: 0xFBF1C7, bgBottom: 0xF2E5BC, surface: 0xF9F5D7, surfaceHover: 0xF2EBC8, elevated: 0xFBF1C7,
                text: 0x3C3836, muted: 0x665C54, accent: 0xAF3A03,
                green: 0x79740E, blue: 0x076678, orange: 0xAF3A03, red: 0x9D0006, purple: 0x8F3F71)
        case .catppuccin:
            return Palette(isDark: false,
                bgTop: 0xEFF1F5, bgBottom: 0xE6E9EF, surface: 0xFFFFFF, surfaceHover: 0xF5F6F9, elevated: 0xEFF1F5,
                text: 0x4C4F69, muted: 0x6C6F85, accent: 0x8839EF,
                green: 0x40A02B, blue: 0x1E66F5, orange: 0xFE640B, red: 0xD20F39, purple: 0x8839EF)
        case .nord:
            return Palette(isDark: false,
                bgTop: 0xECEFF4, bgBottom: 0xE5E9F0, surface: 0xF8F9FB, surfaceHover: 0xEFF2F6, elevated: 0xECEFF4,
                text: 0x2E3440, muted: 0x4C566A, accent: 0x5E81AC,
                green: 0x5F8A4C, blue: 0x5E81AC, orange: 0xC26A4A, red: 0xBF616A, purple: 0xA1739A)
        case .tokyoNight:
            return Palette(isDark: false,
                bgTop: 0xE1E2E7, bgBottom: 0xD5D6DB, surface: 0xF2F3F7, surfaceHover: 0xE9EAEF, elevated: 0xE1E2E7,
                text: 0x343B58, muted: 0x5A6390, accent: 0x2E7DE9,
                green: 0x587539, blue: 0x2E7DE9, orange: 0xB15C00, red: 0xF52A65, purple: 0x9854F1)
        case .rosePine:
            return Palette(isDark: false,
                bgTop: 0xFAF4ED, bgBottom: 0xF2E9E1, surface: 0xFFFAF3, surfaceHover: 0xF8F1E8, elevated: 0xFAF4ED,
                text: 0x575279, muted: 0x6E6A8A, accent: 0x907AA9,
                green: 0x56949F, blue: 0x286983, orange: 0xEA9D34, red: 0xB4637A, purple: 0x907AA9)
        case .everforest:
            return Palette(isDark: false,
                bgTop: 0xFDF6E3, bgBottom: 0xEFEBD4, surface: 0xFFFBEF, surfaceHover: 0xF4F0D9, elevated: 0xFDF6E3,
                text: 0x5C6A72, muted: 0x6B7A80, accent: 0x8DA101,
                green: 0x8DA101, blue: 0x3A94C5, orange: 0xF57D26, red: 0xF85552, purple: 0xDF69BA)
        case .github:
            return Palette(isDark: false,
                bgTop: 0xFFFFFF, bgBottom: 0xF6F8FA, surface: 0xFFFFFF, surfaceHover: 0xF6F8FA, elevated: 0xFFFFFF,
                text: 0x1F2328, muted: 0x656D76, accent: 0x0969DA,
                green: 0x1A7F37, blue: 0x0969DA, orange: 0xBC4C00, red: 0xCF222E, purple: 0x8250DF)
        }
    }
}

/// One resolved variant of an `AppTheme`. Views read it from the environment
/// (`@Environment(\.palette)`) instead of hardcoding white-on-dark colors.
struct Palette {
    let isDark: Bool
    let bgTopHex: UInt32
    let bgBottomHex: UInt32
    let surfaceHex: UInt32
    let surfaceHoverHex: UInt32
    let elevatedHex: UInt32
    let textHex: UInt32
    let mutedHex: UInt32
    let accentHex: UInt32
    let greenHex: UInt32
    let blueHex: UInt32
    let orangeHex: UInt32
    let redHex: UInt32
    let purpleHex: UInt32

    init(isDark: Bool,
         bgTop: UInt32, bgBottom: UInt32, surface: UInt32, surfaceHover: UInt32, elevated: UInt32,
         text: UInt32, muted: UInt32, accent: UInt32,
         green: UInt32, blue: UInt32, orange: UInt32, red: UInt32, purple: UInt32) {
        self.isDark = isDark
        self.bgTopHex = bgTop
        self.bgBottomHex = bgBottom
        self.surfaceHex = surface
        self.surfaceHoverHex = surfaceHover
        self.elevatedHex = elevated
        self.textHex = text
        self.mutedHex = muted
        self.accentHex = accent
        self.greenHex = green
        self.blueHex = blue
        self.orangeHex = orange
        self.redHex = red
        self.purpleHex = purple
    }

    var colorScheme: ColorScheme { isDark ? .dark : .light }

    var bgTop: Color { Color(hex: bgTopHex) }
    var bgBottom: Color { Color(hex: bgBottomHex) }
    var windowBackground: NSColor { NSColor(Color(hex: bgBottomHex)) }
    /// Card fill.
    var surface: Color { Color(hex: surfaceHex) }
    var surfaceHover: Color { Color(hex: surfaceHoverHex) }
    /// Modal panels such as the help overlay.
    var elevated: Color { Color(hex: elevatedHex) }
    var text: Color { Color(hex: textHex) }
    var muted: Color { Color(hex: mutedHex) }
    var accent: Color { Color(hex: accentHex) }
    var green: Color { Color(hex: greenHex) }
    var blue: Color { Color(hex: blueHex) }
    var orange: Color { Color(hex: orangeHex) }
    var red: Color { Color(hex: redHex) }
    var purple: Color { Color(hex: purpleHex) }

    /// A wash of the foreground color, for chips, hover fills, and hairlines.
    /// Dark themes use the opacities the board was designed with; light
    /// themes need less, because dark ink on a light ground reads stronger.
    func ink(_ opacity: Double) -> Color {
        text.opacity(isDark ? opacity : opacity * 0.7)
    }

    /// A recessed well, darker than the surface it sits on (code blocks,
    /// quoted messages).
    func well(_ opacity: Double) -> Color {
        Color.black.opacity(isDark ? opacity : opacity * 0.2)
    }

    /// The dimming layer behind modal overlays.
    var scrim: Color { Color.black.opacity(isDark ? 0.55 : 0.25) }

    /// Border for the selected card.
    var selection: Color { isDark ? text.opacity(0.85) : accent }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue: Palette = AppTheme.classic.dark
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// Resolves the active theme's palette from the color scheme and puts it in
/// the environment, so every themed view below it updates when the system
/// switches between light and dark.
struct ThemedChrome: ViewModifier {
    let theme: AppTheme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = theme.palette(for: colorScheme)
        return content
            .environment(\.palette, palette)
            .foregroundColor(palette.text)
            .tint(palette.accent)
    }
}

extension View {
    func themedChrome(_ theme: AppTheme) -> some View {
        modifier(ThemedChrome(theme: theme))
    }
}
