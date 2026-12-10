#!/usr/bin/env python3
"""Compile the production lifecycle gate AND editor scan/sign entry on Linux Swift.
No SwiftUI or native signer is simulated as verified. The sign entry is extracted
verbatim up to draftWriter.flush(); only the downstream global signer is a spy.
Usage: python3 tests/preflight-attempt-lifecycle.py [swiftc]
"""
from pathlib import Path
import subprocess
import tempfile
import sys
import re

root = Path(__file__).resolve().parents[1]
source = (root / "ios-app/Apps/PersonalProjectDetailView.swift").read_text()
gate = source.split("// BEGIN TESTABLE PREFLIGHT ATTEMPT\n", 1)[1].split("// END TESTABLE PREFLIGHT ATTEMPT", 1)[0]
entry = source[source.index("    private func cancelPreflight()"):source.index("        draftWriter.flush()", source.index("    private func sign(preflightContinuation:"))]
entry = entry.replace("private func ", "func ") + "        signing.start()\n    }\n"
# Source wiring checks complement runtime tests, not a replacement for them.
assert re.search(r"\.onDisappear\s*\{[^{}]*\bcancelPreflight\(\);", source)
assert "presenting: preflightAttempt.reviewID) { attempt in" in source
assert "sign(preflightContinuation: attempt)" in source
assert "sign(ignoringPreflight:" not in source
program = r"""
import Foundation

// The actual ownership implementation requires this app-only dependency.
// No draft store is loaded by this entry-point fixture.
@MainActor enum PersonalProjectDraftWriter {
    static var flushes = 0
    static func flushAll() throws { flushes += 1 }
}

func personalText(_ en: String, _ ar: String) -> String { en }
final class ControlledScan: @unchecked Sendable {
    let lock = NSLock()
    var gates: [String: DispatchSemaphore] = [:]
    var started = Set<String>()
    var finished = Set<String>()
    func prepare(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        gates[name] = DispatchSemaphore(value: 0)
    }
    func scan(_ name: String) -> Bool {
        lock.lock(); let gate = gates[name]!; started.insert(name); lock.unlock()
        gate.wait()
        lock.lock(); finished.insert(name); lock.unlock()
        return name.contains("review")
    }
    func release(_ name: String) {
        lock.lock(); let gate = gates[name]!; lock.unlock(); gate.signal()
    }
    func has(_ name: String, finished end: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return end ? finished.contains(name) : started.contains(name)
    }
}
let scans = ControlledScan()
enum UIDevice { static let current = UIDeviceValue() }
struct UIDeviceValue { let systemVersion = "18.0" }
enum AddonCompatibility {
    static func scan(ipa: URL, addons: [URL], inspectExecutables: Bool, deviceOS: String?) throws -> String? {
        scans.scan(ipa.lastPathComponent) ? "review" : nil
    }
}
struct Intake { func requireReady(loaded: Bool, library: Int) throws {} }
struct Draft { var executablePreflight: Bool? = true }
struct Library { func url(_ name: String) -> URL { URL(fileURLWithPath: "/" + name) } }
@MainActor final class GlobalSigning {
    var running = false
    var starts = 0
    func start() { running = true; starts += 1 }
}
@MainActor final class Editor {
    var preflightAttempt = PersonalPreflightAttempt()
    var preflightTask: Task<Void, Never>?
    var preflightReview: String?
    var configBusy = false
    var message: String?
    var loaded = true
    var tweaks = 0
    var intake = Intake()
    var library = Library()
    var app = ""
    var draft = Draft()
    var addonInputs: [URL] = []
    func compatibilityAddons() throws -> [URL] { addonInputs }
    let signing = GlobalSigning()
"""
program += entry + "\n}\n" + gate
program += r"""
@MainActor func waitFor(_ predicate: () -> Bool) async {
    for _ in 0..<2000 {
        if predicate() { return }
        try! await Task.sleep(nanoseconds: 1_000_000)
    }
    fatalError("Timed out")
}
@MainActor func settle() async {
    // Give the canceled detached result its actor turn after releasing its gate.
    for _ in 0..<20 { try! await Task.sleep(nanoseconds: 1_000_000) }
}
@main struct Tests {
    @MainActor static func main() async {
        let ownership = PortableBackup43Ownership.shared
        if CommandLine.arguments.contains("--failed-startup") {
            enum RecoveryFailure: Error { case fixture }
            var recoveryCalls = 0
            try! ownership.configureStartupRecovery {
                recoveryCalls += 1
                throw RecoveryFailure.fixture
            }
            for preflight in [true, false, true] {
                let denied = Editor()
                denied.app = "failed-startup"
                denied.draft.executablePreflight = preflight
                denied.sign()
                assert(denied.signing.starts == 0 && !denied.signing.running)
                assert(denied.preflightTask == nil && !denied.preflightAttempt.isPending)
                assert(!denied.configBusy && denied.preflightReview == nil)
                assert(denied.message != nil && !scans.has(denied.app))
            }
            assert(recoveryCalls == 1) // Failure is sticky, never silently retried.
            assert(PersonalProjectDraftWriter.flushes == 0)
            print("PASS actual ownership failed startup recovery denies scan and signing")
            return
        }
        var recoveryCalls = 0
        try! ownership.configureStartupRecovery { recoveryCalls += 1 }
        try! await ownership.beginExclusiveAccess()
        try! ownership.requireExclusiveAccess()
        for preflight in [true, false] {
            let denied = Editor()
            denied.app = "exclusive-denied"
            denied.draft.executablePreflight = preflight
            denied.sign()
            assert(denied.signing.starts == 0 && !denied.signing.running)
            assert(denied.preflightTask == nil && !denied.preflightAttempt.isPending)
            assert(!denied.configBusy && denied.preflightReview == nil)
            assert(denied.message != nil && !scans.has(denied.app))
        }
        assert(recoveryCalls == 1 && PersonalProjectDraftWriter.flushes == 1)
        ownership.endExclusiveAccess()
        print("PASS actual ownership exclusive access denies scan and signing")

        var gate = PersonalPreflightAttempt()
        let first = gate.begin()!
        assert(gate.begin() == nil)
        assert(!gate.consume(first))
        gate.cancel()
        let replacement = gate.begin()!
        assert(!gate.complete(first, needsReview: false))
        assert(!gate.consume(first))
        assert(gate.complete(replacement, needsReview: false))
        assert(!gate.complete(replacement, needsReview: false))
        assert(gate.consume(replacement))
        assert(!gate.consume(replacement))

        let canceled = Editor()
        canceled.app = "canceled-slow"; scans.prepare(canceled.app)
        canceled.sign()
        await waitFor { scans.has(canceled.app) }
        let canceledTask = canceled.preflightTask!
        canceled.cancelPreflight()
        assert(canceledTask.isCancelled)
        scans.release(canceled.app)
        await canceledTask.value
        assert(canceled.signing.starts == 0 && canceled.preflightReview == nil)
        assert(!canceled.configBusy && !canceled.preflightAttempt.isPending)

        let editor = Editor()
        editor.app = "old-review"; scans.prepare(editor.app); editor.sign()
        await waitFor { scans.has("old-review") }
        let oldTask = editor.preflightTask!
        let oldID = editor.preflightAttempt.reviewID
        assert(oldID == nil)
        editor.cancelPreflight()
        editor.app = "new-clean"; scans.prepare(editor.app); editor.sign()
        await waitFor { scans.has("new-clean") }
        let activeTask = editor.preflightTask!
        editor.sign() // Repeated tap must not replace active attempt.
        scans.release("old-review"); await oldTask.value; await settle()
        assert(editor.configBusy && editor.preflightReview == nil)
        assert(editor.preflightTask != nil && editor.signing.starts == 0)
        scans.release("new-clean"); await activeTask.value
        assert(editor.signing.starts == 1 && !editor.preflightAttempt.isPending)
        editor.sign()
        editor.cancelPreflight()
        assert(editor.signing.running && editor.signing.starts == 1)

        let alert = Editor()
        alert.app = "alert-review"; scans.prepare(alert.app); alert.sign()
        await waitFor { scans.has(alert.app) }
        let alertTask = alert.preflightTask!
        scans.release(alert.app); await alertTask.value
        let stale = alert.preflightAttempt.reviewID!
        assert(alert.preflightReview == "review")
        alert.sign() // Cannot bypass the pending advisory.
        assert(alert.signing.starts == 0)
        alert.cancelPreflight()
        alert.app = "replacement-review"; scans.prepare(alert.app); alert.sign()
        await waitFor { scans.has(alert.app) }
        let replacementTask = alert.preflightTask!
        alert.sign(preflightContinuation: stale)
        assert(alert.configBusy && alert.signing.starts == 0)
        scans.release(alert.app); await replacementTask.value
        let valid = alert.preflightAttempt.reviewID!
        alert.sign(preflightContinuation: stale)
        assert(alert.preflightReview == "review")
        alert.sign(preflightContinuation: valid)
        alert.sign(preflightContinuation: valid)
        alert.cancelPreflight()
        assert(alert.signing.starts == 1 && alert.signing.running)

        let addonOnly = Editor()
        addonOnly.app = "addon-only-review"
        addonOnly.draft.executablePreflight = false
        addonOnly.addonInputs = [URL(fileURLWithPath: "/Selected.dylib")]
        scans.prepare(addonOnly.app); addonOnly.sign()
        await waitFor { scans.has(addonOnly.app) }
        let addonTask = addonOnly.preflightTask!
        scans.release(addonOnly.app); await addonTask.value
        assert(addonOnly.preflightReview == "review" && addonOnly.signing.starts == 0)
        addonOnly.sign(preflightContinuation: addonOnly.preflightAttempt.reviewID!)
        assert(addonOnly.signing.starts == 1)

        let global = Editor()
        global.draft.executablePreflight = false
        global.sign()
        global.cancelPreflight()
        assert(global.signing.starts == 1 && global.signing.running)
        print("PASS production scan/sign lifecycle: cancel, replacement, one-shot continuation, stale alert, repeated taps, global signing preservation")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="preflight-lifecycle-") as tmp:
    swift = Path(tmp) / "Lifecycle.swift"
    binary = Path(tmp) / "lifecycle"
    swift.write_text(program)
    subprocess.run([sys.argv[1] if len(sys.argv) > 1 else "swiftc",
                    "-swift-version", "5", "-parse-as-library", str(swift),
                    str(root / "ios-app/Apps/PortableBackup43Ownership.swift"),
                    str(root / "ios-app/Apps/LocalFileServer43Core.swift"), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
    subprocess.run([str(binary), "--failed-startup"], check=True)
