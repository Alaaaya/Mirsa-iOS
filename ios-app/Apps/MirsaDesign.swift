import SwiftUI
import UIKit

// MARK: - Mirsa design tokens
//
// One place for every visual constant. Views should use these instead of ad-hoc
// numbers so the same element looks and measures the same on every screen.

enum MirsaPalette {
    /// The active theme (Settings › Theme). Liquid Glass and Classic keep Mirsa's original
    /// values; Sky Glass and Pearl take theirs from `MirsaSkinTokens`.
    private static var theme: MirsaTheme { MirsaTheme.current }
    /// Token table for the five Wave 1 themes; nil for the six legacy themes.
    private static var newSkin: MirsaNewSkin? { MirsaNewSkin.of(theme) }
    private typealias Sky = MirsaSkinTokens.Sky
    private typealias Pearl = MirsaSkinTokens.Pearl
    private typealias Onyx = MirsaSkinTokens.Onyx
    private typealias Vibrant = MirsaSkinTokens.Vibrant

    /// Brand accent (violet) and its partner (blue) used for gradients.
    static var accent: Color {
        if let s = newSkin { return s.accentColor }
        switch theme {
        case .skyGlass: return Sky.accent
        case .pearl: return Color(skinHex: 0x7F77CF)
        case .onyx: return Onyx.champagne
        case .vibrant: return Vibrant.coral
        default: return Color(red: 0.49, green: 0.38, blue: 1.0)          // #7D61FF
        }
    }
    static var accent2: Color {
        if let s = newSkin { return s.accent2Color }
        switch theme {
        case .skyGlass: return Sky.accent2
        case .pearl: return Pearl.button[1]
        case .onyx: return Onyx.champagneDeep
        case .vibrant: return Vibrant.turquoise
        default: return Color(red: 0.20, green: 0.60, blue: 0.98)        // #339AFA
        }
    }
    /// Links and tint on the page background.
    static var accentSoft: Color {
        if let s = newSkin { return s.accentSoftColor }
        switch theme {
        case .skyGlass: return Sky.linkOnDark
        case .pearl: return Pearl.lavenderInk
        case .onyx: return Onyx.link
        case .vibrant: return Vibrant.violet
        default: return Color(red: 0.62, green: 0.55, blue: 1.0)
        }
    }
    static var accentGradient: LinearGradient {
        if let s = newSkin { return s.buttonGradient }
        switch theme {
        case .skyGlass, .pearl, .onyx, .vibrant: return MirsaSkin.primaryFill
        default: return LinearGradient(colors: [accent, accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
    /// Control tint: toggles, steppers, pickers, links in forms.
    static var tint: Color {
        if let s = newSkin { return s.tintColor }
        switch theme {
        case .skyGlass: return Sky.accent
        case .pearl: return Pearl.button[0]
        case .onyx: return Onyx.toggleTint
        case .vibrant: return Vibrant.violet
        default: return accentSoft
        }
    }
    /// Window appearance for the active theme (Pearl and Vibrant are light, every other theme dark).
    static var scheme: ColorScheme { theme.colorScheme }

    /// Card surfaces. Opaque in Classic/Liquid/Vibrant; glass (Sky) or pearl white (Pearl) in the skins.
    static var card: Color {
        if let s = newSkin { return s.cardColor }
        switch theme {
        case .skyGlass: return Color.white.opacity(0.11)
        case .pearl: return Pearl.surface
        case .onyx: return Onyx.glassBottom
        case .vibrant: return Vibrant.card
        default: return Color(red: 0.110, green: 0.114, blue: 0.212)        // #1C1D36
        }
    }
    static var cardTop: Color {
        if let s = newSkin { return s.cardTopColor }
        switch theme {
        case .skyGlass: return Color.white.opacity(0.20)
        case .pearl: return Color.white.opacity(0.96)
        case .onyx: return Onyx.glassTop
        case .vibrant: return Vibrant.card
        default: return Color(red: 0.137, green: 0.141, blue: 0.255)     // #232441
        }
    }
    static var cardRaised: Color {
        if let s = newSkin { return s.cardRaisedColor }
        switch theme {
        case .skyGlass: return Color.white.opacity(0.18)
        case .pearl: return Color.white
        case .onyx: return Onyx.surface3
        case .vibrant: return Vibrant.cardRaised
        default: return Color(red: 0.160, green: 0.165, blue: 0.290)  // #292A4A
        }
    }
    /// List / form rows.
    static var row: Color {
        if let s = newSkin { return s.rowColor }
        switch theme {
        case .skyGlass: return Color.white.opacity(0.13)
        case .pearl: return Color.white.opacity(0.90)
        case .onyx: return Onyx.surface2.opacity(0.82)
        case .vibrant: return Vibrant.row
        default: return Color(red: 0.118, green: 0.122, blue: 0.224)
        }
    }
    /// Page colour for sheets.
    static var sheet: Color {
        if let s = newSkin { return s.sheetColor }
        switch theme {
        case .skyGlass: return Sky.deep
        case .pearl: return Pearl.bgTop
        case .onyx: return Onyx.surface1
        case .vibrant: return Color(skinHex: 0xFFF5F8)
        default: return Color(red: 0.066, green: 0.070, blue: 0.150)       // #111226
        }
    }
    static var stroke: Color {
        if let s = newSkin { return s.strokeColor }
        switch theme {
        case .skyGlass: return Color.white.opacity(0.22)
        case .pearl: return Pearl.hairline
        case .onyx: return Onyx.separator
        case .vibrant: return Vibrant.hairline
        default: return Color.white.opacity(0.09)
        }
    }
    static var strokeStrong: Color {
        if let s = newSkin { return s.strokeStrongColor }
        switch theme {
        case .skyGlass: return Color.white.opacity(0.38)
        case .pearl: return Color(skinHex: 0x29263D, opacity: 0.16)
        case .onyx: return Color.white.opacity(0.26)
        case .vibrant: return Color(skinHex: 0x191438, opacity: 0.14)
        default: return Color.white.opacity(0.16)
        }
    }
    /// Border / focus ring for interactive controls: the Wave 1 themes use their
    /// full-opacity `focusBorder` (WCAG 1.4.11, ≥ 3:1 on cards and page); legacy themes
    /// keep their existing strong hairline so nothing changes for them. Decorative
    /// hairlines stay on `stroke` / `strokeStrong`.
    static var controlBorder: Color {
        if let s = newSkin { return s.focusBorderColor }
        return strokeStrong
    }

    /// Projects page hero cards (patch #5/#6): saturated gradients drawn under
    /// the glass, so the glass/blur stay; Classic theme keeps the tint gradient.
    static let certificatesTop = Color(red: 0.55, green: 0.47, blue: 1.0)
    static let certificatesBottom = Color(red: 0.32, green: 0.20, blue: 0.85)
    static var certificatesGradient: LinearGradient {
        LinearGradient(colors: [certificatesTop, certificatesBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static let signedAppsTop = Color(red: 0.08, green: 0.72, blue: 0.62)
    static let signedAppsBottom = Color(red: 0.04, green: 0.42, blue: 0.52)
    static var signedAppsGradient: LinearGradient {
        LinearGradient(colors: [signedAppsTop, signedAppsBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Text on the page and on cards. `textPrimary` is white in every dark theme,
    /// Pearl ink (#29263D) in Pearl, and Vibrant ink (#191438) in Vibrant; `onAccent` stays white
    /// except on Royal Black's platinum (#0A0A0B).
    static var textPrimary: Color {
        if let s = newSkin { return s.textPrimaryColor }
        switch theme {
        case .pearl: return Pearl.ink
        case .onyx: return Onyx.text
        case .vibrant: return Vibrant.text
        default: return Color.white
        }
    }
    static var textSecondary: Color {
        if let s = newSkin { return s.textSecondaryColor }
        switch theme {
        case .skyGlass: return Sky.ink2
        case .pearl: return Pearl.ink2
        case .onyx: return Onyx.text2
        case .vibrant: return Vibrant.text2
        default: return Color.white.opacity(0.68)
        }
    }
    static var textTertiary: Color {
        if let s = newSkin { return s.textTertiaryColor }
        switch theme {
        case .skyGlass: return Sky.ink3
        case .pearl: return Pearl.ink3
        case .onyx: return Onyx.text3
        case .vibrant: return Vibrant.text3
        default: return Color.white.opacity(0.46)
        }
    }
    /// Text on a primary (accent-filled) button: white, except on Royal Black's platinum (#0A0A0B)
    /// and the five Wave 1 themes, whose button ink comes from their token table.
    static var onAccent: Color {
        if let s = newSkin { return s.onAccentColor }
        return theme == .onyx ? Onyx.onPlatinum : Color.white
    }
    /// Text drawn directly over the page backdrop (headers, standalone subtitles/footnotes).
    /// Vibrant uses dark ink on white cards, but white reads sharply over its coral-violet-turquoise gradient.
    static var onBackdrop: Color {
        if let s = newSkin { return s.onBackdropColor }
        return theme == .vibrant ? Color.white : textPrimary
    }
    static var onBackdropSecondary: Color {
        if let s = newSkin { return s.onBackdropSecondaryColor }
        return theme == .vibrant ? Color.white.opacity(0.88) : textSecondary
    }

    static var success: Color {
        if let s = newSkin { return s.success.color }
        switch theme {
        case .skyGlass: return Sky.success
        case .pearl: return Pearl.mintInk
        case .onyx: return Onyx.success
        case .vibrant: return Vibrant.success
        default: return Color(red: 0.25, green: 0.82, blue: 0.56)
        }
    }
    static var warning: Color {
        if let s = newSkin { return s.warning.color }
        switch theme {
        case .skyGlass: return Sky.warning
        case .pearl: return Pearl.butterInk
        case .onyx: return Onyx.champagneLight
        case .vibrant: return Vibrant.warning
        default: return Color(red: 1.0, green: 0.66, blue: 0.24)
        }
    }
    static var danger: Color {
        if let s = newSkin { return s.danger.color }
        switch theme {
        case .skyGlass: return Sky.danger
        case .pearl: return Pearl.danger
        case .onyx: return Onyx.danger
        case .vibrant: return Vibrant.danger
        default: return Color(red: 1.0, green: 0.36, blue: 0.40)
        }
    }
}

enum MirsaSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 20
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    /// Horizontal margin of every page.
    static let page: CGFloat = 20
    /// Inner padding of every card.
    static let card: CGFloat = 16
    /// Room kept free above the floating tab bar.
    static var tabBarClearance: CGFloat { MirsaTabBarMetrics.clearance }
}

enum MirsaRadius {
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 22
    static let xl: CGFloat = 28
    /// App icon squircle.
    static let icon: CGFloat = 14

    /// Snaps legacy radii to the scale so cards share a handful of corner sizes.
    static func snap(_ r: CGFloat) -> CGFloat {
        switch r {
        case ..<10: return xs
        case ..<14: return s
        case ..<19: return m
        case ..<26: return l
        default: return xl
        }
    }
}

enum MirsaIconSize {
    static let s: CGFloat = 13
    static let m: CGFloat = 17
    static let l: CGFloat = 22
    static let xl: CGFloat = 28
    /// Round icon buttons (globe, gear, close…).
    static let button: CGFloat = 42
    /// Leading icon well in rows and cards.
    static let well: CGFloat = 40
}

enum MirsaFont {
    /// Dynamic Type equivalents of the previous fixed sizes (34 / 11 at the default content size).
    static let pageTitle = Font.system(.largeTitle, design: .rounded).weight(.heavy)
    static let sheetTitle = Font.system(.title2, design: .rounded).weight(.bold)
    static let sectionTitle = Font.headline
    static let cardTitle = Font.headline
    static let body = Font.body
    static let secondary = Font.subheadline
    static let caption = Font.caption.weight(.medium)
    static let badge = Font.caption2.weight(.bold)
    static let button = Font.subheadline.weight(.semibold)
    static let tabLabel = Font.caption2.weight(.semibold)
}

enum MirsaMotion {
    /// Settings › Motion: every role resolves from the selected style; Apple Soft keeps
    /// the original spring timing. nil means "land instantly" (Off / Reduce Motion).
    static var press: Animation? { animation(for: .press) }
    static var appear: Animation? { animation(for: .appear) }
    static var select: Animation? { animation(for: .select) }
    /// Grid ↔ list layout switch.
    static var layout: Animation? { animation(for: .layout) }
    /// Reduce Motion: every spring becomes a short ease with no bounce.
    static let reduced = Animation.easeInOut(duration: MirsaMotionPlan.reducedDuration)

    /// The spring, or the short ease when Reduce Motion is on.
    static func resolved(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
        reduceMotion ? reduced : animation
    }

    static var dockExpand: Animation? { animation(for: .dockExpand) }

    /// Reduce Motion: no animation at all (nil), used by the dock expansion.
    static func resolve(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

// MARK: - Navigation zoom (3.1)

extension View {
    /// Marks the view a pushed screen zooms out of (iOS 18+). A nil namespace
    /// (Reduce Motion) keeps the plain push.
    @ViewBuilder
    func mirsaZoomSource<ID: Hashable>(id: ID, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace,
           MirsaMotionStore.currentStyle.preset.usesZoom {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    /// Pushed screen that zooms from its `mirsaZoomSource` (iOS 18+); otherwise the default push.
    @ViewBuilder
    func mirsaZoomDestination<ID: Hashable>(id: ID, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace,
           MirsaMotionStore.currentStyle.preset.usesZoom {
            self.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}

// MARK: - Solid card

/// The single card surface: opaque fill with a gentle top-lit gradient, a hairline
/// border and a soft shadow. A tint mixes a little colour into the fill (still solid).
struct MirsaSolidCard<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color? = nil
    var elevation: Double = 1
    /// Settings › Theme. Liquid Glass draws real glass; Classic keeps the solid card.
    @AppStorage(MirsaTheme.key) private var theme = MirsaTheme.liquid.rawValue
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        switch MirsaTheme.from(theme) {
        case .skyGlass:
            content.modifier(MirsaSkyGlassSurface(shape: shape, tint: tint, elevation: elevation))
        case .pearl:
            content.modifier(MirsaPearlSurface(shape: shape, tint: tint, elevation: elevation))
        case .onyx:
            content.modifier(MirsaOnyxSurface(shape: shape, tint: tint, elevation: elevation))
        case .vibrant:
            content.modifier(MirsaVibrantSurface(shape: shape, tint: tint, elevation: elevation))
        case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
            if let skin = MirsaNewSkin.of(MirsaTheme.from(theme)) {
                content.modifier(MirsaNewSkinSurface(shape: shape, skin: skin, tint: tint, elevation: elevation))
            } else {
                solid(content)
            }
        case .liquid where !reduceTransparency:
            glass(content)
        default:
            solid(content)
        }
    }

    @ViewBuilder private func glass(_ content: Content) -> some View {
        // Keep live Liquid Glass for the floating dock only; scrolling cards use
        // pre-tinted translucent glass rasterized once so lists stay smooth at 120 Hz.
        material(content)
    }

    /// iOS 18 / older SDK: translucent pre-tinted glass with a light rim, so the background
    /// still shows through. A live `.ultraThinMaterial` per card made every scrolling list
    /// re-blur each card on every frame; the backdrop behind cards is a soft gradient, so a
    /// tinted fill (the same approach as `StoreGlass`) looks the same and scrolls smoothly.
    private func material(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(LinearGradient(colors: [StoreLuxe.glassTop, StoreLuxe.glassBottom],
                                              startPoint: .top, endPoint: .bottom))
                    shape.fill(Color.white.opacity(0.04))
                    if let tint { shape.fill(tint.opacity(0.18)) }
                }
                // Rasterize static gradient + tint fill once; only raised cards keep a soft shadow.
                .drawingGroup()
                .shadow(color: .black.opacity(elevation >= 1 ? 0.16 * elevation : 0), radius: 8 * elevation, y: 4 * elevation)
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.28), Color.white.opacity(0.06)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
            }
            .contentShape(shape)
    }

    private func solid(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(LinearGradient(colors: [MirsaPalette.cardTop, MirsaPalette.card],
                                              startPoint: .top, endPoint: .bottom))
                    if let tint {
                        shape.fill(LinearGradient(colors: [tint.opacity(0.30), tint.opacity(0.12)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .shadow(color: .black.opacity(0.30 * elevation), radius: 14 * elevation, y: 8 * elevation)
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.05)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .contentShape(shape)
    }
}

extension View {
    /// Solid card with the standard radius.
    func mirsaCard(radius: CGFloat = MirsaRadius.l, tint: Color? = nil) -> some View {
        modifier(MirsaSolidCard(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), tint: tint))
    }

    /// Solid page colour for sheets (replaces the old translucent material).
    func mirsaSheetBackground() -> some View {
        presentationBackground(MirsaPalette.sheet)
    }

    /// Soft fade-and-rise when a card first appears.
    func mirsaAppear(delay: Double = 0) -> some View {
        modifier(MirsaAppear(delay: delay))
    }
}

struct MirsaAppear: ViewModifier {
    let delay: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MirsaMotionKeys.style) private var motionStyleRaw = MirsaMotionStyle.default.rawValue

    func body(content: Content) -> some View {
        let style = MirsaMotionStyle.resolve(raw: motionStyleRaw)
        let preset = MirsaMotionPlan.preset(style: style, reduceMotion: reduceMotion)
        let still = shown || reduceMotion || preset.isInstant
        content
            .opacity(still ? 1 : 0)
            .offset(y: still ? 0 : CGFloat(preset.appearOffset))
            .scaleEffect(still ? 1 : CGFloat(preset.appearScale))
            .rotation3DEffect(.degrees(still ? 0 : preset.appearRotation), axis: (x: 1, y: 0, z: 0))
            .blur(radius: still ? 0 : CGFloat(preset.blur))
            .onAppear {
                guard !shown else { return }
                if reduceMotion || preset.isInstant {
                    shown = true
                    return
                }
                withAnimation(MirsaMotion.animation(for: .appear, reduceMotion: reduceMotion, style: style)?.delay(delay)) { shown = true }
            }
    }
}

// MARK: - Buttons

/// Plain button with a gentle press scale. Use for custom-drawn buttons and tappable cards.
struct MirsaPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        MirsaPressBody(configuration: configuration, scale: scale)
    }
}

/// Press feedback body: style-driven scale/tilt, liquid-glass sheen and the living-touch
/// tap ripple; dim only under Reduce Motion.
private struct MirsaPressBody: View {
    let configuration: ButtonStyleConfiguration
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MirsaMotionKeys.style) private var motionStyleRaw = MirsaMotionStyle.default.rawValue
    @AppStorage(MirsaMotionKeys.effects) private var motionEffectsRaw = MirsaMotionEffects.defaultSet.encoded
    var body: some View {
        let style = MirsaMotionStyle.resolve(raw: motionStyleRaw)
        let preset = MirsaMotionPlan.preset(style: style, reduceMotion: reduceMotion)
        let effects = MirsaMotionEffects.effective(MirsaMotionEffects.resolve(raw: motionEffectsRaw), reduceMotion: reduceMotion)
        let factor = CGFloat(MirsaMotionPlan.pressScaleFactor(style: style, reduceMotion: reduceMotion))
        let pressed = configuration.isPressed
        configuration.label
            .scaleEffect(pressed && !reduceMotion ? scale * factor : 1)
            .rotation3DEffect(.degrees(pressed && !reduceMotion ? preset.tiltDegrees : 0), axis: (x: 1, y: 0, z: 0))
            .opacity(pressed ? 0.88 : 1)
            .overlay { if effects.contains(.livingTouch) { MirsaTapRipple(active: pressed) } }
            .overlay { if preset.sheen && !reduceMotion { MirsaSheen(active: pressed) } }
            .animation(MirsaMotion.resolved(MirsaMotion.press, reduceMotion: reduceMotion), value: pressed)
    }
}

/// Main call to action: accent gradient capsule, white semibold label.
struct MirsaPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let skin = MirsaTheme.current
        let pressed = configuration.isPressed
        // Royal Black: a disabled button becomes graphite (#232326→#18181A) with #5A5A5F text.
        let onyxDisabled = skin == .onyx && !enabled && !destructive
        configuration.label
            .font(MirsaFont.button)
            .foregroundStyle(destructive ? Color.white : (onyxDisabled ? MirsaSkinTokens.Onyx.disabledText : MirsaPalette.onAccent))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, controlSize == .small || controlSize == .mini ? 12 : 18)
            .frame(minHeight: controlSize == .small || controlSize == .mini ? 34 : (controlSize == .large ? 50 : 44))
            .background {
                Capsule().fill(destructive
                               ? AnyShapeStyle(MirsaPalette.danger)
                               : (onyxDisabled
                                  ? AnyShapeStyle(LinearGradient(colors: MirsaSkinTokens.Onyx.disabled, startPoint: .top, endPoint: .bottom))
                                  : AnyShapeStyle(MirsaPalette.accentGradient)))
                    // Pressed: a touch darker in the skins (their buttons are bright gloss);
                    // Royal Black's platinum dims to ~82% brightness.
                    .overlay(Capsule().fill(Color.black.opacity(pressed ? (skin == .onyx ? 0.18 : (skin.isSkin ? 0.12 : 0)) : 0)))
            }
            .overlay {
                // Sky Glass: glossy top highlight on the button face.
                if (skin == .skyGlass || (skin == .onyx && !onyxDisabled)) && !destructive { MirsaSkinGloss(shape: Capsule()) }
            }
            .overlay(Capsule().strokeBorder(.white.opacity(skin == .skyGlass ? 0.45 : (skin == .pearl ? 0.28 : (skin == .onyx ? (onyxDisabled ? 0.06 : 0.6) : 0.18))), lineWidth: 1))
            .shadow(color: (destructive ? MirsaPalette.danger : MirsaSkin.primaryShadow).opacity(enabled ? (skin.isSkin ? 0.40 : 0.35) : 0),
                    radius: skin.isSkin ? 12 : 10, y: skin.isSkin ? 6 : 4)
            // Disabled: Sky Glass also drains the colour so it reads as frosted, not just faded.
            .saturation(enabled || skin != .skyGlass ? 1 : 0.35)
            .opacity(enabled || skin == .onyx ? 1 : (skin == .skyGlass ? 0.55 : 0.45))
            .scaleEffect(pressed ? 0.97 : 1)
            .animation(MirsaMotion.press, value: pressed)
            .contentShape(Capsule())
    }
}

/// Secondary action: solid raised capsule with a hairline border.
struct MirsaSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let skin = MirsaTheme.current
        configuration.label
            .font(MirsaFont.button)
            .foregroundStyle(destructive ? MirsaPalette.danger : (skin == .pearl ? MirsaSkinTokens.Pearl.lavenderInk : (skin == .vibrant ? MirsaSkinTokens.Vibrant.text : MirsaPalette.textPrimary)))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, controlSize == .small || controlSize == .mini ? 12 : 16)
            .frame(minHeight: controlSize == .small || controlSize == .mini ? 34 : (controlSize == .large ? 50 : 40))
            .background {
                Capsule().fill(destructive && skin == .pearl ? MirsaSkinTokens.Pearl.dangerTint
                               : (destructive && skin == .vibrant ? MirsaSkinTokens.Vibrant.dangerTint : MirsaPalette.cardRaised))
                    .overlay(Capsule().fill(Color.black.opacity(skin.isSkin && configuration.isPressed ? 0.08 : 0)))
            }
            .overlay {
                if skin == .skyGlass { MirsaSkinGloss(shape: Capsule()).opacity(0.5) }
            }
            .overlay(Capsule().strokeBorder(skin == .pearl ? MirsaSkinTokens.Pearl.lavender.opacity(0.7)
                                            : (skin == .vibrant ? MirsaSkinTokens.Vibrant.violet.opacity(0.28) : MirsaPalette.controlBorder), lineWidth: 1))
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(MirsaMotion.press, value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

extension View {
    /// Interactive border / focus ring for text fields and controls. Only the five Wave 1
    /// themes add it; legacy themes keep their current field look untouched.
    @ViewBuilder func mirsaControlBorder(_ shape: RoundedRectangle, lineWidth: CGFloat = 1) -> some View {
        if MirsaNewSkin.of(MirsaTheme.current) != nil {
            overlay(shape.strokeBorder(MirsaPalette.controlBorder, lineWidth: lineWidth).allowsHitTesting(false))
        } else {
            self
        }
    }
}

extension ButtonStyle where Self == MirsaPressStyle {
    static var mirsaPress: MirsaPressStyle { MirsaPressStyle() }
}
extension ButtonStyle where Self == MirsaPrimaryButtonStyle {
    static var mirsaPrimary: MirsaPrimaryButtonStyle { MirsaPrimaryButtonStyle() }
}
extension ButtonStyle where Self == MirsaSecondaryButtonStyle {
    static var mirsaSecondary: MirsaSecondaryButtonStyle { MirsaSecondaryButtonStyle() }
}

/// Round icon button used in page headers (globe, gear, close).
struct MirsaIconButtonLabel: View {
    let systemName: String
    var size: CGFloat = MirsaIconSize.button
    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: MirsaIconSize.m, weight: .semibold))
            .foregroundStyle(MirsaPalette.textPrimary)
            .frame(width: size, height: size)
    }
}

// MARK: - Global UIKit chrome

@MainActor
enum MirsaChrome {
    /// Physical left-to-right everywhere, including UIKit-hosted chrome (navigation
    /// bars, alerts, menus, search fields, sheets) that SwiftUI's environment does
    /// not reach. Text inside keeps its natural alignment.
    static func apply() {
        UIView.appearance().semanticContentAttribute = .forceLeftToRight
        UINavigationBar.appearance().semanticContentAttribute = .forceLeftToRight
        UITabBar.appearance().semanticContentAttribute = .forceLeftToRight
        UIToolbar.appearance().semanticContentAttribute = .forceLeftToRight
        UISearchBar.appearance().semanticContentAttribute = .forceLeftToRight
        UIStackView.appearance().semanticContentAttribute = .forceLeftToRight
        UICollectionView.appearance().semanticContentAttribute = .forceLeftToRight
        UITableView.appearance().semanticContentAttribute = .forceLeftToRight

        // Rounded heavy titles like the in-page headers. The bar is transparent at the
        // scroll edge and a solid page colour (no blur) once content scrolls under it.
        // White on the dark themes; the Light Sources/Tools Store theme switches the window to
        // light, where a white bar title was invisible on the pale backdrop.
        let skin = MirsaTheme.current
        var lightTitle = skin == .pearl
            ? UIColor(red: 0x29 / 255, green: 0x26 / 255, blue: 0x3D / 255, alpha: 1)
            : (skin == .vibrant
               ? UIColor(red: 0x19 / 255, green: 0x14 / 255, blue: 0x38 / 255, alpha: 1)
               : UIColor(red: 0x17 / 255, green: 0x13 / 255, blue: 0x2E / 255, alpha: 1))
        if let newSkin = MirsaNewSkin.of(skin) { lightTitle = newSkin.textPrimary.uiColor }
        let titleColor = UIColor { $0.userInterfaceStyle == .light ? lightTitle : .white }
        func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        }
        // Scrolled state: thin frosted glass, never an opaque page-coloured slab. An opaque
        // bar painted a dark band over every theme (Sunset, Ocean, Light) at the top edge.
        let solid = UINavigationBarAppearance()
        solid.configureWithTransparentBackground()
        solid.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        switch skin {
        case .skyGlass:
            solid.backgroundColor = UIColor(red: 0x08 / 255, green: 0x38 / 255, blue: 0x7A / 255, alpha: 0.22)
            solid.shadowColor = UIColor.white.withAlphaComponent(0.16)
        case .onyx:
            solid.backgroundColor = UIColor(white: 0, alpha: 0.42)
            solid.shadowColor = UIColor.white.withAlphaComponent(0.075)
        case .pearl:
            solid.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialLight)
            solid.backgroundColor = UIColor(red: 0xF7 / 255, green: 0xF5 / 255, blue: 0xFC / 255, alpha: 0.55)
            solid.shadowColor = UIColor(red: 0x29 / 255, green: 0x26 / 255, blue: 0x3D / 255, alpha: 0.08)
        case .vibrant:
            solid.backgroundEffect = nil
            solid.backgroundColor = UIColor.white.withAlphaComponent(0.92)
            solid.shadowColor = UIColor(red: 0x8B / 255, green: 0x4D / 255, blue: 0xFF / 255, alpha: 0.14)
        case .porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper:
            if let newSkin = MirsaNewSkin.of(skin) {
                if newSkin.isLight { solid.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialLight) }
                solid.backgroundColor = newSkin.bgTop.uiColor.withAlphaComponent(newSkin.isLight ? 0.72 : 0.62)
                solid.shadowColor = newSkin.textPrimary.uiColor.withAlphaComponent(0.08)
            }
        default:
            solid.backgroundColor = UIColor(red: 0.066, green: 0.070, blue: 0.150, alpha: 0.18)
            solid.shadowColor = UIColor.white.withAlphaComponent(0.06)
        }
        solid.largeTitleTextAttributes = [.font: rounded(32, .heavy), .foregroundColor: titleColor]
        solid.titleTextAttributes = [.font: rounded(17, .bold), .foregroundColor: titleColor]
        let clear = UINavigationBarAppearance()
        clear.configureWithTransparentBackground()
        clear.largeTitleTextAttributes = solid.largeTitleTextAttributes
        clear.titleTextAttributes = solid.titleTextAttributes
        UINavigationBar.appearance().standardAppearance = solid
        UINavigationBar.appearance().compactAppearance = solid
        UINavigationBar.appearance().scrollEdgeAppearance = clear
        // Windows do not exist yet when this runs from App.init (UIApplication.shared
        // is not created); mirsaLeftToRightChrome() applies the window override later.
    }

    /// Trait override on every window, so presented sheets, alerts and menus (which
    /// inherit the window's traits) lay out left-to-right too.
    /// Base colour of the Liquid backdrop (#090A1E), used behind every window.
    /// Follows the theme: deep azure for Sky Glass, pearl for Pearl.
    static var windowBase: UIColor {
        if let newSkin = MirsaNewSkin.of(MirsaTheme.current) { return newSkin.bgTop.uiColor }
        switch MirsaTheme.current {
        case .skyGlass: return UIColor(red: 0x04 / 255, green: 0x1C / 255, blue: 0x44 / 255, alpha: 1)
        case .pearl: return UIColor(red: 0xF7 / 255, green: 0xF5 / 255, blue: 0xFC / 255, alpha: 1)
        case .onyx: return UIColor(red: 0, green: 0, blue: 0, alpha: 1)
        case .vibrant: return UIColor(red: 0xFF / 255, green: 0x73 / 255, blue: 0x8C / 255, alpha: 1)
        default: return UIColor(red: 9 / 255, green: 10 / 255, blue: 30 / 255, alpha: 1)
        }
    }
    /// Every window colour this file has ever painted, so a theme change can repaint them.
    private static let paintedBases: [UIColor] = [
        UIColor(red: 9 / 255, green: 10 / 255, blue: 30 / 255, alpha: 1),
        UIColor(red: 0x04 / 255, green: 0x1C / 255, blue: 0x44 / 255, alpha: 1),
        UIColor(red: 0xF7 / 255, green: 0xF5 / 255, blue: 0xFC / 255, alpha: 1),
        UIColor(red: 0, green: 0, blue: 0, alpha: 1),
        UIColor(red: 0xFF / 255, green: 0x73 / 255, blue: 0x8C / 255, alpha: 1),
    ] + MirsaNewSkin.all.map { $0.bgTop.uiColor }

    /// True only for normal-level app windows. System overlay windows (keyboard,
    /// text effects / edit menu, remote keyboard) must stay transparent.
    static func paintsBackdrop(windowLevel: UIWindow.Level, className: String) -> Bool {
        guard windowLevel == .normal else { return false }
        let name = className.lowercased()
        return !name.contains("keyboard") && !name.contains("texteffects")
    }

    static func forceWindowsLeftToRight() {
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            // Reading an override that was never set raises, so test membership first.
            for w in ws.windows where !w.traitOverrides.contains(UITraitLayoutDirection.self) {
                w.traitOverrides.layoutDirection = .leftToRight
                w.semanticContentAttribute = .forceLeftToRight
            }
            // A bare UIWindow is black. Sheet/keyboard transitions and rubber-band
            // overscroll briefly reveal it, which read as black bars at the top and
            // bottom edges. Paint it with the backdrop's own base colour instead.
            // Only the app's own content windows: the system keyboard/text-effects
            // windows also live in `ws.windows`, sit full screen ABOVE the app with a
            // clear (nil) background and stay alive after the keyboard hides. Painting
            // one opaque covered the whole app with a flat dark screen that never went
            // away (after a chat, on return from background, after an update).
            let base = windowBase
            for w in ws.windows where paintsBackdrop(windowLevel: w.windowLevel, className: String(describing: type(of: w)))
                && (w.backgroundColor == nil || w.backgroundColor == .black
                    || paintedBases.contains(where: { $0 == w.backgroundColor })) {
                w.backgroundColor = base
            }
        }
    }
}

