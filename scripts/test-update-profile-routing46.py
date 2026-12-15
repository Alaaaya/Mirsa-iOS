#!/usr/bin/env python3
"""Execute the production request builder and response routing boundary."""
from pathlib import Path
import re,subprocess,tempfile,shutil
root=Path(__file__).resolve().parents[1]
source=(root/'rust-core/vendor/isideload/src/dev/app_ids.rs').read_text()
def function(name):
 start=source.index('fn '+name+'('); end=source.index('{',start)+1; depth=1; pos=end
 while depth:
  if source[pos]=='{': depth+=1
  if source[pos]=='}': depth-=1
  pos+=1
 return source[start:pos]
code='''use plist::Dictionary; use plist_macro::plist;
struct DeveloperTeam { team_id:String }
struct AppId { app_id_id:String }
struct Profile { app_id_id:String }
'''+function('profile_request_body')+'\n'+function('profile_routes_to_registration')+'''
#[test] fn exact_main_and_extension_registration_handles_never_reconstruct_identity() {
 let team=DeveloperTeam{team_id:"ACCOUNTTEAM".into()};
 for (bundle,handle) in [("com.example.app.ACCOUNTTEAM","opaque-main-7"),("com.example.app.ACCOUNTTEAM.widget","opaque-extension-9")] {
  let app=AppId{app_id_id:handle.into()}; let request=profile_request_body(&team,&app);
  assert_eq!(request["teamId"].as_string(),Some("ACCOUNTTEAM"));
  assert_eq!(request["appIdId"].as_string(),Some(handle));
  assert_ne!(request["appIdId"].as_string(),Some(bundle));
  assert!(profile_routes_to_registration(&Profile{app_id_id:handle.into()},&app));
  assert!(!profile_routes_to_registration(&Profile{app_id_id:"opaque-wrong".into()},&app));
 }
}
'''
assert 'let body = profile_request_body(team, app_id);' in source
assert 'if !profile_routes_to_registration(&response, app_id)' in source
app=(root/'rust-core/vendor/isideload/src/sideload/application.rs').read_text()
assert 'app_id.identifier == bundle_id' in app
assert 'app_id.identifier == bundle.bundle_identifier().unwrap_or("")' in app
side=(root/'rust-core/vendor/isideload/src/sideload/sideloader.rs').read_text()
# Compile the actual production branch choosing extension registration and profiles.
# Substitute only the asynchronous callback input, not the policy under test.
selection=side[side.index('        let extensions_behavior = '):side.index('        let mut app_ids = ')]
selection,n=re.subn(r'self\s*\.extensions_behavior\s*\.behavior\(app\.bundle\.app_extensions\(\)\)\s*\.await\?', 'configured', selection)
assert n == 1
selection=selection.replace('identity_planner.is_some()', 'planned')
builder=(root/'rust-core/vendor/isideload/src/sideload/builder.rs').read_text()
start=builder.index('pub enum ExtensionsBehavior {')
end=builder.index('\n}',start)+2
code += '\n#[derive(Debug, Clone)]\n'+builder[start:end]+'\n'
code += 'fn actual_extension_policy(planned:bool, configured:ExtensionsBehavior) -> ExtensionsBehavior {\n'+selection+'extensions_behavior\n}\n'
code += r'''
#[test] fn planned_signing_always_registers_each_extension() {
 for configured in [ExtensionsBehavior::ReuseMain, ExtensionsBehavior::RegisterAll] {
  assert!(matches!(actual_extension_policy(true, configured), ExtensionsBehavior::RegisterAll),
   "A planned update must register every extension and obtain its own selected profile");
 }
}
#[test] fn unplanned_signing_preserves_configured_extension_policy() {
 assert!(matches!(actual_extension_policy(false, ExtensionsBehavior::ReuseMain), ExtensionsBehavior::ReuseMain));
 assert!(matches!(actual_extension_policy(false, ExtensionsBehavior::RegisterAll), ExtensionsBehavior::RegisterAll));
}
'''

# Execute the real per-registration group lookup, not a parallel selector.
group_selection = side[side.index('            let groups = observed_groups'):side.index('            if !groups.is_empty()')]
code += '\nstruct Registration { identifier:String }\nfn actual_groups(observed_groups:Option<&std::collections::BTreeMap<String,Vec<String>>>, app_id:Registration, group_identifier:String)->Vec<String>{\n'+group_selection+'groups\n}\n'
code += r'''
#[test] fn observed_groups_are_per_node_and_empty_is_not_default() {
 use std::collections::BTreeMap;
 let map:BTreeMap<String,Vec<String>> = [
 ("main".into(),vec!["group.historical.main".into()]),
 ("child".into(),vec!["group.historical.child".into()]),
 ("empty".into(),vec![])].into_iter().collect();
 let choose = |name:&str| actual_groups(Some(&map),Registration{identifier:name.into()},"group.default".into());
 assert_eq!(choose("main"),vec!["group.historical.main"]);
 assert_eq!(choose("child"),vec!["group.historical.child"]);
 assert!(choose("empty").is_empty());
 assert_eq!(actual_groups(None,Registration{identifier:"generic".into()},"group.default".into()),vec!["group.default"]);
}
'''

assert 'if identity_planner.is_some() {\n            main_bundle_id.clone()' in side
assert 'if identity_planner.is_none() {\n            app.update_bundle_id' in side
assert side.index('for group in groups') < side.index('.download_team_provisioning_profile')
snapshot=(root/'rust-core/src/install_signing_snapshot.rs').read_text()
capture=snapshot[snapshot.index('pub(crate) async fn capture('):snapshot.index('pub(crate) fn capture_blocking(')]
assert 'requested == "install" || requested == "setupInstall45"' in capture
assert capture.index('client.get_apps(') < capture.index('setup_route45::select(')
install=(root/'rust-core/src/sideload.rs').read_text()
install=install[install.index('async fn install('):]
assert install.index('install_identity::signing::capture(') < install.index('validate_registration_team(') < install.index('.ensure_device_registered(') < install.index('.sign_app_with_identity_plan(')
# Fresh-only normalization runs on the owned tree using the authenticated team,
# re-captures Lookup after rewrite, then validates before any Apple mutation.
assert install.index('let team = s.team.clone();') < install.index('normalize_fresh_registration(')
assert install.index('normalize_fresh_registration(') < install.index('validate_fresh_registration(') < install.index('.ensure_device_registered(')
assert 'if install_intent != "setupInstall45"' in install
assert 'if install_intent == "install" { "install" } else { "freshInstall" }' in install
assert 'final_intent, &mut tunnel, logger).await?' in install
with tempfile.TemporaryDirectory(prefix='setup614-routing-') as t:
 p=Path(t);(p/'src').mkdir();(p/'src/lib.rs').write_text(code)
 shutil.copyfile(root/'rust-core/Cargo.lock',p/'Cargo.lock')
 (p/'Cargo.toml').write_text('[package]\nname="setup614-routing"\nversion="0.1.0"\nedition="2021"\n[dependencies]\nplist="=1.10.1"\nplist-macro="0.1"\n')
 subprocess.run(['cargo','test','--offline','--manifest-path',str(p/'Cargo.toml')],check=True)
