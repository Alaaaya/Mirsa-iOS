import Foundation
import XCTest
#if canImport(Mirsa)
@testable import Mirsa
#endif

/// Bulk-renew verification and run bookkeeping (ios-app/Apps/ExpiryVerification.swift),
/// the same code AppsStore.bulkRenewAll uses. Runs hosted in MirsaTests and
/// portably in scripts/test-multitask.py with a mock InstalledProvisionReading.
final class ExpiryVerificationTests: XCTestCase {
    private struct MockDeviceError: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    private struct MockReader: InstalledProvisionReading {
        var statusValue: InstalledProvisionStatus?
        var failureMessage: String?
        func status(bundleID: String) throws -> InstalledProvisionStatus {
            if let statusValue { return statusValue }
            throw MockDeviceError(message: failureMessage ?? "device error")
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Success

    func testVerifyRenewsFromReadableInstalledProfile() {
        let onDevice = now.addingTimeInterval(6 * 86_400)
        let signed = now.addingTimeInterval(5 * 86_400)
        let reader = MockReader(statusValue: InstalledProvisionStatus(installed: true, profileExpiry: onDevice, warning: nil))
        let outcome = BulkRenewVerification.verify(bundleID: "com.example.app.TEAM", signedExpiry: signed,
                                                   reader: reader, now: now)
        XCTAssertEqual(outcome, .renewed(expires: onDevice, usedSignedExpiry: false, warning: nil))
    }

    func testVerifyFallsBackToSignedExpiryWhenInstalledProfileIsUnreadable() {
        // Stock iPhone: installation_proxy confirms the app; its container's
        // embedded.mobileprovision cannot be read (profileExpiry nil). That is
        // a log warning, not a failure: the expiry from the profile Mirsa signed
        // and installed decides.
        let signed = now.addingTimeInterval(7 * 86_400)
        let reader = MockReader(statusValue: InstalledProvisionStatus(installed: true, profileExpiry: nil, warning: "sandbox warning"))
        let outcome = BulkRenewVerification.verify(bundleID: "com.example.app.TEAM", signedExpiry: signed,
                                                   reader: reader, now: now)
        XCTAssertEqual(outcome, .renewed(expires: signed, usedSignedExpiry: true, warning: "sandbox warning"))
    }

    func testVerifyFallbackCarriesTheSandboxWarningForTheLog() {
        let signed = now.addingTimeInterval(7 * 86_400)
        let reader = MockReader(statusValue: InstalledProvisionStatus(installed: true, profileExpiry: nil, warning: nil))
        let outcome = BulkRenewVerification.verify(bundleID: "b", signedExpiry: signed, reader: reader, now: now)
        guard case .renewed(_, true, let warning) = outcome else {
            return XCTFail("expected signed-expiry fallback, got \(outcome)")
        }
        XCTAssertEqual(warning, BulkRenewVerification.sandboxWarning)
    }

    // MARK: Honest failures

    func testVerifyWithoutSignedOrReadableExpiryFails() {
        // No guessed 7-day date: without an expiry from the signature, fail honestly.
        let reader = MockReader(statusValue: InstalledProvisionStatus(installed: true, profileExpiry: nil, warning: nil))
        let outcome = BulkRenewVerification.verify(bundleID: "com.example.app.TEAM", signedExpiry: nil,
                                                   reader: reader, now: now)
        XCTAssertEqual(outcome, .failed(.noSignedExpiry))
    }

    func testVerifyFailsWhenSignedExpiryIsAlreadyPast() {
        let reader = MockReader(statusValue: InstalledProvisionStatus(installed: true, profileExpiry: nil, warning: nil))
        let past = now.addingTimeInterval(-60)
        guard case .failed(.expiredOrInvalid(_)) = BulkRenewVerification.verify(
            bundleID: "b", signedExpiry: past, reader: reader, now: now) else {
            return XCTFail("an expired signed profile must fail")
        }
    }

    func testVerifyFailsWhenAppIsNotInstalled() {
        let reader = MockReader(statusValue: InstalledProvisionStatus(installed: false, profileExpiry: nil, warning: nil))
        let outcome = BulkRenewVerification.verify(bundleID: "b", signedExpiry: now.addingTimeInterval(86_400),
                                                   reader: reader, now: now)
        XCTAssertEqual(outcome, .failed(.notInstalled))
    }

    func testVerifyReportsDeviceCheckFailure() {
        let reader = MockReader(failureMessage: "Could not look up the installed app: device offline")
        let outcome = BulkRenewVerification.verify(bundleID: "b", signedExpiry: now.addingTimeInterval(86_400),
                                                   reader: reader, now: now)
        guard case .failed(.device(let reason)) = outcome else {
            return XCTFail("expected device failure, got \(outcome)")
        }
        XCTAssertTrue(reason.contains("device offline"))
    }

    // MARK: BulkRenewRun — the bookkeeping bulkRenewAll uses

    func testBulkRenewRunCountsSuccesses() {
        let target = now.addingTimeInterval(7 * 86_400)
        var run = BulkRenewRun(targets: [(id: "a", name: "Alpha"), (id: "b", name: "Beta")])
        run.items[0].state = .succeeded(target)
        run.items[1].state = .succeeded(target)
        XCTAssertEqual(run.succeededCount, 2)
        XCTAssertEqual(run.failedCount, 0)
        XCTAssertTrue(run.failureReasons.isEmpty)
        XCTAssertEqual(run.alertText(summary: "all good"), "all good")
    }

    func testBulkRenewRunKeepsFailureReasonBeyondTheSummary() {
        var run = BulkRenewRun(targets: [(id: "a", name: "Alpha"), (id: "b", name: "Beta")])
        run.items[0].state = .succeeded(now.addingTimeInterval(7 * 86_400))
        run.items[1].state = .failed("The app is not installed on this iPhone.")
        XCTAssertEqual(run.succeededCount, 1)
        XCTAssertEqual(run.failedCount, 1)
        XCTAssertEqual(run.failureReasons, ["Beta: The app is not installed on this iPhone."])

        let summary = "1 renewed, 1 failed. Failed apps were not marked as renewed."
        let alert = run.alertText(summary: summary)
        // The alert keeps the summary AND the detailed per-app reason.
        XCTAssertTrue(alert.contains(summary))
        XCTAssertTrue(alert.contains("Beta: The app is not installed on this iPhone."))
        // Copy log adds row reasons the copied text does not already carry.
        XCTAssertTrue(run.missingFailureLines(alreadyIn: alert).isEmpty)
        XCTAssertEqual(run.missingFailureLines(alreadyIn: summary),
                       ["Beta: The app is not installed on this iPhone."])
    }

    func testBulkRenewRunInFlightRowsDoNotCountAsFailures() {
        var run = BulkRenewRun(targets: [(id: "a", name: "Alpha")])
        XCTAssertEqual(run.items.first?.state, BulkRenewItemState.waiting)
        run.items[0].state = .verifying
        XCTAssertEqual(run.succeededCount, 0)
        XCTAssertEqual(run.failedCount, 0)
        XCTAssertTrue(run.failureReasons.isEmpty)
    }
}
