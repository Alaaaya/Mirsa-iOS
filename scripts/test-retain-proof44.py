#!/usr/bin/env python3
"""Execute production retain and verifyRecord with real moves, hashes and adversarial bytes."""
from pathlib import Path
import os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
source=(root/"ios-app/Apps/CertificateInstall.swift").read_text()
retain=source[source.index("    static func retain("):source.index("    static func retainedMessage(")]
# Linux has no Apple file-protection attributes. Storage location/protection only
# are substituted; movement, proof ordering, cancellation and validation are exact.
retain=retain.replace("let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)", "let base = testRoot")
retain=retain.replace("attributes: [.protectionKey: FileProtectionType.complete]", "attributes: [:]")
proof=(root/"ios-app/Apps/PersonalCertificateView.swift").read_text()
verify=proof[proof.index("    static func verifyRecord("):proof.index("    static func files(")]
main=r"""
import Foundation
enum E: Error { case mismatch }
let fm = FileManager.default
let testRoot = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at:testRoot,withIntermediateDirectories:true)
defer { try? fm.removeItem(at:testRoot) }
var hashCalls=0
var hashHook: ((URL) throws -> Void)?
enum RuntimeOriginalIPA {
    static func hash(_ url: URL) throws -> String {
        hashCalls += 1
        try hashHook?(url)
        let p=Process()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/env")
        #if os(macOS)
        p.arguments=["shasum", "-a", "256", url.path]
        #else
        p.arguments=["sha256sum", url.path]
        #endif
        let pipe=Pipe();p.standardOutput=pipe;try p.run()
        let data=pipe.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw E.mismatch }
        return String(decoding:data,as:UTF8.self).split(separator:" ")[0].description
    }
}
enum PersonalInjectionProof {
    struct Attempt: Codable { let outputSHA256: String }
    static var failure: Error { E.mismatch }
    static func sidecar(_ url:URL)->URL { url.appendingPathExtension("mirsa-attempt.json") }
VERIFY
}
enum MirsaManagedTmp { static func end(_ url:URL) {} }
enum CertificateInstall {
    enum Failure: Error { case retained(String, signedURL:URL) }
RETAIN
}
func input(_ bytes:String="archive") throws -> URL {
    let dir=testRoot.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    let url=dir.appendingPathComponent("App.ipa")
    try Data(bytes.utf8).write(to:url)
    let digest=try RuntimeOriginalIPA.hash(url)
    try JSONEncoder().encode(PersonalInjectionProof.Attempt(outputSHA256:digest)).write(to:PersonalInjectionProof.sidecar(url))
    return url
}
func rejectRetained(_ url:URL) throws {
    do { _=try CertificateInstall.retain(url);fatalError("invalid proof accepted") }
    catch CertificateInstall.Failure.retained(_,let kept) { precondition(fm.fileExists(atPath:kept.path)) }
}
let normal=try input()
hashCalls=0
let kept=try CertificateInstall.retain(normal)
precondition(hashCalls==1 && !fm.fileExists(atPath:normal.path))
precondition(fm.fileExists(atPath:PersonalInjectionProof.sidecar(kept).path))
let mutated=try input()
try Data("modified".utf8).write(to:mutated)
try rejectRetained(mutated)
let replaced=try input()
try fm.removeItem(at:replaced);try Data("replacement".utf8).write(to:replaced)
try rejectRetained(replaced)
let wrong=try input()
try JSONEncoder().encode(PersonalInjectionProof.Attempt(outputSHA256:"wrong")).write(to:PersonalInjectionProof.sidecar(wrong))
try rejectRetained(wrong)
let missing=try input()
try Data("not json".utf8).write(to:PersonalInjectionProof.sidecar(missing))
try rejectRetained(missing)
let duringMove=try input()
hashHook={ url in try Data("changed after move".utf8).write(to:url) }
try rejectRetained(duringMove)
hashHook=nil
let cancelled=try input()
let done=DispatchSemaphore(value:0)
Task {
    withUnsafeCurrentTask { $0?.cancel() }
    do { _=try CertificateInstall.retain(cancelled);fatalError("cancelled retain moved bytes") }
    catch is CancellationError { precondition(fm.fileExists(atPath:cancelled.path)) }
    catch { fatalError("unexpected cancellation error") }
    done.signal()
}
done.wait()
print("PASS production retain: one final hash, mutation/replacement/proof mismatch/malformed proof/postmove mutation rejected, cancelled input unmoved")
"""
with tempfile.TemporaryDirectory() as tmp:
    path=Path(tmp)/"main.swift"
    path.write_text(main.replace("VERIFY",verify).replace("RETAIN",retain))
    binary=Path(tmp)/"retain"
    subprocess.run([os.environ.get("SWIFTC","swiftc"),"-swift-version","5",str(path),"-o",str(binary)],check=True)
    subprocess.run([str(binary)],check=True)
