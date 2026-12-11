import Foundation

// Parent enables this compilation flag ONLY after the Rust/FFI commit is integrated.
// Baseline c027 does not contain these APIs. Never silently use its activating legacy import.
#if MIRSA_TOKEN_HANDOFF_FFI
@MainActor
final class MirsaTokenHandoffNativeAdapter: MirsaTokenHandoffBridge {
    static let shared = MirsaTokenHandoffNativeAdapter()
    func beginAccountOperation() throws -> UInt64 { try SideloadService.beginAccountOperation() }
    func validateDeveloperSession(_ stateJSON: String, activationLease: UInt64) async throws -> [String: Any] {
        try await Task.detached(priority: .userInitiated) {
            try SideloadService.validateDeveloperSession(stateJSON, activationLease: activationLease)
        }.value
    }
    func commitDeveloperSession(_ handle: String) throws -> [String: Any] {
        try SideloadService.commitDeveloperSession(handle)
    }
    func discardDeveloperSession(_ handle: String) { SideloadService.discardDeveloperSession(handle) }
}
#endif

extension MirsaTokenHandoff {
    static func configureIntegratedBridge() {
        #if MIRSA_TOKEN_HANDOFF_FFI
        shared.bridge = MirsaTokenHandoffNativeAdapter.shared
        #endif
    }
}
