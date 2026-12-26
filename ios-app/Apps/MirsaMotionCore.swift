import Foundation

// MARK: - Mirsa Motion: pure model (Foundation only)
//
// Written from scratch for Mirsa.
//
// Settings › Motion lets the owner pick one primary motion style (how every spring,
// press, tab and transition in Mirsa feels) and any number of add-on effects that
// layer on top. This file holds everything that can be tested without UIKit:
// the persisted choices, the encoding, the per-style presets, the curve/duration
// mapping, the Reduce Motion override, the parallax normalisation, the progress →
// checkmark phases and the five-language strings. MirsaMotion.swift turns these
// numbers into real SwiftUI/UIKit/CoreMotion behaviour.

// MARK: Persisted keys

enum MirsaMotionKeys {
    /// Settings › Motion › primary style ("appleSoft" by default).
    static let style = "mirsa.motion.style"
    /// Multi-select add-on effects ("hero,parallax,touch,reveal,harbor").
    static let effects = "mirsa.motion.effects"
}

// MARK: Primary motion style

/// The overall feel of Mirsa's motion. Apple Soft is the default so existing users
/// keep the refined iOS-like springs until they pick another style.
enum MirsaMotionStyle: String, CaseIterable, Identifiable, Equatable, Codable {
    case appleSoft
    case dynamic
    case snappy
    case liquidGlass
    case physics
    case deckPhysics
    case off

    var id: String { rawValue }

    static let `default`: MirsaMotionStyle = .appleSoft

    /// Stored value → style. A missing or unknown value keeps Apple Soft.
    static func resolve(raw: String?) -> MirsaMotionStyle {
        guard let raw, let style = MirsaMotionStyle(rawValue: raw) else { return .default }
        return style
    }

    var isOff: Bool { self == .off }

    /// What actually plays: Reduce Motion collapses every style to minimal motion.
    func effective(reduceMotion: Bool) -> MirsaMotionStyle {
        reduceMotion ? .off : self
    }
}

// MARK: Add-on interactive effects (multi-select)

/// Extra effects the owner can switch on together. None is on by default: touching
/// nothing keeps Mirsa's exact current behaviour.
struct MirsaMotionEffects: OptionSet, Equatable {
    let rawValue: Int

    init(rawValue: Int) { self.rawValue = rawValue }

    /// Connected hero/matched-geometry transitions on key app and tab transitions.
    static let heroTransitions = MirsaMotionEffects(rawValue: 1 << 0)
    /// Light CoreMotion gyro parallax (falls back to zero on Simulator / no gyro).
    static let gyroParallax = MirsaMotionEffects(rawValue: 1 << 1)
    /// Tap ripple/glow and the smooth progress → checkmark morph.
    static let livingTouch = MirsaMotionEffects(rawValue: 1 << 2)
    /// Long-press card lift with a soft backdrop blur.
    static let pressReveal = MirsaMotionEffects(rawValue: 1 << 3)
    /// Animated harbor glow while loading/installing; pauses when idle.
    static let ambientHarbor = MirsaMotionEffects(rawValue: 1 << 4)

    static let all: MirsaMotionEffects = [.heroTransitions, .gyroParallax, .livingTouch, .pressReveal, .ambientHarbor]
    /// All add-on effects start off.
    static let defaultSet: MirsaMotionEffects = []

    /// Stable order for the Settings list and for the stored string.
    static let ordered: [MirsaMotionEffects] = [.heroTransitions, .gyroParallax, .livingTouch, .pressReveal, .ambientHarbor]

    var token: String {
        switch self {
        case .heroTransitions: return "hero"
        case .gyroParallax: return "parallax"
        case .livingTouch: return "touch"
        case .pressReveal: return "reveal"
        case .ambientHarbor: return "harbor"
        default: return ""
        }
    }

    init(token: String) {
        switch token {
        case "hero": self = .heroTransitions
        case "parallax": self = .gyroParallax
        case "touch": self = .livingTouch
        case "reveal": self = .pressReveal
        case "harbor": self = .ambientHarbor
        default: self = []
        }
    }