extension View {
    /// Applies MirsaChrome once the window exists and again whenever a window appears.
    func mirsaLeftToRightChrome() -> some View {
        self
            .onAppear { MirsaChrome.forceWindowsLeftToRight() }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { _ in MirsaChrome.forceWindowsLeftToRight() }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in MirsaChrome.forceWindowsLeftToRight() }
    }
}

// MARK: - Edge-to-edge scrolling

extension View {
    /// iOS 26 draws a "scroll edge effect" on every List/ScrollView: a dark soft fade
    /// under the status bar and above the bottom safe area (the floating dock's
    /// clearance). Over the Sources themes and the app detail sheet it read as black
    /// bars at the top and bottom, as if the page did not reach the screen edges.
    /// Mirsa already draws its own status-bar scrim / glass bars, so hide the system
    /// fade on those pages. No-op on iOS 18 and older SDKs.
    @ViewBuilder
    func mirsaHidesScrollEdgeEffect() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: [.top, .bottom])
        } else {
            self
        }
        #else
        self
        #endif
    }
}

// MARK: - Natural text direction (content text inside the LTR UI)

/// The UI is always laid out left to right, but SwiftUI also takes a Text's base
/// writing direction from `layoutDirection`. Feed-supplied Arabic/Hebrew names and
/// descriptions were therefore laid out as LTR paragraphs: digits, Latin words and
/// punctuation jumped to the wrong end and the words looked reversed. These helpers
/// give each content Text the direction of its own first strong character
/// (Unicode bidi rule P2/P3), without mirroring any layout around it.
enum MirsaTextDirection {
    static func isStrongRTL(_ v: UInt32) -> Bool {
        switch v {
        case 0x0590...0x08FF,      // Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic, Arabic Ext-A/B
             0xFB1D...0xFDFF,      // Hebrew + Arabic presentation forms A
             0xFE70...0xFEFF,      // Arabic presentation forms B
             0x10800...0x10FFF,    // historic RTL scripts
             0x1E800...0x1EFFF:    // Mende Kikakui, Adlam, Arabic math symbols
            return true
        default:
            return false
        }
    }

