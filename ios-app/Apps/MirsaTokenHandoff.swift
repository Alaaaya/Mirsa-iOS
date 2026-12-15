import Foundation
import SwiftUI
import UIKit
import CryptoKit

/// Integration adapter must use Rust STAGE -> checked Keychain -> COMMIT, never legacy import/login.
@MainActor
protocol MirsaTokenHandoffBridge: AnyObject {
    func beginAccountOperation() throws -> UInt64
    func validateDeveloperSession(_ stateJSON: String, activationLease: UInt64) async throws -> [String: Any]
    func commitDeveloperSession(_ handle: String) throws -> [String: Any]
    func discardDeveloperSession(_ handle: String)
}

@MainActor
final class MirsaTokenHandoff: ObservableObject {
    static let shared = MirsaTokenHandoff()
    /// Remains false until parent integrates latest native baseline, native compile and crosslanguage proof.
    #if MIRSA_TOKEN_HANDOFF_FFI
    static let enabled = true
    #else
    static let enabled = false
    #endif
    weak var bridge: (any MirsaTokenHandoffBridge)?
    @Published var showing = false
    @Published private(set) var message = ""
    @Published private(set) var fingerprint: String?
    @Published private(set) var working = false
    private var approval: Approval?
    private var identityProvider: () throws -> MirsaTokenHandoffWire.Identity
    private var storeProvider: (String) -> any MirsaTokenHandoffStateStore
    private var fileProvider: (Bool) throws -> any MirsaTokenHandoffFileStore
    private var protectedData: () -> Bool
    private var sessionActive: () -> Bool
    private var accountPublisher: @MainActor ([String: Any], UUID) -> Void
    private var acquireLease: @MainActor (Bool) -> UUID?
    private var ownsLease: @MainActor (UUID) -> Bool
    private var foreground: () -> Bool
    private var clock: () -> UInt64
    private var restoredThisLaunch = false
    private var epoch: UInt64 = 0
    private var foregroundTask: (id: UUID, task: Task<Void, Never>)?
    private(set) var restoreError: String?

    private func cancelForegroundRestore() {
        foregroundTask?.task.cancel()
        foregroundTask = nil
        working = false
    }

    private struct Approval {
        let snapshot: MirsaTokenHandoffState
        let inbox: Data
        let opened: MirsaTokenHandoffWire.Opened
        let candidate: String
        let account: [String: Any]
        let tokenExpiry: UInt64
        let identity: MirsaTokenHandoffWire.Identity
        let lease: UUID
    }

    init(identity: @escaping () throws -> MirsaTokenHandoffWire.Identity = MirsaTokenHandoff.runtimeIdentity,
         store: @escaping (String) -> any MirsaTokenHandoffStateStore = { MirsaTokenHandoffKeychain(group: $0) },
         files: @escaping (Bool) throws -> any MirsaTokenHandoffFileStore = { try MirsaTokenHandoffFiles(create: $0) },
         protectedData: @escaping () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
         sessionActive: @escaping () -> Bool = { SideloadService.isLoggedIn },
         publish: @escaping @MainActor ([String: Any], UUID) -> Void = { AppsStore.shared.publishValidatedTokenAccount($0, lease: $1) },
         acquireLease: @escaping @MainActor (Bool) -> UUID? = { AppsStore.shared.beginTokenValidation(restoring: $0) },
         ownsLease: @escaping @MainActor (UUID) -> Bool = { AppsStore.shared.ownsTokenValidation($0) },
         foreground: @escaping () -> Bool = { UIApplication.shared.applicationState == .active },
         clock: @escaping () -> UInt64 = { UInt64(Date().timeIntervalSince1970) }) {
        identityProvider = identity; storeProvider = store; self.foreground = foreground; self.clock = clock
        fileProvider = files; self.protectedData = protectedData; accountPublisher = publish
        self.acquireLease = acquireLease; self.ownsLease = ownsLease; self.sessionActive = sessionActive
    }

