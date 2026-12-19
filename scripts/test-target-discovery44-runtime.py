#!/usr/bin/env python3
"""Execute the production target scan owner, not a copied state-machine."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
test = r'''
import Foundation
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String { en }
func personalText(_ en: String, _ ar: String) -> String { en }
enum Broken: Error { case scan }
struct ResetDraft {
    var injectionMethods: [String:String]? = ["selected":"direct", "other":"load_control"]
    var tweakTargets: [String:String]? = ["selected":"main", "other":"ext2"]
    var injectionProcessTargets: [String:[String]]? = ["selected":["main"], "other":["ext2"]]
    var injectionSharedTargets: [String:String]? = ["selected":"shared", "other":"kept"]
}
final class ResetHarness {
    var stored = ResetDraft()
    var writes = 0
    var draft: ResetDraft {
        get { stored }
        set { stored = newValue; writes += 1 }
    }
    RESET_PRODUCTION
}
@MainActor final class UI {
    let discovery = InjectionTargetDiscovery()
    var loading = false
    var events: [Result<InjectionCapabilities, Error>] = []
    func start(timeout: UInt64 = 40_000_000, scan: @escaping @Sendable () throws -> InjectionCapabilities) {
        loading = true
        discovery.start(timeoutNanoseconds: timeout, scan: scan) { result in
            self.loading = false; self.events.append(result)
        }
    }
    func hide() { discovery.cancel(); loading = false }
}
func caps10() -> InjectionCapabilities {
    let extensions = (0..<10).map { ["id":"ext\($0)", "kind":"extension"] }
    let json: [String:Any] = ["targets": [["id":"main","kind":"main"]] + extensions,
        "components": [["id":"a","methods":[["id":"direct","enabled":true],["id":"load_control","enabled":true],
                                                ["id":"separate_extension","enabled":true]],
                         "eligibleTargets":["direct":["main"],"load_control":["main"],
                                            "separate_extension":(0..<10).map { "ext\($0)" }]]]]
    return InjectionCapabilities.parse(try! JSONSerialization.data(withJSONObject: json))!
}
@main struct Main {
    @MainActor static func wait(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try! await Task.sleep(nanoseconds: 5_000_000)
        }
        fatalError("state did not terminate within the test deadline")
    }
    @MainActor static func main() async throws {
        let reset = ResetHarness()
        reset.resetInjectionOverride("selected")
        precondition(reset.writes == 1)
        precondition(reset.stored.injectionMethods == ["other":"load_control"])
        precondition(reset.stored.tweakTargets == ["other":"ext2"])
        precondition(reset.stored.injectionProcessTargets == ["other":["ext2"]])
        precondition(reset.stored.injectionSharedTargets == ["other":"kept"])
        reset.stored.injectionMethods = nil; reset.stored.tweakTargets = nil
        reset.stored.injectionProcessTargets = nil; reset.stored.injectionSharedTargets = nil
        reset.resetInjectionOverride("absent")
        precondition(reset.writes == 2)
        precondition(reset.stored.injectionMethods == nil && reset.stored.tweakTargets == nil)
        precondition(reset.stored.injectionProcessTargets == nil && reset.stored.injectionSharedTargets == nil)
        let ui = UI()
        ui.start { caps10() }
        await wait { !ui.loading }
        guard case .success(let caps) = ui.events.last! else { fatalError("success lost") }
        precondition(caps.extensionTargets.count == 10)
        precondition(caps.isEnabled(.load_control, component:"a"))
        precondition(!caps.isEnabled(.shared_library, component:"a"))
        ui.start(timeout: 500_000_000) {
            Thread.sleep(forTimeInterval: 0.02)
            return caps10()
        }
        await wait { !ui.loading }
        guard case .success = ui.events.last! else { fatalError("slow success lost") }
        ui.start { throw Broken.scan }
        await wait { !ui.loading }
        guard case .failure(Broken.scan) = ui.events.last! else { fatalError("throw lost") }
        // A native scan that ignores cancellation must not hold UI loading or multiply on retry.
        let held = DispatchSemaphore(value:0)
        ui.start { held.wait(); return caps10() }
        await wait { !ui.loading }
        guard case .failure(InjectionTargetDiscovery.Failure.timeout) = ui.events.last! else { fatalError("timeout lost") }
        let other = UI()
        for _ in 0..<20 {
            other.start { fatalError("a second native worker started while old FFI was hung") }
            precondition(!other.loading)
            guard case .failure(InjectionTargetDiscovery.Failure.draining) = other.events.last! else { fatalError("lease lost") }
        }
        let oldCount = ui.events.count
        held.signal()
        try! await Task.sleep(nanoseconds: 30_000_000)
        precondition(ui.events.count == oldCount)
        // Hide/change suppresses the old success, including an identical-context retry.
        let stale = DispatchSemaphore(value:0)
        ui.start(timeout:1_000_000_000) { stale.wait(); return caps10() }
        ui.hide()
        precondition(!ui.loading)
        stale.signal()
        try! await Task.sleep(nanoseconds: 30_000_000)
        precondition(ui.events.count == oldCount)
        ui.start { caps10() }
        await wait { !ui.loading }
        guard case .success = ui.events.last! else { fatalError("retry failed") }
        // Regression .63: cancellation must reach a synchronous native-style
        // worker, release its lease, coalesce retries, and enable checked methods.
        let cancellable = InjectionTargetDiscovery()
        var timedOut = false
        var reloaded = false
        var retryStarts = 0
        cancellable.startCancellable(timeoutNanoseconds: 40_000_000, scan: { marker -> InjectionCapabilities in
            let until = Date().addingTimeInterval(1)
            while !FileManager.default.fileExists(atPath: marker.path) {
                precondition(Date() < until, "native cancellation marker never arrived")
                Thread.sleep(forTimeInterval: 0.001)
            }
            // Model native unwind/cleanup, without overlapping a new worker.
            Thread.sleep(forTimeInterval: 0.03)
            throw CancellationError()
        }) { result in
            guard case .failure(InjectionTargetDiscovery.Failure.timeout) = result else { fatalError("timeout lost") }
            timedOut = true
        }
        await wait { timedOut }
        for _ in 0..<20 {
            cancellable.whenLeaseAvailable {
                retryStarts += 1
                cancellable.startCancellable(scan: { _ in caps10() }) { result in
                    guard case .success(let checked) = result else { fatalError("cancelled scan blocked reload") }
                    precondition(checked.isEnabled(.direct, component: "a"))
                    precondition(checked.isEnabled(.load_control, component: "a"))
                    reloaded = true
                }
            }
        }
        await wait { reloaded }
        precondition(retryStarts == 1, "reload waiters multiplied")
        precondition(!cancellable.hasActiveLease)
        // Explicit reload/hide cancels immediately, before the deadline.
        var explicitFinished = false
        cancellable.startCancellable(timeoutNanoseconds: 1_000_000_000, scan: { marker -> InjectionCapabilities in
            let until = Date().addingTimeInterval(1)
            while !FileManager.default.fileExists(atPath: marker.path) {
                precondition(Date() < until)
                Thread.sleep(forTimeInterval: 0.001)
            }
            throw CancellationError()
        }) { _ in fatalError("cancelled screen received a stale callback") }
        // Allow the worker to enter the synchronous section.
        try! await Task.sleep(nanoseconds: 10_000_000)
        cancellable.cancel()
        cancellable.whenLeaseAvailable { explicitFinished = true }
        await wait { explicitFinished }
        precondition(!cancellable.hasActiveLease)
        // Production resolver, plan, persistence, explicit reset, legacy saved targets.
        var methods: [String:String]? = ["explicit":"direct"]
        var targets: [String:String]? = ["legacy":"ext2", "explicit":"main"]
        var processes: [String:[String]]? = ["explicit":["ext1"]]
        var shared: [String:String]? = ["explicit":"shared"]
        for global in [true,false] {
            precondition(InjectionMethodStore.method(for:"a", methods:methods, legacyDirect:global) == (global ? .direct : .load_control))
            precondition(InjectionMethodStore.method(for:"explicit", methods:methods, legacyDirect:global) == .direct)
            let entry = try InjectionMethodStore.entry(id:"a",library:"a.dylib",tweakTarget:nil,methods:methods,
                legacyDirect:global,processTargets:nil,sharedTargets:nil,caps:caps)
            precondition(entry.target == "main" && entry.method == (global ? .direct : .load_control))
        }
        let saved = try JSONEncoder().encode(methods)
        methods = try JSONDecoder().decode([String:String]?.self,from:saved)
        precondition(methods?["explicit"] == "direct")
        InjectionMethodStore.inherit("explicit",methods:&methods,targets:&targets,processes:&processes,shared:&shared)
        precondition(methods?["explicit"] == nil && targets?["explicit"] == nil && processes?["explicit"] == nil && shared?["explicit"] == nil)
        precondition(targets?["legacy"] == "ext2")
        precondition(InjectionMethodStore.method(for:"explicit",methods:methods,legacyDirect:false) == .load_control)
        for method in InjectionMethod.allCases {
            precondition(InjectionMethodStore.method(for:"a",methods:["a":method.rawValue],legacyDirect:false) == method)
            precondition(InjectionMethodStore.method(for:"a",methods:["a":method.rawValue],legacyDirect:true) == method)
        }
        precondition(InjectionMethodStore.method(for:"a",methods:["a":"bad"],legacyDirect:true) == nil)
        print("PASS production ownership: success 10 extensions, throw, hung timeout, bounded worker lease, stale completion, cancel, retry; inheritance, explicit overrides, persistence, reset")
    }
}
'''
view = (root/"ios-app/Apps/PersonalProjectDetailView.swift").read_text()
assert ".onDisappear { cancelTargetDiscovery(); cancelPreflight(); cancelReplacementDiscovery();" in view
assert "targetDiscoveryContext == context" in view
assert 'Button { cancelTargetDiscovery(); loadTargets() }' in view
scan_view = view[view.index("    private func loadTargets("):view.index("    private var loaderOn:")]
assert 'targetDiscovery.startCancellable(scan: { cancellation in' in scan_view
assert 'extractWorkspace' not in scan_view
assert 'cancellation: cancellation' in scan_view
assert 'previous scan must finish first' not in view
service = (root/"ios-app/Apps/IPAEditorService.swift").read_text()
assert 'try run("targets", input: app, output: out, cancellation: cancellation)' in service
assert 'try run("injection_capabilities", input: app, output: out, injections: entries, cancellation: cancellation)' in service
assert 'settingSymbol("slider.horizontal.3", color: .blue)' in view
assert 'Text(personalText("Injection style", "نمط الحقن")).font(.subheadline)' in view
assert 'symbol: "photo.fill"' in view
assert "options.useLoader = InjectionMethodStore.defaultMethod(direct: draft.directInjection) == .load_control" in view
assert "systemImage: configured && m == current" in view
assert "resetInjectionOverride(comp.id)" in view
# Compile the actual reset against a computed draft, preserving the SDK aliasing rule.
reset = view[view.index("    private func resetInjectionOverride("):view.index("    private func loadTargets(")]
assert "InjectionMethodStore.inherit(id," in reset
assert reset.count("draft = updatedDraft") == 1
assert "var updatedDraft = draft" in reset
test = test.replace("RESET_PRODUCTION", reset.replace("private func", "func", 1))
with tempfile.TemporaryDirectory() as d:
    main = Path(d)/"test.swift"
    main.write_text(test)
    binary = Path(d)/"runtime"
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5","-parse-as-library",
                    str(root/"ios-app/Apps/InjectionMethod.swift"),str(main),"-o",str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