    /// Comma separated tokens in `ordered` order ("hero,touch"). Empty when none are on.
    var encoded: String {
        MirsaMotionEffects.ordered.filter { contains($0) }.map(\.token).joined(separator: ",")
    }

    /// Stored value → set. Missing or unknown values mean no add-on effects.
    static func resolve(raw: String?) -> MirsaMotionEffects {
        guard let raw, !raw.isEmpty else { return .defaultSet }
        var set = MirsaMotionEffects(rawValue: 0)
        for part in raw.split(separator: ",") {
            set.formUnion(MirsaMotionEffects(token: String(part).trimmingCharacters(in: .whitespaces)))
        }
        return set
    }

    /// Turning one effect on or off. Any combination (including none) is valid.
    static func updated(_ current: MirsaMotionEffects, option: MirsaMotionEffects, on: Bool) -> MirsaMotionEffects {
        var next = current
        if on { _ = next.insert(option) } else { next.remove(option) }
        return next
    }
}

// MARK: Effective effects + Reduce Motion

extension MirsaMotionEffects {
    /// Effects that run continuous motion loops (paused under Reduce Motion or in background).
    static let loopEffects: MirsaMotionEffects = [.gyroParallax, .ambientHarbor]

    /// Connected transitions collapse to a plain fade under Reduce Motion.
    static let transitionEffects: MirsaMotionEffects = [.heroTransitions]

    /// What may run for `reduceMotion`: loops and hero transitions are dropped, while the
    /// touch feedback and press reveal remain as minimal fades (handled by the UI layer).
    static func effective(_ effects: MirsaMotionEffects, reduceMotion: Bool) -> MirsaMotionEffects {
        reduceMotion ? effects.subtracting(MirsaMotionEffects.loopEffects.union(MirsaMotionEffects.transitionEffects)) : effects
    }

    static func has(_ effects: MirsaMotionEffects, _ effect: MirsaMotionEffects, reduceMotion: Bool) -> Bool {
        effective(effects, reduceMotion: reduceMotion).contains(effect)
    }
}

// MARK: Stored configuration

/// One value holding both persisted choices. Codable for previews/diagnostics.
struct MirsaMotionConfig: Equatable, Codable {
    var style: MirsaMotionStyle
    var effects: MirsaMotionEffects

    init(style: MirsaMotionStyle = .default, effects: MirsaMotionEffects = .defaultSet) {
        self.style = style
        self.effects = effects
    }

    init(styleRaw: String?, effectsRaw: String?) {
        style = MirsaMotionStyle.resolve(raw: styleRaw)
        effects = MirsaMotionEffects.resolve(raw: effectsRaw)
    }

    private enum CodingKeys: String, CodingKey { case style, effects }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        style = MirsaMotionStyle.resolve(raw: try container.decodeIfPresent(String.self, forKey: .style))
        effects = MirsaMotionEffects.resolve(raw: try container.decodeIfPresent(String.self, forKey: .effects))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(style.rawValue, forKey: .style)
        try container.encode(effects.encoded, forKey: .effects)
    }
}

/// UserDefaults-backed store for Settings › Motion.
struct MirsaMotionStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var style: MirsaMotionStyle {
        get { MirsaMotionStyle.resolve(raw: defaults.string(forKey: MirsaMotionKeys.style)) }
        set { defaults.set(newValue.rawValue, forKey: MirsaMotionKeys.style) }
    }

    var effects: MirsaMotionEffects {
        get { MirsaMotionEffects.resolve(raw: defaults.string(forKey: MirsaMotionKeys.effects)) }
        set { defaults.set(newValue.encoded, forKey: MirsaMotionKeys.effects) }
    }

    var config: MirsaMotionConfig {
        get { MirsaMotionConfig(style: style, effects: effects) }
        set {
            style = newValue.style
            effects = newValue.effects
        }
    }

    static var currentStyle: MirsaMotionStyle { MirsaMotionStore().style }
    static var currentEffects: MirsaMotionEffects { MirsaMotionStore().effects }
}

