import SwiftUI

// MARK: - Five-language text for the redesigned Sources screens and the Tools Store

/// Same convention as `StoreFeatureText`: every string carries en, ar, de, ckb and kmr.
enum SourcesText {
    static func t(_ en: String, _ ar: String, _ de: String, _ ckb: String, _ kmr: String) -> String {
        switch AppLanguageStore.snapshot {
        case .english: return en
        case .arabic: return ar
        case .german: return de
        case .sorani: return ckb
        case .kurmanji: return kmr
        }
    }

    static var title: String { t("Sources", "السورسات", "Quellen", "سەرچاوەکان", "Çavkanî") }
    static var library: String { t("Your library", "مكتبتك", "Deine Bibliothek", "کتێبخانەکەت", "Pirtûkxaneya te") }
    static var statSources: String { t("Sources", "سورسات", "Quellen", "سەرچاوە", "Çavkanî") }
    static var statApps: String { t("Apps", "تطبيق", "Apps", "ئەپ", "Sepan") }
    static var statUpdatedToday: String { t("Updated today", "تحديث اليوم", "Heute aktualisiert", "ئەمڕۆ نوێکراوە", "Îro hate nûkirin") }
    static var newBadge: String { t("New", "جديد", "Neu", "نوێ", "Nû") }
    static var lastUpdated: String { t("Last updated", "آخر تحديث", "Zuletzt aktualisiert", "دوایین نوێکردنەوە", "Nûkirina dawî") }
    static var today: String { t("Today", "اليوم", "Heute", "ئەمڕۆ", "Îro") }
    static var newThisWeek: String { t("New this week", "جديد هذا الأسبوع", "Neu diese Woche", "نوێ لەم هەفتەیە", "Nû vê hefteyê") }
    static var appsSection: String { t("Apps", "التطبيقات", "Apps", "ئەپەکان", "Sepan") }
    static var all: String { t("All", "الكل", "Alle", "هەموو", "Hemû") }
    static var searchSources: String { t("Search sources", "ابحث في السورسات", "Quellen durchsuchen", "گەڕان لە سەرچاوەکان", "Di çavkaniyan de bigere") }
    static var searchApps: String { t("Search apps", "ابحث عن تطبيق", "Apps suchen", "گەڕان بۆ ئەپ", "Li sepanan bigere") }
    static var noMatchingSources: String { t("No matching sources.", "ما في سورسات مطابقة.", "Keine passenden Quellen.", "هیچ سەرچاوەیەکی گونجاو نییە.", "Çavkaniyên lihevhatî tune ne.") }
    static var edit: String { t("Edit", "تعديل", "Bearbeiten", "دەستکاری", "Biguherîne") }
    static var done: String { t("Done", "تم", "Fertig", "تەواو", "Qediya") }
    static var addSource: String { t("Add Source", "أضف سورس", "Quelle hinzufügen", "زیادکردنی سەرچاوە", "Çavkanî zêde bike") }
    static var findOnWeb: String { t("Find apps", "اكتشف تطبيقات", "Apps finden", "دۆزینەوەی ئەپ", "Sepanan bibîne") }
    static var shareSource: String { t("Share source", "مشاركة السورس", "Quelle teilen", "هاوبەشکردنی سەرچاوە", "Çavkaniyê parve bike") }
    static var grid: String { t("Grid", "شبكة", "Raster", "تۆڕ", "Tor") }
    static var list: String { t("List", "قائمة", "Liste", "لیست", "Lîste") }
    static var theme: String { t("Source theme", "ثيم السورس", "Quellen-Design", "ڕووکاری سەرچاوە", "Rûkara çavkaniyê") }

