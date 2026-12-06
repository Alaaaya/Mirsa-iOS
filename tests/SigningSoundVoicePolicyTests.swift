import XCTest
@testable import Mirsa

final class SigningSoundVoicePolicyTests: XCTestCase {
    typealias Voice = SigningSoundVoicePolicy.Voice
    private let fixture = [
        Voice(id: "basic-en", name: "Amy", language: "en-US", quality: 0),
        Voice(id: "enhanced-en", name: "Zoe", language: "en-GB", quality: 1),
        Voice(id: "premium-en-z", name: "Zoe", language: "en-AU", quality: 2),
        Voice(id: "premium-en-a2", name: "Alex", language: "en-US", quality: 2),
        Voice(id: "premium-en-a1", name: "Alex", language: "en-US", quality: 2),
        Voice(id: "ar", name: "Arabic", language: "ar-SA", quality: 1),
        Voice(id: "ku", name: "Kurmanji", language: "ku-TR", quality: 0),
        Voice(id: "ckb", name: "Sorani", language: "ckb-IQ", quality: 0)
    ]

    func testInstalledNamesNeverBecomeProviderNamesOrExposeIdentifiers() {
        let fallbacks = ["iOS voice", "صوت iOS", "iOS-Stimme", "Dengê iOS", "دەنگی iOS"]
        for fallback in fallbacks {
            for unsafe in ["Kat", " KAT ", "Kát", "Ｋａｔ", "Kat (ar-SA)", "com.apple.voice.example", "", "bad\nname", String(repeating: "a", count: 81)] {
                XCTAssertEqual(SigningSoundVoicePolicy.systemDisplayName(unsafe, identifier: "com.apple.voice.example", fallback: fallback), fallback)
            }
            XCTAssertEqual(SigningSoundVoicePolicy.systemDisplayName("Maged", identifier: "system-fixture", fallback: fallback), "Maged")
            XCTAssertEqual(SigningSoundVoicePolicy.systemDisplayName("metadata", identifier: "metadata", fallback: fallback), fallback)
        }
    }

    func testAllMatchingVoicesOrderedByQualityAndStableTies() {
        let expected = ["premium-en-a1", "premium-en-a2", "premium-en-z", "enhanced-en", "basic-en"]
        XCTAssertEqual(SigningSoundVoicePolicy.voices(fixture, language: "en").map(\.id), expected)
        XCTAssertEqual(SigningSoundVoicePolicy.voices(Array(fixture.reversed()), language: "en-GB").map(\.id), expected)
        XCTAssertEqual(SigningSoundVoicePolicy.selected(fixture, language: "en", remembered: nil)?.id, "premium-en-a1")
    }

    func testLanguageAliasesAndStrictIsolation() {
        for code in ["ku", "ku-TR", "ku_Latn_TR", "kmr", "kmr-TR", "kur"] {
            XCTAssertEqual(SigningSoundVoicePolicy.language(code), "kmr")
            XCTAssertEqual(SigningSoundVoicePolicy.voices(fixture, language: code).map(\.id), ["ku"])
        }
        for code in ["ckb", "ckb-IQ", "ku-Arab-IQ"] {
            XCTAssertEqual(SigningSoundVoicePolicy.language(code), "ckb")
            XCTAssertEqual(SigningSoundVoicePolicy.voices(fixture, language: code).map(\.id), ["ckb"])
        }
        XCTAssertEqual(SigningSoundVoicePolicy.language("ARA_sa"), "ar")
        XCTAssertEqual(SigningSoundVoicePolicy.language("deu-DE"), "de")
        XCTAssertTrue(SigningSoundVoicePolicy.voices(fixture, language: "tr").isEmpty)
        XCTAssertNil(SigningSoundVoicePolicy.selected(fixture, language: "fr", remembered: "basic-en"))
    }

    func testRestoresOnlyStillInstalledMatchingPreferenceOtherwiseBest() {
        XCTAssertEqual(SigningSoundVoicePolicy.selected(fixture, language: "en", remembered: "basic-en")?.id, "basic-en")
        XCTAssertEqual(SigningSoundVoicePolicy.selected(fixture, language: "en", remembered: "removed")?.id, "premium-en-a1")
        XCTAssertEqual(SigningSoundVoicePolicy.selected(fixture, language: "ar", remembered: "basic-en")?.id, "ar")
    }