    /// Direction of the first strong character; `.leftToRight` when there is none
    /// (digits, emoji, punctuation only) so such text keeps the UI's direction.
    static func of(_ text: String) -> LayoutDirection {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x200F, 0x061C, 0x202B, 0x202E, 0x2067: return .rightToLeft   // RLM, ALM, RLE, RLO, RLI
            case 0x200E, 0x202A, 0x202D, 0x2066: return .leftToRight           // LRM, LRE, LRO, LRI
            default: break
            }
            // Letters only: Arabic-Indic digits, punctuation and marks are weak/neutral.
            guard scalar.properties.isAlphabetic else { continue }
            return isStrongRTL(scalar.value) ? .rightToLeft : .leftToRight
        }
        return .leftToRight
    }
}

extension View {
    /// Single-line or label text from a source feed: correct character/word order
    /// and truncation side for its own script; its position in the row is unchanged.
    func mirsaNaturalDirection(_ text: String) -> some View {
        environment(\.layoutDirection, MirsaTextDirection.of(text))
    }

    /// Multi-line paragraph from a source feed: correct order and the paragraph
    /// aligns to its own start (right for Arabic, left for English) across the full
    /// width it already occupies.
    func mirsaNaturalParagraph(_ text: String) -> some View {
        multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, MirsaTextDirection.of(text))
    }

    /// Identifiers, URLs, versions, bundle IDs and filenames stay left-to-right
    /// even when the surrounding Arabic sentence is right-to-left.
    func mirsaLTRIdentifier() -> some View {
        environment(\.layoutDirection, .leftToRight)
            .multilineTextAlignment(.leading)
    }
}

