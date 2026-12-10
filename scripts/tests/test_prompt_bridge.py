#!/usr/bin/env python3
"""Execute the actual prompt bridge with native-liveness mocks, no UI/device claims."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[2]
text = (root / "ios-app/Apps/SideloadService.swift").read_text()
production = text[text.index("struct SideloadPrompt:"):text.index("// MARK: - FFI wrapper")]
harness = r"""
import Foundation
final class NativeRequests: @unchecked Sendable {
    static let shared = NativeRequests()
    private let lock = NSLock()
    private var active = Set<UInt64>()
    func set(_ id: UInt64, _ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        if value { active.insert(id) } else { active.remove(id) }
    }
    func get(_ id: UInt64) -> Int32 {
        lock.lock(); defer { lock.unlock() }
        return active.contains(id) ? 1 : 0
    }
}
func al_sl_prompt_is_active(_ id: UInt64) -> Int32 { NativeRequests.shared.get(id) }
@MainActor final class Events<T> {
    var values: [T] = []
    var waiter: CheckedContinuation<T, Never>?
    func send(_ value: T) {
        if let waiter { self.waiter = nil; waiter.resume(returning: value) }
        else { values.append(value) }
    }
    func next() async -> T {
        if !values.isEmpty { return values.removeFirst() }
        return await withCheckedContinuation { waiter = $0 }
    }
}
func payload(_ id: UInt64, _ kind: String = "two_factor") -> String {
    "{\"request_id\":\"\(id)\",\"kind\":\"\(kind)\"}"
}
@main struct Tests {
    @MainActor static func main() async {
        let bridge = PromptBridge.shared
        let shown = Events<SideloadPrompt>(), hidden = Events<UUID>()
        bridge.present = { shown.send($0) }
        bridge.dismiss = { hidden.send($0) }

        NativeRequests.shared.set(1, true)
        let first = Task.detached { bridge.ask(payload(1)) }
        let p1 = await shown.next()
        precondition(bridge.respond("code:123456", to: p1.id))
        let answer1 = await first.value
        precondition(answer1 == "code:123456")
        precondition(!bridge.respond("stale", to: p1.id))
        NativeRequests.shared.set(1, false)

        NativeRequests.shared.set(2, true)
        let cancelled = Task.detached { bridge.ask(payload(2)) }
        let p2 = await shown.next()
        NativeRequests.shared.set(2, false)
        _ = await Task.detached { bridge.ask(payload(2, "cancel_prompt")) }.value
        let cancelAnswer = await cancelled.value
        precondition(cancelAnswer == nil)

        NativeRequests.shared.set(3, true)
        let retry = Task.detached { bridge.ask(payload(3, "max_certs")) }
        let p3 = await shown.next()
        let dismissed = await hidden.next()
        precondition(dismissed == p2.id && dismissed != p3.id)
        precondition(!bridge.respond("old-code", to: p2.id))
        precondition(bridge.respond("selected-cert", to: p3.id))
        let answer3 = await retry.value
        precondition(answer3 == "selected-cert")
        NativeRequests.shared.set(3, false)
        _ = bridge.ask(payload(2, "cancel_prompt"))
        precondition(shown.values.isEmpty && hidden.values.isEmpty)

        // Native cancellation occurred before the blocking callback even started.
        let late = await Task.detached { bridge.ask(payload(4)) }.value
        precondition(late == nil && shown.values.isEmpty)

        NativeRequests.shared.set(5, true)
        let oldAccount = Task.detached { bridge.ask(payload(5)) }
        let p5 = await shown.next()
        bridge.cancelAll()
        let oldAnswer = await oldAccount.value
        precondition(oldAnswer == nil)
        NativeRequests.shared.set(5, false)
        NativeRequests.shared.set(6, true)
        let newAccount = Task.detached { bridge.ask(payload(6)) }
        let p6 = await shown.next()
        let accountDismissed = await hidden.next()
        precondition(accountDismissed == p5.id && accountDismissed != p6.id)
        precondition(!bridge.respond("old-account-response", to: p5.id))
        precondition(bridge.respond("new-account-code", to: p6.id))
        let newAnswer = await newAccount.value
        precondition(newAnswer == "new-account-code")
        NativeRequests.shared.set(6, false)

        // Two independently blocked callbacks must never share an answer or signal.
        NativeRequests.shared.set(7, true); NativeRequests.shared.set(8, true)
        let a = Task.detached { bridge.ask(payload(7)) }
        let pa = await shown.next()
        let b = Task.detached { bridge.ask(payload(8)) }
        let pb = await shown.next()
        NativeRequests.shared.set(7, false)
        _ = bridge.ask(payload(7, "cancel_prompt"))
        precondition(!bridge.respond("abandoned", to: pa.id))
        precondition(bridge.respond("current", to: pb.id))
        let av = await a.value, bv = await b.value
        precondition(av == nil && bv == "current")
        let finalDismiss = await hidden.next()
        precondition(finalDismiss == pa.id)
        NativeRequests.shared.set(8, false)
        precondition(shown.values.isEmpty && hidden.values.isEmpty)
        print("PASS actual prompt bridge foreground answers, cancellation dismissal, immediate retry, stale response isolation, late registration, account change and independent waiters")
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    swift = Path(tmp) / "PromptTests.swift"
    swift.write_text(harness.split("@main struct Tests")[0] + production
                     + "@main struct Tests" + harness.split("@main struct Tests")[1])
    exe = Path(tmp) / "prompt-tests"
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), "-swift-version", "5",
                    "-parse-as-library", str(swift), "-o", str(exe)], check=True, timeout=90)
    subprocess.run([str(exe)], check=True, timeout=30)
