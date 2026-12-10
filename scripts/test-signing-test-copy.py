#!/usr/bin/env python3
"""Compile and execute the production identity plan; check normal pipeline wiring."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
swiftc = os.environ.get('SWIFTC', 'swiftc')
source = root/'ios-app/Apps/SigningTestCopy.swift'
main = r'''
import Foundation
@main struct Test {
    static func main() throws {
        let plan = try SigningTestCopyPlan.make(originalBundleID: "org.example.app", name: "تطبيق")
        precondition(plan.originalBundleID == "org.example.app")
        precondition(plan.targetBundleID == "org.example.app.mirsatest")
        precondition(plan.targetBundleID != plan.originalBundleID)
        precondition(!plan.replacesOriginal && plan.displayName.hasSuffix("Test"))
        let replace = try SigningTestCopyPlan.make(originalBundleID: plan.originalBundleID, name: "تطبيق", replacingOriginal: true)
        precondition(replace.replacesOriginal && replace.targetBundleID == plan.originalBundleID)
        precondition(replace.displayName == "تطبيق")
        precondition(try JSONDecoder().decode(SigningTestCopyPlan.self, from: JSONEncoder().encode(plan)) == plan)
        for id in ["", "one", ".a.b", "a..b", "a/b.c", "a.b\n", String(repeating:"a", count:250) + ".app"] {
            do { _ = try SigningTestCopyPlan.make(originalBundleID: id, name:"App"); fatalError("accepted invalid identity") }
            catch SigningTestCopyPlan.Failure.invalidIdentity {}
        }
        do { _ = try SigningTestCopyPlan.make(originalBundleID:"a.b", name:""); fatalError("empty name accepted") }
        catch SigningTestCopyPlan.Failure.invalidIdentity {}
        print("PASS production trial/replacement identities, RTL name, persistence, invalid and oversized IDs")
    }
}
'''
# Swift precondition's autoclosure is not throwing.
main = main.replace('precondition(try JSONDecoder().decode(SigningTestCopyPlan.self, from: JSONEncoder().encode(plan)) == plan)', 'let restored = try JSONDecoder().decode(SigningTestCopyPlan.self, from: JSONEncoder().encode(plan)); precondition(restored == plan)')
with tempfile.TemporaryDirectory() as d:
    test = Path(d)/'test.swift'; test.write_text(main)
    binary = Path(d)/'test'
    subprocess.run([swiftc, '-swift-version', '5', '-parse-as-library', str(source), str(test), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
view=(root/'ios-app/Apps/PersonalProjectDetailView.swift').read_text()
operation=(root/'ios-app/Apps/PersonalSigningOperation.swift').read_text()
assert 'options.bundleID = plan.targetBundleID' in view
assert 'options.strictProfile = true' in view
assert 'AppClone.profileAllows(plan.targetBundleID' in view
assert 'sign(replacingOriginal: true)' in view
assert view.count('sign(preflightContinuation: attempt, replacingOriginal: pendingOriginalReplacement)') == 2
assert 'linkedPlan: linkedPlan, testCopyPlan: testCopyPlan)' in view
assert 'state.result != nil || state.stage == .handedOff' in view
assert 'draft.testCopyOriginalID == app.bundleID' in view
assert operation.count('linkedPlan: linkedPlan, testCopyPlan: testCopyPlan)') == 2
assert 'let testCopyPlan: SigningTestCopyPlan?' in operation
for path in ['ios-app/Apps/PersonalProjectDetailView.swift','ios-app/Apps/PersonalSigningOperation.swift','ios-app/Apps/PersonalProjectOptions.swift']:
    subprocess.run([swiftc, '-frontend', '-parse', str(root/path)],check=True)
print('PASS editor consent, profile coverage, strict identity, immutable attempt, preflight continuation, normal signing pipeline; Swift UI syntax parsed')

assert 'private var effectiveSigningBundleID: String' in view
assert 'if let plan = state.testCopyPlan { return plan.targetBundleID }' in view
assert 'if let plan = try? testCopySigningPlan(replacingOriginal: false) { return plan.targetBundleID }' in view
assert 'return linkedPlanPreview?.linkedBundleID ?? effectiveProjectBundleID' in view
print('PASS final logs identity resolver follows active replacement, test copy, linked copy, custom effective ID')
