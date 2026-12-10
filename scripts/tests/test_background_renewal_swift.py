#!/usr/bin/env python3
"""Execute production singleflight, typed outcomes, storage and recovery with native boundary mocks.
No device, Keychain, native linking or Apple SDK proof.
"""
from pathlib import Path
import os, subprocess, tempfile
ROOT = Path(__file__).resolve().parents[2]
bridge = (ROOT / "ios-app/Apps/SideloadService.swift").read_text()
store = (ROOT / "ios-app/Apps/AppsStore.swift").read_text()
def between(text, first, last):
    return first + text.split(first,1)[1].split(last,1)[0]
operation = between(bridge, "final class RenewalOperation:", "\nenum SideloadError:")
files = bridge[bridge.index("enum RenewalFiles {"):]
save = between(store, "    private func saveCatalog(", "\n    private func save()")
commit = between(store, "    private func commitRenewal(", "\n    private static var renewalReceipts:")
paths = between(store, "    private static var renewalReceipts:", "\n    func preflightRenewalLibrary(")
preflight = between(store, "    func preflightRenewalLibrary(", "\n    var containerApps:")
renew = between(store, "    private func renewCurrent(", "\n    /// Re-install every real app")
cancel = between(store, "    private func cancelRenewals()", "\n    func signIn(")
harness = r"""
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
enum L { static func f(_ key: String, _ count: Int) -> String { "renewed" } }
enum SideloadError: Error { case renewalUnconfirmed, renewalForegroundRequired, message(String) }
final class AppViewModel {}
enum AppLocation: String, Codable { case real, container }
struct ManagedApp: Codable {
    var id: String
    var name = "test"
    var location: AppLocation = .real
    var installedBundleID: String? = "com.test.app"
    var expires: Date?
}
enum MirsaRenewalCoordinator { static func cancel() {} }
@MainActor enum PairingController { static var path = ""; static func pairingFilePath() -> String { path } }
func al_sl_renewal_create_with_policy(_ policy: Int32) -> UInt64 { UInt64(policy + 1) }
func al_sl_renewal_cancel(_ id: UInt64) {}
func al_sl_renewal_free(_ id: UInt64) {}
func writeReceipt(_ path: URL, _ stage: String) throws {
    try JSONSerialization.data(withJSONObject: [
        "stage":stage, "install_confirmed":true, "bundle_id":"com.test.app",
        "expires":4_000_000_000.0, "profile_uuid":"test-profile"
    ]).write(to: path, options: .atomic)
}
enum SideloadService {
    static var reconciliation: Result<[String:Any], Error> = .failure(SideloadError.renewalUnconfirmed)
    static func renewalReconcile(_ op: RenewalOperation, path: String) throws -> [String:Any] {
        try reconciliation.get()
    }
}
@MainActor final class Gate {
    var ready = false
    var entered = false
    var waiter: CheckedContinuation<Void, Never>?
    var observer: CheckedContinuation<Void, Never>?
    func wait() async {
        entered = true; observer?.resume(); observer = nil
        if ready { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func waitForEntry() async {
        if entered { return }
        await withCheckedContinuation { observer = $0 }
    }
    func open() { ready = true; waiter?.resume(); waiter = nil }
}
@MainActor final class Store {
    static var root = URL(fileURLWithPath: "/unused")
    static var originals: URL { root.appendingPathComponent("Originals") }
    static func originalIPA(_ id: String) -> URL { originals.appendingPathComponent(id + ".ipa") }
    private var dbURL: URL { Self.root.appendingPathComponent("apps.json") }
    var catalogLoadFailure: String?
    var apps = [ManagedApp(id:"same"), ManagedApp(id:"other")]
    private var accountGeneration = UUID()
    private var renewals: [String: Task<AppRenewalResult, Never>] = [:]
    private var renewalOperations: [String: RenewalOperation] = [:]
    private var deletingApps = Set<String>()
    var busy: String?
    var error: String?
    var starts = 0
    var seenPolicy: Bool?
    var confirmAfterCancel = false
    var confirmedThenBreakCatalog = false
    var rejectBeforeSubmission = false
    var unknownAfterSubmission = false
    let gate = Gate()
    static func busyMessage() -> String { "busy" }
    init() throws {
        Self.root = FileManager.default.temporaryDirectory.appendingPathComponent("renew-swift-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: Self.originals, withIntermediateDirectories:true)
        PairingController.path = Self.root.appendingPathComponent("pairing.plist").path
        try Data([1]).write(to: URL(fileURLWithPath:PairingController.path))
        for app in apps { try Data([1]).write(to: Self.originalIPA(app.id)) }
        try saveCatalog(apps)
    }
    func installAsReal(_ app: inout ManagedApp, vm: AppViewModel?, feedback: Bool, renewal: RenewalOperation?) async -> Bool {
        starts += 1; seenPolicy = renewal?.noninteractive
        let path = URL(fileURLWithPath:renewal!.journalPath!)
        try! writeReceipt(path, "prepared")
        await gate.wait()
        if rejectBeforeSubmission { error = "terminal rejection before gate"; return false }
        if unknownAfterSubmission { try! writeReceipt(path, "submitted"); return false }
        do {
            if !confirmAfterCancel { try renewal!.check() }
            try writeReceipt(path, "confirmed")
            app.expires = Date(timeIntervalSince1970:4_000_000_000)
            if confirmedThenBreakCatalog {
                try FileManager.default.removeItem(at:dbURL)
                try FileManager.default.createDirectory(at:dbURL, withIntermediateDirectories:false)
            }
            return true
        } catch { return false }
    }
    func run(background: Bool = true) async -> AppRenewalResult {
        await refresh(apps[0], vm:nil, backgroundOnly:background)
    }
    func switchAccount() { cancelRenewals(); accountGeneration = UUID() }
    var receipt: URL { Self.renewalReceipt("same") }
    func confirmedReceipt() throws { try writeReceipt(receipt,"confirmed") }
    func repairCatalog() throws { try FileManager.default.removeItem(at:dbURL); try saveCatalog(apps) }
    func eraseSource() throws { try FileManager.default.removeItem(at:Self.originalIPA("same")) }
    func cleanup() { try? FileManager.default.removeItem(at:Self.root) }
"""
tests = r"""
}
@main struct Run {
    @MainActor static func main() async throws {
        // Concurrent same-app join, global busy and per-operation foreground policy.
        do {
            let s = try Store(); defer { s.cleanup() }
            let owner = Task { await s.run(background:false) }
            await s.gate.waitForEntry()
            let backgroundJoin = await s.run()
            precondition(backgroundJoin == .busy)
            let join = Task { await s.run(background:false) }
            await Task.yield()
            let other = await s.refresh(s.apps[1], vm:nil, backgroundOnly:true)
            precondition(other == .busy)
            s.gate.open()
            let first = await owner.value, second = await join.value
            precondition(first == .renewed && second == .renewed && s.starts == 1 && s.seenPolicy == false)
            precondition(!FileManager.default.fileExists(atPath:s.receipt.path))
        }
        // Background callers share only a no-UI operation; cancelling a join stops the native owner.
        do {
            let s = try Store(); defer { s.cleanup() }
            let owner = Task { await s.run() }
            await s.gate.waitForEntry()
            let join = Task { await s.run() }
            await Task.yield()
            join.cancel(); s.gate.open()
            let second = await join.value
            let first = await owner.value
            precondition(second == .cancelled && !first.succeeded && s.starts == 1)
        }
        // Cancellation/expiration before native submission must never be success.
        do {
            let s = try Store(); defer { s.cleanup() }
            let task = Task { await s.run() }
            await s.gate.waitForEntry()
            task.cancel(); s.gate.open()
            precondition(await task.value == .cancelled)
            precondition(s.seenPolicy == true)
            // Process restart before the submission gate can retry safely.
            s.gate.open()
            precondition(await s.run() == .renewed && s.starts == 2)
        }
        // Logout/generation mismatch never claims success or publishes old metadata.
        do {
            let s = try Store(); defer { s.cleanup() }
            let task = Task { await s.run() }
            await s.gate.waitForEntry()
            s.switchAccount(); s.gate.open()
            precondition(await task.value == .cancelled && s.apps[0].expires == nil)
        }
        // A confirmed device receipt survives catalog failure and is reconciled with no new install.
        do {
            let s = try Store(); defer { s.cleanup() }
            s.confirmedThenBreakCatalog = true; s.gate.open()
            let failed = await s.run()
            precondition(!failed.succeeded)
            precondition(try RenewalFiles.read(s.receipt)?["stage"] as? String == "confirmed")
            try s.repairCatalog()
            s.confirmedThenBreakCatalog = false
            precondition(await s.run() == .renewed && s.starts == 1)
            precondition(!FileManager.default.fileExists(atPath:s.receipt.path))
        }
        // Submitted/unknown survives restart and retry unless actual native evidence confirms.
        do {
            let s = try Store(); defer { s.cleanup() }
            s.unknownAfterSubmission = true; s.gate.open()
            precondition(await s.run() == .unconfirmed)
            precondition(await s.run() == .unconfirmed && s.starts == 1)
            SideloadService.reconciliation = .success([
                "stage":"confirmed", "install_confirmed":true,
                "bundle_id":"com.test.app", "expires":4_000_000_000.0
            ])
            precondition(await s.run() == .renewed && s.starts == 1)
            SideloadService.reconciliation = .failure(SideloadError.renewalUnconfirmed)
        }
        // Terminal pre-submit rejection is not success, and safe retry uses prepared proof.
        do {
            let s = try Store(); defer { s.cleanup() }
            s.rejectBeforeSubmission = true; s.gate.open()
            precondition(!(await s.run()).succeeded)
            s.rejectBeforeSubmission = false
            precondition(await s.run() == .renewed && s.starts == 2)
        }
        // Real prerequisite failures do not silently look like an empty collection.
        do {
            let s = try Store(); defer { s.cleanup() }
            try s.eraseSource(); s.gate.open()
            precondition(!(await s.run()).succeeded && s.starts == 0)
            let missing = s.receipt.deletingLastPathComponent().appendingPathComponent("missing.json")
            precondition(try RenewalFiles.read(missing) == nil)
            let unreadable = s.receipt.deletingLastPathComponent()
            try FileManager.default.setAttributes([.posixPermissions:0], ofItemAtPath:unreadable.path)
            do { try RenewalFiles.writable(unreadable); fatalError("inaccessible treated writable") }
            catch {}
            try FileManager.default.setAttributes([.posixPermissions:0o700], ofItemAtPath:unreadable.path)
        }
        print("PASS production singleflight/busy, foreground policy, noUI policy, cancellation/expiry, logout generation, prepared restart, unknown evidence, terminal rejection, catalog failure and durable receipt ACK recovery")
        print("LIMIT mocked native install and device evidence; filesystem tests do not prove iOS data-protection classes")
    }
}
"""
# Swift preconditions use synchronous autoclosures.
tests = tests.replace("precondition(await task.value == .cancelled)", "let value = await task.value; precondition(value == .cancelled)")
tests = tests.replace("precondition(await task.value == .cancelled && s.apps[0].expires == nil)", "let value = await task.value; precondition(value == .cancelled && s.apps[0].expires == nil)")
tests = tests.replace('precondition(try RenewalFiles.read(s.receipt)?["stage"] as? String == "confirmed")', 'let saved = try RenewalFiles.read(s.receipt); precondition(saved?["stage"] as? String == "confirmed")')
tests = tests.replace("precondition(try RenewalFiles.read(missing) == nil)", "let absent = try RenewalFiles.read(missing); precondition(absent == nil)")
import re
tests = re.sub(r"precondition\(await s.run\(\) == (.*?)\)", r"let result = await s.run(); precondition(result == \1)", tests)
# result names must be distinct when multiple checks occur in the same block.
for old,new in [
 ('precondition(!(await s.run()).succeeded && s.starts == 0)', 'let result = await s.run(); precondition(!result.succeeded && s.starts == 0)'),
 ('precondition(!(await s.run()).succeeded)', 'let rejected = await s.run(); precondition(!rejected.succeeded)')]:
 tests=tests.replace(old,new)
# Introduce a lexical scope for the repeated result declaration assertions.
tests = re.sub(r"let result = await s.run\(\); precondition\(([^\n]+)\)",r"do { let result = await s.run(); precondition(\1) }",tests)
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)/"Renew.swift"
    path.write_text(harness + save + commit + paths + preflight + renew + cancel + operation + files + tests)
    # Store must close before independent production helpers.
    text=path.read_text().replace(cancel+operation, cancel+"\n}\n"+operation).replace("\n}\n@main struct Run", "\n@main struct Run")
    path.write_text(text)
    exe = str(Path(tmp)/"renew")
    subprocess.run([os.environ.get("SWIFTC","swiftc"), "-swift-version","5","-parse-as-library",str(path),"-o",exe],check=True)
    subprocess.run([exe],check=True)
