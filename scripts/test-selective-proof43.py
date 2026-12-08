#!/usr/bin/env python3
"""Compile production selective proof and real Mach-O reader, no Apple SDK stubs."""
from pathlib import Path
import os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
discovery=(root/"ios-app/Discovery/DiscoveryArchive.swift").read_text()
u32=discovery[discovery.index("    static func u32(",discovery.index("enum MachOInspector")):discovery.index("    /// Slice layout",discovery.index("enum MachOInspector"))]
main=r'''
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
enum TestFailure: Error { case failed }
func reject(_ body: () throws -> Void) { do { try body(); fatalError("accepted invalid proof") } catch {} }
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at:root,withIntermediateDirectories:true)
defer { try? fm.removeItem(at:root) }
let signed = root.appendingPathComponent("signed")
let packed = root.appendingPathComponent("packed")
let paths = ["App", "PlugIns/Widget.appex/Widget", "PlugIns/Widget.appex/Frameworks/T.framework/T", "Frameworks/T.dylib"]
let dep = "@loader_path/Frameworks/T.dylib"
func fixture(_ load: String) -> Data {
    let name = Array(load.utf8) + [0]
    let size = ((24 + name.count + 7) / 8) * 8
    var data=Data(repeating:0,count:32+size)
    func word(_ offset:Int,_ value:UInt32) { for n in 0..<4 { data[offset+n]=UInt8(truncatingIfNeeded:value >> (n*8)) } }
    word(0,0xfeedfacf);word(4,0x0100000c);word(12,2);word(16,1);word(20,UInt32(size))
    word(32,0xc);word(36,UInt32(size));word(40,24)
    data.replaceSubrange(56..<56+name.count,with:name)
    return data
}
func put(_ data:Data,_ base:URL,_ path:String) throws {
    let url=base.appendingPathComponent(path)
    try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
    try data.write(to:url)
}
var readPaths=[String]()
func hash(_ url:URL) throws -> String {
    readPaths.append(url.path)
    #if canImport(CryptoKit)
    return SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    #else
    let task=Process();task.executableURL=URL(fileURLWithPath:"/usr/bin/sha256sum");task.arguments=[url.path]
    let pipe=Pipe();task.standardOutput=pipe;try task.run()
    let bytes=pipe.fileHandleForReading.readDataToEndOfFile();task.waitUntilExit()
    guard task.terminationStatus==0 else { throw TestFailure.failed }
    return String(decoding:bytes,as:UTF8.self).split(separator:" ")[0].description
    #endif
}
func loads(_ url:URL) throws -> [String] { try MachOViewer.report(for:url).flatMap { $0.libraries.map(\.name) } }
for path in paths { try put(fixture(dep),signed,path);try put(fixture(dep),packed,path) }
try put(Data("resource".utf8),signed,"Frameworks/T.framework/asset")
try put(Data("resource".utf8),packed,"Frameworks/T.framework/asset")
let resourceHash=try hash(signed.appendingPathComponent("Frameworks/T.framework/asset"))
let dependencies=Dictionary(uniqueKeysWithValues:paths.map { ($0,[dep]) })
let resources=["Frameworks/T.framework/asset":resourceHash]
func verify(_ deps:[String:[String]]?=nil,_ res:[String:String]?=nil) throws {
    try SelectiveInjectionProof.verify(dependencies:deps ?? dependencies,resources:res ?? resources,signedApp:signed,packedApp:packed,hash:hash,loads:loads)
}
try verify()
let unrelated=signed.appendingPathComponent("huge-unrelated-media")
fm.createFile(atPath:unrelated.path,contents:nil)
let h=try FileHandle(forWritingTo:unrelated);try h.truncate(atOffset:1_073_741_824);try h.close()
readPaths=[]
try verify()
precondition(!readPaths.contains(unrelated.path))
precondition(!fm.fileExists(atPath:packed.appendingPathComponent("huge-unrelated-media").path))
try put(fixture("wrong-target"),packed,paths[1]);reject { try verify() }
try put(fixture(dep),packed,paths[1])
try fm.removeItem(at:packed.appendingPathComponent(paths[3]));reject { try verify() }
try put(fixture(dep),packed,paths[3])
reject { try verify(nil,["Frameworks/T.framework/asset":"stale"]) }
// Matching bytes cannot substitute for the independently captured load commands.
try put(fixture("wrong"),signed,paths[0]);try put(fixture("wrong"),packed,paths[0]);reject { try verify() }
try put(fixture(dep),signed,paths[0]);try put(fixture(dep),packed,paths[0])
for path in ["../escape","/absolute","A/../B","A//B","A/./B","A\\B","A\0B",""] {
    reject { _=try SelectiveInjectionProof.paths(dependencies:[path:[]],resources:[:]) }
}
reject { _=try SelectiveInjectionProof.paths(dependencies:["Frameworks/T":[],"frameworks/t":[]],resources:[:]) }
let target=packed.appendingPathComponent("Frameworks/T.dylib")
try fm.removeItem(at:target)
try fm.createSymbolicLink(at:target,withDestinationURL:signed.appendingPathComponent("Frameworks/T.dylib"))
reject { try verify() }
try fm.removeItem(at:target);try put(fixture(dep),packed,"Frameworks/T.dylib")
let directory=packed.appendingPathComponent("PlugIns")
try fm.removeItem(at:directory)
try fm.createSymbolicLink(at:directory,withDestinationURL:signed.appendingPathComponent("PlugIns"))
reject { try verify() }
print("PASS production selective proof identity, loads, extensions/frameworks, missing/tampered/stale, aliases/traversal, file/ancestor links, 1GiB unrelated not read")
'''
with tempfile.TemporaryDirectory() as tmp:
    path=Path(tmp)/"main.swift";path.write_text("import Foundation\nenum MachOInspector {\n"+u32+"}\n"+main)
    binary=Path(tmp)/"proof"
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",str(root/"ios-app/Apps/SelectiveInjectionProof.swift"),str(root/"ios-app/Apps/MachOViewer.swift"),str(path),"-o",str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
