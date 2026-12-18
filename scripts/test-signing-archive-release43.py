#!/usr/bin/env python3
"""Execute production Swift cleanup/cache and actual release JSON; stub only FFI/scanner."""
from pathlib import Path
import ast, os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
bridge=(root/'ios-app/Apps/IPAEditorService.swift').read_text()
managed=(root/'ios-app/Apps/MirsaManagedTmp.swift').read_text()
signer=(root/'ios-app/Apps/PersonalCertificateView.swift').read_text()
run=bridge[bridge.index('    static func run('):bridge.index('    static func editingError(')]
nodes=ast.parse((root/'scripts/test-signing-rawcopy43.py').read_text())
stubs=next(ast.literal_eval(n.value) for n in nodes.body if isinstance(n,ast.Assign) and any(isinstance(t,ast.Name) and t.id=='stubs' for t in n.targets))
stubs=stubs.replace('var requests: [[String: Any]] = []', '''var requests: [[String: Any]] = []
var packEntered = DispatchSemaphore(value: 0)
var finishPack = DispatchSemaphore(value: 0)
var packWorkerCompleted = true
var releaseOnlyAfterWorkerCompleted = true
var failRelease = false
var releaseWasOffMain = true
var rootExistedAtRelease = true''')
stubs=stubs.replace('    return strdup(', '''    if requests.last!["operation"] as? String == "pack" {
        packWorkerCompleted = false
        packEntered.signal()
        finishPack.wait()
        packWorkerCompleted = true
    }
    if requests.last!["operation"] as? String == "release_archive_reuse" {
        releaseOnlyAfterWorkerCompleted = releaseOnlyAfterWorkerCompleted && packWorkerCompleted
        releaseWasOffMain = releaseWasOffMain && !Thread.isMainThread
        rootExistedAtRelease = rootExistedAtRelease && FileManager.default.fileExists(atPath: requests.last!["input"] as! String)
        if failRelease { return strdup("{\\"ok\\":false,\\"error\\":\\"fixture release failure\\"}") }
    }
    return strdup(''',1)
