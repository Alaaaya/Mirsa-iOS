import Foundation

// MARK: - Bulk renew: device check + outcome logic (pure model, Foundation only)
//
// Foundation-only so tests/ExpiryVerificationTests.swift runs both hosted
// (MirsaTests) and portably (scripts/test-multitask.py). The SwiftUI sheet lives
// in BulkRefresh.swift, the device bridge in InstalledProvisionExpiry.swift /
// SideloadService.swift, and the run itself in AppsStore.bulkRenewAll.

/// What the device check reports for an installed app (`al_dev_tool` "app_provision").
struct InstalledProvisionStatus: Equatable, Sendable {
    /// installation_proxy listed the app as installed on this iPhone.
    var installed: Bool
    /// ExpirationDate read from the installed app's embedded.mobileprovision,
    /// only when a device allowed reading it. A stock iPhone's sandbox cannot
    /// read another app's bundle container, so this is normally nil.
    var profileExpiry: Date?
    /// Non-fatal device detail for the run log; never shown as a failure.
    var warning: String?
}

/// Production reader: confirms the installed bundle through `app_provision`
/// (DeviceInstalledProvisionReader). Tests inject a mock.
protocol InstalledProvisionReading: Sendable {
    func status(bundleID: String) throws -> InstalledProvisionStatus
}

/// Why bulk-renew verification failed for one app. Honest codes only.
enum ExpiryVerificationFailure: Equatable, Sendable {
    /// installation_proxy could not confirm the app (lookup error or not installed).
    case device(String)
    /// The app is not in the device's installed app list after install succeeded.
    case notInstalled
    /// No expiry is known: the installed profile was not readable AND the
    /// install result carried no expiry from the profile Mirsa signed.
    case noSignedExpiry
    /// The expiry date is not in the future (or is invalid).
    case expiredOrInvalid(String)
}

/// Outcome of confirming one re-installed app.
enum ExpiryVerification: Equatable, Sendable {
    /// Confirmed expiry date. `usedSignedExpiry` is true when the on-device
    /// profile file was not readable and the date came from the profile Mirsa
    /// signed and installed (`al_sl_install`'s `expires`); `warning` is for the log.
    case renewed(expires: Date, usedSignedExpiry: Bool, warning: String?)
    case failed(ExpiryVerificationFailure)
}

/// One row of a bulk-renew run, in run order.
enum BulkRenewItemState: Equatable, Sendable {
    case waiting
    case renewing
    case verifying
    case succeeded(Date)
    case failed(String)
}

struct BulkRenewItem: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var state: BulkRenewItemState
}

/// Confirms one re-installed app and decides its verdict.
///
/// The device check (`reader.status`) confirms through installation_proxy that
/// the app is on the iPhone. When the device also lets us read the installed
/// profile, its ExpirationDate decides. When it does not (the normal case on a
/// stock iPhone), the unreadable file is only a log warning: the expiry from
/// the profile Mirsa signed and installed is used instead. A missing signed
/// expiry is an honest failure — never a guessed date.
enum BulkRenewVerification {
    static let sandboxWarning = "The installed app's embedded.mobileprovision is not readable from Mirsa's sandbox; using the expiry from the profile Mirsa signed and installed."

    static func verify(bundleID: String,
                       signedExpiry: Date?,
                       reader: InstalledProvisionReading,
                       now: Date = Date()) -> ExpiryVerification {
        let status: InstalledProvisionStatus
        do {
            status = try reader.status(bundleID: bundleID)
        } catch {
            return .failed(.device(error.localizedDescription))
        }
        guard status.installed else {
            return .failed(.notInstalled)
        }
        if let onDevice = status.profileExpiry {
            switch InstalledProvisionExpiry.verdict(expires: onDevice, now: now) {
            case .renewed(let date):
                return .renewed(expires: date, usedSignedExpiry: false, warning: status.warning)
            case .failed(let reason):
                return .failed(.expiredOrInvalid(reason))
            }
        }
        guard let signedExpiry else {
            return .failed(.noSignedExpiry)
        }
        switch InstalledProvisionExpiry.verdict(expires: signedExpiry, now: now) {
        case .renewed(let date):
            return .renewed(expires: date, usedSignedExpiry: true,
                            warning: status.warning ?? sandboxWarning)
        case .failed(let reason):
            return .failed(.expiredOrInvalid(reason))
        }
    }
}

/// Pure bookkeeping for one bulk-renew run: the rows, the counts, and the
/// failure text that must never be replaced by the summary alone.
struct BulkRenewRun: Equatable, Sendable {
    var items: [BulkRenewItem]

    init(targets: [(id: String, name: String)] = []) {
        items = targets.map { BulkRenewItem(id: $0.id, name: $0.name, state: .waiting) }
    }

    init(items: [BulkRenewItem]) {
        self.items = items
    }

    var succeededCount: Int {
        items.reduce(0) { if case .succeeded = $1.state { return $0 + 1 }; return $0 }
    }

    var failedCount: Int {
        items.reduce(0) { if case .failed = $1.state { return $0 + 1 }; return $0 }
    }

    /// "App name: reason" for every failed row, in run order.
    var failureReasons: [String] {
        items.compactMap { item in
            guard case .failed(let reason) = item.state else { return nil }
            return "\(item.name): \(reason)"
        }
    }

    /// The summary followed by one line per failed app, so the specific reason
    /// is never lost behind the counts (alert message, sheet footer).
    func alertText(summary: String) -> String {
        failedCount > 0 ? ([summary] + failureReasons).joined(separator: "\n") : summary
    }

    /// Failure lines for "Copy log" that are not already part of `text`.
    func missingFailureLines(alreadyIn text: String?) -> [String] {
        let existing = text ?? ""
        return failureReasons.filter { !existing.contains($0) }
    }
}
