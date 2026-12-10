#!/usr/bin/env python3
"""Execute production entitlement policy offline; check both signing entrypoints.
No Apple login, signing identity, device, or network service is exercised.
"""
from pathlib import Path
import subprocess
import os
import shutil
import tempfile

root = Path(__file__).resolve().parents[1]
signing = (root / 'rust-core/src/personal_sign.rs').read_text()
options = signing[signing.index('#[derive(serde::Deserialize)]\npub(crate) struct Options'):signing.index('/// Capture before the native pipeline')]
defaults = signing[signing.index('fn default_install_intent()'):signing.index('\nstruct Profile {')]
native = signing[signing.index('pub(crate) fn merge_native_entitlements('):signing.index('\nfn default_install_intent()')]
source = r'''
#![allow(dead_code)]
use std::collections::BTreeMap;
use plist::Dictionary;
#[cfg(test)] use plist::Value;
OPTIONS
DEFAULTS
pub fn matches_id(pattern: &str,id:&str)->bool {
    if let Some(prefix)=pattern.strip_suffix('*') { !prefix.contains('*') && id.starts_with(prefix) } else { pattern==id }
}
mod ipa_editor {
    pub fn read_macho_ro(_: &std::path::Path)->Result<Vec<u8>,String> { unimplemented!("not exercised by policy tests") }
    pub fn walk(_: &std::path::Path,_: &mut Vec<std::path::PathBuf>)->Result<(),String> { unimplemented!("not exercised by policy tests") }
    pub fn encryption_status(_: &[u8])->Result<(),String> { unimplemented!("not exercised by policy tests") }
}
#[path="NESTED"] mod nested;
struct ProvisioningProfile { allowed: Dictionary, team: String }
impl ProvisioningProfile {
    fn entitlements(&self) -> &Dictionary { &self.allowed }
    fn team_id(&self) -> &str { &self.team }
}
NATIVE
#[cfg(test)] mod merge_tests {
    use super::*;
    fn dict(v: serde_json::Value)->Dictionary {
        fn convert(v: serde_json::Value)->Value {
            match v {
                serde_json::Value::Object(o) => Value::Dictionary(o.into_iter().map(|(k,v)|(k,convert(v))).collect()),
                serde_json::Value::Array(a) => Value::Array(a.into_iter().map(convert).collect()),
                serde_json::Value::String(s) => s.into(),
                serde_json::Value::Bool(b) => b.into(), _ => panic!("unsupported fixture")
            }
        }
        convert(v).into_dictionary().unwrap()
    }
    fn profile()->Dictionary { dict(serde_json::json!({
        "application-identifier":"PREFIX.com.example.*", "com.apple.developer.team-identifier":"TEAM",
        "get-task-allow":false, "aps-environment":"development",
        "keychain-access-groups":["PREFIX.*"],
        "com.apple.security.application-groups":["group.TEAM.shared"],
        "scoped-value":"authorized.*"
    })) }
    fn merge(request: &Dictionary, allowed: &Dictionary)->(Dictionary,Vec<String>) {
        let plan = nested::app_group_plan(&[(request,allowed)]);
        nested::merge_with_profile(request,allowed,"PREFIX","com.example.app","TEAM",&BTreeMap::new(),&plan).unwrap()
    }
    #[test] fn opt_in_is_boolean_default_off() {
        assert!(!Options::default().merge_entitlements);
        assert!(!serde_json::from_str::<Options>(r#"{}"#).unwrap().merge_entitlements);
        assert!(serde_json::from_str::<Options>(r#"{"merge_entitlements":true}"#).unwrap().merge_entitlements);
        for v in ["null","1",r#""true""#,"[]","{}"] {
            assert!(serde_json::from_str::<Options>(&format!(r#"{{"merge_entitlements":{v}}}"#)).is_err());
        }
    }
    #[test] fn profile_wins_conflicts_and_ungranted_source_dropped() {
        let source = dict(serde_json::json!({"get-task-allow":true,"aps-environment":"production",
            "com.apple.private.ungranted":true,"application-identifier":"OLD.other.app",
            "com.apple.developer.team-identifier":"OLD"}));
        let saved = source.clone();
        let (out,dropped) = merge(&source,&profile());
        assert_eq!(source,saved);
        assert_eq!(out["get-task-allow"],Value::Boolean(false));
        assert_eq!(out["aps-environment"],Value::String("development".into()));
        assert!(!out.contains_key("com.apple.private.ungranted"));
        assert!(dropped.contains(&"com.apple.private.ungranted".into()));
        assert_eq!(out["application-identifier"],Value::String("PREFIX.com.example.app".into()));
        assert_eq!(out["com.apple.developer.team-identifier"],Value::String("TEAM".into()));
    }
    #[test] fn wildcard_grants_fill_only_authorized_concrete_requests() {
        let source = dict(serde_json::json!({"scoped-value":"authorized.feature"}));
        let (out,_) = merge(&source,&profile());
        assert_eq!(out["scoped-value"],Value::String("authorized.feature".into()));
        let (off,_) = merge(&Dictionary::new(),&profile());
        assert!(!off.contains_key("scoped-value"));
        assert!(!format!("{off:?}").contains('*'));
        assert_eq!(off["keychain-access-groups"],Value::Array(vec!["PREFIX.com.example.app".into()]));
        let (bad,_) = merge(&dict(serde_json::json!({"scoped-value":"other.feature"})),&profile());
        assert!(!bad.contains_key("scoped-value"));
    }
    #[test] fn keychain_prefix_and_bundle_references_are_mapped_only_with_grant() {
        let source = dict(serde_json::json!({"keychain-access-groups":["OLD.old.app","OLD.other.shared"]}));
        let allowed = dict(serde_json::json!({"keychain-access-groups":["PREFIX.new.app"],"application-identifier":"PREFIX.new.app"}));
        let map = BTreeMap::from([("old.app".into(),"new.app".into())]);
        let (out,dropped) = nested::merge_with_profile(&source,&allowed,"PREFIX","new.app","TEAM",&map,&BTreeMap::new()).unwrap();
        assert_eq!(out["keychain-access-groups"],Value::Array(vec!["PREFIX.new.app".into()]));
        assert!(dropped.contains(&"keychain-access-groups".into()));
    }
    #[test] fn shared_groups_have_single_plan_across_main_and_extension() {
        let request = dict(serde_json::json!({"com.apple.security.application-groups":["group.OLD.shared"]}));
        let allowed = profile();
        let plan = nested::app_group_plan(&[(&request,&allowed),(&request,&allowed)]);
        for id in ["com.example.app","com.example.app.widget"] {
            let (out,_) = nested::merge_with_profile(&request,&allowed,"PREFIX",id,"TEAM",&BTreeMap::new(),&plan).unwrap();
            assert_eq!(out["com.apple.security.application-groups"],Value::Array(vec!["group.TEAM.shared".into()]));
        }
    }
    #[test] fn native_policy_maps_team_and_rejects_wrong_profile_identity() {
        let original = dict(serde_json::json!({"com.apple.developer.team-identifier":"OLD",
            "com.apple.security.application-groups":["group.OLD.shared"],
            "keychain-access-groups":["OLD.com.example.app"],"scoped-value":"authorized.feature","private":true}));
        let profile = ProvisioningProfile {allowed:profile(),team:"TEAM".into()};
        let out = merge_native_entitlements("com.example.app",&profile,&original).unwrap();
        assert_eq!(out["keychain-access-groups"],Value::Array(vec!["PREFIX.com.example.app".into()]));
        assert_eq!(out["com.apple.security.application-groups"],Value::Array(vec!["group.TEAM.shared".into()]));
        assert!(!out.contains_key("private"));
        assert!(merge_native_entitlements("other.app",&profile,&original).is_err());
    }
    #[test] fn unsigned_native_request_uses_profile_not_old_capabilities() {
        let profile = ProvisioningProfile {allowed:profile(),team:"TEAM".into()};
        let out = merge_native_entitlements("com.example.app",&profile,&Dictionary::new()).unwrap();
        assert_eq!(out["get-task-allow"],Value::Boolean(false));
        assert!(!format!("{out:?}").contains('*'));
    }
}
'''.replace('OPTIONS',options).replace('DEFAULTS',defaults).replace('NESTED',str(root/'rust-core/src/personal_nested.rs')).replace('NATIVE',native)
with tempfile.TemporaryDirectory(prefix='mirsa-entitlements-merge-') as tmp:
    p=Path(tmp); (p/'src').mkdir()
    (p/'Cargo.toml').write_text('[package]\nname="mirsa_entitlements_merge_tests"\nversion="0.1.0"\nedition="2021"\n[dependencies]\nplist="=1.10.1"\nserde_json="1"\nserde={version="1",features=["derive"]}\n')
    (p/'src/lib.rs').write_text(source)
    subprocess.run(['cargo','test','--manifest-path',str(p/'Cargo.toml')],check=True)