extension MirsaMotionConfig {
    static let defaults = MirsaMotionConfig(style: .default, effects: .defaultSet)
}

// MARK: Per-style preset (numeric, Foundation only)

/// Every number that distinguishes one motion style from another. The UI layer reads
/// these and builds springs/offsets/shadows; tests pin their ranges and ordering.
struct MirsaMotionPreset: Equatable {
    /// Base spring response in seconds.
    var response: Double
    /// Base spring damping fraction (1 = no bounce).
    var damping: Double
    /// Scale applied while a button is pressed (1 = no scale).
    var pressScale: Double
    /// Entrance rise in points.
    var appearOffset: Double
    /// Entrance start scale.
    var appearScale: Double
    /// Entrance start 3D tilt in degrees.
    var appearRotation: Double
    /// Entrance start blur radius.
    var blur: Double
    /// Extra delay between consecutive cards in a grid/list.
    var stagger: Double
    /// Press tilt in degrees (physics).
    var tiltDegrees: Double
    /// Scale while a card is lifted (press reveal).
    var liftScale: Double
    /// Liquid glass sheen sweep on press.
    var sheen: Bool
    /// Bounce SF Symbols when a tab/icon becomes active.
    var symbolBounce: Bool
    /// Extra card layers drawn behind cards (deck physics).
    var deckLayers: Int
    /// Shadow multiplier for cards (deck physics dynamic shadow).
    var deckShadow: Double
    /// iOS 18 zoom navigation transition.
    var usesZoom: Bool
    /// No custom animation at all (Off / Reduce Motion): snap instantly.
    var isInstant: Bool
}

extension MirsaMotionStyle {
    var preset: MirsaMotionPreset {
        switch self {
        case .appleSoft:
            return MirsaMotionPreset(response: 0.42, damping: 0.86, pressScale: 0.97, appearOffset: 10, appearScale: 0.97,
                                     appearRotation: 0, blur: 0, stagger: 0.015, tiltDegrees: 0, liftScale: 1.03,
                                     sheen: false, symbolBounce: false, deckLayers: 1, deckShadow: 1.0,
                                     usesZoom: true, isInstant: false)
        case .dynamic:
            return MirsaMotionPreset(response: 0.34, damping: 0.70, pressScale: 0.94, appearOffset: 18, appearScale: 0.90,
                                     appearRotation: 0, blur: 0, stagger: 0.06, tiltDegrees: 0, liftScale: 1.06,
                                     sheen: false, symbolBounce: true, deckLayers: 1, deckShadow: 1.3,
                                     usesZoom: true, isInstant: false)
        case .snappy:
            return MirsaMotionPreset(response: 0.18, damping: 1.0, pressScale: 0.98, appearOffset: 6, appearScale: 0.99,
                                     appearRotation: 0, blur: 0, stagger: 0.008, tiltDegrees: 0, liftScale: 1.02,
                                     sheen: false, symbolBounce: false, deckLayers: 1, deckShadow: 0.8,
                                     usesZoom: false, isInstant: false)
        case .liquidGlass:
            return MirsaMotionPreset(response: 0.55, damping: 0.78, pressScale: 0.96, appearOffset: 14, appearScale: 0.94,
                                     appearRotation: 0, blur: 6, stagger: 0.03, tiltDegrees: 0, liftScale: 1.04,
                                     sheen: true, symbolBounce: false, deckLayers: 2, deckShadow: 1.2,
                                     usesZoom: true, isInstant: false)
        case .physics:
            return MirsaMotionPreset(response: 0.40, damping: 0.56, pressScale: 0.92, appearOffset: 12, appearScale: 0.95,
                                     appearRotation: 1.5, blur: 0, stagger: 0.02, tiltDegrees: 4, liftScale: 1.06,
                                     sheen: false, symbolBounce: false, deckLayers: 1, deckShadow: 1.2,
                                     usesZoom: true, isInstant: false)
        case .deckPhysics:
            return MirsaMotionPreset(response: 0.50, damping: 0.90, pressScale: 0.95, appearOffset: 22, appearScale: 0.96,
                                     appearRotation: -2, blur: 0, stagger: 0.035, tiltDegrees: 0, liftScale: 1.05,
                                     sheen: false, symbolBounce: false, deckLayers: 3, deckShadow: 1.7,
                                     usesZoom: true, isInstant: false)
        case .off:
            return MirsaMotionPreset(response: 0.001, damping: 1.0, pressScale: 1.0, appearOffset: 0, appearScale: 1.0,
                                     appearRotation: 0, blur: 0, stagger: 0, tiltDegrees: 0, liftScale: 1.0,
                                     sheen: false, symbolBounce: false, deckLayers: 1, deckShadow: 0.6,
                                     usesZoom: false, isInstant: true)
        }
    }

