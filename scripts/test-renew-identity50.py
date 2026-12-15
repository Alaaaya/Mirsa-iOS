#!/usr/bin/env python3
"""Compile the production explicit identity boundary with a secret-free delayed bridge."""
import pathlib, os, tempfile, subprocess
root=pathlib.Path(__file__).resolve().parents[1]
s=(root/'ios-app/Apps/AppsStore.swift').read_text()
def method(signature):
 start=s.index('    '+signature); opening=s.index('{',start); depth=1; end=opening+1
 while depth:
  depth+=(s[end]=='{')-(s[end]=='}');end+=1
 return s[start:end]
production=method('func prepareRenewalIdentity()')
report=method('struct RefreshReport')
report_types=method('enum ContainerResignOutcome')+'\n'+method('struct ContainerResignResult')
restore=method('func ensureSession()')
assert 'prepareSigningIdentity' not in restore
assert 'SideloadService.login' not in production
assert 'await resignContainerIfCertChanged()' not in method('func refreshAccount()')
shim=r"""
import Foundation
enum L { static func t(_ value:String)->String { value } }
struct AccountState { var email="fixture@example.invalid"; var teamID="SYNTHETIC"; var certSerial=""; var certExpires:Date? }
enum Failure:Error { case failed }
enum SideloadService {
 static var result:[String:Any]=[:]
 static var fails=false
 static var delay=false
 static var started=false
 static var release=false
 static func prepareSigningIdentity() throws -> [String:Any] {
  started=true
  while delay && !release { Thread.sleep(forTimeInterval:0.001) }
  if fails { throw Failure.failed }
  return result
 }
}
@MainActor final class Store {
 var accountGeneration=UUID()
 var account:AccountState?=AccountState()
 var error:String?
 var authenticated=true
 func ensureSession() async -> Bool { authenticated }
 static func canonicalDeveloperEmail(_ s:String)->String { s.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() }
"""
test=r"""
}
@main struct Run {
 @MainActor static func main() async {
  let good:[String:Any]=["email":"fixture@example.invalid","team_id":"SYNTHETIC","cert_serial":"CERT50","cert_expires":2000000000.0]
  var report=Store.RefreshReport()
  report.renewed=["real"]
  report.containers=[.init(name:"container",outcome:.completed),.init(name:"failed",outcome:.failed("failed")),.init(name:"same",outcome:.skipped("unchanged"))]
  precondition(report.totalRenewed==2)
  let store=Store()
  SideloadService.result=good
  precondition(awaitValue(await store.prepareRenewalIdentity()))
  precondition(store.account?.certSerial=="CERT50")
  for invalid in [
   ["email":"other@example.invalid","team_id":"SYNTHETIC","cert_serial":"BAD"],
   ["email":"fixture@example.invalid","team_id":"OTHER","cert_serial":"BAD"],
   ["email":"fixture@example.invalid","team_id":"SYNTHETIC","cert_serial":""]] {
   SideloadService.result=invalid
   let ok=await store.prepareRenewalIdentity();precondition(!ok)
   precondition(store.account?.certSerial=="CERT50")
  }
  SideloadService.fails=true
  let failed=await store.prepareRenewalIdentity();precondition(!failed)
  SideloadService.fails=false;SideloadService.result=good
  SideloadService.delay=true;SideloadService.started=false;SideloadService.release=false
  store.account?.certSerial="OLD"
  let pending=Task { await store.prepareRenewalIdentity() }
  while !SideloadService.started { await Task.yield() }
  store.accountGeneration=UUID();store.account=AccountState();store.account?.email="new@example.invalid"
  SideloadService.release=true
  let stale=await pending.value;precondition(!stale)
  precondition(store.account?.certSerial=="")
  store.authenticated=false;SideloadService.started=false
  let missing=await store.prepareRenewalIdentity();precondition(!missing && !SideloadService.started)
  print("PASS production explicit certificate preparation, binding, failure, stale-account fencing and no password replay")
 }
 static func awaitValue(_ b:Bool)->Bool { b }
}
"""
# await cannot appear inside precondition's synchronous autoclosure.
test=test.replace('precondition(awaitValue(await store.prepareRenewalIdentity()))','let success=await store.prepareRenewalIdentity();precondition(success)')
with tempfile.TemporaryDirectory() as d:
 p=pathlib.Path(d);(p/'main.swift').write_text('\n'.join([shim,report_types,report,production,test]))
 subprocess.run([os.environ.get('SWIFTC','swiftc'),'-parse-as-library',str(p/'main.swift'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)