    // App detail sheet
    static var get: String { t("GET", "تثبيت", "LADEN", "دامەزراندن", "SAZ BIKE") }
    static var installed: String { t("Installed", "مثبّت", "Installiert", "دامەزراوە", "Sazkirî") }
    static var update: String { t("UPDATE", "تحديث", "UPDATE", "نوێکردنەوە", "NÛ BIKE") }
    static var choose: String { t("Choose", "اختيار", "Auswählen", "هەڵبژاردن", "Hilbijêre") }
    static var downloading: String { t("Downloading…", "عم يتحمّل…", "Wird geladen…", "دادەبەزێت…", "Tê daxistin…") }
    static var installNow: String { t("Install now", "تثبيت الآن", "Jetzt installieren", "ئێستا دابمەزرێنە", "Niha saz bike") }
    static var updateNow: String { t("Update now", "تحديث الآن", "Jetzt aktualisieren", "ئێستا نوێی بکەرەوە", "Niha nû bike") }
    static var reinstall: String { t("Install again", "إعادة التثبيت", "Erneut installieren", "دووبارە دامەزراندن", "Dîsa saz bike") }
    static var downloadIPA: String { t("Download IPA", "تنزيل الـIPA", "IPA laden", "داگرتنی IPA", "IPA daxe") }
    static var savedToDownloads: String { t("Saved to Mirsa Downloads.", "انحفظ بتنزيلات مرسى.", "In Mirsa-Downloads gesichert.", "لە داگرتنەکانی Mirsa پاشەکەوت کرا.", "Di daxistinên Mirsa de hate tomarkirin.") }
    static var versions: String { t("Versions", "الإصدارات", "Versionen", "وەشانەکان", "Guherto") }
    static var sourceVersions: String { t("Available releases from this source. Tap a version to install it. Dates and sizes appear only when provided.", "الإصدارات المتوفرة بهالسورس. اكبس على الإصدار لتثبيته. التاريخ والحجم بيظهروا بس إذا السورس موفّرهم.", "Verfügbare Versionen dieser Quelle. Zum Installieren antippen. Datum und Größe nur, wenn angegeben.", "وەشانە بەردەستەکانی ئەم سەرچاوەیە. بۆ دامەزراندن لە وەشانەکە بدە. بەروار و قەبارە تەنها ئەگەر دابین کرابن پیشان دەدرێن.", "Guhertoyên berdest ên vê çavkaniyê. Ji bo sazkirinê li guhertoyê bitikîne. Dîrok û mezinahî tenê dema hatibin dayîn tên nîşandan.") }
    static var noVersionHistory: String { t("This source does not provide other downloadable versions.", "هالسورس ما موفّر إصدارات تانية قابلة للتثبيت.", "Diese Quelle bietet keine weiteren installierbaren Versionen.", "ئەم سەرچاوەیە وەشانی تری بەردەست بۆ دامەزراندن دابین ناکات.", "Ev çavkanî guhertoyên din ên sazkirinê nade.") }
    static var version: String { t("Version", "الإصدار", "Version", "وەشان", "Guherto") }
    static var size: String { t("Size", "الحجم", "Größe", "قەبارە", "Mezinahî") }
    static var source: String { t("Source", "السورس", "Quelle", "سەرچاوە", "Çavkanî") }
    static var compatibility: String { t("Compatibility", "التوافق", "Kompatibilität", "گونجاندن", "Lihevhatin") }
    static var whatsNew: String { t("What's New", "ما الجديد", "Neuigkeiten", "چی نوێیە", "Çi nû ye") }
    static var about: String { t("About", "عن التطبيق", "Info", "دەربارە", "Derbar") }
    static var close: String { t("Close", "إغلاق", "Schließen", "داخستن", "Bigire") }
    static var notice: String { t("Notice", "تنبيه", "Hinweis", "ئاگاداری", "Agahdarî") }
    static var ok: String { t("OK", "تمام", "OK", "باشە", "Baş e") }

    // Themes
    static var aurora: String { t("Aurora", "شفق", "Polarlicht", "شەفەق", "Berbang") }
    static var sunset: String { t("Sunset", "غروب", "Sonnenuntergang", "خۆرئاوابوون", "Avabûna rojê") }
    static var ocean: String { t("Ocean", "محيط", "Ozean", "زەریا", "Okyanûs") }
    static var light: String { t("Light", "فاتح", "Hell", "ڕووناک", "Ronî") }
    static var vibrant: String { t("Vibrant", "ملوّن حيوي", "Lebendig", "ڕەنگاوڕەنگ", "Rengîn") }
}

// MARK: - Theme for the Sources screens (and the Tools Store, which follows it)

enum SourcesTheme: String, CaseIterable, Identifiable {
    case aurora, sunset, ocean, light, vibrant
    static let key = "mirsa.sourceTheme"
    var id: String { rawValue }

    static var current: SourcesTheme {
        SourcesTheme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .aurora
    }

