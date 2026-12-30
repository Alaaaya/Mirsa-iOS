import XCTest
import CryptoKit
@testable import Mirsa

/// Wave 2 tests: pre-install signing diagnostics (PreInstallDiagnostics.swift)
/// and the streaming IPA SHA-256 helper (IPASHA256.swift).
final class PreInstallDiagnosticsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    /// Mirrors the app's real inputs: `identity.expiry` is the earlier of
    /// certificate and profile (min from `al_personal_p12_import`), and
    /// `identity.teamID` is the profile's own team ID — there is no independent
    /// certificate-derived team ID, so `certificateTeamID` is nil.
    private func healthyInput() -> PreInstallDiagnostics.Input {
        PreInstallDiagnostics.Input(
            now: now,
            identityExpiry: now.addingTimeInterval(180 * day),
            profileExpiry: now.addingTimeInterval(180 * day),
            certificateTeamID: nil,
            profileTeamID: "ABCDE12345",
            profileBundleID: "com.example.app",
            appBundleID: "com.example.app",
            isSigned: true)
    }

    // MARK: Diagnostics

    func testHealthyProfileReportsNoWarningsOrErrors() {
        let report = PreInstallDiagnostics.analyze(healthyInput())
        XCTAssertEqual(report.findings.count, 5)
        XCTAssertFalse(report.hasErrors)
        XCTAssertFalse(report.hasWarnings)
        // The profile team ID is informational only, so the worst severity is info.
        XCTAssertEqual(report.worstSeverity, .info)
        XCTAssertEqual(report.finding(.identityValid)?.severity, .ok)
        XCTAssertEqual(report.finding(.identityValid)?.primary, "180")
        XCTAssertEqual(report.finding(.profileValid)?.severity, .ok)
        XCTAssertEqual(report.finding(.profileValid)?.primary, "180")
        XCTAssertEqual(report.finding(.teamIDProfileOnly)?.severity, .info)
        XCTAssertEqual(report.finding(.teamIDProfileOnly)?.primary, "ABCDE12345")
        XCTAssertNil(report.finding(.teamIDMatch))
        XCTAssertNil(report.finding(.teamIDMismatch))
        XCTAssertEqual(report.finding(.bundleIDMatch)?.severity, .ok)
        XCTAssertEqual(report.finding(.bundleIDMatch)?.primary, "com.example.app")
        XCTAssertEqual(report.finding(.signedApp)?.severity, .ok)
        XCTAssertEqual(report.identityDaysLeft, 180)
        XCTAssertEqual(report.profileDaysLeft, 180)
    }

    func testExpiredSigningIdentityIsAnError() {
        var input = healthyInput()
        input.identityExpiry = now.addingTimeInterval(-60)
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertTrue(report.hasErrors)
        XCTAssertEqual(report.worstSeverity, .error)
        XCTAssertEqual(report.finding(.identityExpired)?.severity, .error)
        XCTAssertEqual(report.identityDaysLeft, 0)
        XCTAssertNil(report.finding(.identityValid))
        XCTAssertNil(report.finding(.identityExpiringSoon))
        // A healthy profile next to it stays ok.
        XCTAssertEqual(report.finding(.profileValid)?.severity, .ok)
    }

    func testSigningIdentityExpiringSoonIsAWarning() {
        var input = healthyInput()
        input.identityExpiry = now.addingTimeInterval(3 * day + 60)
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertFalse(report.hasErrors)
        XCTAssertTrue(report.hasWarnings)
        XCTAssertEqual(report.worstSeverity, .warning)
        XCTAssertEqual(report.finding(.identityExpiringSoon)?.severity, .warning)
        XCTAssertEqual(report.finding(.identityExpiringSoon)?.primary, "4")
        XCTAssertEqual(report.identityDaysLeft, 4)
    }

    func testSigningIdentityAtSevenDayBoundaryWarnsAndEightDoesNot() {
        var input = healthyInput()
        input.identityExpiry = now.addingTimeInterval(7 * day)
        XCTAssertEqual(PreInstallDiagnostics.analyze(input).finding(.identityExpiringSoon)?.severity, .warning)
        input.identityExpiry = now.addingTimeInterval(8 * day)
        XCTAssertEqual(PreInstallDiagnostics.analyze(input).finding(.identityValid)?.severity, .ok)
    }

    func testExpiredProfileIsAnError() {
        var input = healthyInput()
        input.profileExpiry = now.addingTimeInterval(-10 * day)
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertTrue(report.hasErrors)
        XCTAssertEqual(report.finding(.profileExpired)?.severity, .error)
        XCTAssertEqual(report.profileDaysLeft, 0)
        XCTAssertNil(report.finding(.profileValid))
    }

    func testExpiringProfileIsAWarning() {
        var input = healthyInput()
        input.profileExpiry = now.addingTimeInterval(2 * day)
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertTrue(report.hasWarnings)
        XCTAssertFalse(report.hasErrors)
        XCTAssertEqual(report.finding(.profileExpiringSoon)?.severity, .warning)
        XCTAssertEqual(report.finding(.profileExpiringSoon)?.primary, "2")
    }

    func testTeamIDMismatchIsAnError() {
        var input = healthyInput()
        input.certificateTeamID = "ABCDE12345"
        input.profileTeamID = "ZZZZZ99999"
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertTrue(report.hasErrors)
        XCTAssertEqual(report.finding(.teamIDMismatch)?.severity, .error)
        XCTAssertEqual(report.finding(.teamIDMismatch)?.primary, "ABCDE12345")
        XCTAssertEqual(report.finding(.teamIDMismatch)?.secondary, "ZZZZZ99999")
        XCTAssertNil(report.finding(.teamIDMatch))
        XCTAssertNil(report.finding(.teamIDProfileOnly))
    }

    func testTeamIDMatchOnlyWhenBothSourcesProvided() {
        var input = healthyInput()
        input.certificateTeamID = "ABCDE12345"
        input.profileTeamID = "ABCDE12345"
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.finding(.teamIDMatch)?.severity, .ok)
        XCTAssertEqual(report.finding(.teamIDMatch)?.primary, "ABCDE12345")
        XCTAssertNil(report.finding(.teamIDProfileOnly))
        XCTAssertNil(report.finding(.teamIDMismatch))
    }

    func testProfileTeamIDIsInformationalWithoutIndependentCertificateTeam() {
        // SavedIdentity.teamID comes from the profile itself, so the card never
        // passes a certificate team and the report must not claim a match.
        let report = PreInstallDiagnostics.analyze(healthyInput())
        XCTAssertEqual(report.finding(.teamIDProfileOnly)?.severity, .info)
        XCTAssertEqual(report.finding(.teamIDProfileOnly)?.primary, "ABCDE12345")
        XCTAssertNil(report.finding(.teamIDMatch))
        XCTAssertNil(report.finding(.teamIDMismatch))
        XCTAssertFalse(report.hasErrors)
        XCTAssertFalse(report.hasWarnings)

        // Blank certificate team is the same as absent: profile-only, no match.
        var blankCertificate = healthyInput()
        blankCertificate.certificateTeamID = "   "
        let blankReport = PreInstallDiagnostics.analyze(blankCertificate)
        XCTAssertEqual(blankReport.finding(.teamIDProfileOnly)?.severity, .info)
        XCTAssertNil(blankReport.finding(.teamIDMatch))
    }

    func testMissingTeamIDIsUnknownNotMismatch() {
        var input = healthyInput()
        input.profileTeamID = nil
        var report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.finding(.teamIDUnknown)?.severity, .info)
        XCTAssertNil(report.finding(.teamIDProfileOnly))
        XCTAssertNil(report.finding(.teamIDMismatch))
        XCTAssertFalse(report.hasErrors)

        input = healthyInput()
        input.profileTeamID = "   "
        report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.finding(.teamIDUnknown)?.severity, .info)
        XCTAssertNil(report.finding(.teamIDProfileOnly))
        XCTAssertNil(report.finding(.teamIDMismatch))
    }

    func testTeamIDWhitespaceIsTrimmedBeforeComparing() {
        var input = healthyInput()
        input.certificateTeamID = " ABCDE12345 "
        input.profileTeamID = "ABCDE12345\n"
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.finding(.teamIDMatch)?.severity, .ok)
        XCTAssertNil(report.finding(.teamIDMismatch))
    }

    func testBundleIDMismatchIsAnError() {
        var input = healthyInput()
        input.appBundleID = "com.other.app"
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertTrue(report.hasErrors)
        XCTAssertEqual(report.finding(.bundleIDMismatch)?.severity, .error)
        XCTAssertEqual(report.finding(.bundleIDMismatch)?.primary, "com.other.app")
        XCTAssertEqual(report.finding(.bundleIDMismatch)?.secondary, "com.example.app")
    }

    func testBundleIDExactAndWildcardMatch() {
        XCTAssertEqual(PreInstallDiagnostics.matchBundleID(profile: "com.example.app", app: "com.example.app"), .exact)
        XCTAssertEqual(PreInstallDiagnostics.matchBundleID(profile: "com.example.*", app: "com.example.app"), .wildcard)
        XCTAssertEqual(PreInstallDiagnostics.matchBundleID(profile: "com.example.*", app: "com.example"), .mismatch)
        XCTAssertEqual(PreInstallDiagnostics.matchBundleID(profile: "*", app: "anything.here"), .wildcard)
        XCTAssertEqual(PreInstallDiagnostics.matchBundleID(profile: "com.example.*", app: "com.other.app"), .mismatch)
        XCTAssertEqual(PreInstallDiagnostics.matchBundleID(profile: "com.example.app", app: "com.example.application"), .mismatch)

        var input = healthyInput()
        input.profileBundleID = "com.example.*"
        input.appBundleID = "com.example.app"
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.finding(.bundleIDWildcardMatch)?.severity, .ok)
        XCTAssertEqual(report.finding(.bundleIDWildcardMatch)?.primary, "com.example.app")
        XCTAssertEqual(report.finding(.bundleIDWildcardMatch)?.secondary, "com.example.*")
        XCTAssertNil(report.finding(.bundleIDMismatch))
    }

    func testMissingBundleIDIsUnknownNotMismatch() {
        var input = healthyInput()
        input.appBundleID = nil
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.finding(.bundleIDUnknown)?.severity, .info)
        XCTAssertNil(report.finding(.bundleIDMismatch))
        XCTAssertFalse(report.hasErrors)
    }

    func testUnsignedAppIsInfoAndUnknownSignatureIsInfo() {
        var input = healthyInput()
        input.isSigned = false
        let unsigned = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(unsigned.finding(.unsignedApp)?.severity, .info)
        XCTAssertFalse(unsigned.hasWarnings)
        XCTAssertFalse(unsigned.hasErrors)

        input.isSigned = nil
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.finding(.signatureUnknown)?.severity, .info)
        XCTAssertNil(report.finding(.unsignedApp))
        XCTAssertFalse(report.hasErrors)
    }

    func testUnknownExpiriesAreInfoNotErrors() {
        let input = PreInstallDiagnostics.Input(now: now, appBundleID: "com.example.app")
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.findings.count, 5)
        XCTAssertEqual(report.finding(.identityExpiryUnknown)?.severity, .info)
        XCTAssertEqual(report.finding(.profileExpiryUnknown)?.severity, .info)
        XCTAssertEqual(report.finding(.teamIDUnknown)?.severity, .info)
        XCTAssertEqual(report.finding(.bundleIDUnknown)?.severity, .info)
        XCTAssertEqual(report.finding(.signatureUnknown)?.severity, .info)
        XCTAssertNil(report.identityDaysLeft)
        XCTAssertNil(report.profileDaysLeft)
        XCTAssertFalse(report.hasErrors)
        XCTAssertFalse(report.hasWarnings)
        XCTAssertEqual(report.worstSeverity, .info)
    }

    func testDaysLeftUsesCeilingAndClampsExpiredToZero() {
        XCTAssertNil(PreInstallDiagnostics.daysLeft(until: nil, now: now))
        XCTAssertEqual(PreInstallDiagnostics.daysLeft(until: now, now: now), 0)
        XCTAssertEqual(PreInstallDiagnostics.daysLeft(until: now.addingTimeInterval(-1), now: now), 0)
        XCTAssertEqual(PreInstallDiagnostics.daysLeft(until: now.addingTimeInterval(-30 * day), now: now), 0)
        XCTAssertEqual(PreInstallDiagnostics.daysLeft(until: now.addingTimeInterval(3_600), now: now), 1)
        XCTAssertEqual(PreInstallDiagnostics.daysLeft(until: now.addingTimeInterval(day), now: now), 1)
        XCTAssertEqual(PreInstallDiagnostics.daysLeft(until: now.addingTimeInterval(day + 1), now: now), 2)
        XCTAssertEqual(PreInstallDiagnostics.daysLeft(until: now.addingTimeInterval(7 * day), now: now), 7)
    }

    func testSeverityOrdering() {
        XCTAssertTrue(PreInstallDiagnostics.Severity.ok < .info)
        XCTAssertTrue(PreInstallDiagnostics.Severity.info < .warning)
        XCTAssertTrue(PreInstallDiagnostics.Severity.warning < .error)
        XCTAssertEqual([PreInstallDiagnostics.Severity.ok, .error, .info, .warning].max(), .error)
    }

    func testApplicationIdentifierHelpers() {
        XCTAssertEqual(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "ABCDE12345.com.example.app"), "com.example.app")
        XCTAssertEqual(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "ABCDE12345.com.example.*"), "com.example.*")
        XCTAssertEqual(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "ABCDE12345.*"), "*")
        // No Team ID prefix: the bundle ID must stay whole rather than lose "com.".
        XCTAssertEqual(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "com.example.app"), "com.example.app")
        XCTAssertEqual(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "com.example.*"), "com.example.*")
        // A lowercase 10-character first label is not an Apple Team ID prefix.
        XCTAssertEqual(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "abcdefghij.example.app"), "abcdefghij.example.app")
        // A short (non-10-character) uppercase prefix is not a Team ID either.
        XCTAssertEqual(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "COM.example.app"), "COM.example.app")
        XCTAssertNil(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: nil))
        XCTAssertNil(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: " "))
        XCTAssertNil(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "nodot"))
        XCTAssertNil(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "ABCDE12345."))

        XCTAssertEqual(PreInstallDiagnostics.teamID(fromApplicationIdentifier: "ABCDE12345.com.example.app"), "ABCDE12345")
        XCTAssertNil(PreInstallDiagnostics.teamID(fromApplicationIdentifier: "com.example.app"))
        XCTAssertNil(PreInstallDiagnostics.teamID(fromApplicationIdentifier: "*.com.example.app"))
        XCTAssertNil(PreInstallDiagnostics.teamID(fromApplicationIdentifier: "nodot"))
        XCTAssertNil(PreInstallDiagnostics.teamID(fromApplicationIdentifier: nil))
    }

    func testBundleIDFallbackDoesNotStripBundleIDWithoutTeamPrefix() {
        // When no profile is parsed the card falls back to identity.bundleID.
        // That fallback may already be a plain bundle ID (`com.example.app`),
        // which must not be mangled into `example.app` (false mismatch).
        let plainFallback = PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "com.example.app")
        XCTAssertEqual(plainFallback, "com.example.app")
        var input = healthyInput()
        input.profileBundleID = plainFallback
        input.appBundleID = "com.example.app"
        let report = PreInstallDiagnostics.analyze(input)
        XCTAssertEqual(report.finding(.bundleIDMatch)?.severity, .ok)
        XCTAssertNil(report.finding(.bundleIDMismatch))

        // A real Team ID prefix is still stripped.
        XCTAssertEqual(PreInstallDiagnostics.bundleID(fromApplicationIdentifier: "ABCDE12345.com.example.app"),
                       "com.example.app")
    }

    func testProfileSummaryParsesBoundedXMLPlist() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Name</key><string>Fixture Development</string>
            <key>CreationDate</key><date>2026-12-01T10:00:00Z</date>
            <key>ExpirationDate</key><date>2027-01-07T10:00:00Z</date>
            <key>ProvisionedDevices</key>
            <array><string>00008110-000A000B000C000D</string><string>00008110-000A000B000C000E</string></array>
            <key>Entitlements</key>
            <dict>
                <key>application-identifier</key><string>ABCDE12345.com.example.app</string>
                <key>com.apple.developer.team-identifier</key><string>ABCDE12345</string>
                <key>get-task-allow</key><true/>
            </dict>
        </dict>
        </plist>
        """
        // Simulate the CMS envelope around the plist: junk before and after the XML.
        var wrapped = Data("MIRSA-FIXTURE-CMS-PREFIX".utf8)
        wrapped.append(Data(xml.utf8))
        wrapped.append(Data("TRAILING-PADDING".utf8))

        let summary = try XCTUnwrap(PreInstallDiagnostics.profileSummary(from: wrapped))
        let formatter = ISO8601DateFormatter()
        XCTAssertEqual(summary.name, "Fixture Development")
        XCTAssertEqual(summary.teamID, "ABCDE12345")
        XCTAssertEqual(summary.applicationIdentifier, "ABCDE12345.com.example.app")
        XCTAssertEqual(summary.expiration, formatter.date(from: "2027-01-07T10:00:00Z"))
        XCTAssertEqual(summary.created, formatter.date(from: "2026-12-01T10:00:00Z"))
        XCTAssertEqual(summary.getTaskAllow, true)
        XCTAssertEqual(summary.deviceCount, 2)
        XCTAssertFalse(summary.allDevices)
    }

    func testProfileSummaryDerivesTeamFromApplicationIdentifierAndRejectsBadInput() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>Name</key><string>Wildcard</string>
            <key>ExpirationDate</key><date>2027-02-01T00:00:00Z</date>
            <key>ProvisionsAllDevices</key><true/>
            <key>Entitlements</key>
            <dict>
                <key>application-identifier</key><string>ABCDE12345.*</string>
            </dict>
        </dict>
        </plist>
        """
        let summary = try XCTUnwrap(PreInstallDiagnostics.profileSummary(from: Data(xml.utf8)))
        XCTAssertEqual(summary.teamID, "ABCDE12345")
        XCTAssertEqual(summary.applicationIdentifier, "ABCDE12345.*")
        XCTAssertTrue(summary.allDevices)
        XCTAssertEqual(summary.deviceCount, 0)
        XCTAssertNil(summary.getTaskAllow)

        XCTAssertNil(PreInstallDiagnostics.profileSummary(from: Data()))
        XCTAssertNil(PreInstallDiagnostics.profileSummary(from: Data("not a profile".utf8)))
        XCTAssertNil(PreInstallDiagnostics.profileSummary(from: Data(repeating: 0x41, count: PreInstallDiagnostics.maximumProfileBytes + 1)))
    }

    // MARK: SHA-256

    private func temporaryFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("preinstall-sha-" + UUID().uuidString + ".ipa")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testSHA256KnownVectors() throws {
        let abc = try IPASHA256.hash(fileAt: try temporaryFile(Data("abc".utf8)))
        XCTAssertEqual(abc.hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(abc.fileSize, 3)

        let empty = try IPASHA256.hash(fileAt: try temporaryFile(Data()))
        XCTAssertEqual(empty.hex, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(empty.fileSize, 0)

        let twoBlock = try IPASHA256.hash(fileAt: try temporaryFile(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
        XCTAssertEqual(twoBlock.hex, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(twoBlock.fileSize, 56)

        // In-memory path agrees with the streaming path and with CryptoKit.
        let sample = Data("mirsa pre-install sha256".utf8)
        let cryptoKit = SHA256.hash(data: sample).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(IPASHA256.hash(data: sample), cryptoKit)
        XCTAssertEqual(try IPASHA256.hash(fileAt: try temporaryFile(sample)).hex, cryptoKit)
    }

    func testSHA256ChunkBoundariesDoNotChangeDigest() throws {
        let data = Data((0..<1_000).map { UInt8($0 % 251) })
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let url = try temporaryFile(data)
        for chunk in [1, 7, 63, 64, 255, 256, 999, 1_000, 1_024] {
            let digest = try IPASHA256.hash(fileAt: url, chunkSize: chunk)
            XCTAssertEqual(digest.hex, expected, "chunkSize \(chunk)")
            XCTAssertEqual(digest.fileSize, 1_000, "chunkSize \(chunk)")
        }
        XCTAssertEqual(IPASHA256.hash(data: data, chunkSize: 64), expected)
        XCTAssertEqual(IPASHA256.hash(data: data, chunkSize: 1), expected)
    }

    func testSHA256Exact256KBChunkBoundarySizesMatchCryptoKit() throws {
        // The default 256 KiB read chunk lands exactly on these file sizes:
        // 256 KiB (one full read), 512 KiB (two) and 512 KiB + 1 (a trailing byte).
        let chunk = IPASHA256.defaultChunkSize
        XCTAssertEqual(chunk, 262_144)
        let sizes = [262_144, 524_288, 524_289]
        for (index, size) in sizes.enumerated() {
            let data = Data(repeating: UInt8(0x61 + index), count: size)
            let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let digest = try IPASHA256.hash(fileAt: try temporaryFile(data))
            XCTAssertEqual(digest.hex, expected, "size \(size)")
            XCTAssertEqual(digest.fileSize, Int64(size), "size \(size)")
        }
        // Same sizes with a non-default chunk size that splits mid-chunk.
        let data = Data(repeating: 0x7A, count: 524_289)
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try IPASHA256.hash(fileAt: try temporaryFile(data), chunkSize: 200_000).hex, expected)
    }

    func testSHA256OneMillionAsWithSmallChunks() throws {
        let data = Data(repeating: 0x61, count: 1_000_000)
        let url = try temporaryFile(data)
        let digest = try IPASHA256.hash(fileAt: url, chunkSize: 4_096)
        XCTAssertEqual(digest.hex, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        XCTAssertEqual(digest.fileSize, 1_000_000)
    }

    func testSHA256ProgressReportsFinalSizeAndCancellationStops() throws {
        let url = try temporaryFile(Data(repeating: 0x62, count: 10_000))
        var reported: [Int64] = []
        let digest = try IPASHA256.hash(fileAt: url, chunkSize: 3_000, progress: { reported.append($0) })
        XCTAssertEqual(digest.fileSize, 10_000)
        XCTAssertEqual(reported.last, 10_000)
        XCTAssertEqual(reported, reported.sorted())
        XCTAssertGreaterThanOrEqual(reported.count, 4)

        XCTAssertThrowsError(try IPASHA256.hash(fileAt: url, chunkSize: 1_000, isCancelled: { true })) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertThrowsError(try IPASHA256.hash(fileAt: url, chunkSize: 0))
        XCTAssertThrowsError(try IPASHA256.hash(fileAt: url.appendingPathComponent("missing.ipa")))
    }

    func testExpectedHashComparisonStates() {
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: nil), .computedOnly)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: ""), .computedOnly)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: "  \n\t "), .computedOnly)

        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: digest), .verified)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: digest.uppercased()), .verified)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: "  " + digest + " \n"), .verified)

        // Colon-separated uppercase pasted from a checksum tool.
        let pairs = (0..<32).map { offset -> String in
            let start = digest.index(digest.startIndex, offsetBy: offset * 2)
            let end = digest.index(start, offsetBy: 2)
            return String(digest[start..<end])
        }
        let colonUpper = pairs.joined(separator: ":").uppercased()
        XCTAssertTrue(colonUpper.contains(":"))
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: colonUpper), .verified)

        // Spaces between byte pairs are ignored too.
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: pairs.joined(separator: " ")), .verified)

        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: String(repeating: "0", count: 64)), .mismatch)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: "abc"), .invalidExpectedHash)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: String(repeating: "g", count: 64)), .invalidExpectedHash)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: String(repeating: "a", count: 63)), .invalidExpectedHash)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: String(repeating: "a", count: 65)), .invalidExpectedHash)
        XCTAssertEqual(IPASHA256.verify(computed: digest, expected: "zz" + String(digest.dropFirst(2))), .invalidExpectedHash)
        XCTAssertNil(IPASHA256.normalizeExpected("not-a-hash"))
        XCTAssertEqual(IPASHA256.normalizeExpected(colonUpper), digest)
    }
}
