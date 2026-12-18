#!/usr/bin/env python3
"""Compile the real injection planner and exercise global inheritance offline."""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
source = root / 'ios-app/Apps/InjectionMethod.swift'
harness = r'''
import Foundation
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String { en }
@main struct Check {
    static func main() throws {
        let key = InjectionDefaults.methodKey
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: key)
        defer {
            if let old { defaults.set(old, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        defaults.removeObject(forKey: key)
        precondition(InjectionMethodStore.defaultMethod(direct: false) == .load_control)
        precondition(InjectionMethodStore.defaultMethod(direct: nil) == .direct)
        var caps = InjectionCapabilities()
        caps.targets = [InjectionTarget(id: "main", kind: "main", label: "Main"),
                        InjectionTarget(id: "extension", kind: "extension", label: "Widget")]
        var component = ComponentCapabilities(id: "one")
        component.enabled = Set(InjectionMethod.allCases)
        component.eligibleTargets = [.direct: ["main"], .load_control: ["main"],
                                     .separate_extension: ["extension"]]
        component.sharedCandidates = [SharedCandidate(id: "shared", label: "Shared", processes: ["main", "extension"])]
        caps.components["one"] = component
        func entry(_ methods: [String: String]? = nil, target: String? = nil,
                   processes: [String: [String]]? = nil, shared: [String: String]? = nil,
                   capabilities: InjectionCapabilities? = nil) throws -> InjectionPlanEntry {
            try InjectionMethodStore.entry(id: "one", library: "library", tweakTarget: target,
                methods: methods, legacyDirect: false, processTargets: processes,
                sharedTargets: shared, caps: capabilities ?? caps)
        }
        func rejects(_ operation: () throws -> Void) {
            var rejected = false
            do { try operation() } catch { rejected = true }
            precondition(rejected, "invalid plan must fail closed")
        }
        for style in InjectionMethod.allCases {
            defaults.set(style.rawValue, forKey: key)
            precondition(InjectionMethodStore.method(for: "one", methods: nil, legacyDirect: false) == style)
            precondition(InjectionMethodStore.method(for: "two", methods: nil, legacyDirect: true) == style)
            precondition(InjectionMethodStore.method(for: "one", methods: ["one": "direct"], legacyDirect: false) == .direct)
            precondition(InjectionMethodStore.method(for: "one", methods: ["one": "future"], legacyDirect: nil) == nil)
            let plan = try entry(processes: ["one": ["extension"]], shared: ["one": "shared"])
            precondition(plan.method == style)
            rejects { _ = try entry(capabilities: InjectionCapabilities()) }
        }
        defaults.set("direct", forKey: key)
        rejects { _ = try entry(target: "stale") }
        var unavailable = caps
        unavailable.components["one"]?.enabled.remove(.direct)
        rejects { _ = try entry(capabilities: unavailable) }
        defaults.set("shared_library", forKey: key)
        rejects { _ = try entry() }
        defaults.set("separate_extension", forKey: key)
        rejects { _ = try entry() }
        defaults.set("future", forKey: key)
        precondition(InjectionMethodStore.defaultMethod(direct: true) == nil)
        rejects { _ = try entry() }
        let explicit = try entry(["one": "direct"]); precondition(explicit.method == .direct)
        var methods: [String: String]? = ["one": "load_control", "two": "direct"]
        var targets: [String: String]? = ["one": "stale"]
        var processes: [String: [String]]? = ["one": ["extension"]]
        var shared: [String: String]? = ["one": "shared"]
        InjectionMethodStore.inherit("one", methods: &methods, targets: &targets,
                                     processes: &processes, shared: &shared)
        precondition(methods == ["two": "direct"] && targets?.isEmpty == true)
        precondition(processes?.isEmpty == true && shared?.isEmpty == true)
        defaults.set("direct", forKey: key)
        let direct = try entry(methods); precondition(direct.method == .direct)
        defaults.set("load_control", forKey: key)
        let loader = try entry(methods); precondition(loader.method == .load_control)
        print("PASS global injection defaults: four styles, live inheritance across projects, explicit/legacy preservation, reset, unsupported/stale/missing-target/unknown rejection")
    }
}
'''
runner = shlex.split(os.environ.get('SWIFT_RUNNER', ''))
with tempfile.TemporaryDirectory() as temp:
    check, binary = Path(temp)/'check.swift', Path(temp)/'check'
    check.write_text(harness)
    subprocess.run(runner + ['swiftc', '-parse-as-library', '-swift-version', '5', str(source), str(check), '-o', str(binary)], check=True, timeout=90)
    subprocess.run(runner + [str(binary)], check=True, timeout=30)
for file in ('MirsaSigningSettingsView.swift', 'PersonalProjectDetailView.swift'):
    text = (root/'ios-app/Apps'/file).read_text()
    assert '@AppStorage(InjectionDefaults.methodKey)' in text
    assert 'ForEach(InjectionMethod.allCases' in text
print('PASS Settings and project selectors observe the same persisted global key')
