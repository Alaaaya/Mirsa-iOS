#!/usr/bin/env python3
"""Compile actual AppsStore lease guards plus suspending route-prefix fixtures.
Heavy disk/network implementations are not executed by this focused serialization test.
Source-position assertions ensure every fixture uses the production guard before mutation.
"""
from pathlib import Path
import os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
store=(root/"ios-app/Apps/AppsStore.swift").read_text()
backups=(root/"ios-app/Apps/Backups.swift").read_text()
def method(source, signature):
    start=source.index(signature); opening=source.index("{",start); depth=1;i=opening+1
    while depth:
        depth += (source[i]=="{")-(source[i]=="}");i+=1
    return source[start:i]
def body(source, signature):
    text=method(source,signature)
    return text[text.index("{")+1:text.rindex("}")]
lease=store[store.index("    private var igQuarantineLease55:"):store.index("    private var containerRecoveryFailure:")]
container=method(store,"    private func containerOperationsAllowed()")
def backup_fixture(signature,boundary,finish):
    original=method(backups,signature)
    before=original[original.index("{")+1:original.index(boundary)]
    assert "guard let activity = beginBackupActivity55()" in before
    assert "defer { endBackupActivity55(activity) }" in before
    assert "await" not in before
    return signature+"{"+before+finish+"\n    }"
manual=backup_fixture("    func backupDataResult(_ app: ManagedApp, quiet: Bool = false) async -> GuestBackup55.Outcome? ",
                      "        let fm", """
        if !quiet { busy = "backup" }
        defer { if !quiet { busy = nil } }
        await gate.pause()
        mutations += 1
        return GuestBackup55.Outcome()
""")
deletion=backup_fixture("    func backupDataForDeletion(_ app: ManagedApp) async throws ",
                        "        let data", """
        await gate.pause()
        mutations += 1
""")
restore=backup_fixture("    func restoreData(_ app: ManagedApp, from backup: DataBackup) async ",
                       "        let fm", """
        busy = "restore"
        defer { busy = nil }
        // Real nested quiet backup, with an independent synchronous owner token.
        _ = await backupDataResult(app, quiet: true)
        await restoreGate.pause()
        mutations += 1
""")
real=method(store,"    private func installAsReal(")
assert real.index("guard igQuarantineOperationsAllowed55()") < real.index("MirsaInstallActivity")
tail=real[real.index("        guard igQuarantineOperationsAllowed55() else { return false }",real.index("guard await realAppNetworkReady")):real.index('        busy = L.t("busy.installing")')]
assert tail.count("guard igQuarantineOperationsAllowed55()") == 2
assert "guard await ensureSession() else { return false }" in tail
install="""    func installFixture(_ app: ManagedApp) async -> Bool {
"""+body(store,"    private func igQuarantineOperationsAllowed55()").split("        guard",1)[0]+"""
        guard igQuarantineOperationsAllowed55() else { return false }
        await networkGate.pause()
"""+tail+"""
        busy = "install"
        mutations += 1
        busy = nil
        return true
    }
"""
move=method(store,"    func move(")
prefix=move[move.index("{")+1:move.index("        guard containerReplacementInFlight")]
assert "containerOperationsAllowed(), busy == nil" in prefix
for signature in ["    private func installToContainer(", "    func installSelf("]:
    original=method(store,signature)
    after=original.index("guard await ensureSession()")
    busy=original.index("        busy =",after)
    assert "guard igQuarantineOperationsAllowed55()" in original[after:busy]