    var title: String {
        switch self {
        case .aurora: return SourcesText.aurora
        case .sunset: return SourcesText.sunset
        case .ocean: return SourcesText.ocean
        case .light: return SourcesText.light
        case .vibrant: return SourcesText.vibrant
        }
    }

    /// Full-app skins (Settings › Theme) repaint Sources and the Tools Store too,
    /// so the whole app reads as one theme; the Sources palette menu is hidden then.
    static var skin: MirsaTheme? { MirsaTheme.current.isSkin ? MirsaTheme.current : nil }
    /// Token table for the five Wave 1 themes; nil for every legacy skin and sub-theme.
    static var newSkin: MirsaNewSkin? { skin.flatMap { MirsaNewSkin.of($0) } }

    var isLight: Bool {
        if let skin = Self.skin { return skin.isLight }
        return self == .light || self == .vibrant
    }
    var colorScheme: ColorScheme { isLight ? .light : .dark }

    /// Gradient stops for primary buttons (install, +, store actions).
    var accent: [Color] {
        if let s = Self.newSkin { return s.button.map(\.color) }
        switch Self.skin {
        case .skyGlass?: return [MirsaSkinTokens.Sky.gloss[1], MirsaSkinTokens.Sky.gloss[3]]
        case .pearl?: return MirsaSkinTokens.Pearl.button
        case .onyx?: return [Color(skinHex: 0xECECEF), Color(skinHex: 0xB3B5BB)]
        case .vibrant?: return MirsaSkinTokens.Vibrant.button
        default: break
        }
        switch self {
        case .aurora: return [Color(sourcesRGB: 0x8B5CF6), Color(sourcesRGB: 0x5B8CFF)]
        case .sunset: return [Color(sourcesRGB: 0xF97316), Color(sourcesRGB: 0xEC4899)]
        case .ocean: return [Color(sourcesRGB: 0x14B8A6), Color(sourcesRGB: 0x3B82F6)]
        case .light: return [Color(sourcesRGB: 0x7C3AED), Color(sourcesRGB: 0x6366F1)]
        case .vibrant: return MirsaSkinTokens.Vibrant.button
        }
    }
    var accentGradient: LinearGradient { LinearGradient(colors: accent, startPoint: .leading, endPoint: .trailing) }

    var glow: Color {
        if let s = Self.newSkin { return s.glow.tint(0.55) }
        switch Self.skin {
        case .skyGlass?: return MirsaSkinTokens.Sky.ice.opacity(0.55)
        case .pearl?: return MirsaSkinTokens.Pearl.mintTint
        case .onyx?: return MirsaSkinTokens.Onyx.vignette
        case .vibrant?: return MirsaSkinTokens.Vibrant.blush.opacity(0.45)
        default: break
        }
        switch self {
        case .aurora: return Color(sourcesRGB: 0x4B2A9C)
        case .sunset: return Color(sourcesRGB: 0x9A3412)
        case .ocean: return Color(sourcesRGB: 0x0F766E)
        case .light: return Color(sourcesRGB: 0xE9DCFF)
        case .vibrant: return MirsaSkinTokens.Vibrant.blush
        }
    }

    var base: [Color] {
        if let s = Self.newSkin { return [s.bgTop.color, s.bgBottom.color] }
        switch Self.skin {
        case .skyGlass?: return [MirsaSkinTokens.Sky.deep, MirsaSkinTokens.Sky.bright]
        case .pearl?: return [MirsaSkinTokens.Pearl.bgTop, MirsaSkinTokens.Pearl.bgBottom]
        case .onyx?: return [Color.black, Color.black]
        case .vibrant?: return MirsaSkinTokens.Vibrant.gradientStops
        default: break
        }
        if self == .vibrant {
            // Coral -> violet -> turquoise, static gradient only (no live blur):
            // speed and smoothness first.
            return MirsaSkinTokens.Vibrant.gradientStops
        }
        return isLight ? [Color(sourcesRGB: 0xF6F4FB), Color(sourcesRGB: 0xEFEAF9)]
                       : [Color(sourcesRGB: 0x120C2E), Color(sourcesRGB: 0x0A0A1C)]
    }

