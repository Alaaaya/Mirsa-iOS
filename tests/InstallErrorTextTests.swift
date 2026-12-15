import XCTest
@testable import Mirsa

final class InstallErrorTextTests: XCTestCase {
    func testApple9401ExplainsFreshTeamSuffixWithoutRenamingUpdates() {
        let raw = "Signing failed: Apple response resultCode 9401";
        let ar = InstallErrorText.sanitize(raw, arabic: true)
        XCTAssertTrue(ar.contains("9401"))
        XCTAssertTrue(ar.contains("فريق"))
        XCTAssertTrue(ar.contains("لا تغيّر المعرّف"))
        XCTAssertEqual(InstallErrorText.sanitize(ar, arabic: true), ar)
        let en = InstallErrorText.sanitize(raw, arabic: false)
        XCTAssertTrue(en.contains("team suffix"))
        XCTAssertTrue(en.contains("keep the installed identifier"))
        XCTAssertFalse(InstallErrorText.sanitize("error 194010", arabic: false).contains("team suffix"))
    }

    func testSessionSaveFailuresAreLocalizedAndDoNotMasqueradeAsAppleAuthFailures() {
        for number in 1...21 {
            let code = String(format: "MSX%02d", number)
            let raw = "Developer session save failed [\(code)]"
            let ar = InstallErrorText.sanitize(raw, arabic: true)
            XCTAssertTrue(ar.contains("نجح تسجيل الدخول إلى Apple"))
            XCTAssertTrue(ar.contains(code))
            XCTAssertFalse(ar.contains("Developer session"))
            for language in ["ar", "en", "de", "kmr", "ckb"] {
                let localized = InstallErrorText.sanitize(raw, arabic: language == "ar", languageCode: language)
                XCTAssertTrue(localized.contains(code))
                XCTAssertEqual(InstallErrorText.sanitize(localized, arabic: language == "ar", languageCode: language), localized)
            }
        }
        XCTAssertNil(InstallErrorText.sessionSaveFailure("secret [MSX12]", languageCode: "ar"))
        XCTAssertNil(InstallErrorText.sessionSaveFailure("Developer session save failed [MSX99]", languageCode: "ar"))
        XCTAssertFalse(InstallErrorText.sanitize("Apple ID sign-in failed", arabic: true).contains("نجح تسجيل"))
    }

    func testIdentifierConflictPreservesReasonAndNeverSuggestsDeletingData() {
        let raw = "Install failed: MismatchedApplicationIdentifierEntitlement: installed app has a different application-identifier"
        for language in ["ar", "en", "de", "kmr", "ckb"] {
            let safe = InstallErrorText.sanitize(raw, arabic: language == "ar", languageCode: language)
            XCTAssertTrue(safe.contains("MismatchedApplicationIdentifierEntitlement"))
            XCTAssertEqual(InstallErrorText.sanitize(safe, arabic: language == "ar", languageCode: language), safe)
            let advice = InstallErrorText.nextStep(for: raw, arabic: language == "ar", languageCode: language)
            XCTAssertEqual(advice, InstallErrorText.identifierConflictMessage(languageCode: language))
            XCTAssertFalse(advice.contains("Delete"))
            XCTAssertFalse(advice.contains("احذف"))
            XCTAssertNotEqual(advice, safe)
        }
        let timeout = "OTA: no IPA request observed after 15 seconds"
        XCTAssertFalse(InstallErrorText.nextStep(for: timeout, arabic: false).contains("signing identity"))
    }

