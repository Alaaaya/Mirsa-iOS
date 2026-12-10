#!/usr/bin/env python3
"""Production IPA comparison tests with a fixture stand-in for the native archive boundary.
The real hardened extractor is unchanged. No test claims to build UIKit on Linux.
"""
from pathlib import Path
import os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
source=(root/'ios-app/Discovery/DiscoveryArchive.swift').read_text()
u32=source[source.index('    static func u32(',source.index('enum MachOInspector')):source.index('    /// Slice layout',source.index('enum MachOInspector'))]
main=r'''
import Foundation
func personalText(_ en: String,_ ar: String) -> String { en }
enum PersonalIPAURL { static let maximumBytes: Int64 = 4*1024*1024*1024 }
enum IPAEditorService {
    static var fixtures: [String: URL] = [:]
    static var failSignature = false
    static var unknownSignature = false
    static var roots: [URL] = []
    static func run(_ action: String, input: URL, output: URL) throws {
        switch action {
        case "extract":
            roots.append(output)
            try FileManager.default.copyItem(at: fixtures[input.lastPathComponent]!, to: output)
        case "incoming_preview":
            if failSignature { throw CocoaError(.fileReadCorruptFile) }
            let name = try info(in: input)["CFBundleShortVersionString"] as! String
            let values = name == "1" ? [["key":"same","value":"true"],["key":"changed","value":"old"],["key":"removed","value":"yes"]] : [["key":"same","value":"true"],["key":"changed","value":"new"],["key":"added","value":"yes"]]
            try JSONSerialization.data(withJSONObject:["entitlements":values,"entitlementsUnavailable":unknownSignature]).write(to:output)
        default: fatalError("Unexpected native operation: " + action)
        }
    }
    static func app(in root: URL) throws -> URL { root.appendingPathComponent("App.app") }
    static func info(in app: URL) throws -> [String:Any] {
        try PropertyListSerialization.propertyList(from:Data(contentsOf:app.appendingPathComponent("Info.plist")),options:[],format:nil) as! [String:Any]
    }
}
func binary() -> Data {
    var d=Data(repeating:0,count:56)
    func word(_ o:Int,_ v:UInt32) { for n in 0..<4 { d[o+n]=UInt8(truncatingIfNeeded:v >> (n*8)) } }
    word(0,0xfeedfacf);word(4,0x0100000c);word(12,2);word(16,1);word(20,24)
    word(32,0x32);word(36,24);word(40,2);word(44,0x00120000)
    return d
}
let fm=FileManager.default
let tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at:tmp,withIntermediateDirectories:true)
defer { try? fm.removeItem(at:tmp) }
func fixture(_ version:String, _ id:String, _ paths:[String]) throws -> URL {
    let root=tmp.appendingPathComponent("fixture"+version)
    let app=root.appendingPathComponent("App.app")
    try fm.createDirectory(at:app,withIntermediateDirectories:true)
    try binary().write(to:app.appendingPathComponent("App"))
    try PropertyListSerialization.data(fromPropertyList:["CFBundleExecutable":"App","CFBundleIdentifier":id,"CFBundleShortVersionString":version,"CFBundleVersion":"100","MinimumOSVersion":"18.0"],format:.xml,options:0).write(to:app.appendingPathComponent("Info.plist"))
    for path in paths {
        let file=app.appendingPathComponent(path)
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try binary().write(to:file)
    }
    return root
}
let a=tmp.appendingPathComponent("a.ipa"), b=tmp.appendingPathComponent("b.ipa")
try Data(repeating:1,count:100).write(to:a);try Data(repeating:2,count:150).write(to:b)
IPAEditorService.fixtures=["a.ipa":try fixture("1","com.example.app",["Frameworks/Keep.framework/Keep","Frameworks/Old.dylib","PlugIns/Share.appex/Share"]),"b.ipa":try fixture("2","com.example.app",["Frameworks/Keep.framework/Keep","Frameworks/New.dylib","PlugIns/Widget.appex/Widget"])]
let value=try IPAVersionComparison.compare(a,b,addons:[],deviceOS:"18.0")
precondition(value.sameApp && value.sizeDelta == 50)
precondition(value.before.version == "1 (100)" && value.after.version == "2 (100)")
precondition(value.entitlementChanges!.count == 3)
precondition(value.entitlementChanges!.first { $0.key == "changed" }!.kind == .changed)
precondition(value.entitlementChanges!.first { $0.key == "removed" }!.kind == .removed)
precondition(value.entitlementChanges!.first { $0.key == "added" }!.kind == .added)
precondition(value.frameworkChanges.count == 2 && value.pluginChanges.count == 2)
precondition(value.before.compatibility == nil && !value.before.inventoryIncomplete)
precondition(IPAEditorService.roots.allSatisfy { !fm.fileExists(atPath:$0.path) })
IPAEditorService.failSignature=true
let unknown=try IPAVersionComparison.compare(a,b,addons:[],deviceOS:nil)
precondition(unknown.entitlementChanges == nil)
IPAEditorService.failSignature=false;IPAEditorService.unknownSignature=true
precondition(try IPAVersionComparison.inspect(a,addons:[],deviceOS:nil).entitlements == nil)
IPAEditorService.unknownSignature=false
let addon=tmp.appendingPathComponent("Extra.dylib")
try binary().write(to:addon)
let withAddon=try IPAVersionComparison.compare(a,b,addons:[addon],deviceOS:"17.0")
precondition(withAddon.before.compatibility!.inspected == 1)
precondition(withAddon.after.compatibility!.warnings.contains { $0.contains("above this device") })
let reverse=IPAVersionComparison.Result(before:value.after,after:value.before)
precondition(reverse.sizeDelta == -50)
let same=IPAVersionComparison.Result(before:value.before,after:value.before)
precondition(same.entitlementChanges!.isEmpty && same.frameworkChanges.isEmpty && same.pluginChanges.isEmpty)
let names=IPAVersionComparison.inventories(["PlugIns/Share.appex/Frameworks/Nested.framework/Nested","Frameworks/X.dylib"])
precondition(names.plugins == ["PlugIns/Share.appex"] && names.frameworks.count == 2)
let link=tmp.appendingPathComponent("alias.ipa")
try fm.createSymbolicLink(at:link,withDestinationURL:a)
do { _=try IPAVersionComparison.inspect(link,addons:[],deviceOS:nil); fatalError("Accepted symlink") } catch {}
precondition(IPAEditorService.roots.allSatisfy { !fm.fileExists(atPath:$0.path) })
print("PASS compiled production version comparison: size, identity, entitlements added/removed/changed/unknown, nested frameworks/plugins, both add-on reports, cleanup, symlinks")
'''
# Swift precondition is not throwing.
main=main.replace('precondition(try IPAVersionComparison.inspect(a,addons:[],deviceOS:nil).entitlements == nil)','let unavailable = try IPAVersionComparison.inspect(a,addons:[],deviceOS:nil)\nprecondition(unavailable.entitlements == nil)')
with tempfile.TemporaryDirectory() as directory:
    path=Path(directory)
    (path/'main.swift').write_text('import Foundation\nenum MachOInspector {\n'+u32+'}\n'+main)
    files=['MachOViewer.swift','SigningTools43Preflight.swift','AddonCompatibility.swift','IPAVersionComparison.swift']
    subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',*[str(root/'ios-app/Apps'/f) for f in files],str(path/'main.swift'),'-o',str(path/'test')],check=True)
    subprocess.run([str(path/'test')],check=True)
view=(root/'ios-app/Apps/IPAVersionComparisonView.swift').read_text()
editor=(root/'ios-app/Apps/PersonalProjectDetailView.swift').read_text()
assert 'project-compare-versions' in editor and 'IPAVersionComparisonView(original: library.url(app), addons: comparisonAddons)' in editor
for expected in ['.rightToLeft', '.appsGlass(', 'startAccessingSecurityScopedResource()', 'stopAccessingSecurityScopedResource()', 'onCancel: { scan.cancel() }', 'ownership.endMutation(lease)']:
    assert expected in view, expected
assert 'PersonalCertificateSigner' not in view and 'https://' not in view
print('PASS existing editor entry, Arabic RTL/glass, scoped file access, cancellation, and ownership release wiring')