    var text: Color {
        if let s = Self.newSkin { return s.textPrimaryColor }
        switch Self.skin {
        case .skyGlass?: return .white
        case .pearl?: return MirsaSkinTokens.Pearl.ink
        case .onyx?: return MirsaSkinTokens.Onyx.text
        case .vibrant?: return MirsaSkinTokens.Vibrant.text
        default: return isLight ? Color(sourcesRGB: 0x17132E) : .white
        }
    }
    var secondary: Color {
        if let s = Self.newSkin { return s.textSecondaryColor }
        switch Self.skin {
        case .skyGlass?: return MirsaSkinTokens.Sky.ink3
        case .pearl?: return MirsaSkinTokens.Pearl.ink2
        case .onyx?: return MirsaSkinTokens.Onyx.text2
        case .vibrant?: return MirsaSkinTokens.Vibrant.text2
        default: return isLight ? Color(sourcesRGB: 0x5B5575) : Color(sourcesRGB: 0xB8B3D2)
        }
    }
    var card: Color {
        if let s = Self.newSkin { return s.cardColor }
        switch Self.skin {
        case .skyGlass?: return Color.white.opacity(0.14)
        case .pearl?: return Color.white.opacity(0.92)
        case .onyx?: return MirsaSkinTokens.Onyx.surface2.opacity(0.82)
        case .vibrant?: return MirsaSkinTokens.Vibrant.card
        default: return isLight ? .white : Color.white.opacity(0.07)
        }
    }
    var stroke: Color {
        if let s = Self.newSkin { return s.strokeColor }
        switch Self.skin {
        case .skyGlass?: return Color.white.opacity(0.30)
        case .pearl?: return MirsaSkinTokens.Pearl.hairline
        case .onyx?: return Color.white.opacity(0.10)
        case .vibrant?: return MirsaSkinTokens.Vibrant.hairline
        default: return isLight ? Color.black.opacity(0.06) : Color.white.opacity(0.12)
        }
    }
    var success: Color {
        if let s = Self.newSkin { return s.success.color }
        switch Self.skin {
        case .skyGlass?: return MirsaSkinTokens.Sky.success
        case .pearl?: return MirsaSkinTokens.Pearl.mintInk
        case .onyx?: return MirsaSkinTokens.Onyx.success
        case .vibrant?: return MirsaSkinTokens.Vibrant.success
        default: return isLight ? Color(sourcesRGB: 0x15803D) : Color(sourcesRGB: 0x86EFAC)
        }
    }
    var sheetBase: [Color] {
        if let s = Self.newSkin { return [s.sheet.color, s.sheet.color, s.bgBottom.color] }
        switch Self.skin {
        case .skyGlass?: return [MirsaSkinTokens.Sky.azure, MirsaSkinTokens.Sky.deep, MirsaSkinTokens.Sky.abyss]
        case .pearl?: return base
        case .onyx?: return [MirsaSkinTokens.Onyx.surface3, MirsaSkinTokens.Onyx.surface1, Color.black]
        case .vibrant?: return [Color(skinHex: 0xFFF5F8), Color(skinHex: 0xF5F0FF), Color(skinHex: 0xE8FBF9)]
        default: return isLight ? base : [Color(sourcesRGB: 0x2A1D5E), Color(sourcesRGB: 0x151036), Color(sourcesRGB: 0x0D0B22)]
        }
    }
}

