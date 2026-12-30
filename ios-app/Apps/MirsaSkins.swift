import SwiftUI
import UIKit

// MARK: - Mirsa skins: Sky Glass («زجاج سماوي»), Pearl («لؤلؤي»), Royal Black («أسود ملكي», Onyx) and Vibrant («ملوّن حيوي»)
//
// Central token table for the two full-app themes added next to Liquid Glass and
// Classic in Settings › Theme. Every shared surface (MirsaPalette, MirsaSolidCard,
// the primary/secondary button styles, the page backdrop, the floating dock, the
// Sources/Tools Store theme and the App Store gallery) reads its colours from here,
// so a screen that already uses the shared design system follows the skin without
// per-screen code. Visual only: nothing here touches sign-in, signing or install logic.

/// Hex literal helper local to the skins (same maths as `Color(sourcesRGB:)`).
extension Color {
    init(skinHex hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

extension MirsaTheme {
    /// Full-app skins repaint every shared surface (and override the separate
    /// Sources/Tools Store and App Store sub-themes so the whole app reads as one theme).
    var isSkin: Bool { self == .skyGlass || self == .pearl || self == .onyx || self == .vibrant || MirsaNewSkin.of(self) != nil }
    /// Pearl, Vibrant, Porcelain Gold, Arctic Glass and Sage Paper are light themes; the others keep Mirsa's dark appearance.
    var isLight: Bool { self == .pearl || self == .vibrant || self == .porcelainGold || self == .arcticGlass || self == .sagePaper }
    var colorScheme: ColorScheme { isLight ? .light : .dark }
    /// Four-column icon grid and the compact icon size (every theme except Classic).
    var usesCompactGrid: Bool { self != .classic }
}

/// Raw palette values from the approved mockups (mirsa-sky/README.md, mirsa-pearl/README.md).
enum MirsaSkinTokens {
    // Sky Glass
    enum Sky {
        static let abyss = Color(skinHex: 0x041C44)
        static let deep = Color(skinHex: 0x08387A)
        static let azure = Color(skinHex: 0x0F5AA8)
        static let cerulean = Color(skinHex: 0x1A72C2)
        static let bright = Color(skinHex: 0x2585D3)
        static let horizon = Color(skinHex: 0x3B9BE0)
        static let ice = Color(skinHex: 0xBAE6FD)
        static let cloud = Color(skinHex: 0xB9DDF6)
        static let auroraCyan = Color(skinHex: 0x22D3EE)
        static let auroraViolet = Color(skinHex: 0x7C8CF8)

        static let ink = Color.white
        static let ink2 = Color(skinHex: 0xECF7FF, opacity: 0.88)
        static let ink3 = Color(skinHex: 0xDCEFFF, opacity: 0.74)
        /// Text on light glass (sheets, menus, selected options).
        static let navy = Color(skinHex: 0x0B2447)
        static let navy2 = Color(skinHex: 0x34507A)
        static let navy3 = Color(skinHex: 0x5F779C)

        static let accent = Color(skinHex: 0x38BDF8)
        static let accent2 = Color(skinHex: 0x0EA5E9)
        static let accentDeep = Color(skinHex: 0x0284C7)
        static let linkOnDark = Color(skinHex: 0x8BDBFF)
        static let linkOnLight = Color(skinHex: 0x0377B8)
        static let gloss: [Color] = [Color(skinHex: 0x7BDCFD), Color(skinHex: 0x2CB5F3),
                                     Color(skinHex: 0x0A8FD6), Color(skinHex: 0x0679BC)]

        static let success = Color(skinHex: 0x5EEAD4)
        static let warning = Color(skinHex: 0xFCD38A)
        static let danger = Color(skinHex: 0xFF8B7E)
        static let dangerOnLight = Color(skinHex: 0xE5484D)
        /// Blue-tinted drop shadow for glass.
        static let shadow = Color(skinHex: 0x041C44)
        /// Opaque stand-in for glass with Reduce Transparency.
        static let solidGlass = Color(skinHex: 0x1F67B4)
    }

    // Pearl
    enum Pearl {
        static let bgTop = Color(skinHex: 0xF7F5FC)
        static let bgBottom = Color(skinHex: 0xEEEBF6)
        static let surface = Color.white.opacity(0.86)
        static let pearlMid = Color(skinHex: 0xF3F1F9)
        static let pearlEdge = Color(skinHex: 0xDEDBEA)

        static let ink = Color(skinHex: 0x29263D)
        static let ink2 = Color(skinHex: 0x625E79)
        static let ink3 = Color(skinHex: 0x8F8AA5)
        static let hairline = Color(skinHex: 0x29263D, opacity: 0.08)

        static let lavender = Color(skinHex: 0xB7B0E4)
        static let lavenderTint = Color(skinHex: 0xECEAFA)
        static let lavenderInk = Color(skinHex: 0x5B53A6)
        static let button: [Color] = [Color(skinHex: 0x958DDD), Color(skinHex: 0x6A61B6)]

        static let butter = Color(skinHex: 0xF2DB86)
        static let butterTint = Color(skinHex: 0xFBF2CE)
        static let butterInk = Color(skinHex: 0x80600C)
        static let coral = Color(skinHex: 0xEFAB98)
        static let coralTint = Color(skinHex: 0xFCE3DB)
        static let coralInk = Color(skinHex: 0xA0452F)
        static let sky = Color(skinHex: 0xA7D0EE)
        static let skyTint = Color(skinHex: 0xDFEEFA)
        static let skyInk = Color(skinHex: 0x2A6493)
        static let mint = Color(skinHex: 0xABDDC3)
        static let mintTint = Color(skinHex: 0xDCF2E6)
        static let mintInk = Color(skinHex: 0x2A714C)

        static let danger = Color(skinHex: 0xD9534A)
        static let dangerTint = Color(skinHex: 0xFBE3E0)
        static let shadow = Color(skinHex: 0x5B53A6)
    }

    // Royal Black (Onyx): true OLED black, black glass, liquid platinum + champagne.
    enum Onyx {
        static let canvas = Color.black
        static let vignette = Color(skinHex: 0x1A1A1D)
        static let surface1 = Color(skinHex: 0x0A0A0B)
        static let surface2 = Color(skinHex: 0x141416)
        static let surface3 = Color(skinHex: 0x1C1C1E)
        static let glassTop = Color(skinHex: 0x161618, opacity: 0.78)
        static let glassBottom = Color(skinHex: 0x0C0C0D, opacity: 0.72)
        static let separator = Color.white.opacity(0.075)

        static let text = Color(skinHex: 0xF5F5F7)
        static let text2 = Color(skinHex: 0xA1A1A6)
        static let text3 = Color(skinHex: 0x8E8E93)
        static let disabledText = Color(skinHex: 0x5A5A5F)
        static let onPlatinum = Color(skinHex: 0x0A0A0B)

        static let champagne = Color(skinHex: 0xD8BD8A)
        static let link = Color(skinHex: 0xE3C995)
        static let champagneLight = Color(skinHex: 0xE6CFA3)
        static let champagneDeep = Color(skinHex: 0xB8995F)
        static let champagneTint = Color(skinHex: 0xD8BD8A, opacity: 0.12)
        static let toggleTint = Color(skinHex: 0xC9AA72)

        /// Liquid platinum, 180°: #FFFFFF 0 · #ECECEF 16% · #CFD0D4 48% · #B3B5BB 74% · #C9CACF 90% · #E4E5E8 100%.
        static let platinumStops: [Gradient.Stop] = [
            .init(color: Color(skinHex: 0xFFFFFF), location: 0),
            .init(color: Color(skinHex: 0xECECEF), location: 0.16),
            .init(color: Color(skinHex: 0xCFD0D4), location: 0.48),
            .init(color: Color(skinHex: 0xB3B5BB), location: 0.74),
            .init(color: Color(skinHex: 0xC9CACF), location: 0.90),
            .init(color: Color(skinHex: 0xE4E5E8), location: 1),
        ]
        static let disabled: [Color] = [Color(skinHex: 0x232326), Color(skinHex: 0x18181A)]

        static let success = Color(skinHex: 0x4CD7A0)
        static let danger = Color(skinHex: 0xFF6B63)
    }

    // Vibrant («ملوّن حيوي»): coral -> violet -> turquoise backdrop, solid white cards,
    // dark ink on cards, bold colored accents, zero live blur.
    enum Vibrant {
        static let bgCoral = Color(skinHex: 0xFF738C)
        static let bgViolet = Color(skinHex: 0x8C4DF2)
        static let bgTurquoise = Color(skinHex: 0x1ABFC7)
        static let gradientStops: [Color] = [bgCoral, bgViolet, bgTurquoise]

        static let coral = Color(skinHex: 0xFF5E7A)
        static let violet = Color(skinHex: 0x8B4DFF)
        static let turquoise = Color(skinHex: 0x14B8C4)
        static let button: [Color] = [coral, violet, turquoise]

        static let card = Color.white
        static let cardRaised = Color(skinHex: 0xF7F5FF)
        static let row = Color.white.opacity(0.96)
        static let text = Color(skinHex: 0x191438)
        static let text2 = Color(skinHex: 0x6B668C)
        static let text3 = Color(skinHex: 0x7A7499)
        static let hairline = Color(skinHex: 0x191438, opacity: 0.08)
        static let rim = Color.white.opacity(0.65)
        static let shadow = violet
        static let blush = Color(skinHex: 0xFFD6E0)

        static let success = Color(skinHex: 0x0F9D6B)
        static let warning = Color(skinHex: 0xC26A0A)
        static let danger = Color(skinHex: 0xD92D4A)
        static let dangerTint = Color(skinHex: 0xFFE6EB)
    }

    /// Bold colorful identity of each main tab in Vibrant (fill, tint, ink).
    static func vibrantTab(_ tab: AppTab) -> (fill: Color, tint: Color, ink: Color) {
        switch tab {
        case .apps: return (Vibrant.coral, Vibrant.coral.opacity(0.14), Color(skinHex: 0xC8274B))
        case .sources: return (Vibrant.turquoise, Vibrant.turquoise.opacity(0.14), Color(skinHex: 0x0C747D))
        case .mirsaAI: return (Vibrant.violet, Vibrant.violet.opacity(0.14), Color(skinHex: 0x5B28C8))
        case .pairing: return (Color(skinHex: 0xFF9F1C), Color(skinHex: 0xFF9F1C).opacity(0.16), Color(skinHex: 0xA85E00))
        default: return (Vibrant.violet, Vibrant.violet.opacity(0.14), Color(skinHex: 0x5B28C8))
        }
    }

    /// Pastel identity of each main tab in Pearl (fill, tint, ink).
    static func pearlTab(_ tab: AppTab) -> (fill: Color, tint: Color, ink: Color) {
        switch tab {
        case .apps: return (Pearl.sky, Pearl.skyTint, Pearl.skyInk)
        case .sources: return (Pearl.mint, Pearl.mintTint, Pearl.mintInk)
        case .mirsaAI: return (Pearl.coral, Pearl.coralTint, Pearl.coralInk)
        case .pairing: return (Pearl.butter, Pearl.butterTint, Pearl.butterInk)
        default: return (Pearl.lavender, Pearl.lavenderTint, Pearl.lavenderInk)
        }
    }
}

// MARK: - Theme-aware helpers shared by buttons, cards and chrome

enum MirsaSkin {
    static var current: MirsaTheme { MirsaTheme.current }

    /// Fill of the main call to action (install, sign in, add, verify).
    static var primaryFill: LinearGradient {
        if let s = MirsaNewSkin.of(current) { return s.buttonGradient }
        switch current {
        case .skyGlass:
            return LinearGradient(colors: MirsaSkinTokens.Sky.gloss, startPoint: .top, endPoint: .bottom)
        case .pearl:
            return LinearGradient(colors: MirsaSkinTokens.Pearl.button, startPoint: .top, endPoint: .bottom)
        case .onyx:
            return LinearGradient(stops: MirsaSkinTokens.Onyx.platinumStops, startPoint: .top, endPoint: .bottom)
        case .vibrant:
            return LinearGradient(colors: MirsaSkinTokens.Vibrant.button, startPoint: .leading, endPoint: .trailing)
        default:
            return LinearGradient(colors: [MirsaPalette.accent, MirsaPalette.accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// Glow under the primary button.
    static var primaryShadow: Color {
        if let s = MirsaNewSkin.of(current) { return s.buttonShadow.color }
        switch current {
        case .skyGlass: return Color(skinHex: 0x0679BC)
        case .pearl: return Color(skinHex: 0x6A61B6)
        case .onyx: return Color.white.opacity(0.35)
        case .vibrant: return MirsaSkinTokens.Vibrant.violet
        default: return MirsaPalette.accent
        }
    }
}

/// Glossy top highlight drawn over a primary button (Sky Glass only).
struct MirsaSkinGloss<S: Shape>: View {
    let shape: S
    var body: some View {
        shape
            .fill(LinearGradient(stops: [
                .init(color: Color.white.opacity(0.42), location: 0),
                .init(color: Color.white.opacity(0.10), location: 0.48),
                .init(color: Color.white.opacity(0), location: 0.52),
            ], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
    }
}

// MARK: - Glass / pearl card recipes

/// Sky Glass: white 22%→10% fill with a faint navy foot, top-left specular light,
/// a 1 pt rim (bright top-left → dim middle → bright bottom-right) and a blue-tinted shadow.
/// On iOS 26 SDKs the system Liquid Glass material sits underneath the same rim.
struct MirsaSkyGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var elevation: Double = 1
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background {
                    ZStack {
                        shape.fill(MirsaSkinTokens.Sky.solidGlass)
                        if let tint { shape.fill(tint.opacity(0.22)) }
                    }
                    .shadow(color: MirsaSkinTokens.Sky.shadow.opacity(0.30 * elevation), radius: 12 * elevation, y: 6 * elevation)
                }
                .overlay { rim }
                .contentShape(shape)
        } else {
            glass(content)
        }
    }

    @ViewBuilder private func glass(_ content: Content) -> some View {
        // Keep live Liquid Glass for the floating dock only; scrolling Sky Glass cards use
        // the rasterized translucent recipe so lists stay smooth at 120 Hz on iOS 26 too.
        fallback(content)
    }

    /// Pre-iOS 26: translucent pre-tinted glass, rasterized flat with no live blur per card (keeps long lists smooth).
    private func fallback(_ content: Content) -> some View {
        content
            .background {
                layers(fillStrength: 1)
                    .drawingGroup()
                    .shadow(color: MirsaSkinTokens.Sky.shadow.opacity(elevation >= 1 ? 0.26 * elevation : 0.12),
                            radius: 10 * elevation, y: 5 * elevation)
            }
            .overlay { rim }
            .contentShape(shape)
    }

    private func layers(fillStrength k: Double) -> some View {
        ZStack {
            shape.fill(LinearGradient(stops: [
                .init(color: Color.white.opacity(0.22 * k), location: 0),
                .init(color: Color.white.opacity(0.10 * k), location: 0.72),
                .init(color: MirsaSkinTokens.Sky.navy.opacity(0.10 * k), location: 1),
            ], startPoint: .top, endPoint: .bottom))
            if let tint {
                shape.fill(LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.08)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            // Specular light from the top-left corner.
            shape.fill(RadialGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0)],
                                      center: .topLeading, startRadius: 0, endRadius: 180))
            // Top gloss band.
            shape.fill(LinearGradient(stops: [
                .init(color: Color.white.opacity(0.12), location: 0),
                .init(color: Color.white.opacity(0), location: 0.34),
            ], startPoint: .top, endPoint: .bottom))
        }
    }

    private var rim: some View {
        shape.strokeBorder(LinearGradient(stops: [
            .init(color: Color.white.opacity(0.72), location: 0),
            .init(color: Color.white.opacity(0.14), location: 0.5),
            .init(color: Color.white.opacity(0.40), location: 1),
        ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        .allowsHitTesting(false)
    }
}

/// Pearl: soft white pearl card (white 95%→pearl 90%), ink hairline and a lavender shadow.
struct MirsaPearlSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var elevation: Double = 1

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(LinearGradient(colors: [Color.white.opacity(0.96), MirsaSkinTokens.Pearl.pearlMid.opacity(0.92)],
                                              startPoint: .top, endPoint: .bottom))
                    if let tint {
                        shape.fill(LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.06)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .drawingGroup()
                .shadow(color: MirsaSkinTokens.Pearl.shadow.opacity(elevation >= 1 ? 0.08 * elevation : 0.04),
                        radius: 8 * elevation, y: 4 * elevation)
            }
            .overlay { shape.strokeBorder(MirsaSkinTokens.Pearl.hairline, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(shape)
    }
}

/// Royal Black: black glass rgba(22,22,24,.78) → rgba(12,12,13,.72), a 1 pt rim that is white 26%
/// at the top fading to 4–8%, a 1 pt inner top specular line and a deep black shadow.
struct MirsaOnyxSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var elevation: Double = 1
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    if reduceTransparency {
                        shape.fill(MirsaSkinTokens.Onyx.surface2)
                    } else {
                        shape.fill(LinearGradient(colors: [MirsaSkinTokens.Onyx.glassTop, MirsaSkinTokens.Onyx.glassBottom],
                                                  startPoint: .top, endPoint: .bottom))
                    }
                    if let tint {
                        shape.fill(LinearGradient(colors: [tint.opacity(0.18), tint.opacity(0.03)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .drawingGroup()
                .shadow(color: Color.black.opacity(elevation >= 1 ? 0.35 : 0.18), radius: 8 * elevation, y: 4 * elevation)
            }
            .overlay {
                shape.strokeBorder(LinearGradient(stops: [
                    .init(color: Color.white.opacity(0.26), location: 0),
                    .init(color: Color.white.opacity(0.10), location: 0.14),
                    .init(color: Color.white.opacity(0.055), location: 0.45),
                    .init(color: Color.white.opacity(0.04), location: 0.8),
                    .init(color: Color.white.opacity(0.08), location: 1),
                ], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}

/// Vibrant: solid white card with an optional subtle tint, rasterized background,
/// soft violet shadow and hairline rim. Zero live blur so long lists scroll smoothly at 120 Hz.
struct MirsaVibrantSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var elevation: Double = 1

    func body(content: Content) -> some View {
        content
            .foregroundStyle(MirsaSkinTokens.Vibrant.text)
            .background {
                ZStack {
                    shape.fill(MirsaSkinTokens.Vibrant.card)
                    if let tint {
                        shape.fill(LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.08)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .drawingGroup()
                .shadow(color: MirsaSkinTokens.Vibrant.shadow.opacity(elevation >= 1 ? 0.18 * elevation : 0.08),
                        radius: 8 * elevation, y: 4 * elevation)
            }
            .overlay { shape.strokeBorder(MirsaSkinTokens.Vibrant.rim, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(shape)
    }
}

// MARK: - Backdrops

/// Full-window backdrop for the active skin. Pinned to the window like the Liquid backdrop,
/// so every copy (root, tab, sheet) lines up with the others.
struct MirsaSkinBackground: View {
    let theme: MirsaTheme
    var body: some View {
        MirsaScreenAnchored { size in
            switch theme {
            case .pearl: PearlBackdrop(size: size)
            case .onyx: OnyxBackdrop(size: size)
            case .vibrant: VibrantBackdrop(size: size)
            case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
                if let skin = MirsaNewSkin.of(theme) {
                    MirsaNewSkinBackdrop(skin: skin, size: size)
                } else {
                    // Safe fallback: a missing Wave 1 token row still paints a full backdrop.
                    SkyGlassBackdrop(size: size)
                }
            default: SkyGlassBackdrop(size: size)
            }
        }
    }
}

/// Layered sky: deep azure → cerulean, ice glows, a cyan/violet aurora, soft clouds
/// along the bottom and a glossy crescent moon at the top trailing corner. Static (no
/// per-frame work), so it scrolls for free and needs no Reduce Motion handling.
struct SkyGlassBackdrop: View {
    let size: CGSize
    var body: some View {
        let w = size.width, h = size.height
        ZStack {
            LinearGradient(stops: [
                .init(color: MirsaSkinTokens.Sky.abyss, location: 0),
                .init(color: MirsaSkinTokens.Sky.deep, location: 0.16),
                .init(color: MirsaSkinTokens.Sky.azure, location: 0.38),
                .init(color: MirsaSkinTokens.Sky.cerulean, location: 0.60),
                .init(color: MirsaSkinTokens.Sky.bright, location: 0.80),
                .init(color: MirsaSkinTokens.Sky.horizon, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            // Ice glow around the moon.
            RadialGradient(colors: [MirsaSkinTokens.Sky.ice.opacity(0.42), MirsaSkinTokens.Sky.ice.opacity(0)],
                           center: UnitPoint(x: 0.86, y: 0.09), startRadius: 0, endRadius: 300)
            // Aurora ribbons.
            RadialGradient(colors: [MirsaSkinTokens.Sky.auroraCyan.opacity(0.26), .clear],
                           center: UnitPoint(x: 0.02, y: 0.36), startRadius: 0, endRadius: 320)
            RadialGradient(colors: [MirsaSkinTokens.Sky.auroraViolet.opacity(0.28), .clear],
                           center: UnitPoint(x: 1.0, y: 0.52), startRadius: 0, endRadius: 300)
            // Low ice glow over the horizon.
            RadialGradient(colors: [MirsaSkinTokens.Sky.ice.opacity(0.30), .clear],
                           center: UnitPoint(x: 0.5, y: 1.0), startRadius: 0, endRadius: max(w, 360))
            SkyClouds(size: size)
            SkyCrescentMoon(diameter: min(132, w * 0.32))
                .position(x: w - min(132, w * 0.32) * 0.46, y: 96)
        }
        .frame(width: w, height: h)
        .drawingGroup()
    }
}

private struct SkyClouds: View {
    let size: CGSize
    var body: some View {
        let w = size.width, h = size.height
        ZStack {
            cloud(width: w * 0.95, height: 120, x: w * 0.18, y: h - 30, opacity: 0.55, blur: 26)
            cloud(width: w * 0.85, height: 110, x: w * 0.86, y: h - 46, opacity: 0.48, blur: 24)
            cloud(width: w * 0.70, height: 86, x: w * 0.52, y: h - 4, opacity: 0.62, blur: 20)
            cloud(width: w * 0.55, height: 60, x: w * 0.10, y: h * 0.62, opacity: 0.16, blur: 22)
            cloud(width: w * 0.60, height: 64, x: w * 0.95, y: h * 0.40, opacity: 0.14, blur: 22)
        }
    }

    private func cloud(width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat, opacity: Double, blur: CGFloat) -> some View {
        Ellipse()
            .fill(LinearGradient(colors: [Color.white.opacity(opacity), MirsaSkinTokens.Sky.cloud.opacity(opacity * 0.45)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: width, height: height)
            .blur(radius: blur)
            .position(x: x, y: y)
    }
}

/// Glossy crescent moon: an ice-white disc with an offset disc cut out, a soft halo and
/// a specular highlight on its lit edge.
struct SkyCrescentMoon: View {
    let diameter: CGFloat
    var blurred: Bool = true
    var body: some View {
        let d = diameter
        ZStack {
            if blurred {
                Circle()
                    .fill(MirsaSkinTokens.Sky.ice.opacity(0.35))
                    .frame(width: d * 1.35, height: d * 1.35)
                    .blur(radius: d * 0.22)
            } else {
                Circle()
                    .fill(RadialGradient(colors: [MirsaSkinTokens.Sky.ice.opacity(0.38), .clear],
                                         center: .center, startRadius: 0, endRadius: d * 0.72))
                    .frame(width: d * 1.35, height: d * 1.35)
            }
            crescent(d)
                .fill(LinearGradient(colors: [Color.white, Color(skinHex: 0xE6F5FF), MirsaSkinTokens.Sky.cloud],
                                     startPoint: .topTrailing, endPoint: .bottomLeading))
                .frame(width: d, height: d)
                .shadow(color: MirsaSkinTokens.Sky.ice.opacity(blurred ? 0.8 : 0.45), radius: blurred ? d * 0.12 : d * 0.08)
            crescent(d)
                .stroke(Color.white.opacity(0.9), lineWidth: 1)
                .frame(width: d, height: d)
                .blur(radius: blurred ? 0.4 : 0)
        }
        .frame(width: d * 1.4, height: d * 1.4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func crescent(_ d: CGFloat) -> CrescentShape {
        // Cut toward the lower leading side, so the lit edge faces the top trailing corner.
        CrescentShape(cutOffset: CGPoint(x: -0.30, y: 0.20), cutScale: 0.86)
    }
}

/// Disc minus an offset disc; offsets are fractions of the diameter.
struct CrescentShape: Shape {
    var cutOffset: CGPoint
    var cutScale: CGFloat
    func path(in rect: CGRect) -> Path {
        let cw = rect.width * cutScale, ch = rect.height * cutScale
        let cut = CGRect(x: rect.midX - cw / 2 + rect.width * cutOffset.x,
                         y: rect.midY - ch / 2 + rect.height * cutOffset.y,
                         width: cw, height: ch)
        return Path(ellipseIn: rect).subtracting(Path(ellipseIn: cut))
    }
}

/// True OLED black with soft corner vignettes, a sparse fixed starfield and a faint
/// obsidian crescent moon with a silver rim. Static and drawn once.
struct OnyxBackdrop: View {
    let size: CGSize
    var body: some View {
        let w = size.width, h = size.height
        ZStack {
            Color.black
            RadialGradient(colors: [MirsaSkinTokens.Onyx.vignette.opacity(0.28), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 260)
            RadialGradient(colors: [MirsaSkinTokens.Onyx.vignette.opacity(0.24), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 280)
            Canvas { context, canvas in
                // Fixed pseudo-random stars (same layout on every launch), 1–1.6 pt, white 10–42%.
                var seed: UInt64 = 0x9E3779B97F4A7C15
                func next() -> Double {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    return Double(seed >> 33) / Double(1 << 31)
                }
                for _ in 0..<46 {
                    let x = next() * canvas.width, y = next() * canvas.height * 0.78
                    let r = 0.5 + next() * 0.3
                    let a = 0.10 + next() * 0.32
                    context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                                 with: .color(Color.white.opacity(a)))
                }
            }
            OnyxCrescentMoon(diameter: min(124, w * 0.30))
                .position(x: w - min(124, w * 0.30) * 0.46, y: 96)
        }
        .frame(width: w, height: h)
        .drawingGroup()
    }
}

/// Obsidian crescent: near-black disc with a thin silver rim on its lit edge.
struct OnyxCrescentMoon: View {
    let diameter: CGFloat
    var blurred: Bool = true
    var body: some View {
        let d = diameter
        let crescent = CrescentShape(cutOffset: CGPoint(x: -0.30, y: 0.20), cutScale: 0.86)
        ZStack {
            if blurred {
                Circle()
                    .fill(Color.white.opacity(0.05))
                    .frame(width: d * 1.3, height: d * 1.3)
                    .blur(radius: d * 0.2)
            } else {
                Circle()
                    .fill(RadialGradient(colors: [Color.white.opacity(0.08), .clear],
                                         center: .center, startRadius: 0, endRadius: d * 0.68))
                    .frame(width: d * 1.3, height: d * 1.3)
            }
            crescent
                .fill(LinearGradient(colors: [Color(skinHex: 0x2A2A2D), Color(skinHex: 0x0C0C0D)],
                                     startPoint: .topTrailing, endPoint: .bottomLeading))
                .frame(width: d, height: d)
            crescent
                .stroke(LinearGradient(colors: [Color(skinHex: 0xE4E5E8).opacity(0.75), Color(skinHex: 0x8E8E93).opacity(0.12)],
                                       startPoint: .topTrailing, endPoint: .bottomLeading), lineWidth: 1)
                .frame(width: d, height: d)
        }
        .frame(width: d * 1.4, height: d * 1.4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Pearl lavender wash with soft pastel light (lavender, sky, coral).
struct PearlBackdrop: View {
    let size: CGSize
    var body: some View {
        ZStack {
            LinearGradient(colors: [MirsaSkinTokens.Pearl.bgTop, MirsaSkinTokens.Pearl.bgBottom],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [MirsaSkinTokens.Pearl.lavenderTint, MirsaSkinTokens.Pearl.lavenderTint.opacity(0)],
                           center: UnitPoint(x: 0.92, y: 0.04), startRadius: 0, endRadius: 360)
            RadialGradient(colors: [MirsaSkinTokens.Pearl.skyTint.opacity(0.85), .clear],
                           center: UnitPoint(x: 0.0, y: 0.44), startRadius: 0, endRadius: 320)
            RadialGradient(colors: [MirsaSkinTokens.Pearl.coralTint.opacity(0.55), .clear],
                           center: UnitPoint(x: 1.0, y: 0.92), startRadius: 0, endRadius: 320)
        }
        .frame(width: size.width, height: size.height)
        .drawingGroup()
    }
}

/// Static coral -> violet -> turquoise gradient. Zero blur, no TimelineView and no
/// repeat-forever animation: composited once for maximum speed and smoothness.
struct VibrantBackdrop: View {
    let size: CGSize
    var body: some View {
        LinearGradient(colors: MirsaSkinTokens.Vibrant.gradientStops,
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: size.width, height: size.height)
            .drawingGroup()
    }
}

// MARK: - Theme picker (Settings › Theme)

/// Swatch picker for the themes, as in the approved Settings mockups: a preview tile
/// per theme with its name and a check on the selected one.
struct MirsaThemePicker: View {
    @Binding var selection: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(MirsaTheme.allCases) { item in
                    tile(item)
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("mirsa-theme-picker")
    }

    private func tile(_ item: MirsaTheme) -> some View {
        let selected = MirsaTheme.from(selection) == item
        return Button {
            withAnimation(reduceMotion ? nil : MirsaMotion.select) { selection = item.rawValue }
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    MirsaThemeSwatch(theme: item)
                        .frame(width: 86, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(selected ? MirsaPalette.tint : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1))
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white, MirsaPalette.tint)
                            .padding(4)
                    }
                }
                Text(item.title)
                    .font(.caption.weight(selected ? .bold : .medium))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 86)
            }
        }
        .buttonStyle(.mirsaPress)
        .accessibilityIdentifier("mirsa-theme-" + item.rawValue)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Miniature of a theme: its backdrop, a card and a primary pill.
struct MirsaThemeSwatch: View {
    let theme: MirsaTheme
    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            ZStack(alignment: .bottom) {
                backdrop(s)
                VStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(card)
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(rim, lineWidth: 0.7))
                        .frame(height: s.height * 0.30)
                    Capsule().fill(pill).frame(height: s.height * 0.16)
                }
                .padding(.horizontal, 9).padding(.bottom, 7)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func backdrop(_ s: CGSize) -> some View {
        switch theme {
        case .skyGlass:
            ZStack(alignment: .topTrailing) {
                LinearGradient(colors: [MirsaSkinTokens.Sky.deep, MirsaSkinTokens.Sky.cerulean, MirsaSkinTokens.Sky.horizon],
                               startPoint: .top, endPoint: .bottom)
                SkyCrescentMoon(diameter: s.height * 0.34, blurred: false).offset(x: 2, y: -2)
            }
        case .pearl:
            LinearGradient(colors: [MirsaSkinTokens.Pearl.bgTop, MirsaSkinTokens.Pearl.lavenderTint],
                           startPoint: .top, endPoint: .bottom)
        case .onyx:
            ZStack(alignment: .topTrailing) {
                Color.black
                OnyxCrescentMoon(diameter: s.height * 0.34, blurred: false).offset(x: 2, y: -2)
            }
        case .vibrant:
            LinearGradient(colors: MirsaSkinTokens.Vibrant.gradientStops,
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
            if let skin = MirsaNewSkin.of(theme) {
                ZStack(alignment: .topTrailing) {
                    LinearGradient(colors: [skin.bgTop.color, skin.bgBottom.color],
                                   startPoint: .top, endPoint: .bottom)
                    Circle()
                        .fill(skin.glow.tint(0.30))
                        .frame(width: s.height * 0.72, height: s.height * 0.72)
                        .blur(radius: 8)
                        .offset(x: 10, y: -12)
                }
            }
        case .liquid:
            ZStack {
                Color(red: 9 / 255, green: 10 / 255, blue: 30 / 255)
                RadialGradient(colors: [Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255).opacity(0.8), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: s.width * 0.8)
                RadialGradient(colors: [Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255).opacity(0.5), .clear],
                               center: .leading, startRadius: 0, endRadius: s.width * 0.6)
            }
        case .classic:
            LinearGradient(colors: [Color(red: 0.06, green: 0.04, blue: 0.16), Color(red: 0.10, green: 0.22, blue: 0.55)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var card: Color {
        switch theme {
        case .skyGlass: return Color.white.opacity(0.22)
        case .pearl: return Color.white
        case .onyx: return MirsaSkinTokens.Onyx.surface2
        case .vibrant: return MirsaSkinTokens.Vibrant.card
        case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
            return MirsaNewSkin.of(theme)?.cardTopColor ?? Color.clear
        case .liquid: return Color.white.opacity(0.12)
        case .classic: return Color(red: 0.137, green: 0.141, blue: 0.255)
        }
    }
    private var rim: Color {
        switch theme {
        case .skyGlass: return Color.white.opacity(0.7)
        case .pearl: return MirsaSkinTokens.Pearl.hairline
        case .onyx: return Color.white.opacity(0.26)
        case .vibrant: return MirsaSkinTokens.Vibrant.rim
        case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
            return MirsaNewSkin.of(theme)?.rim.tint(0.5) ?? Color.white.opacity(0.18)
        default: return Color.white.opacity(0.18)
        }
    }
    private var pill: LinearGradient {
        switch theme {
        case .skyGlass: return LinearGradient(colors: MirsaSkinTokens.Sky.gloss, startPoint: .top, endPoint: .bottom)
        case .pearl: return LinearGradient(colors: MirsaSkinTokens.Pearl.button, startPoint: .top, endPoint: .bottom)
        case .onyx: return LinearGradient(stops: MirsaSkinTokens.Onyx.platinumStops, startPoint: .top, endPoint: .bottom)
        case .vibrant: return LinearGradient(colors: MirsaSkinTokens.Vibrant.button, startPoint: .leading, endPoint: .trailing)
        case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
            return MirsaNewSkin.of(theme)?.buttonGradient
                ?? LinearGradient(colors: [Color(skinHex: 0x191438), Color(skinHex: 0x191438)], startPoint: .top, endPoint: .bottom)
        default: return LinearGradient(colors: [Color(red: 0.49, green: 0.38, blue: 1.0), Color(red: 0.20, green: 0.60, blue: 0.98)],
                                       startPoint: .leading, endPoint: .trailing)
        }
    }
}

// MARK: - Live theme switching

/// Most screens read `MirsaPalette` statically, so a theme change is applied by rebuilding
/// the tab host once: ContentView keys its content on the applied theme and applies a new
/// choice when a settings page that can change it closes (or on the next tab switch), so
/// picking a theme never yanks the open Settings sheet away.
enum MirsaThemeRefresh {
    static let applyNotification = Notification.Name("mirsa.theme.apply")

    static func apply() {
        NotificationCenter.default.post(name: applyNotification, object: nil)
    }
}
