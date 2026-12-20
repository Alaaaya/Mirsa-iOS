#!/usr/bin/env python3
"""Profile-only routing guards plus compiled production Swift result handling.
No device renewal claim. The Rust library and app are compiled separately in CI.
"""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
rust = (root/'rust-core/src/sideload.rs').read_text()
install = rust.split('async fn install(',1)[1].split('async fn uninstall(',1)[0]
branch = install.split('if install_intent == "selfRenew54" {',2)[2].split('\n    progress(0.5, "Installing");',1)[0]
assert 'self_renew_profiles(&signed, &team.team_id)?' in branch
assert 'install_profiles_on_tunnel(&mut tunnel, &selected).await?' in branch
assert 'return Ok(' in branch and '"profile_only": true' in branch
assert 'install_app' not in branch
assert install.index('preflight_self_renew') < install.index('self_renew_profiles') < install.index('install_app_rsd_mode')
helper = rust.split('async fn install_profiles_on_tunnel(',1)[1].split('\nfn plist_to_json',1)[0]
assert 'install_lock()' not in helper
assert 'for profile in profiles' in helper and 'client.install(profile.to_vec()).await.map_err' in helper
assert '.remove(' not in helper
identity = (root/'rust-core/src/install_identity.rs').read_text()
collect = identity.split('pub(crate) fn self_renew_profiles(',1)[1].split('pub(crate) async fn preflight_self_renew',1)[0]
for guard in ['signed_identities(root)', 'node.identity.team.as_deref() != Some(team)', 'node.id.starts_with(&prefix)', 'date > now', 'embedded.mobileprovision']:
    assert guard in collect
store = (root/'ios-app/Apps/AppsStore.swift').read_text()
a = store.index('            if o["profile_only"] as? Bool == true {')
b = store.index('            if returnWhenAccepted {',a)
production = store[a:b]
expiry = store.split('    lazy var ownExpiry: Date? = {',1)[1].split('    /// The date shown',1)[0]
expiry = '    lazy var ownExpiry: Date? = {' + expiry
assert 'MirsaSelfRenewReceipt.clearPending()' in production
native = (root/'ios-app/Apps/MirsaNativeRefresh.swift').read_text()
assert 'if !deferSelfUntilReply && store.selfRenewProfileOnly' in native
assert 'renewed += 1' in native and 'lines[0] = L.f("refresh.report.ok", renewed, attempted)' in native
assert '!completedSelf ? 1 : 0' in native
shim = r'''
import Foundation
struct Bundle {
 static let main = Bundle()
 var bundleIdentifier: String? { "com.alaa.mirsa.S72V3W2Y49" }
 func object(forInfoDictionaryKey key:String) -> Any? { "8.544.65" }
 func url(forResource name:String?, withExtension ext:String?) -> URL? { nil }
}
enum SideloadError: Error { case message(String) }
enum MirsaSelfRenewReceipt { static var cleared=false; static func clearPending(){ cleared=true } }
final class Store {
 static var isSetupMode=false
 var ownExpiry: Date?
 var selfRenewProfileOnly=false
 var selfRenewAccepted=false
 var installedSelfBundleID:String?
 var needsRepair=true
 var activitySucceeded=false
 func apply(_ o:[String:Any], source:URL?=nil) throws {
'''
tests = r'''
 }
}
let defaults=UserDefaults.standard
let key="mirsa.selfRenew.profileReceipt"
let previous=defaults.object(forKey:key)
defer { if let previous { defaults.set(previous,forKey:key) } else { defaults.removeObject(forKey:key) } }
let future=Date().timeIntervalSince1970+86400
let valid:[String:Any]=["profile_only":true,"bundle_id":"com.alaa.mirsa.S72V3W2Y49","expires":future]
let store=Store()
try store.apply(valid)
precondition(store.selfRenewProfileOnly && store.selfRenewAccepted && store.activitySucceeded)
precondition(!store.needsRepair && MirsaSelfRenewReceipt.cleared)
precondition(store.installedSelfBundleID == Bundle.main.bundleIdentifier)
precondition(store.ownExpiry?.timeIntervalSince1970 == future)
let receipt=defaults.dictionary(forKey:key)!
precondition(receipt["expiry"] as? Double == future)
precondition(receipt["build"] as? String == "8.544.65")
precondition(receipt["bundle"] as? String == Bundle.main.bundleIdentifier)
let invalidChanges:[[String:Any]] = [["bundle_id":"com.other.app"],["expires":0.0],["expires":Double.nan],["expires":Double.infinity],["expires":"bad"]]
for change in invalidChanges {
 var invalid=valid
 for (k,v) in change { invalid[k]=v }
 let candidate=Store()
 do { try candidate.apply(invalid); fatalError("invalid profile result accepted") } catch {}
 precondition(!candidate.selfRenewProfileOnly && candidate.installedSelfBundleID == nil)
}
for setup in [false,true] {
 Store.isSetupMode=setup
 let candidate=Store()
 do { try candidate.apply(valid,source: setup ? nil : URL(fileURLWithPath:"/tmp/update.app")); fatalError("update/setup misrouted") } catch {}
 precondition(!candidate.selfRenewProfileOnly)
}
Store.isSetupMode=false
let normal=Store();try normal.apply(["bundle_id":"com.other.app"])
precondition(!normal.selfRenewProfileOnly && normal.ownExpiry == nil)
print("PASS production profile-only result, expiry receipt, invalid-result rejection and update/setup isolation")
'''
expiry_tests = r'''
}
let defaults=UserDefaults.standard
let key="mirsa.selfRenew.profileReceipt"
let previous=defaults.object(forKey:key)
defer { if let previous { defaults.set(previous,forKey:key) } else { defaults.removeObject(forKey:key) } }
let future=Date().timeIntervalSince1970+86400
let valid:[String:Any]=["build":"8.544.65","bundle":"com.alaa.mirsa.S72V3W2Y49","expiry":future]
defaults.set(valid,forKey:key)
precondition(ExpiryStore().ownExpiry?.timeIntervalSince1970 == future)
let badChanges:[[String:Any]]=[["build":"8.544.64"],["bundle":"com.other.app"],["expiry":-1.0],["expiry":"bad"]]
for change in badChanges {
 var invalid=valid
 for (k,v) in change { invalid[k]=v }
 defaults.set(invalid,forKey:key)
 precondition(ExpiryStore().ownExpiry == nil)
}
print("PASS production expiry receipt reload and app/build scoping")
'''
with tempfile.TemporaryDirectory(prefix='mirsa65-test-') as d:
    p=Path(d);(p/'main.swift').write_text(shim+production+tests)
    subprocess.run([os.environ.get('SWIFTC','swiftc'),str(p/'main.swift'),'-o',str(p/'test')],check=True)
    subprocess.run([str(p/'test')],check=True)
    stub = shim.split('enum SideloadError:',1)[0]
    (p/'main.swift').write_text(stub+'final class ExpiryStore {\n'+expiry+expiry_tests)
    subprocess.run([os.environ.get('SWIFTC','swiftc'),str(p/'main.swift'),'-o',str(p/'expiry')],check=True)
    subprocess.run([str(p/'expiry')],check=True)
print('PASS self-renew65 routing guards (not device verification)')