    var symbol: String {
        switch self {
        case .appleSoft: return "sparkles"
        case .dynamic: return "bolt.fill"
        case .snappy: return "hare.fill"
        case .liquidGlass: return "drop.fill"
        case .physics: return "gyroscope"
        case .deckPhysics: return "square.stack.3d.up.fill"
        case .off: return "pause.circle"
        }
    }

    var titleKey: MirsaMotionStringKey {
        switch self {
        case .appleSoft: return .styleAppleSoft
        case .dynamic: return .styleDynamic
        case .snappy: return .styleSnappy
        case .liquidGlass: return .styleLiquidGlass
        case .physics: return .stylePhysics
        case .deckPhysics: return .styleDeckPhysics
        case .off: return .styleOff
        }
    }

    var detailKey: MirsaMotionStringKey {
        switch self {
        case .appleSoft: return .styleAppleSoftDetail
        case .dynamic: return .styleDynamicDetail
        case .snappy: return .styleSnappyDetail
        case .liquidGlass: return .styleLiquidGlassDetail
        case .physics: return .stylePhysicsDetail
        case .deckPhysics: return .styleDeckPhysicsDetail
        case .off: return .styleOffDetail
        }
    }
}

extension MirsaMotionEffects {
    var titleKey: MirsaMotionStringKey {
        if self == .heroTransitions { return .effectHero }
        if self == .gyroParallax { return .effectParallax }
        if self == .livingTouch { return .effectLivingTouch }
        if self == .pressReveal { return .effectPressReveal }
        if self == .ambientHarbor { return .effectAmbientHarbor }
        return .effectHero
    }

    var detailKey: MirsaMotionStringKey {
        if self == .heroTransitions { return .effectHeroDetail }
        if self == .gyroParallax { return .effectParallaxDetail }
        if self == .livingTouch { return .effectLivingTouchDetail }
        if self == .pressReveal { return .effectPressRevealDetail }
        if self == .ambientHarbor { return .effectAmbientHarborDetail }
        return .effectHeroDetail
    }

    var symbol: String {
        if self == .heroTransitions { return "rectangle.2.swap" }
        if self == .gyroParallax { return "gyroscope" }
        if self == .livingTouch { return "hand.tap.fill" }
        if self == .pressReveal { return "rectangle.and.hand.point.up.left.fill" }
        if self == .ambientHarbor { return "water.waves" }
        return "sparkles"
    }
}

// MARK: Curve + role mapping

/// What a role animates with. Pure data so the mapping is testable on Linux.
enum MirsaMotionCurve: Equatable {
    case spring(response: Double, damping: Double)
    /// Minimal cross-fade used under Reduce Motion (and nothing else).
    case ease(duration: Double)
    /// No animation at all (Off): changes land instantly.
    case instant
}

/// The animation roles used across Mirsa's shared components.
enum MirsaMotionRole: String, CaseIterable {
    case press
    case appear
    case select
    case layout
    case dockExpand
}

enum MirsaMotionPlan {
    /// Reduce Motion always collapses to a short fade, never a spring.
    static let reducedDuration = 0.15

