import Foundation
import Security
import UIKit

// Actual single-item platform storage adapter. This is NOT an import authority.
// No application caller is wired to it until all runtime capabilities are reviewed.
// Never share this item with an extension or another process: SecItemUpdate is not CAS.
@MainActor
final class MirsaNativeHandoffStateStore {
    static let shared = MirsaNativeHandoffStateStore()
    enum Failure: Error { case blocked, invalid, revision, storage(OSStatus) }
    struct Record: Codable, Equatable {
        var schema: UInt64 = 4
        var revision: UInt64 = 0
        var pending: Data?
        var active: Data?
        var enrollment: Data?
        var consumed: [Data] = []
        func validate() throws {
            guard schema == 4, consumed.count <= 1024,
                  consumed.allSatisfy({ $0.count == 32 }),
                  Set(consumed).count == consumed.count,
                  (pending?.count ?? 0) <= 262144, (active?.count ?? 0) <= 262144,
                  (enrollment?.count ?? 0) <= 131072 else { throw Failure.invalid }
        }
    }
    private let maximum = 786432
    private var ready = false
    private var poisoned = false
    private init() {}
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "MirsaNativeRefresh.v4.atomic-state",
         kSecAttrAccount as String: "native-single-owner",
         kSecAttrSynchronizable as String: false,
         kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
    }
    // Accessibility is NOT an unlocked-only guarantee. Foreground and protected-data
    // gates are independent prerequisites; lifecycle coordinator is still required.
    private func unlocked() throws {
        guard !poisoned, UIApplication.shared.isProtectedDataAvailable,
              UIApplication.shared.applicationState == .active else { throw Failure.blocked }
    }
    private func encode(_ record: Record) throws -> Data {
        try record.validate()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(record)
        guard data.count <= maximum else { throw Failure.invalid }
        return data
    }
    private func read() throws -> Record? {
        var q = query
        q[kSecReturnAttributes as String] = true
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.storage(status) }
        guard let attributes = result as? [String: Any],
              let accessible = attributes[kSecAttrAccessible as String] as? String,
              accessible == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String),
              let synchronized = attributes[kSecAttrSynchronizable as String] as? NSNumber,
              !synchronized.boolValue,
              let bytes = attributes[kSecValueData as String] as? Data,
              bytes.count <= maximum else { throw Failure.invalid }
        let record = try PropertyListDecoder().decode(Record.self, from: bytes)
        try record.validate()
        return record
    }
    private func update(_ record: Record) throws {
        let bytes = try encode(record)
        try unlocked()
        let status = SecItemUpdate(query as CFDictionary,
                                   [kSecValueData as String: bytes] as CFDictionary)
        guard status == errSecSuccess else { throw Failure.storage(status) }
    }
    // First access every process invalidates pending before ANY snapshot is exposed.
    // If invalidation fails, receiving stays blocked and prior active bytes are not returned.
    func openAfterRestart() throws {
        guard !ready, !poisoned else { throw Failure.blocked }
        do {
            try unlocked()
            if var previous = try read() {
                let (next, overflow) = previous.revision.addingReportingOverflow(1)
                guard !overflow else { throw Failure.revision }
                previous.revision = next
                previous.pending = nil
                try update(previous)
            } else {
                var q = query
                q.removeValue(forKey: kSecUseAuthenticationUI as String)
                q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                q[kSecValueData as String] = try encode(Record())
                let status = SecItemAdd(q as CFDictionary, nil)
                guard status == errSecSuccess else { throw Failure.storage(status) }
            }
            try unlocked()
            ready = true
        } catch {
            poisoned = true
            throw error
        }
    }
    // A snapshot is persisted BYTES, not a validated credential or import receipt.
    // Caller must still perform all identity/authority/current-credential checks.
    func snapshot() throws -> Record {
        guard ready else { throw Failure.blocked }
        do {
            try unlocked()
            guard let state = try read() else { throw Failure.invalid }
            return state
        } catch { poisoned = true; throw error }
    }
    // Exactly one checked SecItemUpdate; no delete/add fallback or optimistic cache.
    // Serial single-process ownership is a prerequisite, not supplied by Keychain.
    func replace(expected: Record, with candidate: Record) throws {
        guard ready else { throw Failure.blocked }
        do {
            try unlocked()
            guard let current = try read(), current == expected else { throw Failure.revision }
            let (next, overflow) = expected.revision.addingReportingOverflow(1)
            guard !overflow, candidate.revision == next,
                  candidate.consumed.count >= expected.consumed.count,
                  candidate.consumed.starts(with: expected.consumed) else { throw Failure.revision }
            try update(candidate)
            try unlocked()
            guard try read() == candidate else { throw Failure.invalid }
        } catch {
            // Even an uncertain post-update result exposes no new candidate.
            // Process restart must invalidate pending before attempting receive again.
            poisoned = true
            throw error
        }
    }
}