# Trace production wiring rather than passing a test-only option to the policy.
opts = (root/'ios-app/Apps/PersonalProjectOptions.swift').read_text()
view = (root/'ios-app/Apps/PersonalProjectDetailView.swift').read_text()
swift = (root/'ios-app/Apps/SideloadService.swift').read_text()
rust = (root/'rust-core/src/sideload.rs').read_text()
cert = (root/'ios-app/Apps/PersonalCertificateView.swift').read_text()
assert 'var mergeEntitlements = false' in opts and 'var mergeEntitlements: Bool? = nil' in opts
assert 'دمج الـentitlements' in view and 'options.mergeEntitlements = draft.mergeEntitlements ?? false' in view
assert '"merge_entitlements": options.mergeEntitlements' in cert
assert 'let mut requested = if opts.merge_entitlements' in signing
assert 'nested::merge_with_profile(&requested' in signing
assert 'mergeEntitlements: Bool = false' in swift and swift.count('al_sl_install_merge46(') == 3
assert 'original_entitlements(&prepared)' in rust and 'merge_native_entitlements(id, profile, original)' in rust
assert rust.index('original_entitlements(&prepared)') < rust.index('.sign_app_with_identity_plan(')
assert 'identity_snapshot.apply(id, &merged' in rust
apps = (root/'ios-app/Apps/AppsStore.swift').read_text()
assert 'SigningEntitlementsPrefs.isOn(app.id)' in apps and 'mergeEntitlements:' in apps
assert 'options.mergeEntitlements = appID.map { SigningEntitlementsPrefs.isOn($0) } ?? false' in (root/'ios-app/Apps/CertificateInstall.swift').read_text()
assert 'crate::renewal_operation::run(op, install(pairing, app, dev, intent, true' in rust
print('Production policy and personal/Apple ID/renewal wiring passed.')

