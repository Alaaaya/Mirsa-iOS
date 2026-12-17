#!/usr/bin/env python3
"""Execute the production deferred owner with UIKit/store stubs on macOS CI."""
from pathlib import Path
import subprocess,tempfile,os
root=Path(__file__).resolve().parents[1]
s=(root/'ios-app/Apps/MirsaShortcutSelfRenew61.swift').read_text()
helper=s[s.index('@MainActor\nfinal class MirsaShortcutSelfRenew61'):].replace('5_000_000_000','50_000_000')
stubs=r"""
import Foundation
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
  try await Task.sleep(nanoseconds:10_000_000)
  precondition(refresh.calls==0, "grace interval ignored")
  try await Task.sleep(nanoseconds:100_000_000)
  precondition(refresh.calls==1 && app.ends==1)
  precondition(UserDefaults.standard.string(forKey:"mirsa.shortcutSelfRenew61")=="accepted")
  try q.enqueue(store:store,vm:vm)
  app.expiry?()
  try await Task.sleep(nanoseconds:100_000_000)
  precondition(refresh.calls==1 && app.ends==2, "expired task installed or leaked assertion")
  refresh.fail=true
  try q.enqueue(store:store,vm:vm)
  try await Task.sleep(nanoseconds:100_000_000)
  precondition(refresh.calls==2 && app.ends==3)
  precondition(UserDefaults.standard.string(forKey:"mirsa.shortcutSelfRenew61")!.hasPrefix("failed:"))
  store.busy="other operation"
  do {try q.enqueue(store:store,vm:vm);fatalError("busy accepted")} catch {}
  print("PASS production deferred owner: denial, no inline install, grace, duplicate, expiry, failure, assertion cleanup")
 }
}
"""
with tempfile.TemporaryDirectory() as t:
 p=Path(t);(p/'test.swift').write_text(stubs+helper+tests)
 subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5','-parse-as-library',str(p/'test.swift'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True,timeout=10)
intents=(root/'ios-app/Apps/AppsIntents.swift').read_text()
assert intents.count('deferSelfUntilReply: true')==2
assert 'try MirsaShortcutSelfRenew61.shared.enqueue(store: store, vm: vm)' in intents
assert 'try await MirsaNativeRefresh.shared.refresh' not in intents
assert 'value: result.failed == 0 && result.skipped == 0' in intents
print('PASS all three intents defer self-replacement without reporting completed renewal')
