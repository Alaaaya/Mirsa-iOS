import Foundation
import XCTest
#if canImport(Mirsa)
@testable import Mirsa
#endif

/// Pure-logic tests for Mirsa Motion (ios-app/Apps/MirsaMotionCore.swift).
/// Runs hosted in MirsaTests and portably (Linux swiftc + XCTest) via scripts/test-motion.py.
final class MirsaMotionTests: XCTestCase {
    // MARK: 1 primary style: default + stored value resolution

    func testStyleDefaultsToAppleSoftAndResolvesStoredValues() {
        XCTAssertEqual(MirsaMotionStyle.default, .appleSoft)
        XCTAssertEqual(MirsaMotionStyle.allCases.count, 7)
        XCTAssertEqual(MirsaMotionStyle.resolve(raw: nil), .appleSoft)
        XCTAssertEqual(MirsaMotionStyle.resolve(raw: ""), .appleSoft)
        XCTAssertEqual(MirsaMotionStyle.resolve(raw: "unknown-style"), .appleSoft)
        for style in MirsaMotionStyle.allCases {
            XCTAssertEqual(MirsaMotionStyle.resolve(raw: style.rawValue), style, style.rawValue)
            XCTAssertEqual(style.id, style.rawValue)
        }
        XCTAssertTrue(MirsaMotionStyle.off.isOff)
        XCTAssertFalse(MirsaMotionStyle.appleSoft.isOff)
        XCTAssertEqual(MirsaMotionStyle.physics.effective(reduceMotion: false), .physics)
        XCTAssertEqual(MirsaMotionStyle.physics.effective(reduceMotion: true), .off)
        XCTAssertEqual(MirsaMotionKeys.style, "mirsa.motion.style")
        XCTAssertEqual(MirsaMotionKeys.effects, "mirsa.motion.effects")
    }

    // MARK: 2 add-on effects: all off by default, multi-select encode/decode

    func testEffectsDefaultOffAndMultiSelectEncodeDecode() {
        XCTAssertTrue(MirsaMotionEffects.defaultSet.isEmpty)
        XCTAssertEqual(MirsaMotionEffects.resolve(raw: nil), .defaultSet)
        XCTAssertEqual(MirsaMotionEffects.resolve(raw: ""), .defaultSet)
        XCTAssertEqual(MirsaMotionEffects.resolve(raw: "nope,also-nope"), .defaultSet)
        XCTAssertEqual(MirsaMotionEffects.all.encoded.split(separator: ",").count, 5)
        XCTAssertEqual(MirsaMotionEffects.ordered.count, 5)
        XCTAssertEqual(Set(MirsaMotionEffects.ordered.map(\.token)).count, 5)
        XCTAssertEqual(MirsaMotionEffects.all.encoded, "hero,parallax,touch,reveal,harbor")
        XCTAssertEqual(MirsaMotionEffects.resolve(raw: "touch,hero"), [.heroTransitions, .livingTouch])
        XCTAssertEqual(MirsaMotionEffects.resolve(raw: " hero , harbor , junk "), [.heroTransitions, .ambientHarbor])
        for token in MirsaMotionEffects.ordered.map(\.token) where !token.isEmpty {
            // A single token round-trips through the stored string.
            let single = MirsaMotionEffects(token: token)
            XCTAssertEqual(single.encoded, token)
            XCTAssertEqual(MirsaMotionEffects.resolve(raw: token), single)
        }
        // Turning one effect on/off never affects the others, and none is allowed.
        var current = MirsaMotionEffects.defaultSet
        current = MirsaMotionEffects.updated(current, option: .gyroParallax, on: true)
        current = MirsaMotionEffects.updated(current, option: .ambientHarbor, on: true)
        XCTAssertEqual(current, [.gyroParallax, .ambientHarbor])
        current = MirsaMotionEffects.updated(current, option: .gyroParallax, on: false)
        XCTAssertEqual(current, [.ambientHarbor])
        current = MirsaMotionEffects.updated(current, option: .ambientHarbor, on: false)
        XCTAssertTrue(current.isEmpty)
        XCTAssertEqual(MirsaMotionEffects(token: "junk"), [])
    }

    // MARK: 3 persistence through UserDefaults