    func testUserDefaultsRoundTripPerLanguageAndRejectsWrongLanguage() throws {
        let suite = "Mirsa.SoundVoice.Test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        SigningSoundVoicePolicy.remember("basic-en", available: fixture, language: "en-US", defaults: defaults)
        SigningSoundVoicePolicy.remember("ar", available: fixture, language: "ar", defaults: defaults)
        SigningSoundVoicePolicy.remember("basic-en", available: fixture, language: "ar", defaults: defaults)
        XCTAssertEqual(SigningSoundVoicePolicy.selected(fixture, language: "en-GB", defaults: defaults)?.id, "basic-en")
        XCTAssertEqual(SigningSoundVoicePolicy.selected(fixture, language: "ar-SA", defaults: defaults)?.id, "ar")
        SigningSoundVoicePolicy.remember("ku", available: fixture, language: "ku", defaults: defaults)
        XCTAssertEqual(SigningSoundVoicePolicy.selected(fixture, language: "kmr-TR", defaults: defaults)?.id, "ku")
        let removed = fixture.filter { $0.id != "basic-en" }
        XCTAssertEqual(SigningSoundVoicePolicy.selected(removed, language: "en", defaults: defaults)?.id, "premium-en-a1")
    }

    func testConfidentTextLanguageOverridesUIButAmbiguousAndBlankFallBack() {
        XCTAssertEqual(SigningSoundVoicePolicy.textLanguage("This is a complete English sentence.", fallback: "ar", hypotheses: ["en": 0.99]), "en")
        XCTAssertEqual(SigningSoundVoicePolicy.textLanguage("Das ist ein vollständiger deutscher Satz.", fallback: "en", hypotheses: ["de": 0.95, "en": 0.02]), "de")
        XCTAssertEqual(SigningSoundVoicePolicy.textLanguage("هذا نص عربي واضح وطويل", fallback: "de", hypotheses: ["ar": 0.99]), "ar")
        XCTAssertEqual(SigningSoundVoicePolicy.textLanguage("Name", fallback: "ckb", hypotheses: ["en": 0.52, "de": 0.48]), "ckb")
        XCTAssertEqual(SigningSoundVoicePolicy.textLanguage("", fallback: "ku", hypotheses: ["en": 1]), "kmr")
        XCTAssertEqual(SigningSoundVoicePolicy.textLanguage("123 .!", fallback: "ar", hypotheses: ["en": 1]), "ar")
        XCTAssertEqual(SigningSoundVoicePolicy.textLanguage("Hi", fallback: "de", hypotheses: ["en": 1]), "de")
        XCTAssertEqual(SigningSoundVoicePolicy.textLanguage("some sample text", fallback: "ar", hypotheses: ["und": 1]), "ar")
        // Confident unsupported language must NOT pick an unrelated installed fallback.
        let language = SigningSoundVoicePolicy.textLanguage("Bonjour tout le monde", fallback: "ar", hypotheses: ["fr": 0.99])
        XCTAssertEqual(language, "fr")
        XCTAssertNil(SigningSoundVoicePolicy.selected(fixture, language: language, remembered: nil))
    }

    #if canImport(UIKit)
    @MainActor func testAppleRecognizerAndInstalledVoiceValidation() {
        XCTAssertEqual(SigningSoundSpeech.textLanguage("This is a long English sentence about choosing a voice for reading aloud."), "en")
        XCTAssertEqual(SigningSoundSpeech.textLanguage("Dies ist ein langer deutscher Satz über eine Stimme zum Vorlesen von Texten."), "de")
        XCTAssertEqual(SigningSoundSpeech.textLanguage("هذه جملة عربية طويلة لاختبار اختيار لغة النص وقراءة الكلمات بصوت واضح"), "ar")
        XCTAssertNil(SigningSoundSpeech.validatedVoice(identifier: "not-installed", text: "This is an English sentence."))
        for voice in SigningSoundSpeech.availableVoices() where SigningSoundVoicePolicy.language(voice.language) != "en" {
            XCTAssertNil(SigningSoundSpeech.validatedVoice(identifier: voice.id, text: "This is an English sentence about the weather today."))
        }
    }
    #endif
}
