import Foundation
import XCTest
@testable import Mirsa

final class InstallIdentityDiagnostics43Tests: XCTestCase {
    private func record(_ fields: [String: String]) -> String {
        record("MIRSA_IDENTITY43|", fields)
    }
    private func record(_ prefix: String, _ fields: [String: String]) -> String {
        prefix + String(data: try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]), encoding: .utf8)!
    }

    func testObservedIdentitySurvivesAllRepeatedDiagnosticBoundaries() {
        let raw = record(["bundleIdentity": "org.example.fixture",
                          "oldAppIdentity": "LEGACYPFX.org.example.fixture",
                          "newAppIdentity": "LEGACYPFX.org.example.fixture",
                          "oldSigningTeam": "ACTUALTEAM",
                          "newSigningTeam": "ACTUALTEAM",
                          "decision": "observedMatch",
                          "keychainGroups": "unchanged", "applicationGroups": "unknown"])
        var safe = raw
        for _ in 0..<20 {
            safe = MirsaDiagnosticPrivacy.line(InstallErrorText.sanitize(safe, arabic: false))
        }
        XCTAssertEqual(safe, raw)
        XCTAssertTrue(safe.contains("LEGACYPFX.org.example.fixture"))
        XCTAssertTrue(safe.contains("ACTUALTEAM"))
        XCTAssertFalse(safe.contains("LEGACYPFX.org.example.fixture.org"))
    }

    func testSystemErrorPreservesStructuredNameDomainCodeButScrubsCredentials() {
        let safe = MirsaDiagnosticPrivacy.line(record("MIRSA_INSTALL_ERROR43|",
            ["Error": "MismatchedApplicationIdentifierEntitlement",
             "ErrorDomain": "MIInstallerErrorDomain", "ErrorCode": "0xe8008016",
             "ErrorDescription": "identity conflict; password=FixtureSecret123; email=person@example.invalid"]))
        XCTAssertTrue(safe.contains("MismatchedApplicationIdentifierEntitlement"))
        XCTAssertTrue(safe.contains("MIInstallerErrorDomain"))
        XCTAssertTrue(safe.contains("0xe8008016"))
        XCTAssertFalse(safe.contains("FixtureSecret123"))
        XCTAssertFalse(safe.contains("person@example.invalid"))
        XCTAssertEqual(MirsaDiagnosticPrivacy.line(safe), safe)
    }

    func testExactNativeStopReasonIsNotMistakenForAnOpaqueSecret() {
        let raw = record(["decision": "stopUnknown",
                          "reason": "signedProfileDoesNotAuthorizeIdentity"])
        XCTAssertEqual(MirsaDiagnosticPrivacy.line(raw), raw)
    }

    func testMissingIdentityIsExplicitUnknownNotAnInventedTeam() {
        let raw = record(["oldAppIdentity": "unknown", "oldSigningTeam": "unknown",
                          "newSigningTeam": "ACTUALTEAM", "decision": "stopUnknown"])
        XCTAssertEqual(MirsaDiagnosticPrivacy.line(raw), raw)
    }

    func testInvalidAndExtraPayloadCannotEnterTrustedRecordPath() {
        for fields in [
            ["password": "FixtureSecret123"],
            ["oldAppIdentity": "email=person@example.invalid"],
            ["oldAppIdentity": String(repeating: "x", count: 5000)],
            ["decision": "overrideTeam"],
            ["keychainGroups": "group.private.secret"],
            ["reason": "MIRSA_IDENTITY43|{}"]
        ] {
            let safe = MirsaDiagnosticPrivacy.line(record(fields))
            XCTAssertLessThanOrEqual(safe.count, MirsaDiagnosticPrivacy.maximumLine)
            XCTAssertFalse(safe.contains("FixtureSecret123"))
            XCTAssertFalse(safe.contains("person@example.invalid"))
        }
    }

    func testForgedCredentialFieldsAreNotTrusted() {
        for credential in ["sk_FixtureCredential12345678901234567890",
                           "ghp_FixtureCredential12345678901234567890",
                           "sk-FixtureCredential12345678901234567890",
                           "AIzaFixtureCredential12345678901234567890",
                           "org.sk-FixtureCredential12345678901234567890",
                           "org.AIzaFixtureCredential12345678901234567890",
                           "org.eyJFixtureHeader.FixturePayload.FixtureSignature"] {
            for fields in [["oldAppIdentity": credential],
                           ["ErrorDomain": credential]] {
                let prefix = fields["ErrorDomain"] == nil ? "MIRSA_IDENTITY43|" : "MIRSA_INSTALL_ERROR43|"
                let safe = MirsaDiagnosticPrivacy.line(record(prefix, fields))
                XCTAssertFalse(safe.contains(credential))
            }
        }
    }

    func testEscapedDescriptionDoesNotCorruptStructuredSystemError() {
        let raw = record("MIRSA_INSTALL_ERROR43|",
            ["Error": "ApplicationVerificationFailed", "ErrorDomain": "MIInstallerErrorDomain",
             "ErrorCode": "18446744073709551615",
             "ErrorDescription": "/private/var/mobile/Containers/source.partial"])
        let safe = MirsaDiagnosticPrivacy.line(InstallErrorText.sanitize(raw, arabic: false))
        XCTAssertTrue(safe.contains("ApplicationVerificationFailed"))
        XCTAssertTrue(safe.contains("MIInstallerErrorDomain"))
        XCTAssertTrue(safe.contains("18446744073709551615"))
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(safe.dropFirst("MIRSA_INSTALL_ERROR43|".count).utf8)))
        XCTAssertEqual(MirsaDiagnosticPrivacy.line(safe), safe)
    }

    func testFullUsefulSystemReasonSurvivesBesideRedactedSecrets() {
        let reason = "The executable contains invalid entitlements; password=FixtureSecret123; source=/private/var/mobile/fixture.app; url=https://example.invalid/?token=FixtureToken123"
        let raw = record("MIRSA_INSTALL_ERROR43|",
            ["Error": "ApplicationVerificationFailed", "ErrorDomain": "MIInstallerErrorDomain",
             "ErrorCode": "-402620395", "ErrorDescription": reason])
        let safe = MirsaDiagnosticPrivacy.line(InstallErrorText.sanitize(raw, arabic: false))
        XCTAssertTrue(safe.contains("The executable contains invalid entitlements"))
        for secret in ["FixtureSecret123", "/private/var/mobile", "example.invalid", "FixtureToken123"] {
            XCTAssertFalse(safe.contains(secret))
        }
        XCTAssertEqual(MirsaDiagnosticPrivacy.line(safe), safe)
    }

    func testLongRedactedDescriptionsNeverEraseObservedCoreFields() {
        for description in [String(repeating: "token=x;", count: 100),
                            String(repeating: "word ", count: 1000)] {
            var safe = record(["oldSigningTeam": "0123456789", "oldAppIdentity": "PREFIX.org.fixture",
                               "reason": description, "decision": "stopUnknown"])
            safe = MirsaDiagnosticPrivacy.line(safe)
            let once = safe
            for _ in 0..<5 { safe = MirsaDiagnosticPrivacy.line(safe) }
            XCTAssertEqual(safe, once)
            XCTAssertTrue(safe.contains("0123456789"))
            XCTAssertTrue(safe.contains("PREFIX.org.fixture"))
            XCTAssertLessThanOrEqual(safe.count, MirsaDiagnosticPrivacy.maximumLine)
        }
    }

    func testFixedSystemReasonSurvivesGenericPrivacyAndFriendlyAdvicePreservesData() {
        let error = "Install failed: MismatchedApplicationIdentifierEntitlement"
        let safe = MirsaDiagnosticPrivacy.line(InstallErrorText.sanitize(error, arabic: false))
        XCTAssertTrue(safe.contains("MismatchedApplicationIdentifierEntitlement"))
        XCTAssertEqual(MirsaDiagnosticPrivacy.line(safe), safe)
        XCTAssertTrue(InstallErrorText.nextStep(for: safe, arabic: false).contains("Keep the existing app"))
    }
}