assert "store.beginBackupActivity55()" in backups[backups.index(".onDelete { idx in"):]
harness=r'''
import Foundation
struct ManagedApp {}
struct DataBackup {}
enum GuestBackup55 { struct Outcome {} }
enum GuestDeletionSafety { struct Failure: Error { let message: String } }
func tr5(_ en: String, _ ar: String, de: String, ckb: String, kmr: String) -> String { en }
@MainActor final class Gate {
    var parked = false
    var continuation: CheckedContinuation<Void,Never>?
    func pause() async { await withCheckedContinuation { continuation = $0; parked = true } }
    func wait() async { while !parked { await Task.yield() } }
    func release() { let c=continuation; continuation=nil; parked=false; c?.resume() }
}
@MainActor final class AppsStore {
    var busy: String?
    var error: String?
    var pending: Int?
    var pendingInstallInProgress = false
    var containerReplacementInFlight: String?
    var deletingApps: Set<String> = []
    var guestLaunchSigningToken: UInt64?
    var guestLaunchReservationToken: UInt64?
    static var loaded = false
    private static func containerIsLoadedOrLaunching(_ id: String) -> Bool { loaded }
    private var containerRecoveryFailure: String?
    var mutations = 0
    let gate=Gate(), restoreGate=Gate(), networkGate=Gate(), sessionGate=Gate()
    var activeCount: Int { backupActivities55.count }
    func ensureSession() async -> Bool { await sessionGate.pause(); return true }
LEASE
CONTAINER
MANUAL
DELETION
RESTORE
INSTALL
    func moveFixture() {
MOVE
        mutations += 1
    }
    func moveAsyncFixture() async {
MOVE
        await networkGate.pause()
        // Child installer may release busy before the parent resumes removal.
        busy = nil
        await restoreGate.pause()
        mutations += 1
    }
}
@main struct Test {
    @MainActor static func main() async {
        let app=ManagedApp()
        // Held quarantine rejects all backup variants before busy/disk activity.
        let s=AppsStore(); let q=s.beginIGQuarantineLease55()!
        precondition(await s.backupDataResult(app) == nil)
        precondition(await s.backupDataResult(app,quiet:true) == nil)
        await s.restoreData(app,from:DataBackup())
        do { try await s.backupDataForDeletion(app); preconditionFailure() } catch {}
        precondition(s.activeCount==0 && s.mutations==0 && !s.gate.parked)
        // Explicit lease is authoritative, even if unrelated code clears busy.
        s.busy=nil;s.moveFixture();precondition(s.mutations==0)
        precondition(!(await s.installFixture(app)))
        s.endIGQuarantineLease55(UUID());precondition(s.beginBackupActivity55()==nil)
        s.endIGQuarantineLease55(q)
        // Nested tokens and stale releases cannot free another operation.
        let a=s.beginBackupActivity55()!,b=s.beginBackupActivity55()!
        precondition(s.activeCount==2 && s.beginIGQuarantineLease55()==nil)
        s.endBackupActivity55(UUID());s.endBackupActivity55(a);s.endBackupActivity55(a)
        precondition(s.activeCount==1 && s.beginIGQuarantineLease55()==nil)
        s.endBackupActivity55(b);precondition(s.activeCount==0)
        // Quiet backup reserves before its first await although busy stays nil.
        let quiet=Task { await s.backupDataResult(app,quiet:true) }
        await s.gate.wait();precondition(s.busy==nil && s.activeCount==1)
        precondition(s.beginIGQuarantineLease55()==nil)
        s.gate.release();_ = await quiet.value
        precondition(s.activeCount==0)
        // Manual backup reserves and cannot be bypassed by clearing presentation state.
        let manual=Task { await s.backupDataResult(app) }
        await s.gate.wait();s.busy=nil
        precondition(s.beginIGQuarantineLease55()==nil)
        s.gate.release();_ = await manual.value
        // Deletion backup reservation survives a suspended asynchronous operation.
        let deletion=Task { try await s.backupDataForDeletion(app) }
        await s.gate.wait();precondition(s.beginIGQuarantineLease55()==nil)
        s.gate.release();try! await deletion.value
        // Restore holds its own token after nested quiet backup releases its token.
        let restore=Task { await s.restoreData(app,from:DataBackup()) }
        await s.gate.wait();precondition(s.activeCount==2)
        s.gate.release();await s.restoreGate.wait()
        precondition(s.activeCount==1)
        s.busy=nil;precondition(s.beginIGQuarantineLease55()==nil)
        s.restoreGate.release();await restore.value;precondition(s.activeCount==0)
        // Quarantine acquired while install awaits network blocks session and mutation.
        let net=Task { await s.installFixture(app) }
        await s.networkGate.wait();let nq=s.beginIGQuarantineLease55()!
        s.networkGate.release();precondition(!(await net.value))
        precondition(!s.sessionGate.parked);s.endIGQuarantineLease55(nq)
        // Quarantine acquired during session await is rechecked before busy assignment.
        let ses=Task { await s.installFixture(app) }
        await s.networkGate.wait();s.networkGate.release();await s.sessionGate.wait()
        let sq=s.beginIGQuarantineLease55()!;let ownedBusy=s.busy
        let before=s.mutations;s.sessionGate.release()
        precondition(!(await ses.value));precondition(s.busy==ownedBusy && s.mutations==before)
        s.endIGQuarantineLease55(sq)
        // Move retains the exact production reservation through child teardown
        // and its final local mutation, even with no busy presentation string.
        let moving=Task { await s.moveAsyncFixture() }
        await s.networkGate.wait();precondition(s.beginIGQuarantineLease55()==nil)
        s.networkGate.release();await s.restoreGate.wait()
        precondition(s.busy==nil && s.activeCount==1 && s.beginIGQuarantineLease55()==nil)
        s.restoreGate.release();await moving.value;precondition(s.activeCount==0)
        // Cancelled suspended work still owns its token until the operation unwinds.
        let cancel=Task { await s.backupDataResult(app,quiet:true) }
        await s.gate.wait();cancel.cancel()
        precondition(s.beginIGQuarantineLease55()==nil)
        s.gate.release();_ = await cancel.value;precondition(s.activeCount==0)
        // Review can start only after the final active token is retired.
        let final=s.beginIGQuarantineLease55()!;s.busy="other-owner"
        s.endIGQuarantineLease55(final);precondition(s.busy=="other-owner")
        print("PASS production guard compilation, route-placement checks, real async network/session/quiet/manual/deletion/nested-restore/cancellation interleavings and stale-owner isolation")
    }
}
'''
for key,value in {"LEASE":lease,"CONTAINER":container,"MANUAL":manual,"DELETION":deletion,"RESTORE":restore,"INSTALL":install,"MOVE":prefix}.items():
    harness=harness.replace(key,value)
