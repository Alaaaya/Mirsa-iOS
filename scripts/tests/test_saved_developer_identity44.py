#!/usr/bin/env python3
"""Execute extracted production identity methods with synchronized, independent I/O seams.
Portable seam coverage only, not an Apple SDK build or Rust session-race proof.
"""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[2]
source = (root / "ios-app/Apps/AppsStore.swift").read_text()
view = (root / "ios-app/Apps/AppsView.swift").read_text()
bridge = (root / "ios-app/Apps/SideloadService.swift").read_text()
renewal = "final class RenewalOperation:" + bridge.split("final class RenewalOperation:", 1)[1].split("\nenum SideloadError:", 1)[0]
helpers = source[source.index("    private var loginBusyOwner"):source.index("    @Published var progress:")]
helpers = helpers.replace("@Published ", "")
account = source[source.index("    private func cancelRenewals()"):source.index("    /// Team ID of the certificate")]
assert source.index("restoreSavedDeveloperIdentity()", source.index("    private init()")) < source.index("Self.cleanNestedLeftovers()", source.index("    private init()"))
assert 'Task { await store.refreshAccount() }' in view
assert 'store.account?.email ?? store.savedDeveloperEmail' in view
harness = r'''
import Foundation
final class PromptBridge { static let shared = PromptBridge(); func cancelAll() {} }
struct Login { var email: String; var password: String }
enum Failure: Error { case offline }
// Immutable static holders; every mutable field is protected by the same lock.
final class State: @unchecked Sendable {
    let lock = NSLock()
    var saved: Login? = Login(email: "Saved@Example.com", password: "secret")
    var session: String? = "Saved@Example.com"
    var failInfo = false
    var failLogin = false
    var foregroundRequired = false
    var credentialReadModes: [Bool] = []
    var nextLogin: Gate?
    var nextInfo: Gate?
    func withLock<T>(_ body: (State) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }; return try body(self)
    }
}
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?
    private let release = DispatchSemaphore(value: 0)
    func block() {
        lock.lock(); entered = true
        let current = waiter; waiter = nil; lock.unlock()
        current?.resume()
        precondition(release.wait(timeout: .now() + 10) == .success, "fixture gate timed out")
    }
    func waitForEntry() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if entered { lock.unlock(); continuation.resume() }
            else { waiter = continuation; lock.unlock() }
        }
    }
    func open() { release.signal() }
}
enum Fixture { static let state = State() }
// Native control is mocked here; the separate renewal-control harness tests Rust.
func al_sl_renewal_create_with_policy(_ policy: Int32) -> UInt64 { 1 }
func al_sl_renewal_cancel(_ id: UInt64) {}
func al_sl_renewal_free(_ id: UInt64) {}
enum SideloadError: Error { case message(String), renewalUnconfirmed, renewalForegroundRequired }
enum MirsaRenewalCoordinator { static func cancel() {} }
enum Keychain {
    struct Failure: Error {}
    static func readLogin(noninteractive: Bool = false) throws -> Login? {
        Fixture.state.withLock { state in
            state.credentialReadModes.append(noninteractive)
            return state.saved
        }
    }
    static func writeLogin(email: String, password: String) throws {
        Fixture.state.withLock { $0.saved = Login(email: email, password: password) }
    }
    static func wipe() { Fixture.state.withLock { $0.saved = nil } }
}
enum L { static func t(_ s: String) -> String { s } }
enum SideloadService {
    static var isLoggedIn: Bool { Fixture.state.withLock { $0.session != nil } }
    static func renewalSessionActive(_ operation: RenewalOperation) throws -> Bool { isLoggedIn }
    static func login(email: String, password: String, renewal: RenewalOperation? = nil) throws -> [String: Any] {
        let input = Fixture.state.withLock { s -> (Gate?, Bool) in
            let gate = s.nextLogin; s.nextLogin = nil; return (gate, s.failLogin)
        }
        input.0?.block()
        if renewal != nil && Fixture.state.withLock({ $0.foregroundRequired }) {
            throw SideloadError.renewalForegroundRequired
        }
        if input.1 { throw Failure.offline }
        // Model the existing Rust behavior deliberately: stale commits are NOT fixed here.
        Fixture.state.withLock { $0.session = email }
        return [:]
    }
    static func logout() { Fixture.state.withLock { $0.session = nil } }
    static func accountInfo() throws -> [String: Any] {
        let input = Fixture.state.withLock { s -> (Gate?, String, Bool) in
            let gate = s.nextInfo; s.nextInfo = nil
            return (gate, s.session ?? "", s.failInfo)
        }
        input.0?.block()
        if input.2 { throw Failure.offline }
        return ["email": input.1]
    }
}
struct AccountState {
    var email = ""; var teamName = ""; var teamID = ""; var certSerial = ""
    var certStatus = ""; var certExpires: Date?; var appIDsAvailable: Int?; var appIDsMax: Int?
}
@MainActor final class AppsStore {
    var account: AccountState?; var savedDeveloperEmail: String?
    private var accountGeneration = UUID()
    private var renewals: [String: Task<Bool, Never>] = [:]
    private var renewalOperations: [String: RenewalOperation] = [:]
    var error: String?; var needsRepair = false
    static var isSetupMode = false
    var containerCertMismatch = false
    init() { restoreSavedDeveloperIdentity() }
    static func withNextStep(_ text: String) -> String { text }
    func scheduleBackgroundRefresh() {}
    func resignContainerIfCertChanged() async {}
'''
tests = r'''
}
@main struct Run {
    @MainActor static func main() async {
        let store = AppsStore()
        precondition(store.savedDeveloperEmail == "Saved@Example.com" && store.account == nil)
        Fixture.state.withLock { $0.failInfo = true }
        await store.refreshAccount()
        precondition(store.account == nil && store.savedDeveloperEmail == "Saved@Example.com")
        Fixture.state.withLock { $0.failInfo = false; $0.session = nil }
        // Exercises the real ensureSession credential-restoration branch.
        await store.refreshAccount()
        precondition(store.account?.email == "Saved@Example.com")
        Fixture.state.withLock { $0.session = "wrong@example.com" }
        store.account = nil
        await store.refreshAccount()
        precondition(store.account == nil)
        Fixture.state.withLock { $0.session = "Saved@Example.com" }
        let info = Gate()
        Fixture.state.withLock { $0.nextInfo = info }
        let refresh = Task { await store.refreshAccount() }
        await info.waitForEntry()
        await store.signIn(email: "new@example.com", password: "new")
        info.open(); await refresh.value
        precondition(store.account?.email == "new@example.com" && store.busy == nil)
        let logoutInfo = Gate()
        Fixture.state.withLock { $0.nextInfo = logoutInfo }
        let pendingInfo = Task { await store.refreshAccount() }
        await logoutInfo.waitForEntry()
        store.signOut()
        logoutInfo.open(); await pendingInfo.value
        precondition(store.account == nil && store.savedDeveloperEmail == nil)
        // Regression: logout must release suspended login's busy immediately.
        let login = Gate()
        Fixture.state.withLock { $0.nextLogin = login }
        let pendingLogin = Task { await store.signIn(email: "stale@example.com", password: "x") }
        await login.waitForEntry()
        precondition(store.busy != nil)
        store.signOut()
        precondition(store.busy == nil)
        login.open(); await pendingLogin.value
        precondition(store.busy == nil && store.account == nil && store.savedDeveloperEmail == nil)
        precondition(try! Keychain.readLogin() == nil)
        // Stale login cannot clear newer login ownership on return.
        let oldGate = Gate(), newGate = Gate()
        Fixture.state.withLock { $0.nextLogin = oldGate }
        let old = Task { await store.signIn(email: "old@example.com", password: "x") }
        await oldGate.waitForEntry()
        Fixture.state.withLock { $0.nextLogin = newGate }
        let newer = Task { await store.signIn(email: "latest@example.com", password: "x") }
        await newGate.waitForEntry()
        oldGate.open(); await old.value
        precondition(store.busy == L.t("login.button") && store.account == nil)
        newGate.open(); await newer.value
        precondition(store.busy == nil && store.account?.email == "latest@example.com")
        // Same text still represents a different busy owner.
        let unrelated = Gate()
        Fixture.state.withLock { $0.nextLogin = unrelated }
        let pending = Task { await store.signIn(email: "unused@example.com", password: "x") }
        await unrelated.waitForEntry()
        store.busy = L.t("login.button")
        store.signOut()
        precondition(store.busy == L.t("login.button"))
        unrelated.open(); await pending.value
        precondition(store.busy == L.t("login.button"))
        store.busy = "install"
        await store.signIn(email: "keep@example.com", password: "x")
        precondition(store.busy == "install")
        store.signOut()
        precondition(store.busy == "install")
        store.busy = nil
        Fixture.state.withLock { $0.failLogin = true }
        await store.signIn(email: "fail@example.com", password: "x")
        precondition(store.busy == nil && store.account == nil)
        let empty = AppsStore()
        precondition(empty.savedDeveloperEmail == nil && empty.account == nil)
        // A modeled expired-session challenge exits without changing saved credentials.
        let background = AppsStore()
        Fixture.state.withLock { state in
            state.session = nil
            state.saved = Login(email: "background@example.com", password: "unchanged")
            state.failLogin = false
            state.foregroundRequired = true
            state.credentialReadModes = []
        }
        let challenged = await background.ensureSession(renewal: RenewalOperation())
        precondition(!challenged)
        precondition(Fixture.state.withLock { state in
            state.session == nil && state.saved?.password == "unchanged"
                && !state.credentialReadModes.isEmpty && state.credentialReadModes.allSatisfy { $0 }
        })
        // A silent restore also uses no-UI for its final ownership recheck.
        Fixture.state.withLock { $0.foregroundRequired = false; $0.credentialReadModes = [] }
        let restored = await background.ensureSession(renewal: RenewalOperation())
        precondition(restored)
        precondition(Fixture.state.withLock { state in
            state.session == "background@example.com" && state.saved?.password == "unchanged"
                && state.credentialReadModes.count >= 2 && state.credentialReadModes.allSatisfy { $0 }
        })
        print("PASS production controlled restore challenge-exit and silent restore use no-UI credential and ownership reads")
        print("PASS extracted production methods: saved presentation, failed verify retention, credential restore, independent remote mismatch, suspended refresh switch/logout, suspended login logout release, newer login ownership, unrelated same-text busy ownership, login failure, empty cache")
        print("LIMIT: modeled stale Rust session commits persist; no native SDK/first-frame timing claim")
    }
}
'''
with tempfile.TemporaryDirectory() as temp:
    swift = Path(temp) / "Identity.swift"
    swift.write_text(harness.replace("@MainActor final class AppsStore {", renewal + "\n@MainActor final class AppsStore {") + helpers + account + tests)
    executable = str(Path(temp) / "identity")
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5", "-parse-as-library", str(swift), "-o", executable], check=True)
    subprocess.run([executable], check=True, timeout=30)