    /// True when the signed keychain-access-groups grant the application identifier
    /// group: either literally, or through the free-provisioning wildcard `TEAM.*`
    /// that installed Mirsa 8.544.44 carries. No other wildcard shape is accepted.
    nonisolated static func keychainGroupsCover(_ groups: [String], appID: String, team: String) -> Bool {
        if groups.contains(appID) { return true }
        return groups.contains { group in
            guard group.hasSuffix(".*") else { return false }
            let prefix = String(group.dropLast(1)) // keeps the trailing "."
            return prefix == team + "." && appID.hasPrefix(prefix) && !prefix.contains("*")
        }
    }

    static func runtimeIdentity() throws -> MirsaTokenHandoffWire.Identity {
        guard let e = MirsaTokenHandoffRuntimeEntitlements(),
              let appID = e["application-identifier"] as? String,
              let team = e["com.apple.developer.team-identifier"] as? String,
              let groups = e["keychain-access-groups"] as? [String],
              let bundle = Bundle.main.bundleIdentifier,
              keychainGroupsCover(groups, appID: appID, team: team),
              appID.hasSuffix("." + bundle) else { throw MirsaTokenHandoffWire.Failure.identity }
        // The checked session item always lives in the access group named by the
        // application identifier (TEAM.bundle). That value is stable across every
        // in-place re-sign that preserves identity, unlike the signature, profile
        // or the literal entitlement list (explicit group vs free `TEAM.*`).
        let identity = MirsaTokenHandoffWire.Identity(bundleID: bundle, teamID: team,
            applicationIdentifier: appID, keychainGroup: appID)
        try identity.check(["bundle_id": bundle, "team_id": team, "application_identifier": appID, "keychain_group": appID])
        return identity
    }

    func present() { showing = true }
    func backgrounded() {
        cancelForegroundRestore()
        invalidateApproval()
        // A manual comparison never survives scene changes or device lock.
    }
    private func invalidateApproval() {
        epoch &+= 1
        if let handle = approval?.candidate { bridge?.discardDeveloperSession(handle) }
        approval = nil; fingerprint = nil
    }
    private func requireForeground() throws {
        guard foreground(), protectedData() else { throw MirsaTokenHandoffWire.Failure.inactive }
    }
    private func fail() {
        message = text("تعذّر نقل الجلسة بأمان. حسابك السابق لم يُحذف. أعد فتح مرسى وابدأ الاستلام من جديد.",
                       "The secure transfer could not complete. Your previous account was not deleted. Reopen Mirsa and start receiving again.")
    }
    /// Explicit action creates the private directory before any producer bootstrap exists.
    func beginReceiving() {
        guard !working else { return }
        invalidateApproval(); working = true; defer { working = false }
        do {
            try requireForeground(); let identity = try identityProvider()
            let files = try fileProvider(true)
            guard let bootstrap = try files.read("bootstrap.json", limit: MirsaTokenHandoffWire.requestLimit) else {
                message = text("افتح a-Shell وشغّل أمر مرسى نفسه لتحضير النقل، ثم ارجع واضغط «استلام الجلسة». لا تحذف التطبيق.",
                               "Open a-Shell and run the same Mirsa command to prepare the transfer, then return and tap Receive session. Do not delete the app.")
                return
            }
            let (request, key) = try MirsaTokenHandoffWire.request(bootstrap: bootstrap, identity: identity, now: clock())
            let store = storeProvider(identity.keychainGroup)
            var state = try store.load()
            // Never overwrite active credentials when creating a new pending request.
            state.pending = .init(request: request, recipientKey: key)
            try store.save(state)
            do { try files.writeRequest(request.json) }
            catch { state.pending = nil; try store.save(state); throw error }
            message = text("طلب الاستلام جاهز لعشر دقائق كحد أقصى. ارجع إلى a-Shell لتكملة النقل، ثم افتح مرسى لمقارنة رمز الأمان كاملًا. هوية الجهاز المرسلة لم تُوثّق بعد.",
                           "The receive request is ready for up to ten minutes. Return to a-Shell to finish sending, then reopen Mirsa to compare the entire security code. The supplied device identity is not yet verified.")
        } catch { fail() }
    }

