#!/usr/bin/env python3
"""Compile and execute production injection planning and entitlement merging."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
sources = [root / "ios-app/Apps/InjectionMethod.swift", root / "ios-app/Apps/SigningTools43Entitlements.swift"]
test = r'''
import Foundation
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String { en }
func personalText(_ en: String, _ ar: String) -> String { en }
func check(_ condition: @autoclosure () throws -> Bool) throws { let value = try condition(); precondition(value) }
func requireThrow(_ body: () throws -> Void) {
    do { try body(); fatalError("Expected rejection") } catch {}
}
func dictionary(_ data: Data?) throws -> [String: Any] {
    try PropertyListSerialization.propertyList(from: data!, options: [], format: nil) as! [String: Any]
}
precondition(InjectionMethodStore.method(for: "a", methods: nil, legacyDirect: nil) == .direct)
precondition(InjectionMethodStore.method(for: "a", methods: nil, legacyDirect: false) == .load_control)
precondition(InjectionMethodStore.method(for: "a", methods: ["a":"unknown"], legacyDirect: true) == nil)
let raw = """
{"targets":[{"id":"main","kind":"main"},{"id":"ext","kind":"extension"}],"methods":[{"id":"direct","enabled":true}],"components":[{"id":"a","methods":[{"id":"direct","enabled":true},{"id":"load_control","enabled":true},{"id":"separate_extension","enabled":true},{"id":"shared_library","enabled":true}],"eligibleTargets":{"direct":["main"],"load_control":["main"],"separate_extension":["ext"]},"sharedCandidates":[{"id":"shared","processes":["main","ext"]}]}]}
"""
let caps = InjectionCapabilities.parse(Data(raw.utf8))!
func plan(_ method: InjectionMethod, process: [String]? = nil, shared: String? = nil) throws -> InjectionPlanEntry {
    try InjectionMethodStore.entry(id: "a", library: "/private/staged/A.dylib", tweakTarget: nil,
        methods: ["a":method.rawValue], legacyDirect: nil, processTargets: process.map { ["a":$0] },
        sharedTargets: shared.map { ["a":$0] }, caps: caps)
}
try check(try plan(.direct).target == "main")
try check(try plan(.load_control).target == "main")
try check(try plan(.separate_extension, process:["ext"]).targets == ["ext"])
try check(try plan(.separate_extension, process:["main","ext"]).targets == ["main","ext"])
try check(try plan(.shared_library, shared:"shared").sharedTarget == "shared")
requireThrow { _ = try plan(.separate_extension) }
requireThrow { _ = try plan(.separate_extension, process:["main"]) }
requireThrow { _ = try plan(.separate_extension, process:["ext","ext"]) }
requireThrow { _ = try plan(.separate_extension, process:["../outside"]) }
requireThrow { _ = try plan(.shared_library, shared:"stale") }
precondition(!caps.isEnabled(.direct, component: "unprobed"))
let noCandidates = InjectionCapabilities.parse(Data(#"{"components":[{"id":"a","methods":[{"id":"shared_library","enabled":true},{"id":"direct","enabled":true}]}]}"#.utf8))!
precondition(!noCandidates.isEnabled(.shared_library, component:"a"))
precondition(!noCandidates.isEnabled(.direct, component:"a"))
var presets = SigningTools43EntitlementPresets()
try check(try presets.merging(custom:nil) == nil)
let custom = try PropertyListSerialization.data(fromPropertyList:["get-task-allow":false,"untouched":["x"]],format:.binary,options:0)
try check(try presets.merging(custom:custom) == custom)
presets.debugger = true
presets.increasedMemory = true
presets.debuggingMemory = true
presets.communicationNotifications = true
let merged = try dictionary(presets.merging(custom:custom))
for key in presets.requestedKeys { precondition(merged[key] as? Bool == true) }
precondition(merged["untouched"] as? [String] == ["x"])
try check(try dictionary(custom)["get-task-allow"] as? Bool == false)
requireThrow { _ = try presets.merging(custom:Data("not plist".utf8)) }
let array = try PropertyListSerialization.data(fromPropertyList:["x"],format:.xml,options:0)
requireThrow { _ = try presets.merging(custom:array) }
requireThrow { _ = try presets.merging(custom:Data(repeating:65,count:65_537)) }

let replacement = OriginalPluginReplacement(owner:"Main", loadPath:"@loader_path/Frameworks/A.dylib", bundledPath:"Frameworks/A.dylib", originalSha256:String(repeating:"a",count:64), sourceSha256:String(repeating:"b",count:64))
let oldPlan = Data(#"{"id":"a","library":"/stage/A.dylib","target":"Main","method":"direct"}"#.utf8)
let oldEntry = try JSONDecoder().decode(InjectionPlanEntry.self,from:oldPlan)
precondition(oldEntry.replacement == nil && oldEntry.json["replacement"] == nil)
var staged = InjectionPlanEntry(id:"a",library:"/stage/A.dylib",target:replacement.owner,method:.direct,replacement:replacement)
let payload = staged.json["replacement"] as! [String:String]
precondition(payload["owner"] == "Main" && payload["bundledPath"] == replacement.bundledPath)
precondition(payload["sourceSha256"] == replacement.sourceSha256 && payload["originalSha256"] == replacement.originalSha256)
let replacementData = try JSONEncoder().encode(staged)
let restored = try JSONDecoder().decode(InjectionPlanEntry.self,from:replacementData)
precondition(restored == staged)
staged.replacement = nil
precondition(staged.json["replacement"] == nil)
let encoded = try JSONEncoder().encode(presets)
try check(try JSONDecoder().decode(SigningTools43EntitlementPresets.self,from:encoded) == presets)
presets = SigningTools43EntitlementPresets()
try check(try presets.merging(custom:custom) == custom)
print("Production injection planning and entitlement preset runtime checks passed")
'''
with tempfile.TemporaryDirectory() as directory:
    main = Path(directory)/"main.swift"
    main.write_text(test)
    binary = Path(directory)/"runtime"
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",*[str(p) for p in sources],str(main),"-o",str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