extension Color {
    /// 0xRRGGBB literal. Named apart from the existing `Color(hex: String?)` so call sites never become ambiguous.
    init(sourcesRGB hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

private struct SourcesThemeKey: EnvironmentKey {
    static let defaultValue: SourcesTheme? = nil
}

extension EnvironmentValues {
    /// Set by the Sources screens. Shared rows (e.g. `RepoAppRow`, also used by Discovery) fall back to the
    /// dark Aurora colours when they are shown outside a themed Sources screen.
    var sourcesTheme: SourcesTheme? {
        get { self[SourcesThemeKey.self] }
        set { self[SourcesThemeKey.self] = newValue }
    }
}

/// Full-page backdrop for a Sources screen in the selected theme.
struct SourcesThemeBackground: View {
    let theme: SourcesTheme
    var glowTint: Color? = nil
    var body: some View {
        // This backdrop already belongs to the full-window Sources host.
        // An anchored, clipped GeometryReader truncates its ignored safe areas,
        // leaving UIKit's black window visible above and below the page.
        if let skin = SourcesTheme.skin {
            MirsaSkinBackground(theme: skin)
        } else {
            mesh
        }
    }

    private var mesh: some View {
        Group {
            if theme == .vibrant {
                LinearGradient(colors: theme.base, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .drawingGroup()
            } else {
                ZStack {
                    LinearGradient(colors: theme.base, startPoint: .top, endPoint: .bottom)
                    RadialGradient(colors: [theme.glow.opacity(theme.isLight ? 1 : 0.9), .clear],
                                   center: .topTrailing, startRadius: 0, endRadius: 420)
                    RadialGradient(colors: [theme.accent[1].opacity(theme.isLight ? 0.15 : 0.25), .clear],
                                   center: .leading, startRadius: 0, endRadius: 380)
                    if let glowTint {
                        RadialGradient(colors: [glowTint.opacity(theme.isLight ? 0.35 : 0.55), .clear],
                                       center: UnitPoint(x: 0.5, y: 0.08), startRadius: 0, endRadius: 280)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct SourcesGlass<S: InsettableShape>: ViewModifier {
    let theme: SourcesTheme
    let shape: S
    func body(content: Content) -> some View {
        let newSkin = SourcesTheme.newSkin
        content
            .background {
                ZStack {
                    if let s = newSkin {
                        // Wave 1 themes: themed card fill with a top-left specular light.
                        shape.fill(LinearGradient(colors: [s.cardTopColor, s.cardColor],
                                                  startPoint: .top, endPoint: .bottom))
                        shape.fill(RadialGradient(colors: [Color.white.opacity(s.specularOpacity * 0.5), Color.white.opacity(0)],
                                                  center: .topLeading, startRadius: 0, endRadius: 160))
                    } else if SourcesTheme.skin == .onyx {
                        shape.fill(LinearGradient(colors: [MirsaSkinTokens.Onyx.glassTop, MirsaSkinTokens.Onyx.glassBottom],
                                                  startPoint: .top, endPoint: .bottom))
                    } else if SourcesTheme.skin == .skyGlass {
                        // Sky Glass: white glass with a top-left specular light.
                        shape.fill(LinearGradient(colors: [Color.white.opacity(0.20), Color.white.opacity(0.09)],
                                                  startPoint: .top, endPoint: .bottom))
                        shape.fill(RadialGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0)],
                                                  center: .topLeading, startRadius: 0, endRadius: 160))
                    } else if SourcesTheme.skin == .vibrant || theme == .vibrant {
                        shape.fill(MirsaSkinTokens.Vibrant.card)
                    } else if theme.isLight {
                        shape.fill(Color.white)
                    } else {
                        // Flat translucent fill instead of a live blur per row: Sources lists
                        // scroll many of these cards over a smooth gradient, where a blur
                        // adds per-frame cost but no visible detail.
                        shape.fill(Color(sourcesRGB: 0x1A1538).opacity(0.38))
                        shape.fill(theme.card)
                    }
                }
                .drawingGroup()
            }
            .overlay(shape.strokeBorder(newSkin != nil
                                        ? AnyShapeStyle(newSkin?.rim.tint(0.48) ?? theme.stroke)
                                        : (SourcesTheme.skin == .skyGlass
                                           ? AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(0.65), Color.white.opacity(0.14), Color.white.opacity(0.36)],
                                                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                                           : AnyShapeStyle(theme.stroke)), lineWidth: 1))
            .shadow(color: newSkin != nil
                    ? (newSkin?.shadow.tint(newSkin?.shadowOpacity ?? 0) ?? .clear)
                    : (SourcesTheme.skin == .skyGlass ? MirsaSkinTokens.Sky.shadow.opacity(0.22)
                       : (SourcesTheme.skin == .vibrant || theme == .vibrant ? MirsaSkinTokens.Vibrant.shadow.opacity(0.14)
                          : (theme.isLight ? Color(sourcesRGB: 0x3C2878).opacity(0.08) : .clear))), radius: 8, y: 4)
    }
}

extension View {
    func sourcesGlass(_ theme: SourcesTheme, radius: CGFloat = 22) -> some View {
        modifier(SourcesGlass(theme: theme, shape: RoundedRectangle(cornerRadius: radius, style: .continuous)))
    }
    func sourcesGlassCapsule(_ theme: SourcesTheme) -> some View {
        modifier(SourcesGlass(theme: theme, shape: Capsule()))
    }
}

/// 42 pt round button label; `filled` uses the theme gradient (the + button).
struct SourcesCircleLabel: View {
    let systemName: String
    let theme: SourcesTheme
    var filled = false
    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(filled ? MirsaPalette.onAccent : theme.text)
            .frame(width: 42, height: 42)
            .background {
                if filled {
                    Circle().fill(theme.accentGradient)
                        .shadow(color: theme.accent[0].opacity(0.45), radius: 10, y: 5)
                } else {
                    Circle().fill(theme.card).overlay(Circle().stroke(theme.stroke))
                }
            }
            .contentShape(Circle())
    }
}

/// Capsule action label: gradient when it is the primary action, green tick when installed.
struct SourcesPillLabel: View {
    let title: String
    let theme: SourcesTheme
    var installed = false
    /// Fills the available width (grid tiles) instead of hugging the title.
    var expand = false
    var body: some View {
        Group {
            if installed {
                Label(title, systemImage: "checkmark")
                    .lineLimit(1)
                    .frame(maxWidth: expand ? .infinity : nil)
                    .foregroundStyle(theme.isLight ? Color(sourcesRGB: 0x15803D) : Color(sourcesRGB: 0x6EE7B7))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(Color(sourcesRGB: 0x34D399).opacity(0.15)))
                    .overlay(Capsule().stroke(Color(sourcesRGB: 0x34D399).opacity(0.35)))
            } else {
                Text(title)
                    .lineLimit(1)
                    .frame(maxWidth: expand ? .infinity : nil)
                    .foregroundStyle(MirsaPalette.onAccent)
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(Capsule().fill(theme.accentGradient))
                    .shadow(color: theme.accent[0].opacity(0.4), radius: 8, y: 4)
            }
        }
        .font(.system(size: 13, weight: .bold))
        .fixedSize(horizontal: !expand, vertical: false)
    }
}

/// Palette menu that switches the Sources theme. The choice is persisted in `SourcesTheme.key`.
struct SourcesThemeMenu: View {
    @AppStorage(SourcesTheme.key) private var themeRaw = SourcesTheme.aurora.rawValue
    @AppStorage(MirsaTheme.key) private var mirsaTheme = MirsaTheme.liquid.rawValue
    private var theme: SourcesTheme { SourcesTheme(rawValue: themeRaw) ?? .aurora }
    var body: some View {
        // Sky Glass and Pearl theme Sources themselves, so the palette menu has nothing to pick.
        if !MirsaTheme.from(mirsaTheme).isSkin {
            menu
        }
    }

    private var menu: some View {
        Menu {
            Picker(SourcesText.theme, selection: Binding(get: { theme }, set: { value in
                withAnimation(.easeInOut(duration: 0.35)) { themeRaw = value.rawValue }
            })) {
                ForEach(SourcesTheme.allCases) { item in
                    Label(item.title, systemImage: item.isLight ? "sun.max.fill" : "moon.stars.fill").tag(item)
                }
            }
        } label: {
            Image(systemName: "paintpalette.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: theme.accent, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 42, height: 42)
                .background(Circle().fill(theme.card).overlay(Circle().stroke(theme.stroke)))
                .contentShape(Circle())
        }
        .accessibilityLabel(SourcesText.theme)
        .accessibilityIdentifier("sources-theme-menu")
    }
}

/// Search capsule used on the Sources list, the source page and the Tools Store.
struct SourcesSearchField: View {
    let placeholder: String
    let theme: SourcesTheme
    @Binding var text: String
    var identifier: String = "sources-search"
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.secondary)
            TextField(placeholder, text: $text)
                .foregroundStyle(theme.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier(identifier)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(theme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MirsaTr.lit("Clear"))
                .accessibilityIdentifier(identifier + "-clear")
            }
        }
        .padding(.horizontal, 16).frame(height: 46)
        .sourcesGlass(theme, radius: 23)
    }
}

enum SourcesDates {
    /// "Recently updated" for the New badge: within the last 48 hours.
    static func isRecent(_ date: Date?, now: Date = Date()) -> Bool {
        guard let date else { return false }
        let age = now.timeIntervalSince(date)
        return age >= -3600 && age <= 48 * 3600
    }
    static func label(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? SourcesText.today : date.formatted(date: .numeric, time: .omitted)
    }
}