    /// Runs at foreground / exact parameterless URL only. No timer, background polling or implicit Receive.
    func foregrounded() async {
        await joinForegroundRestore()
    }

    /// Foreground, refresh and renewal share one operation, including any pending transfer.
    /// A waiter never allocates an activation lease or cancels another waiter's work.
    private func joinForegroundRestore() async {
        if let current = foregroundTask { await current.task.value; return }
        guard !working, !Task.isCancelled else { return }
        let id = UUID()
        working = true
        restoreError = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.foregroundTask?.id == id {
                    self.foregroundTask = nil
                    self.working = false
                }
            }
            await self.performForegroundRestore()
        }
        foregroundTask = (id, task)
        await task.value
    }

    private func performForegroundRestore() async {
        do {
            try Task.checkCancellation()
            try requireForeground(); let identity = try identityProvider()
            let store = storeProvider(identity.keychainGroup)
            let keychainStart = Date()
            let snapshot = try store.load()
            NSLog("[mirsa-session] stage=keychain-load milliseconds=%.0f",
                  Date().timeIntervalSince(keychainStart) * 1000)
            guard let pending = snapshot.pending else {
                try await restoreIfNeeded(snapshot, identity: identity)
                return
            }
            guard let bridge else { return }
            try pending.request.validate(identity: identity, now: clock())
            let files = try fileProvider(false)
            guard let inbox = try files.read("inbox.json", limit: MirsaTokenHandoffWire.inboxLimit) else { return }
            if let current = approval, current.snapshot == snapshot, current.inbox == inbox { return }
            invalidateApproval()
            let opened = try MirsaTokenHandoffWire.open(inbox: inbox, request: pending.request,
                recipientKey: pending.recipientKey, identity: identity, now: clock())
            guard snapshot.lastConsumedID != opened.requestID else { throw MirsaTokenHandoffWire.Failure.changed }
            try Self.checkTokenShape(opened.plaintext, expectedTeam: identity.teamID)
            guard let json = String(data: opened.plaintext, encoding: .utf8) else { throw MirsaTokenHandoffWire.Failure.invalid }
            // Rust validation is nonpublishing and does not mutate the active SESSION.
            guard let lease = acquireLease(false) else { throw MirsaTokenHandoffWire.Failure.changed }
            let activationLease = try bridge.beginAccountOperation() // Synchronous intent, BEFORE any await.
            let validationEpoch = epoch
            let validated = try await bridge.validateDeveloperSession(json, activationLease: activationLease)
            let handle = try MirsaTokenHandoffWire.string(validated, "validation_handle", max: 512)
            do {
                try Task.checkCancellation()
                try requireForeground()
                guard ownsLease(lease), epoch == validationEpoch, try identityProvider() == identity, try store.load() == snapshot,
                      try files.read("inbox.json", limit: MirsaTokenHandoffWire.inboxLimit) == inbox else { throw MirsaTokenHandoffWire.Failure.changed }
                try pending.request.validate(identity: identity, now: clock())
                guard let stagedAccount = validated["account"] as? [String: Any] else { throw MirsaTokenHandoffWire.Failure.invalid }
                try Self.checkValidatedAccount(stagedAccount, expectedTeam: identity.teamID)
                let expiry = try MirsaTokenHandoffWire.integer(validated, "token_expiry")
                approval = Approval(snapshot: snapshot, inbox: inbox, opened: opened, candidate: handle,
                    account: stagedAccount, tokenExpiry: expiry, identity: identity, lease: lease)
                fingerprint = opened.fingerprint; showing = true
                message = text("قارن الرمز كاملًا مع الرمز الظاهر في a-Shell. وافق فقط إذا تطابقت كل المجموعات. هذه مقارنة يدوية وليست إثباتًا عتاديًا لهوية الجهاز.",
                               "Compare the entire code with the independent code shown in a-Shell. Approve only if every group matches. This is manual recipient binding, not hardware attestation.")
            } catch { bridge.discardDeveloperSession(handle); throw error }
        } catch {
            // Do not let an older suspended operation invalidate a newer foreground/login.
            guard !Task.isCancelled else { return }
            invalidateApproval()
            if let failure = error as? MirsaTokenHandoffWire.Failure, case .expired = failure {
                restoreError = text("انتهت صلاحية الجلسة المحفوظة. سجّل الدخول من جديد.",
                                    "The saved session expired. Sign in again.")
            } else {
                restoreError = text("تعذّر التحقق من الجلسة المحفوظة. تحقق من الاتصال وحاول مجددًا.",
                                    "Could not verify the saved session. Check your connection and try again.")
            }
            if showing { fail() }
        }
    }

    func approveExactTranscript() {
        guard !working, let a = approval, let bridge else { return }
        working = true; defer { working = false }
        do {
            try requireForeground()
            let identity = try identityProvider(), store = storeProvider(identity.keychainGroup)
            guard ownsLease(a.lease), identity == a.identity, fingerprint == a.opened.fingerprint,
                  try store.load() == a.snapshot, let pending = a.snapshot.pending else { throw MirsaTokenHandoffWire.Failure.changed }
            try pending.request.validate(identity: identity, now: clock())
            let files = try fileProvider(false)
            guard try files.read("inbox.json", limit: MirsaTokenHandoffWire.inboxLimit) == a.inbox else { throw MirsaTokenHandoffWire.Failure.changed }
            var committed = a.snapshot
            committed.pending = nil; committed.lastConsumedID = a.opened.requestID
            committed.active = .init(stateJSON: a.opened.plaintext, tokenExpiry: a.tokenExpiry, identity: identity)
            // All token state + consumed nonce + recipient private-key removal atomically persisted first.
            try store.save(committed)
            do {
                // Persistence can cross a TTL boundary; checked rollback below preserves prior state.
                try requireForeground()
                try pending.request.validate(identity: identity, now: clock())
                guard a.tokenExpiry == 0 || clock() < a.tokenExpiry else { throw MirsaTokenHandoffWire.Failure.expired }
                guard ownsLease(a.lease) else { throw MirsaTokenHandoffWire.Failure.changed }
                let account = try bridge.commitDeveloperSession(a.candidate)
                accountPublisher(account, a.lease)
            } catch {
                // Rust commit is non-network and must leave its old active session on any failure.
                // If rollback itself fails, never claim activation; revalidation on next open recovers checked state.
                try store.save(a.snapshot)
                throw error
            }
            approval = nil; fingerprint = nil; restoredThisLaunch = true
            try? files.removeInbox(ifUnchanged: a.inbox)
            message = text("تم استلام الجلسة والتحقق من الحساب. لم تُنقل كلمة مرورك.",
                           "Session received and account verified. Your password was not transferred.")
        } catch { invalidateApproval(); fail() }
    }

    func reject() {
        invalidateApproval()
        // Remove only the pending recipient key; active credentials remain untouched.
        do {
            let identity = try identityProvider(), store = storeProvider(identity.keychainGroup)
            var state = try store.load(); state.pending = nil; try store.save(state)
            message = text("أُلغي النقل. حسابك الحالي لم يتغيّر.", "Transfer cancelled. Your current account is unchanged.")
        } catch { fail() }
    }

    private func restoreIfNeeded(_ state: MirsaTokenHandoffState, identity: MirsaTokenHandoffWire.Identity, background: Bool = false) async throws {
        // Never replace an already working manually signed-in account on foreground/launch.
        guard !sessionActive(), !restoredThisLaunch, let active = state.active, let bridge else { return }
        guard active.identity == identity, active.tokenExpiry == 0 || clock() < active.tokenExpiry,
              let json = String(data: active.stateJSON, encoding: .utf8) else { throw MirsaTokenHandoffWire.Failure.expired }
        try Self.checkTokenShape(active.stateJSON, expectedTeam: identity.teamID)
        // Even unknown expiry is revalidated with Apple on process launch, never treated as indefinitely valid.
        guard let lease = acquireLease(true) else { throw MirsaTokenHandoffWire.Failure.changed }
        let activationLease = try bridge.beginAccountOperation() // Never reserve inside detached work.
        let validationEpoch = epoch
        let candidate = try await bridge.validateDeveloperSession(json, activationLease: activationLease)
        let handle = try MirsaTokenHandoffWire.string(candidate, "validation_handle", max: 512)
        do {
            try Task.checkCancellation()
            if !background { try requireForeground() }
            guard let stagedAccount = candidate["account"] as? [String: Any] else { throw MirsaTokenHandoffWire.Failure.invalid }
            try Self.checkValidatedAccount(stagedAccount, expectedTeam: identity.teamID)
            guard ownsLease(lease), epoch == validationEpoch, try storeProvider(identity.keychainGroup).load() == state,
                  try identityProvider() == identity else { throw MirsaTokenHandoffWire.Failure.changed }
            guard active.tokenExpiry == 0 || clock() < active.tokenExpiry,
                  ownsLease(lease) else { throw MirsaTokenHandoffWire.Failure.expired }
            let commitStart = Date()
            let account = try bridge.commitDeveloperSession(handle)
            NSLog("[mirsa-session] stage=commit milliseconds=%.0f",
                  Date().timeIntervalSince(commitStart) * 1000)
            accountPublisher(account, lease); restoredThisLaunch = true
        } catch { bridge.discardDeveloperSession(handle); throw error }
    }

    static func checkValidatedAccount(_ account: [String: Any], expectedTeam: String) throws {
        guard account["session_validated"] as? Bool == true,
              account["certificate_loaded"] as? Bool == false,
              account["team_id"] as? String == expectedTeam else { throw MirsaTokenHandoffWire.Failure.identity }
    }

    static func checkTokenShape(_ data: Data, expectedTeam: String) throws {
        let o = try MirsaTokenHandoffWire.canonicalObject(data, limit: MirsaTokenHandoffWire.payloadLimit)
        try MirsaTokenHandoffWire.exact(o, ["schema_version", "email", "adsid", "xcode_auth_token", "token_duration", "token_expiry", "team_id", "anisette_url", "anisette_state"])
        guard try MirsaTokenHandoffWire.integer(o, "schema_version") == 1,
              try MirsaTokenHandoffWire.string(o, "team_id", max: 32) == expectedTeam else { throw MirsaTokenHandoffWire.Failure.identity }
        let adsid = try MirsaTokenHandoffWire.string(o, "adsid", max: 128)
        guard adsid.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }) else { throw MirsaTokenHandoffWire.Failure.invalid }
        _ = try MirsaTokenHandoffWire.integer(o, "token_duration"); _ = try MirsaTokenHandoffWire.integer(o, "token_expiry")
        _ = try MirsaTokenHandoffWire.string(o, "email", max: 254)
        _ = try MirsaTokenHandoffWire.string(o, "xcode_auth_token", max: 65536)
        _ = try MirsaTokenHandoffWire.string(o, "anisette_url", max: 2048)
        _ = try MirsaTokenHandoffWire.base64(o, "anisette_state")
        // Rust owns vetted HTTPS provider, exact XML plist/data types, and genuine listTeams checks.
    }

    /// Own native-password success only. No incoming-file import, auth, signing or identity migration.
    /// Caller must check its Swift generation after login/export and before this synchronous call.
    func persistOwnDeveloperSession(_ tokenJSON: String) throws {
        try requireForeground()
        let identity = try identityProvider()
        let data = Data(tokenJSON.utf8)
        try Self.checkTokenShape(data, expectedTeam: identity.teamID)
        let object = try MirsaTokenHandoffWire.canonicalObject(data, limit: MirsaTokenHandoffWire.payloadLimit)
        let expiry = try MirsaTokenHandoffWire.integer(object, "token_expiry")
        guard expiry == 0 || clock() < expiry else { throw MirsaTokenHandoffWire.Failure.expired }
        let store = storeProvider(identity.keychainGroup)
        var state = try store.load()
        // Retain the exact signing identity, old access group and unrelated envelope metadata.
        // This replaces only our own completed login's restore material, not the live Rust session.
        state.active = .init(stateJSON: data, tokenExpiry: expiry, identity: identity)
        state.pending = nil
        try store.save(state)
        invalidateApproval()
        restoredThisLaunch = false
    }

    /// Presence is independent of expiry: a failed/expired token must not fall through to password login.
    var hasPersistedTokenState: Bool {
        guard Self.enabled else { return false }
        do {
            let identity = try identityProvider()
            return try storeProvider(identity.keychainGroup).load().active != nil
        } catch { return true } // Storage/identity failure is fail-closed, never password fallback.
    }

    /// Saved material is a restore opportunity only, never proof of an authenticated account.
    var hasCheckedPersistedSession: Bool {
        guard Self.enabled, let identity = try? identityProvider(),
              let state = try? storeProvider(identity.keychainGroup).load(),
              let active = state.active, active.identity == identity else { return false }
        return active.tokenExpiry == 0 || clock() < active.tokenExpiry
    }
    /// Restores only a previously approved active session. No inbox, password or UI.
    /// Keychain denies access before first unlock. Identity, lease, epoch, expiry,
    /// remote validation and staged commit are identical to foreground restoration.
    func restoreForBackgroundRenewal() async -> Bool {
        guard Self.enabled, bridge != nil, !working, approval == nil,
              !Task.isCancelled else { return false }
        working = true
        defer { working = false }
        do {
            let identity = try identityProvider()
            let state = try storeProvider(identity.keychainGroup).load()
            guard state.pending == nil, state.active != nil else { return false }
            try await restoreIfNeeded(state, identity: identity, background: true)
            return !Task.isCancelled && sessionActive()
        } catch {
            restoreError = error.localizedDescription
            return false
        }
    }

    func restoreForEnsureSession() async -> Bool {
        guard Self.enabled, bridge != nil, !Task.isCancelled else { return false }
        let requestEpoch = epoch
        await joinForegroundRestore()
        // Explicit account changes and backgrounding invalidate every old waiter,
        // even if a different account has become active before it resumes.
        guard !Task.isCancelled, requestEpoch == epoch, foreground(), protectedData() else { return false }
        if approval != nil {
            restoreError = text("أكمل مقارنة رمز نقل الجلسة أولًا.",
                                "Complete the session transfer code comparison first.")
            return false
        }
        return restoredThisLaunch && sessionActive()
    }
    func clearImportedSession() throws {
        cancelForegroundRestore()
        invalidateApproval(); let identity = try identityProvider()
        let store = storeProvider(identity.keychainGroup)
        var state = try store.load(); state.active = nil; state.pending = nil
        try store.save(state); restoredThisLaunch = false
    }

    static func accepts(_ url: URL) -> Bool {
        url.scheme == "mirsa" && url.host == "token-handoff" && url.user == nil && url.password == nil &&
        url.port == nil && url.query == nil && url.fragment == nil && (url.path.isEmpty || url.path == "/")
    }
    func text(_ ar: String, _ en: String) -> String { MirsaTokenHandoffStrings.translate(en, arabic: ar) }
}