    /// The curve for `role` under `style`, collapsed to a short fade when Reduce Motion is on.
    static func curve(role: MirsaMotionRole, style: MirsaMotionStyle, reduceMotion: Bool) -> MirsaMotionCurve {
        if reduceMotion { return .ease(duration: reducedDuration) }
        if style.isOff { return .instant }
        let preset = style.preset
        let factor: Double
        let dampingBoost: Double
        switch role {
        case .press: factor = 0.70; dampingBoost = 0
        case .appear: factor = 1.0; dampingBoost = 0.04
        case .select: factor = 0.85; dampingBoost = 0
        case .layout: factor = 1.0; dampingBoost = 0.04
        case .dockExpand: factor = 1.0; dampingBoost = 0.02
        }
        let response = max(0.01, preset.response * factor)
        let damping = min(1.0, preset.damping + dampingBoost)
        return .spring(response: response, damping: damping)
    }

    /// Effective preset: Off when Reduce Motion is on, otherwise the style's preset.
    static func preset(style: MirsaMotionStyle, reduceMotion: Bool) -> MirsaMotionPreset {
        reduceMotion ? MirsaMotionStyle.off.preset : style.preset
    }

    /// Relative press scale against the Apple Soft default so call sites that pass a
    /// custom scale keep their own factor.
    static func pressScaleFactor(style: MirsaMotionStyle, reduceMotion: Bool) -> Double {
        reduceMotion ? 1.0 : style.preset.pressScale / MirsaMotionStyle.appleSoft.preset.pressScale
    }

    /// Whether a pushed screen should use the iOS 18 zoom transition.
    static func usesZoom(style: MirsaMotionStyle, reduceMotion: Bool) -> Bool {
        !reduceMotion && style.preset.usesZoom
    }
}

// MARK: Parallax normalisation

struct MirsaMotionPoint: Equatable {
    var x: Double
    var y: Double
    static let zero = MirsaMotionPoint(x: 0, y: 0)
}

enum MirsaParallax {
    /// Device attitude (radians) → clamped [-1, 1] offsets. Tilt past `limit` radians locks to the edge.
    static func normalized(roll: Double, pitch: Double, limit: Double = 0.6) -> MirsaMotionPoint {
        let safeLimit = max(limit, 0.01)
        return MirsaMotionPoint(x: clamp(roll / safeLimit), y: clamp(-pitch / safeLimit))
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(-1, value))
    }
}

// MARK: Progress → checkmark phases (living touch)

/// Maps a measured fraction to the drawn state: filling ring while below 1, then the
/// checkmark reveal. Keeps the morph boundary testable.
enum MirsaMotionProgress {
    static let completionThreshold = 0.999

    static func isComplete(_ fraction: Double?) -> Bool {
        guard let fraction, fraction.isFinite else { return false }
        return min(1, max(0, fraction)) >= completionThreshold
    }

    /// Stroke trim for the ring before completion; 1 once complete.
    static func ringTrim(_ fraction: Double?) -> Double {
        guard let fraction, fraction.isFinite else { return 0.35 }
        return min(1, max(0, fraction))
    }
}

// MARK: Language

enum MirsaMotionLanguage: String, CaseIterable {
    case ar, en, de, ckb, kmr
    /// Mirsa's default UI language is Arabic.
    static func from(_ raw: String?) -> MirsaMotionLanguage { raw.flatMap(MirsaMotionLanguage.init(rawValue:)) ?? .ar }
    var isRTL: Bool { self == .ar || self == .ckb }
}

// MARK: Strings

enum MirsaMotionStringKey: String, CaseIterable {
    case settingsTitle, styleHeader, effectsHeader, effectsFooter
    case previewTitle, previewReplay, previewInstalling, previewDone, reduceMotionNote
    case styleAppleSoft, styleAppleSoftDetail, styleDynamic, styleDynamicDetail
    case styleSnappy, styleSnappyDetail, styleLiquidGlass, styleLiquidGlassDetail
    case stylePhysics, stylePhysicsDetail, styleDeckPhysics, styleDeckPhysicsDetail
    case styleOff, styleOffDetail
    case effectHero, effectHeroDetail, effectParallax, effectParallaxDetail
    case effectLivingTouch, effectLivingTouchDetail, effectPressReveal, effectPressRevealDetail
    case effectAmbientHarbor, effectAmbientHarborDetail
}

