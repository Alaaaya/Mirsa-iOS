#!/usr/bin/env python3
"""Execute exact parent capture/verify plus selective signed-snapshot proof."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(os.environ.get("PROOF_SOURCE_ROOT", Path(__file__).resolve().parents[1]))
source = (root/"ios-app/Apps/PersonalCertificateView.swift").read_text()
start = source.index("    static func files(", source.index("enum PersonalInjectionProof"))
end = source.index("    /// Prove selected final bytes", start)
capture = source[start:end]
discovery = (root/"ios-app/Discovery/DiscoveryArchive.swift").read_text()
u32 = discovery[discovery.index("    static func u32(",discovery.index("enum MachOInspector")):discovery.index("    /// Slice layout",discovery.index("enum MachOInspector"))]
prefix = r'''
import Foundation
enum TestError: Error { case failed }
func reject(_ body: () throws -> Void) { do { try body(); fatalError("bad proof accepted") } catch {} }
struct Injection { var library: String }
struct PersonalProjectOptions { var injections: [Injection]; var libraries: [URL] = [] }
enum SigningSoundStore { static func appliedResources(in: URL) throws -> [String:String] { [:] } }
enum RuntimeOriginalIPA {
    static func hash(_ file: URL) throws -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sha256sum"); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe; try p.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw TestError.failed }
        return String(decoding: result, as: UTF8.self).split(separator: " ")[0].description
    }
}
enum IPAEditorService {
    static func dependenciesAll(in app: URL) throws -> [String:[String]] {
        var map = [String:[String]]()
        for file in try PersonalInjectionProof.files(app) where try PersonalInjectionProof.isMachO(file) {
            map[PersonalInjectionProof.relative(file,app)] = try MachOViewer.report(for:file).flatMap { $0.libraries.map(\.name) }
        }
        return map
    }
}
enum PersonalInjectionProof {
    struct Snapshot { var dependencies: [String:[String]]; var resources: [String:String] }
    static var failure: Error { TestError.failed }
'''
main = r'''
let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at:base,withIntermediateDirectories:true)
defer { try? fm.removeItem(at:base) }
func code(_ kind: UInt32, _ loads: [String], _ payload: UInt8) -> Data {
    var commands = Data()
    func word(_ n: UInt32) -> Data { var n=n.littleEndian; return withUnsafeBytes(of:&n) { Data($0) } }
    for load in loads {
        let bytes = Data(load.utf8)+Data([0]); let size=(24+bytes.count+7) & ~7
        commands += word(0xc); commands += word(UInt32(size)); commands += word(24); commands += Data(repeating:0,count:12); commands += bytes
        commands += Data(repeating:0,count:size-24-bytes.count)
    }
    var result=Data(); for value in [UInt32(0xfeedfacf),0x0100000c,0,kind,UInt32(loads.count),UInt32(commands.count),0,0] { result += word(value) }; result += commands; result += Data([payload]); return result
}
func put(_ data: Data,_ root: URL,_ path: String) throws {
    let file=root.appendingPathComponent(path)
    try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
    try data.write(to:file)
}
for owner in ["Main","PlugIns/Widget.appex/Widget"] {
    let signed=base.appendingPathComponent(UUID().uuidString)
    let packed=base.appendingPathComponent(UUID().uuidString)
    let dest = owner == "Main" ? "Frameworks/Original.dylib" : "PlugIns/Widget.appex/Frameworks/Original.dylib"
    let edge="@loader_path/Frameworks/Original.dylib"
    let old=code(6,[],1), replacement=code(6,[],2), signedReplacement=code(6,[],3)
    try put(code(2,[edge],9),signed,owner)
    try put(replacement,signed,dest)
    // Same-name standalone replacement is an existing edge, not a new load command.
    let options=PersonalProjectOptions(injections:[Injection(library:base.appendingPathComponent("Original.dylib").path)])
    let snapshot=try PersonalInjectionProof.capture(app:signed,options:options)
    precondition(snapshot.dependencies[owner] == [edge])
    precondition(snapshot.dependencies[dest] == [])
    // Signer changes signature bytes; capture's edge proof must still pass.
    try put(signedReplacement,signed,dest)
    try PersonalInjectionProof.verify(snapshot,app:signed)
    try fm.copyItem(at:signed,to:packed)
    func verifyPacked() throws {
        try SelectiveInjectionProof.verify(dependencies:snapshot.dependencies,resources:snapshot.resources,
            signedApp:signed,packedApp:packed,hash:RuntimeOriginalIPA.hash,
            loads:{ try MachOViewer.report(for:$0).flatMap { $0.libraries.map(\.name) } })
    }
    try verifyPacked()
    // Neither original bytes nor pre-sign replacement bytes can masquerade as final signed output.
    for stale in [old,replacement] {
        try put(stale,packed,dest); reject { try verifyPacked() }
    }
    try put(signedReplacement,packed,dest)
    try put(code(2,["@loader_path/Frameworks/Other.dylib"],9),packed,owner)
    reject { try verifyPacked() }
    try put(code(2,[edge],9),packed,owner)
    try fm.removeItem(at:packed.appendingPathComponent(dest))
    reject { try verifyPacked() }
}
print("PASS exact parent replacement capture, existing edges, signed snapshot hashes, stale/pre-sign bytes, missing roots, main and extension")
'''
with tempfile.TemporaryDirectory() as temp:
    mainfile=Path(temp)/"main.swift"
    mainfile.write_text("import Foundation\nenum MachOInspector {\n"+u32+"}\n"+prefix+capture+"}\n"+main)
    binary=Path(temp)/"proof"
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",
        str(root/"ios-app/Apps/SelectiveInjectionProof.swift"),str(root/"ios-app/Apps/MachOViewer.swift"),
        str(mainfile),"-o",str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
