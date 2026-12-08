#!/usr/bin/env python3
"""Real metadata parsing and scoped file enumeration, with untrusted fixture binaries."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
discovery = (root/"ios-app/Discovery/DiscoveryArchive.swift").read_text()
# Compile the existing production endian decoder, not a duplicated implementation.
u32 = discovery[discovery.index("    static func u32(", discovery.index("enum MachOInspector")):discovery.index("    /// Slice layout", discovery.index("enum MachOInspector"))]
test = r'''
import Foundation
func personalText(_ en: String, _ ar: String) -> String { en }
enum IPAEditorService {
    static func run(_ action: String, input: URL, output: URL) throws { fatalError("Extraction is not used in bundle tests") }
    static func app(in root: URL) throws -> URL { root }
}
func check(_ body: @autoclosure () throws -> Bool) throws { let value = try body(); precondition(value) }
func fixture(encrypted: UInt32 = 0, cpu: UInt32 = 0x0100000C, platform: UInt32 = 2) -> Data {
    var bytes = Data(repeating: 0, count: 80)
    func word(_ offset: Int, _ value: UInt32) {
        for n in 0..<4 { bytes[offset+n] = UInt8(truncatingIfNeeded: value >> (n*8)) }
    }
    word(0,0xfeedfacf); word(4,cpu); word(12,2); word(16,2); word(20,48)
    word(32,0x2c); word(36,24); word(48,encrypted)
    word(56,0x32); word(60,24); word(64,platform)
    return bytes
}
let fm = FileManager.default
let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at:temporary,withIntermediateDirectories:true)
defer { try? fm.removeItem(at:temporary) }
let bundle = temporary.appendingPathComponent("Bundle")
try fm.createDirectory(at:bundle,withIntermediateDirectories:true)
let binary = bundle.appendingPathComponent("App")
try fixture().write(to:binary)
let normal = try SigningTools43Preflight.scanBundle(bundle)
precondition(normal.inspected == 1 && !normal.needsReview)
try fixture(encrypted:1).write(to:binary)
let encrypted = try SigningTools43Preflight.scanBundle(bundle)
precondition(encrypted.findings.count == 1 && encrypted.needsReview)
precondition(encrypted.summary.contains("does not decrypt"))
try fixture(cpu:0x01000007,platform:7).write(to:binary)
let simulator = try SigningTools43Preflight.scanBundle(bundle)
precondition(simulator.findings.count == 2)
try Data([0xcf,0xfa,0xed,0xfe]).write(to:binary)
let malformed = try SigningTools43Preflight.scanBundle(bundle)
precondition(malformed.incomplete)
let external = temporary.appendingPathComponent("External")
try fixture(encrypted:1).write(to:external)
try fm.removeItem(at:binary)
try fixture().write(to:binary)
try fm.createSymbolicLink(at:bundle.appendingPathComponent("Escape"),withDestinationURL:external)
let linked = try SigningTools43Preflight.scanBundle(bundle)
precondition(linked.inspected == 1 && linked.findings.isEmpty && linked.incomplete)
do { _ = try SigningTools43Preflight.scanBundle(bundle.appendingPathComponent("Escape")); fatalError("Accepted symlink") } catch {}
precondition(!SigningTools43Preflight.isMachO(Data("not!".utf8)))
precondition(SigningTools43Preflight.isMachO(Data([0xca,0xfe,0xba,0xbf])))
try fm.removeItem(at:binary)
let empty = try SigningTools43Preflight.scanBundle(bundle)
precondition(empty.incomplete && empty.inspected == 0)
print("Production preflight metadata, encryption, platform, malformed and symlink checks passed")
'''
with tempfile.TemporaryDirectory() as directory:
    main=Path(directory)/"main.swift"
    main.write_text("import Foundation\nenum MachOInspector {\n"+u32+"}\n"+test)
    binary=Path(directory)/"runtime"
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",
        str(root/"ios-app/Apps/MachOViewer.swift"),str(root/"ios-app/Apps/SigningTools43Preflight.swift"),str(main),"-o",str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