scanner=r"""
enum MirsaContainerCleanup {
    struct Result { var bytes: Int64 = 0; var removed = 0; var isPartial = false }
    enum Scope { case temporary, caches }
    // Peripheral scanner fixture only; production registry remains verbatim.
    static func hostRoot(_ kind: Int32) -> URL? {
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        return kind == 0 ? tmp : tmp.appendingPathComponent("fixture-caches", isDirectory: true)
    }
    static func canonicalHostContainerURL(_ u: URL) -> URL { u.standardizedFileURL.resolvingSymlinksInPath() }
    static func hostPathValid(_ u: URL) -> Bool {
        let root = hostRoot(0)!.path
        let path = canonicalHostContainerURL(u).path
        return path == root || path.hasPrefix(root + "/")
    }
    static var processStart = Date()
    static let drained = DispatchSemaphore(value: 0)
    static func canonicalDarwinPath(_ u: URL) -> String { u.standardizedFileURL.path }
    static func scan(root: URL, scope: Scope, delete: Bool, cutoff: Date, protectedPaths: Set<String>, now: Date, maxEntries: Int? = nil, deadline: Date? = nil) -> Result {
        if case .temporary = scope { drained.signal() }
        return Result()
    }
}
"""
checks=r"""
extension MirsaManagedTmp { static func flushFixtureCleanup() { cleanupQueue.sync {} } }
let fm=FileManager.default
func stage(_ label: String) throws -> (URL, URL) {
    let dir=try MirsaManagedTmp.begin(label)
    let root=dir.appendingPathComponent("archive", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    return (dir,root)
}
func waitSweep() { MirsaManagedTmp.flushFixtureCleanup() }
let (dir, root)=try stage("release-success")
let batch=MirsaManagedTmp.CleanupBatch()
batch.append(dir, archiveReuseRoot: root)
precondition(requests.isEmpty && MirsaManagedTmp.isActive(dir.path))
batch.finish(); batch.finish(); waitSweep()
precondition(requests.count == 1)
precondition(requests[0]["operation"] as? String == "release_archive_reuse")
precondition(requests[0]["input"] as? String == root.path)
precondition(requests[0]["output"] == nil && requests[0]["reuse_compressed_entries"] == nil)
precondition(!fm.fileExists(atPath: dir.path))
enum Fixture: Error { case failure }
for cancelled in [false,true] {
    let (d,r)=try stage(cancelled ? "release-cancel" : "release-error")
    let before=requests.count
    do {
        let b=MirsaManagedTmp.CleanupBatch()
        defer { b.finish() }
        b.append(d, archiveReuseRoot: r)
        if cancelled { throw CancellationError() }
        throw Fixture.failure
    } catch {}
    waitSweep()
    precondition(requests.count == before+1 && !fm.fileExists(atPath: d.path))
}
// Native failure cannot replace the original attempt failure or stop disk cleanup.
failRelease=true
let (failedDir, failedRoot)=try stage("release-best-effort")
MirsaManagedTmp.endDeferred(failedDir, archiveReuseRoot: failedRoot)
let drain=MirsaManagedTmp.CleanupBatch(); drain.finish(); waitSweep()
precondition(!fm.fileExists(atPath: failedDir.path))
precondition(requests.count == 4 && releaseWasOffMain && rootExistedAtRelease)
// Match signer's structured native call: cleanup cannot run while FFI owns a lease.
failRelease=false
let (workerDir,workerRoot)=try stage("release-after-worker")
let previous=requests.count
let workerReturned=DispatchSemaphore(value: 0)
DispatchQueue.global(qos: .utility).async {
    defer { workerReturned.signal() }
    let attempt=MirsaManagedTmp.CleanupBatch()
    defer { attempt.finish() }
    attempt.append(workerDir, archiveReuseRoot: workerRoot)
    try! IPAEditorService.run("pack", input: workerRoot)
}
precondition(packEntered.wait(timeout:.now()+5) == .success)
precondition(requests.count == previous+1 && !packWorkerCompleted)
precondition(fm.fileExists(atPath:workerRoot.path) && MirsaManagedTmp.isActive(workerDir.path))
finishPack.signal()
precondition(workerReturned.wait(timeout:.now()+5) == .success)
waitSweep()
precondition(requests.count == previous+2 && releaseOnlyAfterWorkerCompleted)
precondition(!fm.fileExists(atPath:workerDir.path))
print("PASS actual release JSON, utility queue only, before root deletion, success/error/cancel, nonthrowing native failure and AFTER synchronous worker completion")
"""
cache=signer[signer.index('private final class PreparedSigningCache'):signer.index('\nenum PersonalCertificateSigner')]
cacheStubs=r"""
import Foundation
// Controlled clock only for executing the exact production cache expiry branch.
struct Date {
    static var clock: TimeInterval = 0
    let value: TimeInterval
    init() { value=Self.clock }
    func timeIntervalSince(_ old: Date) -> TimeInterval { value-old.value }
}
enum MirsaManagedTmp {
    static var released: [(URL,URL?)] = []
    static func endDeferred(_ stage: URL, archiveReuseRoot: URL? = nil) { released.append((stage,archiveReuseRoot)) }
}
"""
cacheChecks=r"""
private let c=PreparedSigningCache.shared
let ipa=URL(fileURLWithPath:"/tmp/input.ipa")
func s(_ name:String)->URL { URL(fileURLWithPath:"/tmp/"+name) }
func store(_ name:String) { c.store(ipa:ipa, identity:"r1", sourceSHA256:"original-bytes", stage:s(name), root:s(name+"/archive"), app:s(name+"/archive/A.app"), info:[:]) }
store("retry")
precondition(c.take(ipa:ipa,identity:"other") == nil)
precondition(MirsaManagedTmp.released.isEmpty)
let retry=c.take(ipa:ipa,identity:"r1")!
precondition(retry.sourceSHA256 == "original-bytes")
precondition(retry.root == s("retry/archive") && MirsaManagedTmp.released.isEmpty)
c.discardAll()
precondition(MirsaManagedTmp.released.isEmpty)
store("replaced"); store("new")
precondition(MirsaManagedTmp.released.count==1 && MirsaManagedTmp.released[0].1==s("replaced/archive"))
store("new")
precondition(MirsaManagedTmp.released.count==1) // same live workspace is not destroyed
c.discardAll(); c.discardAll()
precondition(MirsaManagedTmp.released.count==2 && MirsaManagedTmp.released.last!.1==s("new/archive"))
store("expired"); Date.clock=601
precondition(c.take(ipa:ipa,identity:"r1")==nil)
precondition(MirsaManagedTmp.released.count==3 && MirsaManagedTmp.released.last!.1==s("expired/archive"))
print("PASS production cache preserves consent retry/mismatched lookup, releases only replacement/discard/expiry and never schedules under its lock")
"""
def execute(code):
    with tempfile.TemporaryDirectory() as tmp:
        p=Path(tmp); f=p/'main.swift'; out=p/'test'
        f.write_text(code)
        subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5',str(f),'-o',str(out)],check=True)
        subprocess.run([str(out)],check=True)
collision=(root/'ios-app/Apps/ExistingLibraryPlan.swift').read_text()
collision_parser=collision[collision.index('    static func normalizedNames('):collision.index('    static func existingFrameworksEntryName(')]
collision_support='import Foundation\nenum InjectionCollisionPlan {\n'+collision_parser+'\n}\nstruct SigningCollisionError: Error { let names: [String] }\n'
execute(collision_support+stubs+run+'\n}\n'+scanner+managed+checks)
execute(cacheStubs+cache+cacheChecks)
# Keep native work deferred and outside the cache lock.
assert 'MirsaManagedTmp.end(' not in cache
assert 'cleanupBatch.append(stage, archiveReuseRoot: archiveRoot)' in signer
assert 'MirsaManagedTmp.endDeferred(stage, archiveReuseRoot: archiveRoot)' in signer
assert 'if !keepStage {' in signer
print('PASS attempt teardown connects release, kept consent cache does not')