    func testOnlyExactChangedSelfBuildSuppressesInterruptedAlert() {
        XCTAssertTrue(InstallErrorText.completedSelfUpdate(expected: "476", previous: "472", current: "476"))
        XCTAssertFalse(InstallErrorText.completedSelfUpdate(expected: "476", previous: "476", current: "476"))
        XCTAssertFalse(InstallErrorText.completedSelfUpdate(expected: "476", previous: "472", current: "472"))
        XCTAssertFalse(InstallErrorText.completedSelfUpdate(expected: nil, previous: nil, current: "476"))
        XCTAssertFalse(InstallErrorText.completedSelfUpdate(expected: "", previous: "472", current: "476"))
    }
    func testNextStepMatchesRecordedCauseNotBlanketVPNAdvice() {
        for (cause, expected) in [("session expired 1100", "Apple ID"),
                                   ("RemoteXPC timed out", "LocalDevVPN"),
                                   ("maximum apps reached", "خانات"),
                                   ("provisioning failed", "شهادة"),
                                   ("cancelled", "انلغت"),
                                   ("unknown error 42", "انسخ السجل")] {
            XCTAssertTrue(InstallErrorText.nextStep(for: cause, arabic: true).contains(expected))
        }
        XCTAssertTrue(InstallErrorText.interrupted(arabic: true).contains("ممكن التحديث اكتمل"))
    }
    func testOnlyConfirmedSourceAbsenceSuggestsRedownload() {
        XCTAssertEqual(InstallErrorText.sanitize("MIRSA_SOURCE_IPA_MISSING", arabic: false),
                       "The original IPA is missing. Import the IPA again or download it from its link.")
        XCTAssertEqual(InstallErrorText.sanitize("MIRSA_SOURCE_IPA_MISSING", arabic: true),
                       "ملف التثبيت الأصلي مو موجود. استورد ملف الـIPA أو حمّله من الرابط من جديد.")
        let error = "Install failed: No such file or directory (os error 2)\n/Users/runner/.cargo/registry/src/isideload-0.5.2/src/sideload/install.rs:162"
        for arabic in [true, false] {
            let safe = InstallErrorText.sanitize(error, arabic: arabic)
            XCTAssertFalse(safe.contains("runner"))
            XCTAssertFalse(safe.contains("isideload"))
            XCTAssertFalse(safe.contains("Download"))
            XCTAssertFalse(safe.contains("نزّله"))
            XCTAssertTrue(safe.contains("os error 2"))
        }
    }
    func testPreparationAndOtherENOENTKeepTheirOwnStage() {
        let error = "Preparing app snapshot: No such file or directory (os error 2)"
        let en = InstallErrorText.sanitize(error, arabic: false)
        XCTAssertTrue(en.hasPrefix("Preparing app snapshot:"))
        XCTAssertFalse(en.contains("Download"))
        XCTAssertTrue(InstallErrorText.sanitize(error, arabic: true).contains("تجهيز نسخة التثبيت"))
    }
    func testPathRedactionPreservesUsefulCause() {
        let raw = "Signing failed: permission denied /home/kit/private/Test.app and /private/var/mobile/tmp/output"
        let safe = InstallErrorText.sanitize(raw, arabic: false)
        XCTAssertEqual(safe, "Signing failed: permission denied …/private/Test.app and …/tmp/output")
        XCTAssertFalse(safe.contains("/home/"))
        XCTAssertFalse(safe.contains("/private/var/"))
        XCTAssertEqual(InstallErrorText.sanitize(safe, arabic: false), safe)
    }
    func testPathSanitizationIsStableForRepeatedAccountErrorsInAllLanguages() {
        let cases = [
            "Session expired: /private/var/mobile/Containers/Data/account/session.json",
            "Signing failed: permission denied /home/kit/private/Test.app and /private/var/mobile/tmp/output",
            "Already redacted …/account/session.json",
            "Session expired: /session.json",
            "No session at /private/var/mobile/جلسة/session.json",
            "Request https://example.com/account/session.json failed"
        ]
        for language in ["ar", "en", "de", "kmr", "ckb"] {
            for raw in cases {
                let safe = InstallErrorText.sanitize(raw, arabic: language == "ar", languageCode: language)
                var repeated = safe
                for _ in 0..<100 {
                    repeated = InstallErrorText.sanitize(repeated, arabic: language == "ar", languageCode: language)
                }
                XCTAssertEqual(repeated, safe, "Sanitizer must not grow redacted paths: \(raw)")
                XCTAssertFalse(safe.contains("/private/var/"))
                XCTAssertFalse(safe.contains("/home/"))
            }
        }
    }
    func testOtherInstallCausesRemainUseful() {
        let raw = "Install failed: provisioning profile expired (0xe8008015)"
        XCTAssertEqual(InstallErrorText.sanitize(raw, arabic: false), raw)
    }
}
