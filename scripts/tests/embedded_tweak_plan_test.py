#!/usr/bin/env python3
"""Compile the production preexisting-tweak plan without SwiftUI, then run grouping/selection tests."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
swift = os.environ.get("SWIFTC") or shutil.which("swiftc")
if not swift:
    raise SystemExit("Set SWIFTC to a Swift compiler")
model_source = (root / "ios-app/Apps/PersonalProjectOptions.swift").read_text()
models = model_source[model_source.index("struct ExistingProjectLibrary:"):model_source.index("/// Shared copy for the certificate")]
plan_source = (root / "ios-app/Apps/ExistingLibraryPlan.swift").read_text()
plan = plan_source[plan_source.index("enum ExistingLibraryPlan {"):plan_source.index("struct ExistingLibrariesCard:")]
stub = '''
import Foundation
func tr(_ en:String,_ ar:String,ckb:String,kmr:String)->String { en }
func tr5(_ en:String,_ ar:String,de:String,ckb:String,kmr:String)->String { en }
'''
tests = r'''
func lib(_ id: String, _ owner: String, _ path: String, _ identity: String?, _ bundled: String) -> ExistingProjectLibrary {
    ExistingProjectLibrary(id: id, owner: owner, loadPath: path, kind: "load", bundledPath: bundled,
        provenance: "injectionEvidence", slices: ["100000c:0"], tweakIdentity: identity,
        injectionEvidence: identity == nil ? nil : "recognizedNameOrDirectHookDependency")
}
let main = lib("main|asignpatch", "App", "@rpath/asignpatch.dylib", "embedded:asignpatch:hash1", "Frameworks/asignpatch.dylib")
let ext = lib("ext|asignpatch", "PlugIns/AWEVideoWidget.appex/Widget", "@executable_path/Frameworks/asignpatch.dylib", "embedded:asignpatch:hash1", "PlugIns/AWEVideoWidget.appex/Frameworks/asignpatch.dylib")
let collision = lib("ext|collision", "PlugIns/Other.appex/Other", "@rpath/asignpatch.dylib", "embedded:asignpatch:hash2", "PlugIns/Other.appex/Frameworks/asignpatch.dylib")
let ordinary = lib("ordinary", "App", "@rpath/Ordinary.dylib", nil, "Frameworks/Ordinary.dylib")
let groups = ExistingLibraryPlan.tweakGroups([ordinary, collision, ext, main])
precondition(groups.count == 2, "ordinary entry filtered, same-name distinct identities retained")
let group = groups.first { $0.id == main.tweakIdentity }!
precondition(group.entries.count == 2)
precondition(group.targetNote == "Targets: main + 1 extensions")
let selected = ExistingLibraryPlan.setRemoval(true, group: group, in: [])
precondition(ExistingLibraryPlan.isRemovalSelected(group, in: selected))
precondition(selected.contains { $0.owner == main.owner && $0.removed == [main.loadPath] })
precondition(selected.contains { $0.owner == ext.owner && $0.removed == [ext.loadPath] })
precondition(selected.first { $0.owner == main.owner }!.expectedTargets![main.loadPath] == ExistingLibraryExpectedTarget(bundledPath: main.bundledPath!, tweakIdentity: main.tweakIdentity!))
precondition(selected.first { $0.owner == ext.owner }!.expectedTargets![ext.loadPath]?.bundledPath == ext.bundledPath)
let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(selected)) as! [[String: Any]]
precondition(encoded.contains { ($0["expectedTargets"] as? [String: Any])?[main.loadPath] != nil })
precondition(!selected.contains { $0.owner == collision.owner })
precondition(!selected.contains { $0.removed.contains(ordinary.loadPath) })
precondition(ExistingLibraryPlan.setRemoval(false, group: group, in: selected).isEmpty)
let prior = [ExistingLibraryEdit(owner: main.owner, order: [main.loadPath], disabled: [main.loadPath])]
let cleaned = ExistingLibraryPlan.setRemoval(true, group: group, in: prior)
precondition(cleaned.first { $0.owner == main.owner }!.order.isEmpty)
precondition(cleaned.first { $0.owner == main.owner }!.disabled!.isEmpty)
let legacyJSON = """
{"id":"old","owner":"App","loadPath":"@rpath/Ordinary.dylib","kind":"load","bundledPath":"Frameworks/Ordinary.dylib","provenance":"bundledDependency","slices":[]}
"""
let legacy = try JSONDecoder().decode(ExistingProjectLibrary.self, from: Data(legacyJSON.utf8))
precondition(legacy.tweakIdentity == nil && legacy.injectionEvidence == nil && legacy.associatedBundles == nil)
precondition(ExistingLibraryPlan.tweakGroups([legacy]).isEmpty)

// Root tikdog.dylib + TikDog.bundle pairing + BHTikTokPlus 5 preservation via mergedDetected:
let tikdogMain = ExistingProjectLibrary(
    id: "Main|@executable_path/tikdog.dylib", owner: "Main",
    loadPath: "@executable_path/tikdog.dylib", kind: "load",
    bundledPath: "tikdog.dylib", provenance: "bundledDependency", slices: ["100000c:0"],
    tweakIdentity: "embedded:tikdog.dylib:tikhash", injectionEvidence: "machoLoadOrFrameworksTweak",
    associatedBundles: ["TikDog.bundle"]
)
let tikdogExt = ExistingProjectLibrary(
    id: "PlugIns/Share.appex/Share|@executable_path/tikdog.dylib", owner: "PlugIns/Share.appex/Share",
    loadPath: "@executable_path/tikdog.dylib", kind: "load",
    bundledPath: "tikdog.dylib", provenance: "bundledDependency", slices: ["100000c:0"],
    tweakIdentity: "embedded:tikdog.dylib:tikhash", injectionEvidence: "machoLoadOrFrameworksTweak",
    associatedBundles: ["TikDog.bundle"]
)
let bhTweaks = ["BHTikTokPlus.dylib", "BH++Fix.dylib", "AutoCacheDelete.dylib", "RyukGram.dylib", "asignpatch.dylib"].enumerated().map { idx, file in
    lib("main|\(file)", "App", "@executable_path/Frameworks/\(file)", "embedded:\(file):bh\(idx)", "Frameworks/\(file)")
}
let merged = ExistingLibraryPlan.mergedDetected(existing: bhTweaks, injected: [tikdogMain, tikdogExt])
let mergedGroups = ExistingLibraryPlan.tweakGroups(merged)
precondition(mergedGroups.count == 6, "5 BHTikTokPlus tweaks + 1 deduped tikdog group")
let tikdogGroup = mergedGroups.first { $0.id == "embedded:tikdog.dylib:tikhash" }!
precondition(tikdogGroup.name == "tikdog")
precondition(tikdogGroup.associatedBundles == ["TikDog.bundle"])
precondition(tikdogGroup.associatedBundleNote == "Bundle: TikDog.bundle")
precondition(tikdogGroup.entries.count == 2)
precondition(tikdogGroup.targetNote == "Targets: main + 1 extensions")
precondition(!tikdogGroup.canRemove)

print("Mirsa55 production grouping and all-target selection checks passed")
'''
with tempfile.TemporaryDirectory(prefix="mirsa55-plan-") as directory:
    directory = Path(directory)
    source = directory / "main.swift"
    binary = directory / "test"
    source.write_text(stub + models + plan + tests)
    sdk = os.environ.get("SWIFTC_SDK") or os.environ.get("SDKROOT")
    cmd = [swift]
    if sdk:
        cmd += ["-sdk", sdk]
    cmd += [str(source), "-o", str(binary)]
    subprocess.run(cmd, check=True)
    subprocess.run([str(binary)], check=True)
