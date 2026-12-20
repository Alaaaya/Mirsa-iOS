#!/usr/bin/env python3
"""Compile exact renewal and journal recovery code with isolated boundary doubles.
No device-launch or signing claim is made by these native filesystem fixtures.
"""
import ast
import os
import pathlib
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
compiler = os.environ.get("SWIFTC", "swiftc")
old = ast.parse((ROOT / "scripts/test-renewal50-runtime.py").read_text())
shim = next(ast.literal_eval(n.value) for n in old.body
            if isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "shim" for t in n.targets))
shim = shim.replace("func resign(_ app: ManagedApp) async", "func resign(_ app: ManagedApp, editBeforeSigning: Bool) async")
renew = (ROOT / "ios-app/Apps/MirsaNativeRefresh.swift").read_text()
checks = r'''
@main struct Runner {
    @MainActor static func main() async throws {
        for failed in [false, true] {
            let store = AppsStore()
            store.report.renewed = ["guest"]
            if failed { store.report.failed = [("bad", "denied")] }
            let result = await MirsaRenewalCoordinator.run(store: store, vm: AppViewModel(),
                                                           containerPolicy: .all, includeSelf: false)
            precondition(store.installCalls == 0 && !result.pendingSelf)
            precondition(result.succeeded == !failed)
            precondition(result.completed == 1)
            precondition(result.requested == (failed ? 2 : 1))
            precondition(result.message.contains("needs opening Mirsa"))
        }
        do {
            let store = AppsStore()
            store.apps = [.init(name: "one", location: .container), .init(name: "two", location: .container)]
            store.outcomes = [.completed, .completed]
            let result = await MirsaRenewalCoordinator.run(store: store, vm: AppViewModel(),
                                                           containerPolicy: .all, includeSelf: false)
            precondition(result.succeeded && result.completed == 2 && result.requested == 2)
            precondition(store.resignCalls == 2 && store.installCalls == 0)
        }
        do {
            let store = AppsStore()
            store.apps = [.init(name: "bad", location: .container)]
            store.outcomes = [.failed("sign rejected")]
            let result = await MirsaRenewalCoordinator.run(store: store, vm: AppViewModel(),
                                                           containerPolicy: .all, includeSelf: false)
            precondition(!result.succeeded && result.failed == 1 && store.installCalls == 0)
        }
        do {
            let store = AppsStore()
            // Foreground retains the real self-renew path and pending receipt semantics.
            let result = await MirsaRenewalCoordinator.run(store: store, vm: AppViewModel())
            precondition(store.installCalls == 1 && !result.succeeded)
        }
        do {
            let store = AppsStore()
            store.apps = [.init(name: "guest", location: .container)]
            store.outcomes = [.completed]
            let result = await MirsaRenewalCoordinator.run(store: store, vm: AppViewModel(),
                containerPolicy: .all, includeSelf: true, returnWhenSelfAccepted: true)
            precondition(store.resignCalls == 1 && store.installCalls == 1)
            precondition(store.selfRenewAccepted && result.pendingSelf && !result.succeeded)
            precondition(result.completed == 1 && result.failed == 0)
            precondition(result.message.contains("accepted by the device"))
            precondition(UserDefaults.standard.dictionary(forKey: MirsaSelfRenewReceipt.key) != nil)
            MirsaSelfRenewReceipt.clearPending()
        }
        for guestRenewed in [false, true] {
            let store = AppsStore()
            store.profileRenewalSucceeds = true
            if guestRenewed { store.report.renewed = ["guest"] }
            let result = await MirsaRenewalCoordinator.run(store: store, vm: AppViewModel(),
                returnWhenSelfAccepted: true)
            let expected = guestRenewed ? 2 : 1
            precondition(store.installCalls == 1 && store.selfRenewProfileOnly)
            precondition(result.succeeded && !result.pendingSelf && result.failed == 0)
            precondition(result.completed == expected && result.requested == expected && result.attempted == expected)
            precondition(result.message.hasPrefix("\(expected)/\(expected)\n"))
            precondition(result.message.contains("Mirsa: ✓"))
            precondition(UserDefaults.standard.dictionary(forKey: MirsaSelfRenewReceipt.key) == nil)
        }
        print("PASS .59 compiled renewal coordinator: background guests only, failures retained, foreground self path")
    }
}
'''
store = (ROOT / "ios-app/Apps/AppsStore.swift").read_text()
def section(start, end):
    return store[store.index(start):store.index(end, store.index(start))]
