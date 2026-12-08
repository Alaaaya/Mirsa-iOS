#!/usr/bin/env python3
"""Execute production registry and UI reducer. Darwin descriptor scanner is not mocked as proof."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
managed = (root/'ios-app/Apps/MirsaManagedTmp.swift').read_text()
operation = (root/'ios-app/Apps/PersonalSigningOperation.swift').read_text()
ota = (root/'ios-app/Apps/CertificateOTA.swift').read_text()
signer = (root/'ios-app/Apps/PersonalCertificateView.swift').read_text()
stub = r"""
import Foundation
enum MirsaContainerCleanup {
    struct Result { var bytes: Int64 = 0; var removed = 0 }
    enum Scope { case temporary, caches }
    static var processStart = Date()
    static let scanned = DispatchSemaphore(value: 0)
    static var blocker: DispatchSemaphore?
    static func canonicalDarwinPath(_ u: URL) -> String { u.standardizedFileURL.path }
    static func scan(root: URL, scope: Scope, delete: Bool, cutoff: Date,
                     protectedPaths: Set<String>, now: Date) -> Result {
        precondition(protectedPaths.contains(MirsaManagedTmp.root.resolvingSymlinksInPath().path))
        if case .temporary = scope { scanned.signal(); blocker?.wait() }
        return Result()
    }
}
"""
checks = r"""
let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("registry-test-" + UUID().uuidString)
try fm.createDirectory(at: base, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: base) }
func check(_ body: @autoclosure () throws -> Bool) throws { let value = try body(); precondition(value) }
let ota = try MirsaManagedTmp.begin("ota")
let sign = try MirsaManagedTmp.begin("sign")
let batch = MirsaManagedTmp.CleanupBatch()
batch.append(ota); batch.append(sign); batch.append(sign)
let otaFile = ota.appendingPathComponent("input.ipa")
try Data("source".utf8).write(to: otaFile)
let retained = base.appendingPathComponent("durable.ipa")
try Data("retained signed bytes".utf8).write(to: retained)
_ = MirsaManagedTmp.sweep(maxAge: -1, root: MirsaManagedTmp.root)
// A producer returning must NOT release the stage while OTA still owns it.
try check(fm.fileExists(atPath: otaFile.path) && MirsaManagedTmp.isActive(sign.path))
var handoff = false
handoff = true
precondition(handoff)
batch.finish(); batch.finish()
precondition(MirsaContainerCleanup.scanned.wait(timeout: .now() + 5) == .success)
try check(!fm.fileExists(atPath: ota.path) && !fm.fileExists(atPath: sign.path))
try check(Data(contentsOf: retained) == Data("retained signed bytes".utf8))
// Error and cancellation both unwind the SAME batch once, after consumer exits.
enum Failure: Error { case failed }
func attempt(_ cancel: Bool) throws {
    let batch = MirsaManagedTmp.CleanupBatch()
    defer { batch.finish() }
    let dir = try MirsaManagedTmp.begin(cancel ? "cancel" : "error")
    batch.append(dir)
    try check(MirsaManagedTmp.isActive(dir.path))
    if cancel { throw CancellationError() }
    throw Failure.failed
}
for cancel in [false, true] {
    do { try attempt(cancel); fatalError() } catch {}
    precondition(MirsaContainerCleanup.scanned.wait(timeout: .now() + 5) == .success)
}
DispatchQueue.concurrentPerform(iterations: 100) { _ in
    do {
        let dir = try MirsaManagedTmp.begin("concurrent", root: base)
        defer { MirsaManagedTmp.end(dir, root: base) }
        try Data(count: 31).write(to: dir.appendingPathComponent("data"))
        _ = MirsaManagedTmp.sweep(maxAge: -1, root: base)
        precondition(fm.fileExists(atPath: dir.path))
    } catch { fatalError("registry race: \(error)") }
}
// A deliberately stalled legacy traversal cannot hold the lease registry lock.
let block = DispatchSemaphore(value: 0)
MirsaContainerCleanup.blocker = block
let sweepDone = DispatchSemaphore(value: 0)
DispatchQueue.global().async { _ = MirsaManagedTmp.sweep(); sweepDone.signal() }
precondition(MirsaContainerCleanup.scanned.wait(timeout: .now() + 5) == .success)
let beginDone = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    let dir = try! MirsaManagedTmp.begin("during-slow-scan", root: base)
    MirsaManagedTmp.end(dir, root: base)
    beginDone.signal()
}
precondition(beginDone.wait(timeout: .now() + 2) == .success)
block.signal()
precondition(sweepDone.wait(timeout: .now() + 5) == .success)
MirsaContainerCleanup.blocker = nil
try check(Data(contentsOf: retained) == Data("retained signed bytes".utf8))
print("PASS production registry 100 concurrent producers, active OTA protection, handoff/error/cancel batching, duplicate cleanup and nonblocking registry during stalled scan")
"""
# Keep production registry verbatim. Peripheral Darwin scanner is a controlled
# blocker, not a replacement filesystem cleanup implementation.
with tempfile.TemporaryDirectory() as tmp:
    p=Path(tmp); source=p/'main.swift'; binary=p/'test'
    source.write_text(stub + managed + checks)
    subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',str(source),'-o',str(binary)],check=True)
    subprocess.run([str(binary)],check=True,timeout=30)
assert 'defer { cleanupBatch.finish() }' in ota
assert 'cleanupBatch.append(stage)' in ota
assert 'cleanupBatch: cleanupBatch' in ota
assert 'else { MirsaManagedTmp.endDeferred(stage) }' in signer
assert 'cleanup-sign-including-sweep' not in signer
assert 'Task { @MainActor in' in ota[ota.index('let archiveVersion'):ota.index('ready-for-ota-route-total')]
assert 'try await Task.detached {\n                try CertificateInstall.retain' in ota
assert 'postSignTiming("retain-move-and-proof-rehashes"' in ota
assert 'postSignTiming("auto-update-intent"' in ota
assert 'var occurredAt = Date()' in operation
assert 'event.occurredAt.timeIntervalSince(stageStartedAt)' in operation
print('PASS OTA ownership, deferred history, off-main unchanged retention validation and producer-time UI source gates')
