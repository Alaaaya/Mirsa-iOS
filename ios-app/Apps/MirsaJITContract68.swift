import Foundation

/// Ephemeral request handed only to the exact embedded helper activity.
struct MirsaJITRequest68: Codable, Sendable {
    static let requestType = "com.alaa.mirsa.jit-request"
    static let receiptType = "com.alaa.mirsa.jit-receipt"
    static let maxEncodedBytes = 1_500_000
    let nonce: UUID
    let hostPID: Int32
    let hostBundleID: String
    let hostExecutable: String
    let issuedAt: TimeInterval
    let expiresAt: TimeInterval
    let pairing: Data
    let targetHost: String

    func valid(now: TimeInterval, helperPID: Int32, helperBundleID: String) -> Bool {
        hostPID > 1 && helperPID > 1 && hostPID != helperPID &&
        !hostBundleID.isEmpty && helperBundleID == hostBundleID + ".jithelper" &&
        hostExecutable.hasPrefix("/") &&
        issuedAt.isFinite && expiresAt.isFinite &&
        issuedAt <= now + 2 && expiresAt > now && expiresAt > issuedAt &&
        expiresAt - issuedAt <= 90 && !pairing.isEmpty && pairing.count <= 1_000_000 &&
        targetHost.split(separator: ".").count == 4 &&
        targetHost.split(separator: ".").allSatisfy { UInt8($0) != nil }
    }
}
struct MirsaJITReceipt68: Codable, Sendable {
    let nonce: UUID
    let hostPID: Int32
    let helperPID: Int32
    /// Debugger receipt only. Not an executable-memory capability claim.
    let status: String
}
struct MirsaJITLease68 {
    private let pid: Int32
    private let deadline: TimeInterval
    private var used = false
    init(pid: Int32, deadline: TimeInterval) { self.pid = pid; self.deadline = deadline }
    mutating func consume(currentPID: Int32, now: TimeInterval, probeSucceeded: Bool) -> Bool {
        guard !used else { return false }
        used = true
        return currentPID == pid && now < deadline && probeSucceeded
    }
}
enum MirsaJITAcceptance68 {
    static func accepts(_ receipt: MirsaJITReceipt68, request: MirsaJITRequest68,
                        currentPID: Int32, now: TimeInterval, probeSucceeded: Bool) -> Bool {
        currentPID == request.hostPID && receipt.hostPID == currentPID &&
        receipt.helperPID > 1 && receipt.helperPID != currentPID &&
        receipt.nonce == request.nonce && receipt.status == "detached" &&
        now >= request.issuedAt && now < request.expiresAt && probeSucceeded
    }
}


// There is deliberately no ready case in this revision's availability policy.
enum MirsaJITUnavailable68: Equatable {
    case cancelled
    case unavailable(String)
}
enum MirsaJITAvailability68 {
    static let helperTransportEnabled = false
    static let blockedReason = "JIT is unavailable in this build. Independent helper authorization and debugger cleanup after cancellation have not been verified. No debugger attachment was attempted."
    static func outcome(current: Bool, osMajor: Int) -> MirsaJITUnavailable68 {
        guard current else { return .cancelled }
        guard osMajor >= 18 && osMajor < 26 else {
            return .unavailable("JIT is unavailable on this iOS version. iOS 26 and later compatibility is unverified. No debugger attachment was attempted.")
        }
        return .unavailable(blockedReason)
    }
}