types = section("    private struct PublicationIdentity:", "    // Synchronous owner token")
identity = section("    private static func publicationIdentity(", "    private static func syncPublicationTree(")
recovery = section("    private static func recoverPublication(", "    private func persistPublicationRecord(")
journal_shim = r'''
import Foundation
import Darwin
enum SideloadError: Error { case message(String) }
enum Location: String, Codable { case container, real }
struct ManagedApp: Codable { let id: String; let location: Location }
enum Fixture {
    static var root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static func appDir(_ id: String) -> URL { root.appendingPathComponent(id + ".app") }
    static func originalIPA(_ id: String) -> URL { root.appendingPathComponent(id + ".ipa") }
'''
journal_checks = r'''
    static func exercise() throws {
        let fm = FileManager.default
        for hadArchive in [false, true] {
            for phase in 0...2 {
                root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: root) }
                let id = "fixture.guest", token = UUID().uuidString
                let app = appDir(id), ipa = originalIPA(id)
                let stagedApp = root.appendingPathComponent(".resign-" + token + ".app")
                let stagedIPA = root.appendingPathComponent(".resign-" + token + ".ipa")
                let data = root.appendingPathComponent("guest-data")
                try Data("untouched login".utf8).write(to: data)
                try fm.createDirectory(at: app, withIntermediateDirectories: true)
                try Data("old".utf8).write(to: app.appendingPathComponent("payload"))
                try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
                try Data("new".utf8).write(to: stagedApp.appendingPathComponent("payload"))
                if hadArchive { try Data("old ipa".utf8).write(to: ipa) }
                try Data("new ipa".utf8).write(to: stagedIPA)
                let journal = ContainerPublicationJournal(token: token, previous: .init(id: id, location: .container),
                    oldApp: try publicationIdentity(app), newApp: try publicationIdentity(stagedApp),
                    oldIPA: hadArchive ? try publicationIdentity(ipa) : nil, newIPA: try publicationIdentity(stagedIPA))
                let url = root.appendingPathComponent(".container-transaction-" + token + ".json")
                try JSONEncoder().encode(journal).write(to: url)
                if phase >= 1 { precondition(renamex_np(stagedApp.path, app.path, UInt32(RENAME_SWAP)) == 0) }
                if phase >= 2 {
                    precondition(renamex_np(stagedIPA.path, ipa.path, UInt32(hadArchive ? RENAME_SWAP : RENAME_EXCL)) == 0)
                }
                for _ in 0..<2 {
                    _ = try recoverPublication(url) // recovery must be idempotent
                    precondition(try publicationIdentity(app) == journal.oldApp)
                    precondition(try String(contentsOf: app.appendingPathComponent("payload"), encoding: .utf8) == "old")
                    if hadArchive { precondition(try String(contentsOf: ipa, encoding: .utf8) == "old ipa") }
                    else { precondition(!fm.fileExists(atPath: ipa.path)) }
                    precondition(try String(contentsOf: data, encoding: .utf8) == "untouched login")
                }
            }
        }
        // A different archive created after the journal must not be overwritten.
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let id = "collision", token = UUID().uuidString
        let app = appDir(id), ipa = originalIPA(id)
        let stagedApp = root.appendingPathComponent(".resign-" + token + ".app")
        let stagedIPA = root.appendingPathComponent(".resign-" + token + ".ipa")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        try Data("new ipa".utf8).write(to: stagedIPA)
        let journal = ContainerPublicationJournal(token: token, previous: .init(id: id, location: .container),
            oldApp: try publicationIdentity(app), newApp: try publicationIdentity(stagedApp),
            oldIPA: nil, newIPA: try publicationIdentity(stagedIPA))
        let url = root.appendingPathComponent(".container-transaction-" + token + ".json")
        try JSONEncoder().encode(journal).write(to: url)
        try Data("unrelated".utf8).write(to: ipa)
        do { _ = try recoverPublication(url); fatalError("unrelated archive accepted") } catch {}
        precondition(try String(contentsOf: ipa, encoding: .utf8) == "unrelated")
        print("PASS .59 exact journal rollback: 6 interruption states, repeated recovery, unrelated archive retained")
    }
}
try Fixture.exercise()
'''
# Throwing expressions cannot appear in precondition's nonthrowing autoclosure.
journal_checks = journal_checks.replace("precondition(try ", "try require(")
journal_shim = journal_shim.replace("enum Fixture {", "func require(_ value: @autoclosure () throws -> Bool) rethrows { precondition(try value()) }\nenum Fixture {")
# require itself evaluates the throw before entering precondition.
journal_shim = journal_shim.replace("precondition(try value())", "let ok = try value(); precondition(ok)")
with tempfile.TemporaryDirectory(prefix="mirsa59-runtime-") as d:
    for name, source, flags in [
        ("renewal", shim + renew + checks, ["-parse-as-library"]),
        ("journal", journal_shim + types + identity + recovery + journal_checks, [])
    ]:
        p = pathlib.Path(d) / (name + ".swift")
        p.write_text(source)
        binary = pathlib.Path(d) / name
        subprocess.run([compiler, "-swift-version", "5", *flags, str(p), "-o", str(binary)],
                       check=True, timeout=120)
        subprocess.run([str(binary)], check=True, timeout=30)