# Foundation-only production persistence/preferences coverage on macOS CI.
swiftc = shutil.which(os.environ.get("SWIFTC", "swiftc"))
if swiftc:
    prefs = (root/'ios-app/Apps/SigningTools43Entitlements.swift').read_text()
    prefs = prefs[prefs.index('enum SigningEntitlementsPrefs {'):prefs.index('/// Requests only.')]
    draft = opts[opts.index('struct PersonalProjectDraft:'):opts.index('/// Original IPA dependency')]
    swift_source = """
import Foundation
struct Stub: Codable, Equatable {}
typealias SigningSoundReplacement = Stub
typealias SigningTools43EntitlementPresets = Stub
typealias PersonalGameMode = Stub
typealias BundleOverlay = Stub
typealias ExistingLibraryEdit = Stub
typealias OriginalPluginReplacement = Stub
""" + prefs + draft + """
let suite = "mirsa.entitlements.test." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
precondition(!SigningEntitlementsPrefs.isOn("com.example.app", defaults: defaults))
SigningEntitlementsPrefs.set(true, bundleID: "com.example.app", defaults: defaults)
precondition(SigningEntitlementsPrefs.isOn("com.example.app", defaults: defaults))
precondition(!SigningEntitlementsPrefs.isOn("com.example.other", defaults: defaults))
SigningEntitlementsPrefs.set(false, bundleID: "com.example.app", defaults: defaults)
precondition(!SigningEntitlementsPrefs.isOn("com.example.app", defaults: defaults))
var original = PersonalProjectDraft()
precondition(original.mergeEntitlements == nil)
let encoded = try JSONEncoder().encode(original)
let restored = try JSONDecoder().decode(PersonalProjectDraft.self, from: encoded)
precondition(restored.mergeEntitlements == nil)
for choice in [true, false] {
 original.mergeEntitlements = choice
 let data = try JSONEncoder().encode(original)
 let decoded = try JSONDecoder().decode(PersonalProjectDraft.self, from: data)
 precondition(decoded.mergeEntitlements == choice)
}
print("PASS production Swift draft persistence, legacy default-off, per-app preference isolation")
"""
    with tempfile.TemporaryDirectory(prefix="mirsa-entitlements-swift-") as tmp:
        p = Path(tmp); main = p/'main.swift'; main.write_text(swift_source)
        binary = p/'test'
        subprocess.run([swiftc, '-swift-version', '5', str(main), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
else:
    print('Swift persistence tests require macOS CI; no local swiftc.')
