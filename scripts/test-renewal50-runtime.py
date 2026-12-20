#!/usr/bin/env python3
"""Compile the exact renewal coordinator with boundary doubles, not install proof.

The simulator process-reset fixture does not replace the app. No result of this
portable suite permits enabling self-renewal or claims physical-device evidence.
"""
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
production = (ROOT / "ios-app/Apps/MirsaNativeRefresh.swift").read_text()
shim = r'''
import Foundation
@MainActor final class MirsaShortcutSelfRenew61 {
 static let shared = MirsaShortcutSelfRenew61()
 static let queuedMessage = "queued"
 func enqueue(store: AppsStore, vm: AppViewModel) throws {
  fatalError("deferred path must use the dedicated production test-shortcut61 harness")
 }
}
func tr5(_ en: String, _ ar: String, de: String, ckb: String, kmr: String) -> String { en }
enum L {
    static func t(_ key: String) -> String { key }
    static func f(_ key: String, _ renewed: Int, _ attempted: Int) -> String { "\(renewed)/\(attempted)" }
}
@MainActor final class AppViewModel {
    var vpnUp = true
    func refreshNetworkStatus() {}
}
enum Location { case container, real }
struct ManagedApp { let name: String; let location: Location }
@MainActor final class AppsStore {
    enum ContainerResignOutcome { case completed, failed(String), skipped(String) }
    struct ContainerResignResult { let name: String; let outcome: ContainerResignOutcome }
    struct RefreshReport {
        var renewed: [String] = []
        var failed: [(name: String, reason: String)] = []
        var attempted: Int { renewed.count + failed.count }
        var containers: [ContainerResignResult] = []
    }
    var ownExpiry: Date? = Date().addingTimeInterval(10 * 86_400)
    var error: String?
    var busy: String?
    var installedSelfBundleID: String?
    var selfRenewAccepted = false
    // Legacy reinstall fixture; profile-only success has its own .65 harness.
    var selfRenewProfileOnly = false
    var profileRenewalSucceeds = false
    var apps: [ManagedApp] = []
    var report = RefreshReport()
    var changedContainers: [ContainerResignResult] = []
    var outcomes: [ContainerResignOutcome] = []
    var refreshCalls = 0, changedCalls = 0, resignCalls = 0, installCalls = 0
    var signedIn = true
    func ensureSession() async -> Bool { signedIn }
    func refreshAccount() async {}
    func refreshAllDetailed(vm: AppViewModel?, withinDays: Int?, includeLegacySelf: Bool,
                            renewContainers: Bool = true) async -> RefreshReport {
        precondition(!includeLegacySelf)
        refreshCalls += 1
        var result = report
        if renewContainers { changedCalls += 1; result.containers = changedContainers }
        return result
    }
    func resign(_ app: ManagedApp, editBeforeSigning: Bool = false) async -> ContainerResignOutcome {
        resignCalls += 1; return outcomes.removeFirst()
    }
    func installSelf(vm: AppViewModel?, from: URL?, feedback: Bool, returnWhenAccepted: Bool = false) async {
        installCalls += 1
        selfRenewProfileOnly = profileRenewalSucceeds
        if returnWhenAccepted || profileRenewalSucceeds {
            selfRenewAccepted = true
            installedSelfBundleID = "fixture.mirsa"
        }
    }
}
'''
checks = r'''
@main struct Runner {
    @MainActor static func main() async throws {
        let vm = AppViewModel()
        func app(_ name: String) -> ManagedApp { ManagedApp(name: name, location: .container) }
        func row(_ name: String, _ outcome: AppsStore.ContainerResignOutcome) -> AppsStore.ContainerResignResult {
            .init(name: name, outcome: outcome)
        }
        do {
            let s = AppsStore()
            s.report.renewed = ["real"]
            s.changedContainers = [row("one", .completed), row("two", .completed)]
            let result = await MirsaRenewalCoordinator.run(store: s, vm: vm, withinDays: 1)
            precondition(result.succeeded && result.message.hasPrefix("3/3\n"))
            precondition(result.requested == 3 && result.attempted == 3 && result.completed == 3 && result.failed == 0)
            precondition(s.changedCalls == 1 && s.resignCalls == 0 && s.installCalls == 0)
        }
        do {
            let s = AppsStore()
            s.changedContainers = [row("one", .completed), row("bad", .failed("certificate rejected")),
                                   row("same", .skipped("Certificate unchanged; not attempted."))]
            let result = await MirsaRenewalCoordinator.run(store: s, vm: vm, withinDays: 1)
            precondition(!result.succeeded && result.message.hasPrefix("1/2\n"))
            precondition(result.message.contains("bad: ✗ certificate rejected"))
        }
        do {
            let s = AppsStore()
            s.changedContainers = [row("same", .skipped("Certificate unchanged; not attempted."))]
            let result = await MirsaRenewalCoordinator.run(store: s, vm: vm, withinDays: 1)
            precondition(result.succeeded && result.message.hasPrefix("0/0\n"))
        }
        do {
            let s = AppsStore()
            s.apps = [app("one"), app("two")]
            s.outcomes = [.completed, .completed]
            s.changedContainers = [row("must-not-run", .failed("duplicate"))]
            let result = await MirsaRenewalCoordinator.run(store: s, vm: vm, withinDays: 1, containerPolicy: .all)
            precondition(result.succeeded && result.message.hasPrefix("2/2\n"))
            precondition(s.changedCalls == 0 && s.resignCalls == 2 && s.refreshCalls == 1)
            precondition(!result.message.contains("duplicate"))
        }
        for outcome in [AppsStore.ContainerResignOutcome.failed("failed"), .skipped("busy")] {
            let s = AppsStore()
            s.apps = [app("first"), app("second")]
            s.outcomes = [outcome, .completed]
            let result = await MirsaRenewalCoordinator.run(store: s, vm: vm, withinDays: 1, containerPolicy: .all)
            precondition(!result.succeeded && s.resignCalls == 1 && s.changedCalls == 0)
            if case .failed = outcome { precondition(result.message.hasPrefix("0/1\n")) }
            else { precondition(result.message.hasPrefix("0/0\n")) }
            precondition(result.message.contains("Not attempted after an earlier failure or skip."))
        }
        do {
            let s = AppsStore()
            s.report.failed = [("real", "failed")]
            s.changedContainers = [row("one", .completed)]
            let result = await MirsaRenewalCoordinator.run(store: s, vm: vm, withinDays: 1)
            precondition(!result.succeeded && result.message.hasPrefix("1/2\n"))
        }
        do {
            let s = AppsStore()
            // A missing foreground installation result must clear the pending receipt.
            let sentinel = ["fixture": "unchanged"]
            UserDefaults.standard.set(sentinel, forKey: MirsaSelfRenewReceipt.key)
            defer { MirsaSelfRenewReceipt.clearPending() }
            precondition(MirsaNativeRefresh.isReady)
            do {
                try await MirsaNativeRefresh.shared.refresh(store: s, vm: vm)
                preconditionFailure("missing result accepted")
            } catch {
                precondition(error.localizedDescription.contains("No installation result"))
            }
            precondition(s.installCalls == 1)
            precondition(UserDefaults.standard.dictionary(forKey: MirsaSelfRenewReceipt.key) == nil)
            let result = await MirsaRenewalCoordinator.run(store: s, vm: vm)
            precondition(!result.succeeded && s.installCalls == 2)
            precondition(result.requested == 1 && result.completed == 0 && result.failed == 1 && !result.pendingSelf)
        }
        do {
            let old = "00000000-0000-0000-0000-000000000001"
            let new = "00000000-0000-0000-0000-000000000002"
            let pending: [String: Any] = ["uuid": old, "expiry": 1000.0]
            func rejected(_ baseline: [String: Any], _ uuid: String?, _ expiry: Date?) {
                if case .notRenewed = MirsaSelfRenewReceipt.decide(pending: baseline, currentUUID: uuid, currentExpiry: expiry) {} else {
                    preconditionFailure("unproven renewal receipt accepted")
                }
            }
            let later = Date(timeIntervalSince1970: 2000)
            rejected([:], new, later)
            rejected(["uuid": old], new, later)
            rejected(["expiry": 1000.0], new, later)
            rejected(["uuid": "invalid", "expiry": 1000.0], new, later)
            rejected(["uuid": old, "expiry": Double.nan], new, later)
            rejected(pending, old, later)
            rejected(pending, nil, later)
            rejected(pending, "invalid", later)
            rejected(pending, new, nil)
            rejected(pending, new, Date(timeIntervalSince1970: 1000))
            rejected(pending, new, Date(timeIntervalSince1970: 500))
            if case .renewed(let date) = MirsaSelfRenewReceipt.decide(pending: pending, currentUUID: new, currentExpiry: later) {
                precondition(date == later)
            } else { preconditionFailure("valid renewal receipt rejected") }
        }
        print("PASS production renewal50 coordinator: container totals, failures, unchanged skips, all policy single signing, self-renew safety gate")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="mirsa-renewal50-") as directory:
    path = Path(directory)
    source = path / "main.swift"
    source.write_text(shim + production + checks)
    binary = path / "renewal50"
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5", "-parse-as-library",
                    str(source), "-o", str(binary)], check=True, timeout=120)
    subprocess.run([str(binary)], check=True, timeout=30)