    func testStorePersistsStyleAndEffectsInUserDefaults() {
        let suite = "mirsa.motion.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("UserDefaults suite unavailable")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        var store = MirsaMotionStore(defaults: defaults)
        // Fresh install: Apple Soft and no add-on effects.
        XCTAssertEqual(store.style, .appleSoft)
        XCTAssertTrue(store.effects.isEmpty)
        XCTAssertEqual(store.config, MirsaMotionConfig.defaults)

        store.style = .deckPhysics
        store.effects = [.livingTouch, .ambientHarbor]
        XCTAssertEqual(defaults.string(forKey: MirsaMotionKeys.style), "deckPhysics")
        XCTAssertEqual(defaults.string(forKey: MirsaMotionKeys.effects), "touch,harbor")
        // A fresh store reading the same defaults sees the same choices.
        var reread = MirsaMotionStore(defaults: defaults)
        XCTAssertEqual(reread.style, .deckPhysics)
        XCTAssertEqual(reread.effects, [.livingTouch, .ambientHarbor])
        // Unknown stored values fall back safely.
        defaults.set("garbage", forKey: MirsaMotionKeys.style)
        defaults.set("garbage", forKey: MirsaMotionKeys.effects)
        XCTAssertEqual(reread.style, .appleSoft)
        XCTAssertTrue(reread.effects.isEmpty)
        // Clearing add-on effects is persisted as an empty string, not the default set.
        reread.effects = .defaultSet
        XCTAssertEqual(defaults.string(forKey: MirsaMotionKeys.effects), "")
        XCTAssertTrue(MirsaMotionStore(defaults: defaults).effects.isEmpty)
        reread.config = MirsaMotionConfig(style: .snappy, effects: [.heroTransitions])
        XCTAssertEqual(MirsaMotionStore(defaults: defaults).style, .snappy)
        XCTAssertEqual(MirsaMotionStore(defaults: defaults).effects, [.heroTransitions])
    }

    // MARK: 4 Codable round trip

    func testConfigCodableRoundTripAndUnknownFallback() throws {
        let config = MirsaMotionConfig(style: .liquidGlass, effects: [.heroTransitions, .pressReveal])
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(MirsaMotionConfig.self, from: data)
        XCTAssertEqual(decoded, config)
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("liquidGlass"))
        XCTAssertTrue(json.contains("hero,reveal"))

