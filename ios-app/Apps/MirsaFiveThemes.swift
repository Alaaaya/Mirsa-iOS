import SwiftUI
import UIKit

// MARK: - Five new full-app themes (Wave 1)
//
// Porcelain Gold, Arctic Glass, Obsidian Ink, Sage Paper and Warm Copper extend the
// existing Settings › Theme skins additively. Their raw values are new, while the
// `mirsa.theme` storage key, the Liquid Glass fallback and every existing theme stay
// exactly as they were. Every surface (palette, cards, backdrop, dock, Sources,
// store gallery) reads its colours from the token table below.

/// Plain sRGB hex value so palettes stay testable (WCAG contrast) without sampling pixels.
struct MirsaThemeRGB: Equatable, Sendable {
    let hex: UInt32

    var r: Double { Double((hex >> 16) & 0xFF) / 255 }
    var g: Double { Double((hex >> 8) & 0xFF) / 255 }
    var b: Double { Double(hex & 0xFF) / 255 }

    var color: Color { Color(skinHex: hex) }
    func tint(_ opacity: Double) -> Color { Color(skinHex: hex, opacity: opacity) }

    var uiColor: UIColor {
        UIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1)
    }

    /// WCAG relative luminance.
    var relativeLuminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    /// WCAG contrast ratio (1...21) between two opaque colours.
    func contrastRatio(with other: MirsaThemeRGB) -> Double {
        let a = relativeLuminance
        let b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// Token table for one of the five new themes. `MirsaNewSkin.of` returns nil for the six legacy themes.
struct MirsaNewSkin: Equatable, Sendable {
    let theme: MirsaTheme
    let isLight: Bool

    // Backdrop
    let bgTop: MirsaThemeRGB
    let bgBottom: MirsaThemeRGB
    let glow: MirsaThemeRGB
    let glow2: MirsaThemeRGB

    // Surfaces
    let card: MirsaThemeRGB
    let cardTop: MirsaThemeRGB
    let cardRaised: MirsaThemeRGB
    let row: MirsaThemeRGB
    let sheet: MirsaThemeRGB
    let cardOpacity: Double
    let rim: MirsaThemeRGB
    let rimTopAlpha: Double
    let rimMidAlpha: Double
    let rimBottomAlpha: Double
    let specularOpacity: Double
    let shadow: MirsaThemeRGB
    let shadowOpacity: Double

    // Text
    let textPrimary: MirsaThemeRGB
    let textSecondary: MirsaThemeRGB
    let textTertiary: MirsaThemeRGB

    // Accents
    let accent: MirsaThemeRGB
    let accent2: MirsaThemeRGB
    let accentSoft: MirsaThemeRGB
    let accentInk: MirsaThemeRGB
    let tint: MirsaThemeRGB
    let onAccent: MirsaThemeRGB
    let button: [MirsaThemeRGB]
    let buttonShadow: MirsaThemeRGB

    // Hairlines (decorative only) and interactive control/focus border (WCAG 1.4.11 ≥ 3:1)
    let stroke: MirsaThemeRGB
    let strokeAlpha: Double
    let strokeStrong: MirsaThemeRGB
    let strokeStrongAlpha: Double
    /// Full-opacity border / focus ring for interactive controls (≥ 3:1 against card, bgTop, bgBottom, cardRaised and sheet).
    let focusBorder: MirsaThemeRGB

    // Status
    let success: MirsaThemeRGB
    let warning: MirsaThemeRGB
    let danger: MirsaThemeRGB
    let dangerTint: MirsaThemeRGB
}

extension MirsaNewSkin {
    var accentColor: Color { accent.color }
    var accent2Color: Color { accent2.color }
    var accentSoftColor: Color { accentSoft.color }
    var accentInkColor: Color { accentInk.color }
    var tintColor: Color { tint.color }
    var onAccentColor: Color { onAccent.color }
    var cardColor: Color { card.tint(cardOpacity) }
    var cardTopColor: Color { cardTop.tint(cardOpacity) }
    var cardRaisedColor: Color { cardRaised.tint(cardOpacity) }
    var rowColor: Color { row.tint(cardOpacity) }
    var sheetColor: Color { sheet.color }
    var strokeColor: Color { stroke.tint(strokeAlpha) }
    var strokeStrongColor: Color { strokeStrong.tint(strokeStrongAlpha) }
    var focusBorderColor: Color { focusBorder.color }
    var textPrimaryColor: Color { textPrimary.color }
    var textSecondaryColor: Color { textSecondary.color }
    var textTertiaryColor: Color { textTertiary.color }
    var onBackdropColor: Color { isLight ? textPrimary.color : Color.white }
    var onBackdropSecondaryColor: Color { isLight ? textSecondary.color : Color.white.opacity(0.88) }
    var buttonGradient: LinearGradient {
        LinearGradient(colors: button.map(\.color), startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// All five themes in picker order.
    static let all: [MirsaNewSkin] = [.porcelainGold, .arcticGlass, .obsidianInk, .sagePaper, .warmCopper]

    /// Resolves one of the five new themes; nil for the legacy themes.
    static func of(_ theme: MirsaTheme) -> MirsaNewSkin? {
        switch theme {
        case .porcelainGold: return .porcelainGold
        case .arcticGlass: return .arcticGlass
        case .obsidianInk: return .obsidianInk
        case .sagePaper: return .sagePaper
        case .warmCopper: return .warmCopper
        default: return nil
        }
    }

    /// Warm light palette: soft porcelain cards, gold hairlines and warm ink.
    static let porcelainGold = MirsaNewSkin(
        theme: .porcelainGold, isLight: true,
        bgTop: MirsaThemeRGB(hex: 0xFBF7F1), bgBottom: MirsaThemeRGB(hex: 0xF3ECE1),
        glow: MirsaThemeRGB(hex: 0xC9A227), glow2: MirsaThemeRGB(hex: 0xE8C36A),
        card: MirsaThemeRGB(hex: 0xFFFFFF), cardTop: MirsaThemeRGB(hex: 0xFFFFFF),
        cardRaised: MirsaThemeRGB(hex: 0xFDFBF7), row: MirsaThemeRGB(hex: 0xFDFCF9),
        sheet: MirsaThemeRGB(hex: 0xFBF7F1), cardOpacity: 0.96,
        rim: MirsaThemeRGB(hex: 0xC9A227), rimTopAlpha: 0.42, rimMidAlpha: 0.16, rimBottomAlpha: 0.30,
        specularOpacity: 0.55, shadow: MirsaThemeRGB(hex: 0x2A2320), shadowOpacity: 0.10,
        textPrimary: MirsaThemeRGB(hex: 0x2A2320), textSecondary: MirsaThemeRGB(hex: 0x6B5E55),
        textTertiary: MirsaThemeRGB(hex: 0x6E6157),
        accent: MirsaThemeRGB(hex: 0x7E6210), accent2: MirsaThemeRGB(hex: 0xC9A227),
        accentSoft: MirsaThemeRGB(hex: 0x7E6210), accentInk: MirsaThemeRGB(hex: 0x7E6210),
        tint: MirsaThemeRGB(hex: 0x7E6210), onAccent: MirsaThemeRGB(hex: 0xFFFFFF),
        button: [MirsaThemeRGB(hex: 0x8E6F10), MirsaThemeRGB(hex: 0x7A5E0D)],
        buttonShadow: MirsaThemeRGB(hex: 0xA6831B),
        stroke: MirsaThemeRGB(hex: 0xC9A227), strokeAlpha: 0.22,
        strokeStrong: MirsaThemeRGB(hex: 0xC9A227), strokeStrongAlpha: 0.42,
        focusBorder: MirsaThemeRGB(hex: 0x7E6210),
        success: MirsaThemeRGB(hex: 0x2E7D5B), warning: MirsaThemeRGB(hex: 0x80600C),
        danger: MirsaThemeRGB(hex: 0xB4412E), dangerTint: MirsaThemeRGB(hex: 0xFBE8E4)
    )

    /// Crisp cool light palette: frosted ice glass with a glacial blue accent.
    static let arcticGlass = MirsaNewSkin(
        theme: .arcticGlass, isLight: true,
        bgTop: MirsaThemeRGB(hex: 0xF5FAFD), bgBottom: MirsaThemeRGB(hex: 0xDCEBF7),
        glow: MirsaThemeRGB(hex: 0x7FC8EC), glow2: MirsaThemeRGB(hex: 0xE8F5FE),
        card: MirsaThemeRGB(hex: 0xF4FBFF), cardTop: MirsaThemeRGB(hex: 0xFFFFFF),
        cardRaised: MirsaThemeRGB(hex: 0xF9FDFF), row: MirsaThemeRGB(hex: 0xF2FAFF),
        sheet: MirsaThemeRGB(hex: 0xF5FAFD), cardOpacity: 0.72,
        rim: MirsaThemeRGB(hex: 0x9AD4F0), rimTopAlpha: 0.90, rimMidAlpha: 0.35, rimBottomAlpha: 0.60,
        specularOpacity: 0.60, shadow: MirsaThemeRGB(hex: 0x0E7AA6), shadowOpacity: 0.16,
        textPrimary: MirsaThemeRGB(hex: 0x0E2433), textSecondary: MirsaThemeRGB(hex: 0x3F5B6E),
        textTertiary: MirsaThemeRGB(hex: 0x4F6A7C),
        accent: MirsaThemeRGB(hex: 0x0B6E99), accent2: MirsaThemeRGB(hex: 0x0E86B8),
        accentSoft: MirsaThemeRGB(hex: 0x0B6E99), accentInk: MirsaThemeRGB(hex: 0x0B5E86),
        tint: MirsaThemeRGB(hex: 0x0B6E99), onAccent: MirsaThemeRGB(hex: 0xFFFFFF),
        button: [MirsaThemeRGB(hex: 0x0E7AA6), MirsaThemeRGB(hex: 0x0B5E86)],
        buttonShadow: MirsaThemeRGB(hex: 0x0E7AA6),
        stroke: MirsaThemeRGB(hex: 0x5E9FC4), strokeAlpha: 0.30,
        strokeStrong: MirsaThemeRGB(hex: 0x3E86AE), strokeStrongAlpha: 0.55,
        focusBorder: MirsaThemeRGB(hex: 0x0B5E86),
        success: MirsaThemeRGB(hex: 0x147A5C), warning: MirsaThemeRGB(hex: 0x9A6408),
        danger: MirsaThemeRGB(hex: 0xB83A3A), dangerTint: MirsaThemeRGB(hex: 0xFBE7E7)
    )

    /// High-contrast dark palette: deep obsidian canvas with calm cyan and teal accents.
    static let obsidianInk = MirsaNewSkin(
        theme: .obsidianInk, isLight: false,
        bgTop: MirsaThemeRGB(hex: 0x06080A), bgBottom: MirsaThemeRGB(hex: 0x0C1216),
        glow: MirsaThemeRGB(hex: 0x2DD4BF), glow2: MirsaThemeRGB(hex: 0x22D3EE),
        card: MirsaThemeRGB(hex: 0x10171C), cardTop: MirsaThemeRGB(hex: 0x141D24),
        cardRaised: MirsaThemeRGB(hex: 0x17222A), row: MirsaThemeRGB(hex: 0x11181D),
        sheet: MirsaThemeRGB(hex: 0x06080A), cardOpacity: 0.92,
        rim: MirsaThemeRGB(hex: 0x2DD4BF), rimTopAlpha: 0.35, rimMidAlpha: 0.10, rimBottomAlpha: 0.20,
        specularOpacity: 0.06, shadow: MirsaThemeRGB(hex: 0x000000), shadowOpacity: 0.45,
        textPrimary: MirsaThemeRGB(hex: 0xF2F7F9), textSecondary: MirsaThemeRGB(hex: 0xB3C4CC),
        textTertiary: MirsaThemeRGB(hex: 0x8FA3AD),
        accent: MirsaThemeRGB(hex: 0x2DD4BF), accent2: MirsaThemeRGB(hex: 0x22D3EE),
        accentSoft: MirsaThemeRGB(hex: 0x5EEAD4), accentInk: MirsaThemeRGB(hex: 0x5EEAD4),
        tint: MirsaThemeRGB(hex: 0x2DD4BF), onAccent: MirsaThemeRGB(hex: 0x04201D),
        button: [MirsaThemeRGB(hex: 0x2DD4BF), MirsaThemeRGB(hex: 0x14B8A6)],
        buttonShadow: MirsaThemeRGB(hex: 0x14B8A6),
        stroke: MirsaThemeRGB(hex: 0x2DD4BF), strokeAlpha: 0.16,
        strokeStrong: MirsaThemeRGB(hex: 0x2DD4BF), strokeStrongAlpha: 0.34,
        focusBorder: MirsaThemeRGB(hex: 0x5EEAD4),
        success: MirsaThemeRGB(hex: 0x4ADE80), warning: MirsaThemeRGB(hex: 0xFBBF24),
        danger: MirsaThemeRGB(hex: 0xF87171), dangerTint: MirsaThemeRGB(hex: 0x3A1618)
    )

    /// Natural editorial light palette: sage-tinted warm paper with a muted forest accent.
    static let sagePaper = MirsaNewSkin(
        theme: .sagePaper, isLight: true,
        bgTop: MirsaThemeRGB(hex: 0xF4F5EE), bgBottom: MirsaThemeRGB(hex: 0xE8ECDF),
        glow: MirsaThemeRGB(hex: 0x9DB59B), glow2: MirsaThemeRGB(hex: 0xD8E3CB),
        card: MirsaThemeRGB(hex: 0xFDFDF8), cardTop: MirsaThemeRGB(hex: 0xFFFFFB),
        cardRaised: MirsaThemeRGB(hex: 0xFFFFFE), row: MirsaThemeRGB(hex: 0xF9FAF4),
        sheet: MirsaThemeRGB(hex: 0xF4F5EE), cardOpacity: 0.95,
        rim: MirsaThemeRGB(hex: 0x2F6B4F), rimTopAlpha: 0.30, rimMidAlpha: 0.12, rimBottomAlpha: 0.22,
        specularOpacity: 0.45, shadow: MirsaThemeRGB(hex: 0x2F6B4F), shadowOpacity: 0.10,
        textPrimary: MirsaThemeRGB(hex: 0x1F2A22), textSecondary: MirsaThemeRGB(hex: 0x4E5D51),
        textTertiary: MirsaThemeRGB(hex: 0x58685D),
        accent: MirsaThemeRGB(hex: 0x2F6B4F), accent2: MirsaThemeRGB(hex: 0x3D7A5C),
        accentSoft: MirsaThemeRGB(hex: 0x2F6B4F), accentInk: MirsaThemeRGB(hex: 0x2F6B4F),
        tint: MirsaThemeRGB(hex: 0x2F6B4F), onAccent: MirsaThemeRGB(hex: 0xFFFFFF),
        button: [MirsaThemeRGB(hex: 0x2F6B4F), MirsaThemeRGB(hex: 0x1F4E39)],
        buttonShadow: MirsaThemeRGB(hex: 0x2F6B4F),
        stroke: MirsaThemeRGB(hex: 0x2F6B4F), strokeAlpha: 0.16,
        strokeStrong: MirsaThemeRGB(hex: 0x2F6B4F), strokeStrongAlpha: 0.32,
        focusBorder: MirsaThemeRGB(hex: 0x2F6B4F),
        success: MirsaThemeRGB(hex: 0x2E7D4F), warning: MirsaThemeRGB(hex: 0x8A6410),
        danger: MirsaThemeRGB(hex: 0xA63D33), dangerTint: MirsaThemeRGB(hex: 0xF6E4E0)
    )

    /// Warm charcoal dark palette: burnished copper and amber accents, strong readable text.
    static let warmCopper = MirsaNewSkin(
        theme: .warmCopper, isLight: false,
        bgTop: MirsaThemeRGB(hex: 0x16110F), bgBottom: MirsaThemeRGB(hex: 0x211915),
        glow: MirsaThemeRGB(hex: 0xD98E4A), glow2: MirsaThemeRGB(hex: 0xF2B36B),
        card: MirsaThemeRGB(hex: 0x261D19), cardTop: MirsaThemeRGB(hex: 0x2C221D),
        cardRaised: MirsaThemeRGB(hex: 0x33271F), row: MirsaThemeRGB(hex: 0x2A201B),
        sheet: MirsaThemeRGB(hex: 0x16110F), cardOpacity: 0.92,
        rim: MirsaThemeRGB(hex: 0xD98E4A), rimTopAlpha: 0.40, rimMidAlpha: 0.12, rimBottomAlpha: 0.24,
        specularOpacity: 0.07, shadow: MirsaThemeRGB(hex: 0x000000), shadowOpacity: 0.42,
        textPrimary: MirsaThemeRGB(hex: 0xFBF3EA), textSecondary: MirsaThemeRGB(hex: 0xD8C4B4),
        textTertiary: MirsaThemeRGB(hex: 0xB09B8A),
        accent: MirsaThemeRGB(hex: 0xD98E4A), accent2: MirsaThemeRGB(hex: 0xB87333),
        accentSoft: MirsaThemeRGB(hex: 0xE8B37A), accentInk: MirsaThemeRGB(hex: 0xE8B37A),
        tint: MirsaThemeRGB(hex: 0xD98E4A), onAccent: MirsaThemeRGB(hex: 0x1B0F07),
        button: [MirsaThemeRGB(hex: 0xE0A05A), MirsaThemeRGB(hex: 0xC77B3A)],
        buttonShadow: MirsaThemeRGB(hex: 0xB87333),
        stroke: MirsaThemeRGB(hex: 0xD98E4A), strokeAlpha: 0.20,
        strokeStrong: MirsaThemeRGB(hex: 0xD98E4A), strokeStrongAlpha: 0.38,
        focusBorder: MirsaThemeRGB(hex: 0xE8B37A),
        success: MirsaThemeRGB(hex: 0x7FD8A0), warning: MirsaThemeRGB(hex: 0xF2C14E),
        danger: MirsaThemeRGB(hex: 0xFF8A80), dangerTint: MirsaThemeRGB(hex: 0x3B1C18)
    )
}

// MARK: - Localised names and descriptions (ar / en / de / ckb / kmr)

private func fiveThemeText(_ language: AppLanguage, en: String, ar: String, de: String, ckb: String, kmr: String) -> String {
    switch language {
    case .english: return en
    case .arabic: return ar
    case .german: return de
    case .sorani: return ckb
    case .kurmanji: return kmr
    }
}

extension MirsaTheme {
    /// True for the five Wave 1 themes; false for the six legacy themes.
    var isNewWaveTheme: Bool { MirsaNewSkin.of(self) != nil }

    /// Five-language name of a Wave 1 theme. Legacy themes return their existing title.
    func localizedTitle(for language: AppLanguage) -> String {
        switch self {
        case .porcelainGold:
            return fiveThemeText(language, en: "Porcelain Gold", ar: "خزف وذهب", de: "Porzellan-Gold",
                                 ckb: "پۆرسەلان و ئاڵتون", kmr: "Porselen û Zêr")
        case .arcticGlass:
            return fiveThemeText(language, en: "Arctic Glass", ar: "زجاج قطبي", de: "Arktis-Glas",
                                 ckb: "شووشەی جەمسەری", kmr: "Cama Arktîk")
        case .obsidianInk:
            return fiveThemeText(language, en: "Obsidian Ink", ar: "حبر ليلي", de: "Obsidian-Tinte",
                                 ckb: "مەرەکەبی شەوانی", kmr: "Murekeba Şevê")
        case .sagePaper:
            return fiveThemeText(language, en: "Sage Paper", ar: "مريمية وورق", de: "Salbei-Papier",
                                 ckb: "مەریوانی و کاغەز", kmr: "Mêriyok û Kaxez")
        case .warmCopper:
            return fiveThemeText(language, en: "Warm Copper", ar: "نحاس دافئ", de: "Warmes Kupfer",
                                 ckb: "مسی گەرم", kmr: "Sifirê Germ")
        default:
            return title
        }
    }

    /// One-line description shown under the picker for a Wave 1 theme.
    func localizedDetail(for language: AppLanguage) -> String {
        switch self {
        case .porcelainGold:
            return fiveThemeText(language, en: "Warm porcelain cards with fine gold hairlines.",
                                 ar: "كروت خزفية دافئة بخطوط ذهبية ناعمة.",
                                 de: "Warme Porzellankarten mit feinen Goldlinien.",
                                 ckb: "کارتی پۆرسەلانی گەرم لەگەڵ هێڵی ئاڵتونیی نازک.",
                                 kmr: "Kartên porselen ên germ bi xêzên zêrîn ên nerm.")
        case .arcticGlass:
            return fiveThemeText(language, en: "Crisp frosted glass over a cool glacial glow.",
                                 ar: "زجاج قطبي مصنفر فوق ضوء جليدي بارد.",
                                 de: "Klares Milchglas über einem kühlen Gletscherschein.",
                                 ckb: "شووشەی سەهۆڵیی ناسک لەسەر ڕووناکیی ساردی جەمسەری.",
                                 kmr: "Cama qeşa nerm li ser ronahiya sar a grîsê.")
        case .obsidianInk:
            return fiveThemeText(language, en: "Deep obsidian black with calm teal ink accents.",
                                 ar: "أسود سبج عميق مع لمسات حبر فيروزية هادئة.",
                                 de: "Tiefes Obsidianschwarz mit ruhigen Türkis-Akzenten.",
                                 ckb: "ڕەشێکی ئۆبسیدیی قووڵ لەگەڵ دەنگی مەرەکەبی ئارام.",
                                 kmr: "Reşek obsîdyan ê kûr bi dengên murekeb ên aram.")
        case .sagePaper:
            return fiveThemeText(language, en: "Warm paper and gentle sage tones like a quiet notebook.",
                                 ar: "ورق دافئ بلمسات مريمية هادئة كدفتر قديم.",
                                 de: "Warmes Papier und sanfte Salbeitöne wie ein stilles Notizbuch.",
                                 ckb: "کاغەزی گەرم و دەنگی مەریوانیی نەرم وەک تێبینییەکی هێمن.",
                                 kmr: "Kaxezek germ û dengên mêriyok ên nerm mîna deftereke aram.")
        case .warmCopper:
            return fiveThemeText(language, en: "Warm charcoal with burnished copper and amber glow.",
                                 ar: "فحم دافئ مع نحاس مصقول وتوهج كهرماني.",
                                 de: "Warme Kohle mit poliertem Kupfer und Bernsteinglanz.",
                                 ckb: "خەڵوزی گەرم لەگەڵ مسێکی بریقەدار و درەوشانەوەی کەهرەبایی.",
                                 kmr: "Koma germ bi sifirekî birqok û ronahiya kehrîbanê.")
        default:
            return title
        }
    }
}

// MARK: - Card surface

/// Card look for the five new themes: a tinted translucent fill, a top-left specular light,
/// a themed hairline rim and a shallow shadow. Rasterized, so lists stay smooth.
struct MirsaNewSkinSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let skin: MirsaNewSkin
    var tint: Color? = nil
    var elevation: Double = 1
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let alpha = reduceTransparency ? 1 : skin.cardOpacity
        content
            .background {
                ZStack {
                    shape.fill(LinearGradient(colors: [skin.cardTop.tint(alpha), skin.card.tint(alpha)],
                                              startPoint: .top, endPoint: .bottom))
                    if !reduceTransparency {
                        shape.fill(RadialGradient(colors: [Color.white.opacity(skin.specularOpacity), .clear],
                                                  center: .topLeading, startRadius: 0, endRadius: 170))
                    }
                    if let tint {
                        shape.fill(LinearGradient(colors: [tint.opacity(0.20), tint.opacity(0.05)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .drawingGroup()
                .shadow(color: skin.shadow.tint(skin.shadowOpacity * elevation),
                        radius: 10 * elevation, y: 5 * elevation)
            }
            .overlay {
                shape.strokeBorder(LinearGradient(stops: [
                    .init(color: skin.rim.tint(skin.rimTopAlpha), location: 0),
                    .init(color: skin.rim.tint(skin.rimMidAlpha), location: 0.5),
                    .init(color: skin.rim.tint(skin.rimBottomAlpha), location: 1),
                ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}

// MARK: - Backdrops

/// Full-window backdrop for a Wave 1 theme, pinned to the window like the other skins.
struct MirsaNewSkinBackground: View {
    let skin: MirsaNewSkin
    var body: some View {
        MirsaScreenAnchored { size in
            MirsaNewSkinBackdrop(skin: skin, size: size)
        }
    }
}

/// Static themed backdrop: page gradient, two soft glows and a small theme-specific ornament.
struct MirsaNewSkinBackdrop: View {
    let skin: MirsaNewSkin
    let size: CGSize

    var body: some View {
        let w = size.width, h = size.height
        ZStack {
            LinearGradient(colors: [skin.bgTop.color, skin.bgBottom.color],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [skin.glow.tint(skin.isLight ? 0.20 : 0.22), .clear],
                           center: UnitPoint(x: 0.88, y: 0.07), startRadius: 0, endRadius: 320)
            RadialGradient(colors: [skin.glow2.tint(skin.isLight ? 0.14 : 0.16), .clear],
                           center: UnitPoint(x: 0.04, y: 0.80), startRadius: 0, endRadius: 300)
            switch skin.theme {
            case .porcelainGold: PorcelainGoldOrnament(skin: skin, size: size)
            case .arcticGlass: ArcticGlassFrost(size: size)
            case .obsidianInk: ObsidianInkLines(size: size)
            case .sagePaper: SagePaperGrain(skin: skin, size: size)
            case .warmCopper: WarmCopperArc(skin: skin, size: size)
            default: EmptyView()
            }
        }
        .frame(width: w, height: h)
        .drawingGroup()
    }
}

/// Porcelain Gold: two fine gold rings near the top trailing corner, like a plate rim.
private struct PorcelainGoldOrnament: View {
    let skin: MirsaNewSkin
    let size: CGSize
    var body: some View {
        let d = min(190, size.width * 0.46)
        ZStack {
            Circle().strokeBorder(skin.accent.tint(0.20), lineWidth: 1).frame(width: d, height: d)
            Circle().strokeBorder(skin.accent.tint(0.10), lineWidth: 1).frame(width: d - 22, height: d - 22)
        }
        .position(x: size.width - 34, y: 92)
    }
}

/// Arctic Glass: a white diagonal frost sheen and a low ice mist band.
private struct ArcticGlassFrost: View {
    let size: CGSize
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.white.opacity(0.42), Color.white.opacity(0)],
                           startPoint: .topTrailing, endPoint: UnitPoint(x: 0.35, y: 0.55))
            Ellipse()
                .fill(Color.white.opacity(0.35))
                .frame(width: size.width * 0.9, height: 120)
                .blur(radius: 34)
                .position(x: size.width * 0.5, y: size.height - 20)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Obsidian Ink: a few faint teal ink strokes in the top leading corner.
private struct ObsidianInkLines: View {
    let size: CGSize
    var body: some View {
        Canvas { context, canvas in
            var path = Path()
            for i in 0..<4 {
                let y = canvas.height * (0.12 + CGFloat(i) * 0.055)
                path.move(to: CGPoint(x: -20, y: y + 40))
                path.addLine(to: CGPoint(x: canvas.width * 0.55, y: y))
            }
            context.stroke(path, with: .color(Color(skinHex: 0x2DD4BF, opacity: 0.10)), lineWidth: 1)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Sage Paper: fine horizontal paper fibres drawn once.
private struct SagePaperGrain: View {
    let skin: MirsaNewSkin
    let size: CGSize
    var body: some View {
        Canvas { context, canvas in
            var path = Path()
            let lines = 26
            for i in 0..<lines {
                let y = canvas.height * (CGFloat(i) + 0.5) / CGFloat(lines)
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: canvas.width, y: y + CGFloat(i % 2 == 0 ? 1 : -1)))
            }
            context.stroke(path, with: .color(skin.accent.tint(0.035)), lineWidth: 0.7)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Warm Copper: a burnished copper arc near the top trailing corner.
private struct WarmCopperArc: View {
    let skin: MirsaNewSkin
    let size: CGSize
    var body: some View {
        let d = min(210, size.width * 0.52)
        Circle()
            .trim(from: 0.55, to: 0.95)
            .stroke(skin.accent.tint(0.30), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: d, height: d)
            .rotationEffect(.degrees(20))
            .position(x: size.width * 0.86, y: 100)
    }
}

// MARK: - Dock surface

/// Floating dock surface for the five new themes: a themed solid glass capsule with a rim.
struct MirsaNewSkinDock<S: InsettableShape>: View {
    let shape: S
    let skin: MirsaNewSkin
    let reduceTransparency: Bool

    var body: some View {
        let alpha = reduceTransparency ? 1 : min(1, skin.cardOpacity + 0.04)
        shape.fill(LinearGradient(colors: [skin.cardTop.tint(alpha), skin.card.tint(alpha)],
                                  startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(LinearGradient(colors: [skin.rim.tint(skin.rimTopAlpha),
                                                                skin.rim.tint(skin.rimBottomAlpha)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: skin.shadow.tint(skin.shadowOpacity), radius: 12, y: 6)
            .allowsHitTesting(false)
    }
}
