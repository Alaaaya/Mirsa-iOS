#!/usr/bin/env python3
"""Run production metadata parsing against inert files, not Apple/UI proof."""
from pathlib import Path
import os, shlex, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
apps = root / "ios-app/Apps"
source = (apps / "IPATweakImport.swift").read_text()
candidate = source[source.index("struct IPATweakImportCandidate:"):source.index("\nstruct IPATweakImportChoice:")]
metadata = source[source.index("enum TweakBundleMetadata {"):]
tweak = (apps / "IPATweakLibrary.swift").read_text()
tweak = tweak[tweak.index("struct IPATweak:"):tweak.index("\n/// Owns")]
test = r'''
func expect(_ value: @autoclosure () throws -> Bool) rethrows {
    let result = try value(); precondition(result); checks += 1
}
var checks = 0
let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("bundle-metadata62-" + UUID().uuidString)
try fm.createDirectory(at: base, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: base) }
func plist(_ filter: [String: Any], format: PropertyListSerialization.PropertyListFormat = .xml) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: ["Filter": filter], format: format, options: 0)
}
for format: PropertyListSerialization.PropertyListFormat in [.xml, .binary] {
    try expect(TweakBundleMetadata.targets(plist(["Bundles": ["org.test.App", "org.test.App", "org.other"]], format: format)) == ["org.other", "org.test.App"])
}
let openStep = Data(#"{ Filter = { Bundles = ("org.test.App"); }; }"#.utf8)
expect(TweakBundleMetadata.targets(openStep) == ["org.test.App"])
for value in ["", "org", ".org.test", "org..test", "org.test.", "org.*", "org.test app", " org.test", "org.test\n", "org.tést", String(repeating: "a", count: 256) + ".test"] {
    expect(!TweakBundleMetadata.validBundleID(value))
}
for value in ["org.test", "com.example.App-1", "ORG.Test"] { expect(TweakBundleMetadata.validBundleID(value)) }
for filter: [String: Any] in [
    [:], ["Bundles": []], ["Bundles": ["*"]], ["Bundles": "org.test"],
    ["Bundles": ["org.test"], "Executables": ["App"]],
    ["Bundles": ["org.test"], "Classes": ["AppDelegate"]],
    ["Bundles": ["org.test"], "CoreFoundationVersion": [100]],
    ["Bundles": ["org.test", "invalid"]],
    ["Bundles": Array(repeating: "org.test", count: 257)]
] { try expect(TweakBundleMetadata.targets(plist(filter)) == nil) }
expect(TweakBundleMetadata.targets(Data(repeating: 65, count: 65_537)) == nil)
expect(TweakBundleMetadata.targets(Data("bad".utf8)) == nil)
expect(TweakBundleMetadata.commonTargets([["org.a", "org.b"], ["org.b", "org.c"]]) == ["org.b"])
expect(TweakBundleMetadata.commonTargets([["org.a"], ["org.b"]]) == nil)
expect(TweakBundleMetadata.commonTargets([["org.a"], nil]) == nil)
expect(TweakBundleMetadata.commonTargets([["org.a"], []]) == nil)
expect(TweakBundleMetadata.commonTargets([]) == nil)
expect(TweakBundleMetadata.commonTargets([["org.*"]]) == nil)
func candidate(_ path: String, kind: String = "dylib") -> IPATweakImportCandidate {
    IPATweakImportCandidate(id: path, path: path, name: "test.dylib", kind: kind, origin: "deb",
                           sha256: "unused", identity: "test", ambiguous: false)
}
let folder = base.appendingPathComponent("deb-0/Library/DynamicLibraries")
try fm.createDirectory(at: folder, withIntermediateDirectories: true)
let sidecar = folder.appendingPathComponent("test.plist")
let relative = "deb-0/Library/DynamicLibraries/test.dylib"
try plist(["Bundles": ["org.test"]]).write(to: sidecar)
expect(TweakBundleMetadata.read(candidate(relative), session: base) == ["org.test"])
expect(TweakBundleMetadata.read(candidate(relative, kind: "framework"), session: base) == nil)
for path in ["../test.dylib", "/tmp/test.dylib", "deb-0//test.dylib", "deb-0/./test.dylib", "deb-0/../test.dylib", "a\\b.dylib"] {
    expect(TweakBundleMetadata.read(candidate(path), session: base) == nil)
}
try Data(repeating: 0, count: 65_537).write(to: sidecar)
expect(TweakBundleMetadata.read(candidate(relative), session: base) == nil)
try fm.removeItem(at: sidecar)
expect(TweakBundleMetadata.read(candidate(relative), session: base) == nil)
let external = base.appendingPathComponent("external.plist")
try plist(["Bundles": ["org.external"]]).write(to: external)
try fm.createSymbolicLink(at: sidecar, withDestinationURL: external)
expect(TweakBundleMetadata.read(candidate(relative), session: base) == nil)
let linked = base.appendingPathComponent("linked")
try fm.createSymbolicLink(at: linked, withDestinationURL: folder)
expect(TweakBundleMetadata.read(candidate("linked/test.dylib"), session: base) == nil)
// Synthesized Codable remains compatible with every legacy index.
let item = IPATweak(id: UUID(), name: "test", roots: ["0/test.dylib"], addedAt: Date(), packageOnlyCode: true)
var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as! [String: Any]
json.removeValue(forKey: "targetBundleIDs")
let legacy = try JSONDecoder().decode(IPATweak.self, from: JSONSerialization.data(withJSONObject: json))
expect(legacy.targetBundleIDs == nil)
var declared = item
declared.targetBundleIDs = ["org.test"]
let restored = try JSONDecoder().decode(IPATweak.self, from: JSONEncoder().encode(declared))
expect(restored.targetBundleIDs == ["org.test"])
// Identical code can be repackaged with different external filters. Dedup
// must preserve those routing semantics, including legacy/manual-only items.
var a = item, b = item
a.contentID = "same-code"; b.contentID = "same-code"
expect(a.hasSameImportIdentity(as: b))
a.targetBundleIDs = ["org.a"]
expect(!a.hasSameImportIdentity(as: b))
b.targetBundleIDs = ["org.b"]
expect(!a.hasSameImportIdentity(as: b))
b.targetBundleIDs = ["ORG.a"]
expect(!a.hasSameImportIdentity(as: b))
b.targetBundleIDs = ["org.a"]
expect(a.hasSameImportIdentity(as: b))
a.targetBundleIDs = ["org.a", "org.b"]; b.targetBundleIDs = ["org.b", "org.a"]
expect(a.hasSameImportIdentity(as: b))
b.contentID = "different-code"
expect(!a.hasSameImportIdentity(as: b))
a.contentID = nil; b.contentID = nil
expect(!a.hasSameImportIdentity(as: b))
print("PASS \(checks) production bundle metadata and import identity checks")
'''
runner = shlex.split(os.environ.get("SWIFT_RUNNER", ""))
compiler = shlex.split(os.environ.get("SWIFTC", "swiftc"))
with tempfile.TemporaryDirectory(prefix="tweak-bundle-metadata62-") as tmp:
    path = Path(tmp)
    file = path / "main.swift"
    file.write_text("import Foundation\n" + candidate + "\n" + tweak + "\n" + metadata + "\n" + test)
    binary = path / "checks"
    subprocess.run(compiler + [str(file), "-o", str(binary)], check=True)
    subprocess.run(([str(binary)] if os.environ.get("SWIFTC") else runner + [str(binary)]), check=True)

identity_source = (apps / "IPATweakLibrary.swift").read_text()
assert "items.first(where: { $0.hasSameImportIdentity(as: item) })" in identity_source
print("PASS actual import dedup uses metadata-aware production identity")