        let unknown = Data("{\"style\":\"nope\",\"effects\":\"nope\"}".utf8)
        let fallback = try JSONDecoder().decode(MirsaMotionConfig.self, from: unknown)
        XCTAssertEqual(fallback, MirsaMotionConfig.defaults)
        let empty = try JSONDecoder().decode(MirsaMotionConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, MirsaMotionConfig.defaults)
        // Single-value style Codable still round-trips.
        let styleData = try JSONEncoder().encode(MirsaMotionStyle.physics)
        XCTAssertEqual(try JSONDecoder().decode(MirsaMotionStyle.self, from: styleData), .physics)
    }

    // MARK: 5 curve / duration mapping

    func testCurveMappingForEveryStyleAndRole() {
        // Apple Soft keeps a spring for every role with positive response and bounded damping.
        for role in MirsaMotionRole.allCases {
            guard case .spring(let response, let damping) = MirsaMotionPlan.curve(role: role, style: .appleSoft, reduceMotion: false) else {
                XCTFail("appleSoft should map to a spring for \(role)")
                continue
            }
            XCTAssertGreaterThan(response, 0)
            XCTAssertLessThanOrEqual(response, 1)
            XCTAssertGreaterThan(damping, 0.5)
            XCTAssertLessThanOrEqual(damping, 1)
        }
        // Snappy: short response, zero bounce.
        if case .spring(let response, let damping) = MirsaMotionPlan.curve(role: .select, style: .snappy, reduceMotion: false) {
            XCTAssertLessThanOrEqual(response, 0.2)
            XCTAssertEqual(damping, 1.0, accuracy: 0.0001)
        } else { XCTFail("snappy should be a spring") }
        // Dynamic: bouncier and quicker than Apple Soft.
        if case .spring(let dResponse, let dDamping) = MirsaMotionPlan.curve(role: .appear, style: .dynamic, reduceMotion: false),
           case .spring(let aResponse, let aDamping) = MirsaMotionPlan.curve(role: .appear, style: .appleSoft, reduceMotion: false) {
            XCTAssertLessThan(dDamping, aDamping)
            XCTAssertLessThan(dResponse, aResponse)
        } else { XCTFail("dynamic/appleSoft should be springs") }
        // Physics: the most rebounding spring.
        if case .spring(_, let pDamping) = MirsaMotionPlan.curve(role: .press, style: .physics, reduceMotion: false),
           case .spring(_, let aDamping) = MirsaMotionPlan.curve(role: .press, style: .appleSoft, reduceMotion: false) {
            XCTAssertLessThan(pDamping, aDamping)
        } else { XCTFail("physics should be a spring") }
        // Press is faster than appear/select for every non-off style.
        for style in MirsaMotionStyle.allCases where !style.isOff {
            if case .spring(let press, _) = MirsaMotionPlan.curve(role: .press, style: style, reduceMotion: false),
               case .spring(let appear, _) = MirsaMotionPlan.curve(role: .appear, style: style, reduceMotion: false) {
                XCTAssertLessThan(press, appear, style.rawValue)
            } else { XCTFail("\(style) should map to springs") }
        }
        // Liquid Glass is the slowest, most fluid spring.
        if case .spring(let lResponse, _) = MirsaMotionPlan.curve(role: .appear, style: .liquidGlass, reduceMotion: false),
           case .spring(let aResponse, _) = MirsaMotionPlan.curve(role: .appear, style: .appleSoft, reduceMotion: false) {
            XCTAssertGreaterThan(lResponse, aResponse)
        } else { XCTFail("liquidGlass should be a spring") }
        // Off: every role lands instantly with no animation.
        for role in MirsaMotionRole.allCases {
            XCTAssertEqual(MirsaMotionPlan.curve(role: role, style: .off, reduceMotion: false), .instant, role.rawValue)
        }
        XCTAssertNil(MirsaMotionPlan.curve(role: .press, style: .off, reduceMotion: false).animationValue)
    }

    // MARK: 6 Reduce Motion override

    func testReduceMotionCollapsesCurveEffectsAndPresets() {
        XCTAssertEqual(MirsaMotionPlan.reducedDuration, 0.15, accuracy: 0.0001)
        // Every style and role collapses to the same short fade, never a spring or instant snap.
        for style in MirsaMotionStyle.allCases {
            for role in MirsaMotionRole.allCases {
                XCTAssertEqual(MirsaMotionPlan.curve(role: role, style: style, reduceMotion: true),
                               .ease(duration: MirsaMotionPlan.reducedDuration), "\(style) \(role)")
            }
            XCTAssertEqual(MirsaMotionPlan.preset(style: style, reduceMotion: true), MirsaMotionStyle.off.preset)
            XCTAssertEqual(MirsaMotionPlan.pressScaleFactor(style: style, reduceMotion: true), 1.0)
            XCTAssertFalse(MirsaMotionPlan.usesZoom(style: style, reduceMotion: true))
        }
        // Loops pause and hero transitions collapse; touch + reveal stay as minimal fades.
        let all = MirsaMotionEffects.all
        let reduced = MirsaMotionEffects.effective(all, reduceMotion: true)
        XCTAssertFalse(reduced.contains(.gyroParallax))
        XCTAssertFalse(reduced.contains(.ambientHarbor))
        XCTAssertFalse(reduced.contains(.heroTransitions))
        XCTAssertTrue(reduced.contains(.livingTouch))
        XCTAssertTrue(reduced.contains(.pressReveal))
        XCTAssertFalse(MirsaMotionEffects.has(all, .gyroParallax, reduceMotion: true))
        XCTAssertFalse(MirsaMotionEffects.has(all, .ambientHarbor, reduceMotion: true))
        XCTAssertFalse(MirsaMotionEffects.has(all, .heroTransitions, reduceMotion: true))
        XCTAssertTrue(MirsaMotionEffects.has(all, .livingTouch, reduceMotion: true))
        // With Reduce Motion off the same set runs untouched.
        XCTAssertEqual(MirsaMotionEffects.effective(all, reduceMotion: false), all)
        XCTAssertTrue(MirsaMotionEffects.has(all, .ambientHarbor, reduceMotion: false))
        XCTAssertEqual(MirsaMotionEffects.loopEffects, [.gyroParallax, .ambientHarbor])
        XCTAssertEqual(MirsaMotionEffects.transitionEffects, [.heroTransitions])
    }

    // MARK: 7 preset ranges and distinguishing traits

    func testPresetsStayInRangeAndDistinguishStyles() {
        for style in MirsaMotionStyle.allCases {
            let p = style.preset
            XCTAssertGreaterThan(p.response, 0, style.rawValue)
            XCTAssertLessThanOrEqual(p.response, 1, style.rawValue)
            XCTAssertGreaterThan(p.damping, 0, style.rawValue)
            XCTAssertLessThanOrEqual(p.damping, 1, style.rawValue)
            XCTAssertGreaterThan(p.pressScale, 0.85, style.rawValue)
            XCTAssertLessThanOrEqual(p.pressScale, 1, style.rawValue)
            XCTAssertGreaterThanOrEqual(p.appearOffset, 0, style.rawValue)
            XCTAssertGreaterThan(p.appearScale, 0, style.rawValue)
            XCTAssertLessThanOrEqual(p.appearScale, 1, style.rawValue)
            XCTAssertGreaterThanOrEqual(p.blur, 0, style.rawValue)
            XCTAssertGreaterThanOrEqual(p.stagger, 0, style.rawValue)
            XCTAssertGreaterThanOrEqual(p.tiltDegrees, 0, style.rawValue)
            XCTAssertGreaterThanOrEqual(p.liftScale, 1, style.rawValue)
            XCTAssertGreaterThanOrEqual(p.deckLayers, 1, style.rawValue)
            XCTAssertGreaterThan(p.deckShadow, 0, style.rawValue)
            XCTAssertEqual(p.isInstant, style == .off, style.rawValue)
            XCTAssertFalse(p.usesZoom && p.isInstant, style.rawValue)
        }
        // Off: nothing moves, nothing scales, no bounce.
        let off = MirsaMotionStyle.off.preset
        XCTAssertTrue(off.isInstant)
        XCTAssertEqual(off.pressScale, 1.0)
        XCTAssertEqual(off.appearOffset, 0)
        XCTAssertEqual(off.stagger, 0)
        XCTAssertFalse(off.usesZoom)
        // Distinctive traits land on the right styles only.
        XCTAssertTrue(MirsaMotionStyle.liquidGlass.preset.sheen)
        XCTAssertEqual(MirsaMotionStyle.allCases.filter { $0.preset.sheen }, [.liquidGlass])
        XCTAssertTrue(MirsaMotionStyle.dynamic.preset.symbolBounce)
        XCTAssertEqual(MirsaMotionStyle.allCases.filter { $0.preset.symbolBounce }, [.dynamic])
        XCTAssertGreaterThan(MirsaMotionStyle.dynamic.preset.stagger, MirsaMotionStyle.appleSoft.preset.stagger)
        XCTAssertGreaterThan(MirsaMotionStyle.physics.preset.tiltDegrees, 0)
        XCTAssertEqual(MirsaMotionStyle.deckPhysics.preset.deckLayers, 3)
        XCTAssertGreaterThan(MirsaMotionStyle.deckPhysics.preset.deckShadow, MirsaMotionStyle.appleSoft.preset.deckShadow)
        XCTAssertFalse(MirsaMotionStyle.snappy.preset.usesZoom)
        XCTAssertTrue(MirsaMotionStyle.appleSoft.preset.usesZoom)
        XCTAssertEqual(MirsaMotionPlan.pressScaleFactor(style: .appleSoft, reduceMotion: false), 1.0, accuracy: 0.0001)
        XCTAssertLessThan(MirsaMotionPlan.pressScaleFactor(style: .physics, reduceMotion: false), 1.0)
        XCTAssertTrue(MirsaMotionPlan.usesZoom(style: .dynamic, reduceMotion: false))
        XCTAssertFalse(MirsaMotionPlan.usesZoom(style: .off, reduceMotion: false))
    }

    // MARK: 8 gyro parallax normalisation

    func testParallaxNormalisationClampsAndFallsBackToZero() {
        XCTAssertEqual(MirsaParallax.normalized(roll: 0, pitch: 0), .zero)
        let tilted = MirsaParallax.normalized(roll: 0.3, pitch: 0.3, limit: 0.6)
        XCTAssertEqual(tilted.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(tilted.y, -0.5, accuracy: 0.0001)
        // A small pitch tilts the card downward (positive y offset).
        XCTAssertGreaterThan(MirsaParallax.normalized(roll: 0, pitch: -0.3).y, 0)
        // Past the limit the value locks to the edge.
        XCTAssertEqual(MirsaParallax.normalized(roll: 9, pitch: -9).x, 1)
        XCTAssertEqual(MirsaParallax.normalized(roll: 9, pitch: -9).y, 1)
        XCTAssertEqual(MirsaParallax.normalized(roll: -9, pitch: 9).x, -1)
        XCTAssertEqual(MirsaParallax.normalized(roll: -9, pitch: 9).y, -1)
        // Non-finite input (sensor glitch / Simulator) never moves the card.
        XCTAssertEqual(MirsaParallax.normalized(roll: .nan, pitch: .infinity), .zero)
        XCTAssertEqual(MirsaParallax.normalized(roll: 1, pitch: 1, limit: 0), MirsaMotionPoint(x: 1, y: -1))
    }

    // MARK: 9 progress → checkmark morph

    func testProgressToCheckThresholdsAndRingTrim() {
        XCTAssertFalse(MirsaMotionProgress.isComplete(nil))
        XCTAssertFalse(MirsaMotionProgress.isComplete(0))
        XCTAssertFalse(MirsaMotionProgress.isComplete(0.5))
        XCTAssertFalse(MirsaMotionProgress.isComplete(0.998))
        XCTAssertTrue(MirsaMotionProgress.isComplete(0.999))
        XCTAssertTrue(MirsaMotionProgress.isComplete(1))
        XCTAssertTrue(MirsaMotionProgress.isComplete(1.4))
        XCTAssertFalse(MirsaMotionProgress.isComplete(.nan))
        XCTAssertEqual(MirsaMotionProgress.ringTrim(nil), 0.35)
        XCTAssertEqual(MirsaMotionProgress.ringTrim(-1), 0)
        XCTAssertEqual(MirsaMotionProgress.ringTrim(0.42), 0.42)
        XCTAssertEqual(MirsaMotionProgress.ringTrim(3), 1)
        XCTAssertEqual(MirsaMotionProgress.ringTrim(.nan), 0.35)
        XCTAssertEqual(MirsaMotionProgress.completionThreshold, 0.999)
    }

    // MARK: 10 localization: all five languages for every key

    func testLocalizationAllFiveLanguagesForEveryKey() {
        XCTAssertEqual(Set(MirsaMotionLanguage.allCases.map(\.rawValue)), ["ar", "en", "de", "ckb", "kmr"])
        XCTAssertEqual(MirsaMotionLanguage.from(nil), .ar)
        XCTAssertEqual(MirsaMotionLanguage.from("garbage"), .ar)
        XCTAssertEqual(MirsaMotionLanguage.from("en"), .en)
        XCTAssertTrue(MirsaMotionLanguage.ar.isRTL)
        XCTAssertTrue(MirsaMotionLanguage.ckb.isRTL)
        XCTAssertFalse(MirsaMotionLanguage.en.isRTL)
        XCTAssertFalse(MirsaMotionLanguage.de.isRTL)
        XCTAssertFalse(MirsaMotionLanguage.kmr.isRTL)
        var seen = Set<String>()
        for key in MirsaMotionStringKey.allCases {
            seen.insert(key.rawValue)
            for lang in MirsaMotionLanguage.allCases {
                let text = MirsaMotionStrings.t(key, lang)
                XCTAssertTrue(MirsaMotionStrings.has(key, lang), "\(key.rawValue) \(lang.rawValue)")
                XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(key.rawValue) \(lang.rawValue)")
                XCTAssertNotEqual(text, key.rawValue, "\(key.rawValue) \(lang.rawValue) fell back to the key")
            }
            let arabic = MirsaMotionStrings.t(key, .ar)
            let hasArabicLetter = arabic.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
            XCTAssertTrue(hasArabicLetter, "\(key.rawValue) ar is not Arabic")
        }
        XCTAssertEqual(seen.count, MirsaMotionStringKey.allCases.count)
        // Every style and effect points at a real title and detail key.
        for style in MirsaMotionStyle.allCases {
            XCTAssertTrue(MirsaMotionStringKey.allCases.contains(style.titleKey))
            XCTAssertTrue(MirsaMotionStringKey.allCases.contains(style.detailKey))
            XCTAssertFalse(style.symbol.isEmpty)
        }
        for effect in MirsaMotionEffects.ordered {
            XCTAssertTrue(MirsaMotionStringKey.allCases.contains(effect.titleKey))
            XCTAssertTrue(MirsaMotionStringKey.allCases.contains(effect.detailKey))
            XCTAssertFalse(effect.symbol.isEmpty)
        }
    }
}

private extension MirsaMotionCurve {
    /// Mirrors the UI layer: nil animation means "instant".
    var animationValue: String? {
        switch self {
        case .instant: return nil
        case .ease: return "ease"
        case .spring: return "spring"
        }
    }
}