enum MirsaMotionStrings {
    // en, ar, de, ckb, kmr
    private static let table: [MirsaMotionStringKey: [MirsaMotionLanguage: String]] = [
        .settingsTitle: [.en: "Motion", .ar: "الحركات", .de: "Bewegung", .ckb: "جووڵە", .kmr: "Tevger"],
        .styleHeader: [.en: "Primary motion style", .ar: "نمط الحركة الأساسي", .de: "Haupt-Bewegungsstil",
                       .ckb: "شێوازی سەرەکی جووڵە", .kmr: "Şêwaza sereke ya tevgerê"],
        .effectsHeader: [.en: "Add-on effects", .ar: "مؤثرات إضافية", .de: "Zusatz-Effekte",
                         .ckb: "کاریگەرییە زیادەکان", .kmr: "Bandorên zêde"],
        .effectsFooter: [.en: "Add-on effects stack on top of the motion style. Reduce Motion in iPhone Settings always wins: loops pause and transitions collapse to a short fade.",
                         .ar: "المؤثرات الإضافية تنضاف فوق نمط الحركة. «تقليل الحركة» بإعدادات الآيفون دائماً له الأولوية: اللوب يتوقّف والانتقالات تصير تلاشي قصير.",
                         .de: "Zusatz-Effekte kommen zum Bewegungsstil dazu. „Bewegung reduzieren“ in den iPhone-Einstellungen hat immer Vorrang: Schleifen pausieren, Übergänge werden zu kurzem Einblenden.",
                         .ckb: "کاریگەرییە زیادەکان بۆ سەر شێوازی جووڵە زیاد دەبن. «کەمکردنەوەی جووڵە» لە ڕێکخستنەکانی ئایفۆن هەمیشە پێشەنگی هەیە: خولەکان ڕادەگیرێن و گۆڕانەکان دەبنە لێکچوونێکی کورت.",
                         .kmr: "Bandorên zêde li ser şêwaza tevgerê lê zêde dibin. «Kêmkirina tevgerê» li Mîhengên iPhone her tim pêşeng e: xelek disekinin û guherîn dibin vedana kurt."],
        .previewTitle: [.en: "Live preview", .ar: "معاينة حيّة", .de: "Live-Vorschau",
                       .ckb: "پێشبینینی ڕاستەوخۆ", .kmr: "Pêşdîtina zindî"],
        .previewReplay: [.en: "Play preview", .ar: "أعد المعاينة", .de: "Vorschau abspielen",
                         .ckb: "پێشبینینەکە بکەرەوە", .kmr: "Pêşdîtinê bilîze"],
        .previewInstalling: [.en: "Installing", .ar: "جاري التثبيت", .de: "Wird installiert",
                             .ckb: "دەدامەزرێنرێت", .kmr: "Tê sazkirin"],
        .previewDone: [.en: "Done", .ar: "تم", .de: "Fertig", .ckb: "تەواو", .kmr: "Qediya"],
        .reduceMotionNote: [.en: "Reduce Motion is on, so the preview plays the short fade used everywhere.",
                            .ar: "«تقليل الحركة» شغّال، فالمعاينة تعرض التلاشي القصير المستخدم بكل التطبيق.",
                            .de: "„Bewegung reduzieren“ ist aktiv; die Vorschau zeigt das kurze Einblenden, das überall gilt.",
                            .ckb: "«کەمکردنەوەی جووڵە» چالاکە، بۆیە پێشبینینەکە لێکچوونی کورت پیشان دەدات کە لە هەموو شوێنێک بەکاردێت.",
                            .kmr: "«Kêmkirina tevgerê» çalak e, ji ber vê pêşdîtin vedana kurt nîşan dide ku li her derê tê bikaranîn."],
        .styleAppleSoft: [.en: "Apple Soft", .ar: "ناعم وفخم", .de: "Apple Soft", .ckb: "نەرم و شیک", .kmr: "Nerm û xweş"],
        .styleAppleSoftDetail: [.en: "Subtle Apple-like springs — the default", .ar: "نوابض ناعمة متل iOS الأصلي — الافتراضي",
                                .de: "Dezente Federn wie bei iOS — Standard", .ckb: "نەرمی وەک iOS — بنەڕەت",
                                .kmr: "Nermî mîna iOS — standard"],
        .styleDynamic: [.en: "Dynamic", .ar: "واضح وحيوي", .de: "Dynamisch", .ckb: "ڕوون و زیندوو", .kmr: "Zelal û zindî"],
        .styleDynamicDetail: [.en: "Staggered entrances, stronger zoom, icon bounce", .ar: "دخول متدرّج للبطاقات، تكبير أوضح، ونطة للأيقونات",
                              .de: "Gestaffelte Einblendungen, stärkerer Zoom, Symbol-Hüpfer", .ckb: "هاتنە ناو بە قۆناغ، زوومی بەهێزتر، بازدانی ئایکۆن",
                              .kmr: "Ketina qonaxî, zoom bihêztir, bazdana îkonan"],
        .styleSnappy: [.en: "Snappy", .ar: "خفيف وسريع", .de: "Flink", .ckb: "سووک و خێرا", .kmr: "Sivik û bilez"],
        .styleSnappyDetail: [.en: "Short crisp moves, zero bounce", .ar: "حركات قصيرة وحاسمة بلا ارتداد",
                             .de: "Kurze klare Bewegungen, kein Nachschwingen", .ckb: "جووڵەی کورت و ڕاست، بێ وەرگەڕان",
                             .kmr: "Tevgerên kurt û rast, bê veger"],
        .styleLiquidGlass: [.en: "Liquid Glass", .ar: "زجاج سائل", .de: "Liquid Glass", .ckb: "شووشەی شل", .kmr: "Cama şilî"],
        .styleLiquidGlassDetail: [.en: "Fluid springs with a soft glass sheen", .ar: "نوابض سائلة مع لمعة زجاج ناعمة",
                                  .de: "Flüssige Federn mit weichem Glasglanz", .ckb: "نەرمی شلەتاو لەگەڵ درەوشانەوەی شووشەیی",
                                  .kmr: "Nermiya şilî bi biriqîna camî"],
        .stylePhysics: [.en: "Physics", .ar: "مغناطيسي وتفاعلي مع اللمس", .de: "Physik", .ckb: "موگناتیسی", .kmr: "Fizîk"],
        .stylePhysicsDetail: [.en: "Tilt and spring rebound on every press", .ar: "ميل شوي وارتداد نابض مع كل ضغطة",
                              .de: "Leichtes Kippen und Feder-Rückprall bei jedem Tipp", .ckb: "لایش و وەرگەڕانی فنری لە هەر داگرتنێک",
                              .kmr: "Xwetewîn û vegerandina kanîdanî li her tik"],
        .styleDeckPhysics: [.en: "Card deck", .ar: "إحساس الكروت", .de: "Kartenstapel", .ckb: "دەستی کارت", .kmr: "Destê kartan"],
        .styleDeckPhysicsDetail: [.en: "Layered cards with live shadows", .ar: "بطاقات متراكبة بظلال حيّة",
                                  .de: "Gestapelte Karten mit lebendigen Schatten", .ckb: "کارتە چینکراوەکان لەگەڵ سێبەری زیندوو",
                                  .kmr: "Kartên qatkirî bi sîwan zindî"],
        .styleOff: [.en: "Off", .ar: "مطفي", .de: "Aus", .ckb: "ناچالاک", .kmr: "Neçalak"],
        .styleOffDetail: [.en: "No custom animations", .ar: "بلا حركات مخصّصة", .de: "Keine eigenen Animationen",
                          .ckb: "هیچ جووڵەیەکی تایبەت نییە", .kmr: "Tevgerên taybet tune"],
        .effectHero: [.en: "Hero transitions", .ar: "انتقالات Hero متّصلة", .de: "Hero-Übergänge",
                      .ckb: "گۆڕانی Hero بەستراو", .kmr: "Guherînên Hero yên girêdayî"],
        .effectHeroDetail: [.en: "Icons and tabs glide between screens", .ar: "الأيقونات والتبويبات تنزلق بين الشاشات",
                            .de: "Symbole und Tabs gleiten zwischen Ansichten", .ckb: "ئایکۆن و تابەکان لە نێوان شاشەکان دەخزێن",
                            .kmr: "Îkon û tab di nav dîmendan de dileqin"],
        .effectParallax: [.en: "Gyro parallax", .ar: "بارالاكس خفيف مع حركة الآيفون", .de: "Gyro-Parallaxe",
                          .ckb: "پارالاکسی گیرۆ", .kmr: "Paralaksa gîro"],
        .effectParallaxDetail: [.en: "Cards follow a light tilt of the phone", .ar: "البطاقات تتبع ميل الآيفون الخفيف",
                                .de: "Karten folgen der leichten Neigung des iPhones", .ckb: "کارتەکان بە شێوەیەکی سووک بە ئامێرەکە دەچن",
                                .kmr: "Kart li xwesteka sivik a telefonê diçin"],
        .effectLivingTouch: [.en: "Living touch", .ar: "لمسة حيّة", .de: "Lebendige Berührung",
                             .ckb: "دەستدانا زیندوو", .kmr: "Destdana zindî"],
        .effectLivingTouchDetail: [.en: "Tap ripple/glow and a progress-to-check morph", .ar: "موجة توهّج عند اللمس وتحوّل سلس من التقدّم لعلامة الصح",
                                   .de: "Tipp-Welle/-Glühen und Fortschritt-zu-Haken-Morph", .ckb: "شەپۆلی درەوشانەوە لە کاتی دەستدان و گۆڕانی نەرم لە پێشکەوتن بۆ نیشانەی چک",
                                   .kmr: "Pêla biriqînê li destdanê û guherîna nerm ji pêşkeftinê bo nîşana çek"],
        .effectPressReveal: [.en: "Press & reveal", .ar: "كبسة مطوّلة بتنفيخ البطاقة وضبابية الخلفية", .de: "Drücken & Enthüllen",
                             .ckb: "دەستدان و دەرکەوتن", .kmr: "Destdan û eşkerekirin"],
        .effectPressRevealDetail: [.en: "Long-press lifts the card with a soft backdrop blur", .ar: "الكبسة المطوّلة تنفّخ البطاقة مع ضبابية خفيفة للخلفية",
                                   .de: "Langes Drücken hebt die Karte mit weichem Hintergrund-Blur", .ckb: "دەستدانی درێژ کارتەکە بەرز دەکاتەوە لەگەڵ تەمومژێکی نەرمی پاشبنەما",
                                   .kmr: "Destdana dirêj kartê bilind dike bi tîrêja nerm a paşmayî"],
        .effectAmbientHarbor: [.en: "Ambient harbor", .ar: "تدرّج مرسى الحيّ", .de: "Lebendiger Hafen",
                               .ckb: "بەندەری زیندوو", .kmr: "Lîmana zindî"],
        .effectAmbientHarborDetail: [.en: "Soft moving harbor glow while installing; pauses when idle", .ar: "توهّج مرسى خفيف متحرّك وقت التثبيت، وبيوقف لما ما في شي شغّال",
                                     .de: "Sanftes bewegtes Hafen-Leuchten beim Installieren; pausiert im Leerlauf", .ckb: "درەوشانەوەی نەرمی بەندەر لە کاتی دامەزراندن؛ لە بێکاری ڕادەوەستێت",
                                     .kmr: "Biriqîna nerm a lîmanê dema sazkirinê; dema betal e disekine"],
    ]

    /// The text for `key` in `lang`, English when a language is missing.
    static func t(_ key: MirsaMotionStringKey, _ lang: MirsaMotionLanguage) -> String {
        table[key]?[lang] ?? table[key]?[.en] ?? key.rawValue
    }

    static func has(_ key: MirsaMotionStringKey, _ lang: MirsaMotionLanguage) -> Bool {
        guard let s = table[key]?[lang] else { return false }
        return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
