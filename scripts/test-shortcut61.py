#!/usr/bin/env python3
"""Execute the production deferred owner with UIKit/store stubs on macOS CI."""
from pathlib import Path
import subprocess,tempfile,os,shlex
root=Path(__file__).resolve().parents[1]
s=(root/'ios-app/Apps/MirsaShortcutSelfRenew61.swift').read_text()
helper=s[s.index('@MainActor\nfinal class MirsaShortcutSelfRenew61'):]
sleep_call='try await Task.sleep(nanoseconds: 5_000_000_000)'
assert helper.count(sleep_call)==1, 'review production grace change explicitly'
# Substitute only the clock boundary, never the production owner/lifecycle.
helper=helper.replace(sleep_call, 'try await GraceClock.sleep(nanoseconds: 5_000_000_000)')
stubs=r"""
import Foundation
@MainActor enum GraceClock {
 static var pending: CheckedContinuation<Void, Never>?
 static var requested: UInt64?
 static func sleep(nanoseconds: UInt64) async throws {
  precondition(pending == nil)
  requested=nanoseconds
  await withCheckedContinuation { pending=$0 }
 }
 static func advance() {
  guard let continuation=pending else { preconditionFailure("grace was never awaited") }
  pending=nil
  continuation.resume()
 }
}
@MainActor func until(_ message:String, _ predicate:()->Bool) async {
 for _ in 0..<100000 {
  if predicate() {return}
  await Task.yield()
 }
 preconditionFailure(message)
}
struct UIBackgroundTaskIdentifier: Equatable {
 let value:Int
 static let invalid=Self(value: -1)
}
@MainActor final class UIApplication {
 static let shared=UIApplication()
 var grant=true
 var ends=0
 var expiry:(()->Void)?
 func beginBackgroundTask(withName:String,expirationHandler:@escaping ()->Void)->UIBackgroundTaskIdentifier {
  expiry=expirationHandler
  return grant ? .init(value:1) : .invalid
 }
 func endBackgroundTask(_ id:UIBackgroundTaskIdentifier){ends += 1}
}
@MainActor final class AppsStore { var busy:String? }
final class AppViewModel {}
enum MirsaNativeRefreshError:Error { case failed(String) }
@MainActor final class MirsaNativeRefresh {
 static let shared=MirsaNativeRefresh()
 var calls=0
 var fail=false
 func refresh(store:AppsStore,vm:AppViewModel,returnWhenAccepted:Bool) async throws {
  calls += 1
  if fail {throw MirsaNativeRefreshError.failed("fixture")}
 }
}
"""
tests=r"""
@main struct Check {
 @MainActor static func main() async throws {
  let q=MirsaShortcutSelfRenew61.shared
  let app=UIApplication.shared
  let refresh=MirsaNativeRefresh.shared
  let store=AppsStore()
  let vm=AppViewModel()
  app.grant=false
  do {try q.enqueue(store:store,vm:vm);fatalError("denial accepted")} catch {}
  precondition(refresh.calls==0)
  app.grant=true
  try q.enqueue(store:store,vm:vm)
  precondition(refresh.calls==0, "replacement began before reply")
  do {try q.enqueue(store:store,vm:vm);fatalError("duplicate accepted")} catch {}
  await until("grace was never awaited") {GraceClock.pending != nil}
  precondition(GraceClock.requested==5_000_000_000, "production grace duration changed")
  // The old 10ms vs 50ms timer race fails under a descheduled CI runner.
  // Even a late observer cannot release this explicitly controlled clock.
  try await Task.sleep(nanoseconds:100_000_000)
  precondition(refresh.calls==0 && app.ends==0, "grace interval ignored")
  GraceClock.advance()
  await until("accepted renewal did not finish") {refresh.calls==1 && app.ends==1}
  precondition(UserDefaults.standard.string(forKey:"mirsa.shortcutSelfRenew61")=="accepted")
  try q.enqueue(store:store,vm:vm)
  await until("second grace was never awaited") {GraceClock.pending != nil}
  app.expiry?()
  await until("expiry did not end assertion") {app.ends==2}
  GraceClock.advance()
  await until("cancelled renewal did not finish") {
   UserDefaults.standard.string(forKey:"mirsa.shortcutSelfRenew61")!.hasPrefix("failed:")
  }
  precondition(refresh.calls==1 && app.ends==2, "expired task installed or leaked assertion")
  refresh.fail=true
  try q.enqueue(store:store,vm:vm)
  await until("third grace was never awaited") {GraceClock.pending != nil}
  GraceClock.advance()
  await until("failed renewal did not finish") {refresh.calls==2 && app.ends==3}
  precondition(UserDefaults.standard.string(forKey:"mirsa.shortcutSelfRenew61")!.hasPrefix("failed:"))
  store.busy="other operation"
  do {try q.enqueue(store:store,vm:vm);fatalError("busy accepted")} catch {}
  print("PASS production deferred owner: denial, no inline install, grace, duplicate, expiry, failure, assertion cleanup")
 }
}
"""
with tempfile.TemporaryDirectory() as t:
 p=Path(t);(p/'test.swift').write_text(stubs+helper+tests)
 runner=shlex.split(os.environ.get('SWIFT_RUNNER',''))
 subprocess.run(runner+[os.environ.get('SWIFTC','swiftc'),'-swift-version','5','-parse-as-library',str(p/'test.swift'),'-o',str(p/'test')],check=True)
 subprocess.run(runner+[str(p/'test')],check=True,timeout=30)
 # Negative controls execute the same lifecycle assertions, not source-only checks.
 for name,old,new in (
  ('missing-grace', 'try await GraceClock.sleep(nanoseconds: 5_000_000_000)', ''),
  ('wrong-duration', 'nanoseconds: 5_000_000_000', 'nanoseconds: 0'),
  ('missing-cancellation', 'try Task.checkCancellation()', ''),
 ):
  assert helper.count(old)==1
  changed=helper.replace(old,new)
  (p/'test.swift').write_text(stubs+changed+tests)
  subprocess.run(runner+[os.environ.get('SWIFTC','swiftc'),'-swift-version','5','-parse-as-library',str(p/'test.swift'),'-o',str(p/'test')],check=True)
  result=subprocess.run(runner+[str(p/'test')],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=30)
  assert result.returncode != 0, 'negative control accepted: '+name
  expected={'missing-grace':'grace was never awaited', 'wrong-duration':'production grace duration changed', 'missing-cancellation':'cancelled renewal did not finish'}[name]
  assert expected.encode() in result.stdout, 'negative control failed for unrelated reason: '+name
  print('PASS negative control rejected:',name)
intents=(root/'ios-app/Apps/AppsIntents.swift').read_text()
assert intents.count('deferSelfUntilReply: true')==2
assert 'try MirsaShortcutSelfRenew61.shared.enqueue(store: store, vm: vm)' in intents
assert 'try await MirsaNativeRefresh.shared.refresh' not in intents
assert 'value: result.failed == 0 && result.skipped == 0' in intents
print('PASS all three intents defer self-replacement without reporting completed renewal')
