import XCTest
import Foundation
@testable import Mirsa

/// AR/DE 3.6.1 localization pack: German for existing Arabic call sites, and Arabic/German
/// for strings that were still hard-coded in English.
final class GermanLocalization361Tests: XCTestCase {
    private func withLanguage(_ language: AppLanguage, _ body: () -> Void) {
        let old = AppLanguageStore.shared.current
        defer { AppLanguageStore.shared.set(old) }
        AppLanguageStore.shared.set(language)
        body()
    }

    func testGermanLookupThroughPersonalEditorAndPickerHelpers() {
        withLanguage(.german) {
            // personalText and editorText both resolve through MirsaTr.pick -> deByEnglish.
            XCTAssertEqual(personalText("Return to Mirsa and try again.", "ارجع لمرسى وجرب من جديد."),
                           "Kehre zu Mirsa zurück und versuch es erneut.")
            XCTAssertEqual(personalText("Enabling container JIT", "تفعيل JIT للحاوية"),
                           "Container-JIT wird aktiviert")
            XCTAssertEqual(MirsaTr.pick("Save IPA edits", "احفظ تعديلات التطبيق"), "IPA-Änderungen speichern")
            XCTAssertEqual(MirsaTr.pick("Edit IPA", "تعديل التطبيق"), "IPA bearbeiten")
        }
        withLanguage(.arabic) {
            XCTAssertEqual(personalText("Return to Mirsa and try again.", "ارجع لمرسى وجرب من جديد."),
                           "ارجع لمرسى وجرب من جديد.")
            XCTAssertEqual(MirsaTr.pick("Save IPA edits", "احفظ تعديلات التطبيق"), "احفظ تعديلات التطبيق")
        }
    }

    func testNewlyWiredStringsResolveInArabicAndGerman() {
        withLanguage(.german) {
            XCTAssertEqual(tr("Team ID: ", "معرّف الفريق: "), "Team-ID: ")
            XCTAssertEqual(tr("Activity Log", "سجل النشاط"), "Aktivitätsprotokoll")
            XCTAssertEqual(tr("Delete pairing session?", "حذف جلسة الاقتران؟"), "Pairing-Sitzung löschen?")
            // Already present in deByEnglish before 3.6.1; the call site now uses it.
            XCTAssertEqual(tr("Couldn't Load Photo", "ما قدرت أحمّل الصورة"), "Foto konnte nicht geladen werden")
            XCTAssertEqual(tr("Copied!", "اننسخ!"), "Kopiert!")
        }
        withLanguage(.arabic) {
            XCTAssertEqual(tr("Team ID: ", "معرّف الفريق: "), "معرّف الفريق: ")
            XCTAssertEqual(tr("Activity Log", "سجل النشاط"), "سجل النشاط")
            XCTAssertEqual(tr("Delete pairing session?", "حذف جلسة الاقتران؟"), "حذف جلسة الاقتران؟")
            XCTAssertEqual(tr("Copied!", "اننسخ!"), "اننسخ!")
        }
    }

    func testStoreTextUsesItsExplicitGermanParameter() {
        let english = "Mac downloads are not supported yet"
        let arabic = "تنزيل تطبيقات Mac مو مدعوم لسه"
        let german = "Mac-Downloads werden noch nicht unterstützt"
        withLanguage(.german) {
            XCTAssertEqual(storeText(english, arabic, de: german, ckb: "ckb", kmr: "kmr"), german)
        }
        withLanguage(.arabic) {
            XCTAssertEqual(storeText(english, arabic, de: german, ckb: "ckb", kmr: "kmr"), arabic)
        }
    }

    func testUploadStalledMessageHasGermanTemplate() {
        let english = "Upload stalled during %@. No progress for 45 seconds. Try again."
        let arabic = "توقف الرفع بمرحلة %@. ما صار تقدم خلال 45 ثانية. جرب مرة تانية."
        XCTAssertEqual(MirsaTr.deByEnglish[english],
                       "Der Upload hängt bei %@. Seit 45 Sekunden kein Fortschritt. Versuch es erneut.")
        withLanguage(.german) {
            XCTAssertEqual(String(format: personalText(english, arabic), "oracle"),
                           "Der Upload hängt bei oracle. Seit 45 Sekunden kein Fortschritt. Versuch es erneut.")
        }
        withLanguage(.english) {
            XCTAssertEqual(String(format: personalText(english, arabic), "oracle"),
                           "Upload stalled during oracle. No progress for 45 seconds. Try again.")
        }
        withLanguage(.arabic) {
            XCTAssertEqual(String(format: personalText(english, arabic), "oracle"),
                           "توقف الرفع بمرحلة oracle. ما صار تقدم خلال 45 ثانية. جرب مرة تانية.")
        }
    }
}
