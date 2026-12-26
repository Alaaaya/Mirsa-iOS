import SwiftUI

// MARK: - Vibrant light-gradient chat themes (Mirsa AI screen)
//
// Three light themes shown in the existing chat palette menu next to
// فاتح / داكن / مرسى الكلاسيكي. They persist through the same storage key
// (`mirsa.chat.appearance`) and keep the default (`system`) unchanged.
// Regular users see only the message input, replies, and this palette menu.

/// Plain RGB value so palettes stay testable (contrast / lightness) without
/// sampling pixels.
struct ForgeChatRGB: Equatable, Sendable {
    let r: Double
    let g: Double
    let b: Double

    var color: Color { Color(red: r, green: g, blue: b) }

    func color(opacity: Double) -> Color { Color(red: r, green: g, blue: b, opacity: opacity) }

    /// WCAG relative luminance.
    var relativeLuminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    /// WCAG contrast ratio (1...21) between two opaque colours.
    func contrastRatio(with other: ForgeChatRGB) -> Double {
        let a = relativeLuminance
        let b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

enum ForgeChatLightTheme: String, CaseIterable, Identifiable, Sendable {
    case sunrise
    case seafoam
    case lavender

    var id: String { rawValue }

    struct Palette: Sendable {
        /// Row-major 3×3 mesh stops: top-left → bottom-right.
        let mesh: [ForgeChatRGB]
        let userStart: ForgeChatRGB
        let userEnd: ForgeChatRGB
        let userText: ForgeChatRGB
        let assistantFill: ForgeChatRGB
        let assistantFillOpacity: Double
        let assistantText: ForgeChatRGB
        let mutedText: ForgeChatRGB
        let rimOpacity: Double
        let accent: ForgeChatRGB
        let composerTint: ForgeChatRGB
        let headerTint: ForgeChatRGB
        let canvasBase: ForgeChatRGB
    }

    /// Every one of the three themes is a light theme.
    var isLight: Bool { true }

    var palette: Palette {
        switch self {
        case .sunrise:
            // luminous mesh: soft sky blue, translucent periwinkle lavender,
            // warm peach cream, pearl white.
            return Palette(
                mesh: [
                    ForgeChatRGB(r: 0.66, g: 0.85, b: 0.99), ForgeChatRGB(r: 0.74, g: 0.78, b: 0.99), ForgeChatRGB(r: 0.99, g: 0.98, b: 0.96),
                    ForgeChatRGB(r: 0.55, g: 0.80, b: 0.99), ForgeChatRGB(r: 0.99, g: 0.90, b: 0.82), ForgeChatRGB(r: 0.82, g: 0.82, b: 1.00),
                    ForgeChatRGB(r: 0.80, g: 0.92, b: 1.00), ForgeChatRGB(r: 0.99, g: 0.89, b: 0.80), ForgeChatRGB(r: 0.99, g: 0.99, b: 0.98),
                ],
                userStart: ForgeChatRGB(r: 0.15, g: 0.50, b: 0.93),
                userEnd: ForgeChatRGB(r: 0.30, g: 0.28, b: 0.82),
                userText: ForgeChatRGB(r: 1.00, g: 1.00, b: 1.00),
                assistantFill: ForgeChatRGB(r: 1.00, g: 1.00, b: 1.00),
                assistantFillOpacity: 0.62,
                assistantText: ForgeChatRGB(r: 0.10, g: 0.15, b: 0.24),
                mutedText: ForgeChatRGB(r: 0.34, g: 0.40, b: 0.52),
                rimOpacity: 0.70,
                accent: ForgeChatRGB(r: 0.24, g: 0.46, b: 0.92),
                composerTint: ForgeChatRGB(r: 0.72, g: 0.82, b: 1.00),
                headerTint: ForgeChatRGB(r: 0.74, g: 0.85, b: 1.00),
                canvasBase: ForgeChatRGB(r: 0.93, g: 0.96, b: 1.00)
            )
        case .seafoam:
            // flowing aqua mint, crisp azure blue, soft seafoam, cloud white.
            return Palette(
                mesh: [
                    ForgeChatRGB(r: 0.68, g: 0.94, b: 0.88), ForgeChatRGB(r: 0.97, g: 0.99, b: 0.99), ForgeChatRGB(r: 0.78, g: 0.95, b: 0.92),
                    ForgeChatRGB(r: 0.62, g: 0.84, b: 0.98), ForgeChatRGB(r: 0.74, g: 0.96, b: 0.90), ForgeChatRGB(r: 0.98, g: 0.99, b: 1.00),
                    ForgeChatRGB(r: 0.72, g: 0.93, b: 0.89), ForgeChatRGB(r: 0.62, g: 0.91, b: 0.95), ForgeChatRGB(r: 0.96, g: 0.99, b: 0.99),
                ],
                userStart: ForgeChatRGB(r: 0.04, g: 0.55, b: 0.58),
                userEnd: ForgeChatRGB(r: 0.05, g: 0.42, b: 0.82),
                userText: ForgeChatRGB(r: 1.00, g: 1.00, b: 1.00),
                assistantFill: ForgeChatRGB(r: 1.00, g: 1.00, b: 1.00),
                assistantFillOpacity: 0.56,
                assistantText: ForgeChatRGB(r: 0.11, g: 0.13, b: 0.14),
                mutedText: ForgeChatRGB(r: 0.33, g: 0.42, b: 0.44),
                rimOpacity: 0.72,
                accent: ForgeChatRGB(r: 0.06, g: 0.50, b: 0.66),
                composerTint: ForgeChatRGB(r: 0.70, g: 0.92, b: 0.94),
                headerTint: ForgeChatRGB(r: 0.72, g: 0.92, b: 0.95),
                canvasBase: ForgeChatRGB(r: 0.93, g: 0.99, b: 0.98)
            )
        case .lavender:
            // pearl white, radiant iris-lavender, warm coral-rose blush, apricot hint.
            return Palette(
                mesh: [
                    ForgeChatRGB(r: 0.99, g: 0.98, b: 0.98), ForgeChatRGB(r: 0.85, g: 0.80, b: 0.99), ForgeChatRGB(r: 1.00, g: 0.83, b: 0.82),
                    ForgeChatRGB(r: 0.78, g: 0.74, b: 0.98), ForgeChatRGB(r: 0.99, g: 0.99, b: 0.99), ForgeChatRGB(r: 1.00, g: 0.90, b: 0.80),
                    ForgeChatRGB(r: 0.90, g: 0.86, b: 1.00), ForgeChatRGB(r: 1.00, g: 0.84, b: 0.84), ForgeChatRGB(r: 0.99, g: 0.98, b: 0.97),
                ],
                userStart: ForgeChatRGB(r: 0.42, g: 0.30, b: 0.82),
                userEnd: ForgeChatRGB(r: 0.88, g: 0.36, b: 0.40),
                userText: ForgeChatRGB(r: 1.00, g: 1.00, b: 1.00),
                assistantFill: ForgeChatRGB(r: 1.00, g: 1.00, b: 1.00),
                assistantFillOpacity: 0.66,
                assistantText: ForgeChatRGB(r: 0.15, g: 0.11, b: 0.20),
                mutedText: ForgeChatRGB(r: 0.44, g: 0.38, b: 0.50),
                rimOpacity: 0.78,
                accent: ForgeChatRGB(r: 0.48, g: 0.34, b: 0.86),
                composerTint: ForgeChatRGB(r: 0.94, g: 0.86, b: 0.98),
                headerTint: ForgeChatRGB(r: 0.90, g: 0.84, b: 0.99),
                canvasBase: ForgeChatRGB(r: 0.99, g: 0.96, b: 0.98)
            )
        }
    }

    /// Localized name across all five languages (ar/en/de/ckb/kmr).
    var name: String {
        switch self {
        case .sunrise:
            return tr5("Sunrise Sky & Peach", "سماوي وخوخي", de: "Himmelsblau & Pfirsich",
                       ckb: "ئاسمانی شین و قەیسی", kmr: "Şîna asîmanî û qeysî")
        case .seafoam:
            return tr5("Seafoam Mint & Azure", "نعناعي وبحري", de: "Meeresschaum-Minze & Azur",
                       ckb: "نەعناعی دەریایی و شینی ئاسمانی", kmr: "Neyne'a deryayî û şîna azure")
        case .lavender:
            return tr5("Pearl Lavender & Coral", "بنفسجي ومرجاني", de: "Perllavendel & Koralle",
                       ckb: "مۆری پرل و مەرجانی", kmr: "Morê perl û mircanî")
        }
    }

    // Convenience palette accessors used by the chat view.
    var meshColors: [Color] { palette.mesh.map(\.color) }
    var userBubbleStart: ForgeChatRGB { palette.userStart }
    var userBubbleEnd: ForgeChatRGB { palette.userEnd }
    var userBubbleText: ForgeChatRGB { palette.userText }
    var assistantFill: ForgeChatRGB { palette.assistantFill }
    var assistantText: ForgeChatRGB { palette.assistantText }
    var mutedText: ForgeChatRGB { palette.mutedText }
    var accent: ForgeChatRGB { palette.accent }
    var composerTint: ForgeChatRGB { palette.composerTint }
    var headerTint: ForgeChatRGB { palette.headerTint }
    var canvasBase: ForgeChatRGB { palette.canvasBase }

    /// Contrast of the white user-bubble text at both gradient ends.
    var userTextStartContrast: Double { palette.userText.contrastRatio(with: palette.userStart) }
    var userTextEndContrast: Double { palette.userText.contrastRatio(with: palette.userEnd) }
    /// Contrast of the assistant text on its frosted white card.
    var assistantTextContrast: Double { palette.assistantText.contrastRatio(with: palette.assistantFill) }
}

// MARK: - Appearance resolution + persistence

enum ForgeChatAppearance: Equatable, Sendable {
    case system
    case light
    case dark
    case classic
    case gradient(ForgeChatLightTheme)

    /// Unknown legacy values fall back to `.system` (the unchanged default).
    static func resolve(_ raw: String) -> ForgeChatAppearance {
        switch raw {
        case "light": return .light
        case "dark": return .dark
        case "classic": return .classic
        default:
            if let theme = ForgeChatLightTheme(rawValue: raw) { return .gradient(theme) }
            return .system
        }
    }
}

/// Persistence through the existing `mirsa.chat.appearance` storage key.
enum ForgeChatAppearanceStore {
    static let key = "mirsa.chat.appearance"
    static let defaultRaw = "system"
    static let baseChoices: [String] = ["light", "dark", "classic"]
    static var gradientChoices: [String] { ForgeChatLightTheme.allCases.map(\.rawValue) }
    /// Exact order shown in the palette menu.
    static var menuChoices: [String] { baseChoices + gradientChoices }

    static func storedRaw(_ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: key) ?? defaultRaw
    }

    static func save(_ raw: String, to defaults: UserDefaults = .standard) {
        defaults.set(raw, forKey: key)
    }

    /// The row that carries the checkmark in the menu (`system` maps to the
    /// system light/dark row, exactly like before).
    static func effectiveChoice(stored: String, systemDark: Bool) -> String {
        stored == defaultRaw ? (systemDark ? "dark" : "light") : stored
    }

    /// Light/dark flag for the chat screen. All three gradient themes are light.
    static func isDark(stored: String, systemDark: Bool) -> Bool {
        switch ForgeChatAppearance.resolve(stored) {
        case .light, .gradient: return false
        case .dark, .classic: return true
        case .system: return systemDark
        }
    }
}

// MARK: - Luminous mesh backdrop + floating glass header for the light themes

/// Flowing mesh gradient background for the three light themes. Paused under
/// Reduce Motion, inactivity, or the UI-test harness (static, still luminous).
struct ForgeChatGradientBackdrop: View {
    let theme: ForgeChatLightTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var paused: Bool {
        reduceMotion || MirsaUITestHarness.active || scenePhase != .active
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: paused)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate)
            let drift = paused ? 0 : sin(t * 0.22) * 0.06
            let driftB = paused ? 0 : cos(t * 0.19) * 0.06
            MeshGradient(
                width: 3, height: 3,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.5 + drift, 0.48 + driftB], [1, 0.5],
                    [0, 1], [0.5 - driftB, 1], [1, 1],
                ],
                colors: theme.meshColors
            )
        }
        .overlay(theme.canvasBase.color(opacity: 0.12))
        .allowsHitTesting(false)
    }
}

/// Floating translucent Liquid Glass header bar: scrolled chat messages pass
/// and blur underneath it. Tinted softly with the chosen gradient's colour.
struct ForgeChatHeaderGlass: View {
    let theme: ForgeChatLightTheme

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(theme.headerTint.color(opacity: 0.22))
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.45)).frame(height: 0.5)
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
    }
}
