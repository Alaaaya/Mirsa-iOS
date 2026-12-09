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
#if canImport(CryptoKit)
import CryptoKit
#endif
enum TestError: Error { case failed }
func reject(_ body: () throws -> Void) { do { try body(); fatalError("bad proof accepted") } catch {} }
struct Injection { var library: String }
struct PersonalProjectOptions { var injections: [Injection]; var libraries: [URL] = [] }
enum SigningSoundStore { static func appliedResources(in: URL) throws -> [String:String] { [:] } }
enum RuntimeOriginalIPA {
    static func hash(_ file: URL) throws -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
        #else
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sha256sum"); p.arguments = [file.path]
        let pipe = Pipe(); p.standardOutput = pipe; try p.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw TestError.failed }
        return String(decoding: result, as: UTF8.self).split(separator: " ")[0].description
        #endif
    }
}
enum IPAEditorService {
    static var omitted: String?
    static func dependenciesAll(in app: URL) throws -> [String:[String]] {
        var map = [String:[String]]()
        for file in try PersonalInjectionProof.files(app) where try PersonalInjectionProof.isMachO(file) {
            map[try PersonalInjectionProof.relative(file,app)] = try MachOViewer.report(for:file).flatMap { $0.libraries.map(\.name) }
        }
        if let omitted { map.removeValue(forKey: omitted) }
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
// Force the same root alias mismatch as Apple's /var and /private/var,
// even on Linux where the temporary directory normally has no alias.
let canonicalRoot = base.appendingPathComponent("canonical")
let aliasRoot = base.appendingPathComponent("alias")
try fm.createDirectory(at:canonicalRoot,withIntermediateDirectories:true)
try fm.createSymbolicLink(at:aliasRoot,withDestinationURL:canonicalRoot)
let nested = canonicalRoot.appendingPathComponent("Frameworks/A.dylib")
try fm.createDirectory(at:nested.deletingLastPathComponent(),withIntermediateDirectories:true)
try Data("abc".utf8).write(to:nested)
let knownHash = try RuntimeOriginalIPA.hash(nested)
precondition(knownHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
let canonicalRelative = try PersonalInjectionProof.relative(nested,aliasRoot)
precondition(canonicalRelative == "Frameworks/A.dylib")
let aliasRelative = try PersonalInjectionProof.relative(aliasRoot.appendingPathComponent("Frameworks/A.dylib"),canonicalRoot)
precondition(aliasRelative == "Frameworks/A.dylib")
reject { _ = try PersonalInjectionProof.relative(canonicalRoot,aliasRoot) }
reject { _ = try PersonalInjectionProof.relative(base.appendingPathComponent("canonical-other/file"),canonicalRoot) }
reject { _ = try PersonalInjectionProof.relative(canonicalRoot.appendingPathComponent("../escape"),aliasRoot) }
try Data("outside".utf8).write(to:base.appendingPathComponent("outside"))
let escape = canonicalRoot.appendingPathComponent("escape")
try fm.createSymbolicLink(at:escape,withDestinationURL:base)
reject { _ = try PersonalInjectionProof.relative(escape.appendingPathComponent("outside"),aliasRoot) }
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
  for captureRoot in [canonicalRoot, aliasRoot] {
    let signed=captureRoot.appendingPathComponent(UUID().uuidString)
    let packed=base.appendingPathComponent(UUID().uuidString)
    let dest = owner == "Main" ? "Frameworks/Original.dylib" : "PlugIns/Widget.appex/Frameworks/Original.dylib"
    let edge="@loader_path/Frameworks/Original.dylib"
    let old=code(6,[],1), replacement=code(6,[],2), signedReplacement=code(6,[],3)
    try put(code(2,[edge],9),signed,owner)
    try put(replacement,signed,dest)
    // Same-name standalone replacement is an existing edge, not a new load command.
    let options=PersonalProjectOptions(injections:[Injection(library:base.appendingPathComponent("Original.dylib").path)])
    // A truncated or stale batch map must never downgrade a binary to a resource.
    IPAEditorService.omitted=dest
    reject { _=try PersonalInjectionProof.capture(app:signed,options:options) }
    IPAEditorService.omitted=nil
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
}
print("PASS canonical/alias roots, bounded outside-path rejection, exact parent replacement capture, existing edges, signed snapshot hashes, stale/pre-sign bytes, missing roots, main and extension")
'''
with tempfile.TemporaryDirectory() as temp:
    mainfile=Path(temp)/"main.swift"
    mainfile.write_text("import Foundation\nenum MachOInspector {\n"+u32+"}\n"+prefix+capture+"}\n"+main)
    binary=Path(temp)/"proof"
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",
        str(root/"ios-app/Apps/SelectiveInjectionProof.swift"),str(root/"ios-app/Apps/MachOViewer.swift"),
        str(mainfile),"-o",str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
