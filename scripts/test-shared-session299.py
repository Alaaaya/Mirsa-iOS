#!/usr/bin/env python3
"""Compile the production restore coordinator/commit gates against a delayed, secret-free bridge."""
import os
import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/MirsaTokenHandoff.swift").read_text()
store = (root / "ios-app/Apps/AppsStore.swift").read_text()
status = store.split("func ensureSession() async -> Bool {", 1)[1].split("func refreshAccount()", 1)[0]
assert "beginAccountOperation" not in status, "status must not invalidate activation"
for explicit in ("signIn(email:", "signOut()"):
    body = store.split("func " + explicit, 1)[1].split("\n    }", 1)[0]
    assert "beginAccountOperation()" in body and ".backgrounded()" in body

def method(name):
    start = source.index("    " + name)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]

production = "\n".join(method(name) for name in [
    "private func cancelForegroundRestore()", "func backgrounded()", "func foregrounded()",
    "private func joinForegroundRestore()", "private func restoreIfNeeded(",
    "func restoreForEnsureSession()"
])
shim = r"""
import Foundation
enum TestFailure: Error { case failed }
enum MirsaTokenHandoffWire {
    enum Failure: Error { case expired, changed, invalid, inactive }
    struct Identity: Equatable { let keychainGroup = "synthetic"; let teamID = "SYNTHETIC" }
    static func string(_ o: [String: Any], _ key: String, max: Int) throws -> String {
        guard let s = o[key] as? String, s.count <= max else { throw Failure.invalid }; return s
    }
}
struct MirsaTokenHandoffState: Equatable {
    struct Active: Equatable {
        var identity = MirsaTokenHandoffWire.Identity()
        var tokenExpiry: UInt64 = 9000
        var stateJSON = Data("synthetic-state".utf8)
    }
    var active: Active? = Active()
}
@MainActor final class Store {
    var state = MirsaTokenHandoffState()
    func load() throws -> MirsaTokenHandoffState { state }
}
@MainActor final class Bridge {
    var operations: UInt64 = 0, validations = 0, commits = 0, discards = 0
    var delayed = true, failed = false
    var started: CheckedContinuation<Void, Never>?
    var gate: CheckedContinuation<Void, Never>?
    func beginAccountOperation() throws -> UInt64 { operations += 1; return operations }
    func validateDeveloperSession(_ json: String, activationLease: UInt64) async throws -> [String: Any] {
        validations += 1
        if delayed {
            await withCheckedContinuation { gate = $0; started?.resume(); started = nil }
        }
        if failed { throw TestFailure.failed }
        guard activationLease == operations else { throw MirsaTokenHandoffWire.Failure.changed }
        return ["validation_handle": "synthetic", "account": ["session_validated": true]]
    }
    func commitDeveloperSession(_ handle: String) throws -> [String: Any] { commits += 1; return [:] }
    func discardDeveloperSession(_ handle: String) { discards += 1 }
    func wait() async { if gate != nil { return }; await withCheckedContinuation { started = $0 } }
    func release() { gate?.resume(); gate = nil }
}
@MainActor final class Coordinator {
    static let enabled = true
    var foregroundTask: (id: UUID, task: Task<Void, Never>)?
    var working = false, restoredThisLaunch = false, inForeground = true, leaseValid = true
    var epoch: UInt64 = 0, now: UInt64 = 1100
    var restoreError: String?, approval: Bool?
    var bridge: Bridge? = Bridge(), store = Store(), published = 0
    let lease = UUID()
    func foreground() -> Bool { inForeground }
    func protectedData() -> Bool { true }
    func sessionActive() -> Bool { published > 0 }
    func clock() -> UInt64 { now }
    func identityProvider() throws -> MirsaTokenHandoffWire.Identity { .init() }
    func storeProvider(_ group: String) -> Store { store }
    func acquireLease(_ restoring: Bool) -> UUID? { leaseValid ? lease : nil }
    func ownsLease(_ value: UUID) -> Bool { leaseValid && value == lease }
    func accountPublisher(_ account: [String: Any], _ lease: UUID) { published += 1 }
    func requireForeground() throws { if !inForeground { throw MirsaTokenHandoffWire.Failure.inactive } }
    func invalidateApproval() { epoch += 1 }
    static func checkTokenShape(_ data: Data, expectedTeam: String) throws {}
    static func checkValidatedAccount(_ account: [String: Any], expectedTeam: String) throws {}
    func text(_ ar: String, _ en: String) -> String { en }
    func performForegroundRestore() async {
        do {
            try Task.checkCancellation()
            try requireForeground()
            try await restoreIfNeeded(store.load(), identity: identityProvider())
        } catch { if !Task.isCancelled { invalidateApproval(); restoreError = "verification failed" } }
    }
"""
checks = r"""
}
@main struct Runner {
    @MainActor static func join(_ c: Coordinator) async -> Task<Bool, Never> {
        var task: Task<Bool, Never>!
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            task = Task { @MainActor in started.resume(); return await c.restoreForEnsureSession() }
        }
        return task
    }
    @MainActor static func main() async {
        let c = Coordinator(), b = Bridge()
        c.bridge = b
        let launch = Task { @MainActor in await c.foregrounded() }
        await b.wait()
        let refresh = await join(c), renew = await join(c)
        precondition(b.operations == 1 && b.validations == 1)
        b.release(); await launch.value
        let r = await refresh.value, n = await renew.value
        precondition(r && n && b.commits == 1 && c.published == 1 && !c.working)
        precondition(c.foregroundTask == nil)
        let later = await c.restoreForEnsureSession()
        precondition(later && b.operations == 1)

        for signedOut in [false, true] {
            let c = Coordinator(), b = Bridge(); c.bridge = b
            let launch = Task { @MainActor in await c.foregrounded() }
            await b.wait()
            let waiter = await join(c)
            c.backgrounded(); c.leaseValid = false
            _ = try! b.beginAccountOperation()
            if signedOut { c.store.state.active = nil }
            b.release(); await launch.value
            let result = await waiter.value
            precondition(!result && b.commits == 0 && c.published == 0 && !c.working)
        }
        do {
            let c = Coordinator(), b = Bridge(); c.bridge = b; b.delayed = false; b.failed = true
            let failed = await c.restoreForEnsureSession()
            precondition(!failed && c.foregroundTask == nil && !c.working)
            b.failed = false
            let retry = await c.restoreForEnsureSession()
            precondition(retry && b.validations == 2 && b.operations == 2)
        }
        do {
            let c = Coordinator(), b = Bridge(); c.bridge = b
            let launch = Task { @MainActor in await c.foregrounded() }; await b.wait()
            let cancelled = await join(c), other = await join(c)
            cancelled.cancel(); b.release(); await launch.value
            let x = await cancelled.value, y = await other.value
            precondition(!x && y && b.commits == 1)
        }
        do {
            let c = Coordinator(), b = Bridge(); c.bridge = b
            let launch = Task { @MainActor in await c.foregrounded() }; await b.wait()
            c.now = 9000; b.release(); await launch.value
            precondition(b.commits == 0 && b.discards == 1 && !c.working)
        }
        do {
            let c = Coordinator(), b = Bridge(); c.bridge = b
            let launch = Task { @MainActor in await c.foregrounded() }; await b.wait()
            c.inForeground = false; c.backgrounded(); b.release(); await launch.value
            precondition(b.commits == 0 && c.foregroundTask == nil)
            c.inForeground = true; b.delayed = false
            let retry = await c.restoreForEnsureSession()
            precondition(retry && b.validations == 2)
        }
        print("production shared restore concurrent join, status lease, explicit changes, retry, cancellation, expiry and background gates PASS")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="mirsa-shared-session299-") as directory:
    path = pathlib.Path(directory)
    (path / "main.swift").write_text(shim + production + checks)
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5", "-parse-as-library",
                    str(path / "main.swift"), "-o", str(path / "regressions")], check=True)
    subprocess.run([str(path / "regressions")], check=True, timeout=30)
