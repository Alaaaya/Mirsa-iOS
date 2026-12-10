#!/usr/bin/env python3
"""Compile and exercise production static checks using bounded, synthetic Mach-O files."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
source = (root/'ios-app/Discovery/DiscoveryArchive.swift').read_text()
u32 = source[source.index('    static func u32(', source.index('enum MachOInspector')):source.index('    /// Slice layout', source.index('enum MachOInspector'))]
main = r'''
import Foundation
func personalText(_ en: String, _ ar: String) -> String { en }
enum IPAEditorService {
    static func run(_ a: String, input: URL, output: URL) throws { fatalError("Native extractor not invoked in bundle tests") }
    static func app(in root: URL) throws -> URL { root }
    static func info(in root: URL) throws -> [String: Any] {
        try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Info.plist")), options: [], format: nil) as! [String: Any]
    }
}
func fixture(type: UInt32 = 6, cpu: UInt32 = 0x0100000c, min: UInt32 = 0x00120000, platform: UInt32 = 2) -> Data {
    var bytes = Data(repeating: 0, count: 80)
    func word(_ o: Int, _ v: UInt32) { for n in 0..<4 { bytes[o+n] = UInt8(truncatingIfNeeded: v >> (n*8)) } }
    word(0,0xfeedfacf); word(4,cpu); word(12,type); word(16,2); word(20,48)
    word(32,0x2c); word(36,24); word(56,0x32); word(60,24); word(64,platform); word(68,min)
    bytes.append(Data("\0_OBJC_CLASS_$_ExampleController\0".utf8))
    return bytes
}
let fm = FileManager.default
// Darwin enumerators canonicalize /var to /private/var; keep fixture paths consistent.
let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
let app = root.appendingPathComponent("Target.app")
try fm.createDirectory(at: app, withIntermediateDirectories: true)
try fixture(type: 2).write(to: app.appendingPathComponent("Target"))
try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable":"Target","MinimumOSVersion":"17.0"], format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
let addon = root.appendingPathComponent("Check.dylib")
try fixture().write(to: addon)
// Surface Darwin-only inventory failures before top-level errors hide their origin.
let fixtureSlices = try MachOViewer.report(for: app.appendingPathComponent("Target"))
precondition(fixtureSlices.count == 1)
let inventory = try AddonCompatibility.binaries(in: app)
if !inventory.items.contains(where: { $0.path == "Target" }) {
    let detail = "Fixture inventory missing Target: root=\(app.path), paths=\(inventory.paths.sorted()), binaries=\(inventory.items.map(\.path)), incomplete=\(inventory.incomplete)\n"
    FileHandle.standardError.write(Data(detail.utf8))
}
let actual = try AddonCompatibility.scanBundle(app, addons: [addon], deviceOS: "17.5")
precondition(actual.inspected == 1 && !actual.incomplete)
precondition(actual.warnings.contains { $0.contains("above the app minimum") })
precondition(actual.warnings.contains { $0.contains("above this device") })
precondition(!actual.warnings.contains { $0.contains("ExampleController") }) // overlap is not a warning
var absentFixture = fixture()
absentFixture.append(Data("\0_OBJC_CLASS_$_AbsentController\0_OBJC_CLASS_$_UIView\0".utf8))
try absentFixture.write(to: addon)
let absent = try AddonCompatibility.scanBundle(app, addons: [addon], deviceOS: "18.0")
precondition(absent.warnings.contains { $0.contains("AbsentController") && $0.contains("system/framework") })
precondition(!absent.warnings.contains { $0.contains("ExampleController") })
precondition(absent.warnings.contains { $0.contains("not proof of missing hooks") })
try fixture().write(to: addon)
var slices = try MachOViewer.report(for: addon)
var main = slices[0]; main.fileType = "Executable"; main.minOS = "17.0"; main.rpaths = ["@executable_path/Frameworks"]
let context = AddonCompatibility.Target(slices: [main], minimumOS: "17.0", paths: ["Target", "Frameworks/Ready.framework/Ready"], classes: ["ExampleController"], incomplete: false)
slices[0].minOS = "17.0"
slices[0].libraries = [MachOLibrary(name: "@rpath/Ready.framework/Ready", kind: "load"), MachOLibrary(name: "/usr/lib/libobjc.A.dylib", kind: "load"), MachOLibrary(name: "@rpath/Optional.dylib", kind: "weak")]
func assess(_ slices: [MachOSliceReport], path: String = "Frameworks/Check.dylib") -> AddonCompatibility.Report {
    AddonCompatibility.assess([.init(url: addon, path: path, slices: slices)], target: context, deviceOS: "18.0")
}
precondition(!assess(slices).needsReview)
var loaderMain = main; loaderMain.rpaths = ["@loader_path/Frameworks"]
let loaderTarget = AddonCompatibility.Target(slices: [loaderMain], minimumOS: "17.0", paths: context.paths, classes: ["ExampleController"], incomplete: false)
let loaderReport = AddonCompatibility.assess([.init(url: addon, path: "Frameworks/Check.dylib", slices: slices)], target: loaderTarget)
precondition(!loaderReport.needsReview)
slices[0].libraries.append(MachOLibrary(name: "@loader_path/Missing.dylib", kind: "load"))
precondition(assess(slices).warnings.count == 1)
slices[0].libraries = [MachOLibrary(name:"@loader_path/Ready.framework/Ready",kind:"load")]
precondition(!assess(slices).needsReview)
slices[0].libraries = [MachOLibrary(name:"@loader_path/../../Frameworks/Ready.framework/Ready",kind:"load")]
precondition(assess(slices).needsReview) // escaping the bundle must not resolve
slices[0].libraries = []; slices[0].arch = "x86_64"; slices[0].platform = "iOS Simulator"
precondition(assess(slices).warnings.contains { $0.contains("architecture") })
slices[0].arch = "arm64e"; slices[0].platform = "iOS"
precondition(assess(slices).needsReview)
precondition(AddonCompatibility.newer("18.10", than: "18.9"))
precondition(!AddonCompatibility.newer("18.0", than: "18.0.0"))
let link = root.appendingPathComponent("Link.dylib")
try fm.createSymbolicLink(at: link, withDestinationURL: addon)
let linked = try AddonCompatibility.scanBundle(app, addons: [link])
precondition(linked.incomplete && linked.inspected == 0)
try Data([0xcf,0xfa,0xed,0xfe]).write(to: addon)
let malformed = try AddonCompatibility.scanBundle(app, addons: [addon])
precondition(malformed.incomplete)
print("PASS production add-on checks: architecture, minOS, dependencies, weak links, absent-class hints without shared-class noise, traversal, symlinks, malformed binaries")
'''
with tempfile.TemporaryDirectory() as directory:
    path=Path(directory)
    (path/'main.swift').write_text('import Foundation\nenum MachOInspector {\n'+u32+'}\n'+main)
    files=['MachOViewer.swift','SigningTools43Preflight.swift','AddonCompatibility.swift']
    subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',*[str(root/'ios-app/Apps'/f) for f in files],str(path/'main.swift'),'-o',str(path/'test')],check=True)
    subprocess.run([str(path/'test')],check=True)
view=(root/'ios-app/Apps/PersonalProjectDetailView.swift').read_text()
assert '|| !addonInputs.isEmpty' in view
assert 'AddonCompatibility.scan(ipa: input, addons: addonInputs' in view
assert 'preflightAttempt.consume(attempt)' in view
assert 'components(requireAvailable: true)' in view
print('PASS pre-sign wiring retains one-shot consent and checks selected add-ons even when optional executable scan is off')