# Swift precondition autoclosures cannot suspend.
harness=harness.replace("precondition(await s.backupDataResult(app) == nil)","let rejectedManual = await s.backupDataResult(app); precondition(rejectedManual == nil)")
harness=harness.replace("precondition(await s.backupDataResult(app,quiet:true) == nil)","let rejectedQuiet = await s.backupDataResult(app,quiet:true); precondition(rejectedQuiet == nil)")
harness=harness.replace("precondition(!(await s.installFixture(app)))","let rejectedInstall = await s.installFixture(app); precondition(!rejectedInstall)")
harness=harness.replace("precondition(!(await net.value))","let netResult=await net.value; precondition(!netResult)")
harness=harness.replace("precondition(!(await ses.value))","let sesResult=await ses.value; precondition(!sesResult)")
compiler=os.environ.get("SWIFTC","/home/kit/swift62-mirsa-qa/usr/bin/swiftc")
with tempfile.TemporaryDirectory(prefix="mirsa-lease-serialization55-") as directory:
    path=Path(directory); source=path/"Guards.swift";source.write_text(harness)
    subprocess.run([compiler,"-frontend","-parse",str(root/"ios-app/Apps/AppsStore.swift"),str(root/"ios-app/Apps/Backups.swift")],check=True)
    subprocess.run([compiler,"-swift-version","5","-warnings-as-errors","-parse-as-library",str(source),"-o",str(path/"tests")],check=True)
    subprocess.run([str(path/"tests")],check=True,timeout=30)