/// Unicode LTR isolate (U+2066 … U+2069) for identifiers mixed into Arabic copy.
enum MirsaBidi {
    static let lri = "\u{2066}"
    static let pdi = "\u{2069}"

    static func isolateLTR(_ value: String) -> String {
        guard !value.isEmpty else { return value }
        if value.hasPrefix(lri) && value.hasSuffix(pdi) { return value }
        return lri + value + pdi
    }

    /// Keep filenames, addresses and similar tokens left-to-right inside Arabic copy.
    static func isolateTokens(_ text: String, _ tokens: [String]) -> String {
        var result = text
        for token in tokens where !token.isEmpty {
            let isolated = isolateLTR(token)
            if result.contains(isolated) { continue }
            result = result.replacingOccurrences(of: token, with: isolated)
        }
        return result
    }
}

struct MirsaOptionalLTR: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.mirsaLTRIdentifier() } else { content }
    }
}

/// Shared empty / loading / error placeholder that follows the active theme.
struct MirsaStatusPlaceholder: View {
    enum Kind { case loading, empty, error }
    let kind: Kind
    let title: String
    var detail: String? = nil

    var body: some View {
        VStack(spacing: MirsaSpacing.s) {
            switch kind {
            case .loading:
                ProgressView()
                    .tint(MirsaPalette.accent)
                    .accessibilityLabel(title)
            case .empty:
                Image(systemName: "tray")
                    .font(.title2)
                    .foregroundStyle(MirsaPalette.textTertiary)
                    .accessibilityHidden(true)
            case .error:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(MirsaPalette.danger)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(MirsaFont.secondary.weight(.semibold))
                .foregroundStyle(kind == .error ? MirsaPalette.danger : MirsaPalette.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(MirsaFont.caption)
                    .foregroundStyle(MirsaPalette.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, MirsaSpacing.l)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Page header

/// Large leading page title with optional subtitle and trailing round buttons.
/// Shared by the in-page headers of the main tabs so they line up identically.
struct MirsaPageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(alignment: .bottom, spacing: MirsaSpacing.xs) {
            VStack(alignment: .leading, spacing: 2) {
                if let subtitle {
                    Text(subtitle)
                        .font(MirsaFont.secondary.weight(.medium))
                        .foregroundStyle(MirsaPalette.onBackdropSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(title)
                    .font(MirsaFont.pageTitle)
                    .foregroundStyle(MirsaPalette.onBackdrop)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: MirsaSpacing.xs)
            trailing()
        }
        .padding(.top, MirsaSpacing.s)
    }
}

/// Round solid icon button label (42 pt) used next to page titles.
struct MirsaRoundIcon: View {
    let systemName: String
    var body: some View {
        MirsaIconButtonLabel(systemName: systemName)
            .appsGlassCapsule()
    }
}

// MARK: - Status bar scrim

/// Soft solid fade behind the status bar so scrolled content never collides with
/// the clock and battery on pages without a navigation bar.
struct MirsaStatusBarScrim: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        // A thin strip below the status bar whose background grows up into the
        // top safe area, so the fade covers exactly the status bar plus 14 pt.
        Color.clear
            .frame(height: 14)
            .frame(maxWidth: .infinity)
            .background {
                // Frosted glass that fades out downward, so scrolled content blurs
                // under the clock instead of meeting a dark band.
                Rectangle()
                    .fill(.ultraThinMaterial)
                    // Light themes (Sources/Tools Store "Light") get a pale tint, never a dark band.
                    .overlay(colorScheme == .light ? Color.white.opacity(0.35) : MirsaPalette.sheet.opacity(0.25))
                    .mask(LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.85), location: 0.55),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom))
                    .ignoresSafeArea(edges: .top)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Shows the scrim only once the scroll view has actually scrolled, so the page
/// top keeps its background at rest. Apply directly to a ScrollView.
struct MirsaScrollScrim: ViewModifier {
    @State private var scrolled = false
    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.contentInsets.top > 6
            } action: { _, now in
                withAnimation(.easeOut(duration: 0.2)) { scrolled = now }
            }
            .overlay(alignment: .top) { MirsaStatusBarScrim().opacity(scrolled ? 1 : 0) }
    }
}

extension View {
    func mirsaStatusBarScrim() -> some View {
        modifier(MirsaScrollScrim())
    }
}
