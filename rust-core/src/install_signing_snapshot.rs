//! Owned read-only Lookup captured before signing. Not a request-deserializable
//! identity override. The same selected-profile planner serves both signers.
use super::{nested, plan, installed};
use crate::exploit::{AppDeviceTunnel, Logger};
use plist::{Dictionary, Value};
use std::{collections::{BTreeMap, BTreeSet, HashMap}, path::{Path, PathBuf}};

pub(crate) struct Snapshot {
    main: String,
    ids: BTreeSet<String>,
    paths: BTreeMap<PathBuf, String>,
    apps: HashMap<String, Value>,
    intent: plan::Intent,
}
impl Snapshot {
    /// Recheck the Setup route after signing, immediately before native preflight.
    /// Fresh cannot silently become update (or vice versa) during registration.
    pub(crate) fn same_setup_route(&self, current: &Snapshot) -> Result<(), String> {
        if self.main != current.main || self.ids != current.ids || self.paths != current.paths || self.intent != current.intent {
            return Err("Setup installation stopped: observed target or nested inventory changed. Nothing was uninstalled.".into());
        }
        Ok(())
    }
    pub(crate) fn check_setup_lookup(&self, main: &str, ids: &BTreeSet<String>, paths: &BTreeMap<PathBuf, String>, apps: &HashMap<String, Value>) -> Result<(), String> {
        let intent = super::setup_route45::select(main, ids, Ok(apps))?;
        let current = Snapshot { main: main.into(), ids: ids.clone(), paths: paths.clone(), apps: HashMap::new(), intent };
        self.same_setup_route(&current)
    }
    /// Configure Apple's registrations from observed data before requesting profiles.
    /// This does not authorize signing; apply() still checks each selected profile.
    pub(crate) fn validate_registration_team(&self, team: &str) -> Result<(), String> {
        for id in &self.ids {
            if let Some(value) = installed(&self.apps, id, &self.main) {
                let installed_team = super::Identity::installed(value).team;
                if installed_team.as_deref() != Some(team) {
                    return Err(format!("Update signing stopped [profile_team]: selected account differs from the installed team (installed {}, signed-in account {}). Nothing was uninstalled.",
                        super::shown(installed_team.as_deref()), super::shown(Some(team))));
                }
            }
        }
        Ok(())
    }
    pub(crate) fn registration_groups(&self) -> Result<BTreeMap<String, Vec<String>>, String> {
        let mut result = BTreeMap::new();
        for id in &self.ids {
            if let Some(value) = installed(&self.apps, id, &self.main) {
                let identity = super::Identity::installed(value);
                let app = identity.app.ok_or("Installed registration identity is unknown.")?;
                if app.split_once('.').map(|(_, suffix)| suffix) != Some(id.as_str()) {
                    return Err("Installed registration bundle differs from Lookup.".into());
                }
                let groups = identity.groups.ok_or("Installed application groups are unknown.")?;
                result.insert(id.clone(), groups.into_iter().collect());
            }
        }
        Ok(result)
    }
    pub(crate) fn apply(&self, id: &str, proposed: &Dictionary,
        selected: &Dictionary, team: &str) -> Result<Dictionary, String> {
        if !self.ids.contains(id) { return Err("Update signing stopped: bundle was not in the observed inventory.".into()); }
        let observed = plan::ObservedNode { bundle_id: id,
            installed: installed(&self.apps, id, &self.main), lookup_succeeded: true };
        let result = plan::plan(self.intent, &observed, id, false, proposed, selected, team);
        let detail = result.as_ref().err().and_then(|e|
            plan::explain(*e, &observed, id, proposed, selected, team));
        // Keep the complete fixed privacy-safe reason intact before appending
        // identifier-only field diagnostics. Never format the raw planner error.
        result
            .map_err(|e| e.update_signing_message().to_owned())
            .map_err(|fixed| plan::with_detail(fixed, detail))
    }
}
fn parse_intent(intent: &str) -> Result<Option<plan::Intent>, String> {
    match intent {
        "signOnly" => Ok(None), "freshInstall" => Ok(Some(plan::Intent::FreshInstall)),
        "updateInstall" => Ok(Some(plan::Intent::UpdateInstall)),
        _ => Err("Unknown install_intent. Use signOnly, freshInstall or updateInstall.".into()),
    }
}
pub(crate) async fn capture(root: &Path, opts: &crate::personal_sign::Options,
    requested: &str, tunnel: &mut AppDeviceTunnel, logger: &Logger) -> Result<Option<Snapshot>, String> {
    // Native 'install' can discover intent only from a successful actual Lookup.
    let intent = if requested == "install" || requested == "setupInstall45" { None } else {
        let Some(intent) = parse_intent(requested)? else { return Ok(None) }; Some(intent)
    };
    let nodes = nested::inventory(root, opts)?;
    let original = nodes.iter().find(|n| n.path == root).ok_or("Signed main bundle is unknown.")?.id.clone();
    if requested == "updateInstall" && !opts.bundle_id.is_empty() && opts.bundle_id != original {
        return Err("An in-place update cannot rename the installed bundle. Choose a separate fresh installation.".into());
    }
    let target = if opts.bundle_id.is_empty() { &original } else { &opts.bundle_id };
    let mapping = nested::id_map(&nodes, &original, target)?;
    let ids: BTreeSet<String> = nodes.iter().filter(|n| !n.framework)
        .map(|n| mapping[&n.id].clone()).collect();
    // Keep relative bundle locations paired with their post-rebase IDs, not
    // merely the set of IDs. Moving a child with unchanged identity must stop.
    let paths = nodes.iter().filter(|n| !n.framework).map(|n| {
        let path = n.path.strip_prefix(root)
            .map_err(|_| "Setup installation stopped: bundle path is outside the owned root.")?;
        Ok((path.to_path_buf(), mapping[&n.id].clone()))
    }).collect::<Result<BTreeMap<_, _>, String>>()?;
    let mut client = tunnel.connect_installation_proxy(logger).await
        .map_err(|_| "Update signing stopped: actual installed metadata is unavailable. Nothing was changed.")?;
    let apps = client.get_apps(Some("Any"), Some(ids.iter().cloned().collect())).await
        .map_err(|_| "Update signing stopped: actual installed metadata is unavailable. Nothing was changed.")?;
    let intent = if requested == "setupInstall45" {
        super::setup_route45::select(target, &ids, Ok(&apps))?
    } else { intent.unwrap_or_else(|| if apps.contains_key(target) {
        plan::Intent::UpdateInstall
    } else { plan::Intent::FreshInstall }) };
    // Decide update-vs-fresh BEFORE upstream certificate/profile registration.
    if intent == plan::Intent::UpdateInstall && !apps.contains_key(target) {
        return Err("Update signing stopped: installed identity is unknown. An explicit update is not a fresh installation.".into());
    }
    if intent == plan::Intent::FreshInstall && apps.contains_key(target) {
        return Err("Fresh installation stopped: this bundle is already installed. Choose an in-place update explicitly.".into());
    }
    Ok(Some(Snapshot { main: target.clone(), ids, paths, apps, intent }))
}
pub(crate) fn capture_blocking(root: &Path, opts: &crate::personal_sign::Options) -> Result<Option<Snapshot>, String> {
    // Detached/offline signing does not require an installed-app channel.
    if parse_intent(&opts.install_intent)?.is_none() { return Ok(None); }
    if tokio::runtime::Handle::try_current().is_ok() {
        return Err("Update identity lookup requires an independent signing worker.".into());
    }
    if opts.pairing_path.is_empty() {
        return Err("Update signing stopped: pair this device to observe the installed identity, or choose signOnly. No compatibility was inferred.".into());
    }
    let bytes = crate::personal_sign::read_pairing(&opts.pairing_path)?;
    let logger = Logger { cb: None, ctx: std::ptr::null_mut() };
    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build().map_err(|e| e.to_string())?;
    rt.block_on(async {
        let mut tunnel = crate::exploit::connect_tunnel(&bytes, &logger).await
            .map_err(|_| "Update signing stopped: actual installed metadata is unavailable. Nothing was changed.")?;
        capture(root, opts, &opts.install_intent, &mut tunnel, &logger).await
    })
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn setup_route_must_stay_stable_until_upload() {
        let make = |intent, ids: &[&str]| Snapshot { paths: BTreeMap::new(), main: "com.alaa.mirsa.TEAM".into(),
            ids: ids.iter().map(|id| id.to_string()).collect(), apps: HashMap::new(), intent };
        let id = "com.alaa.mirsa.TEAM";
        let original = make(plan::Intent::FreshInstall, &[id]);
        assert!(original.same_setup_route(&make(plan::Intent::FreshInstall, &[id])).is_ok());
        assert!(original.same_setup_route(&make(plan::Intent::UpdateInstall, &[id])).is_err());
        assert!(original.same_setup_route(&make(plan::Intent::FreshInstall, &[id, "com.alaa.mirsa.TEAM.widget"])).is_err());
        let mut renamed = make(plan::Intent::FreshInstall, &[id]);
        renamed.main = "com.alaa.mirsa.OTHER".into();
        assert!(original.same_setup_route(&renamed).is_err());
    }
    #[test] fn final_lookup_enforces_expected_setup_route() {
        let id = "com.alaa.mirsa.TEAM";
        let ids = BTreeSet::from([id.to_owned()]);
        let make = |intent| Snapshot { paths: BTreeMap::new(), main: id.into(), ids: ids.clone(), apps: HashMap::new(), intent };
        let mut e = identity(&format!("LEGACY.{id}"), "TEAM");
        e.insert("keychain-access-groups".into(), Value::Array(vec![]));
        e.insert("com.apple.security.application-groups".into(), Value::Array(vec![]));
        let mut d = Dictionary::new();d.insert("CFBundleIdentifier".into(), id.into());
        d.insert("Entitlements".into(), e.into());d.insert("PlugIns".into(), Dictionary::new().into());
        let existing = HashMap::from([(id.into(), Value::Dictionary(d))]);
        let absent = HashMap::new();
        assert!(make(plan::Intent::FreshInstall).check_setup_lookup(id, &ids, &BTreeMap::new(), &absent).is_ok());
        assert!(make(plan::Intent::FreshInstall).check_setup_lookup(id, &ids, &BTreeMap::new(), &existing).is_err());
        assert!(make(plan::Intent::UpdateInstall).check_setup_lookup(id, &ids, &BTreeMap::new(), &absent).is_err());
        assert!(make(plan::Intent::UpdateInstall).check_setup_lookup(id, &ids, &BTreeMap::new(), &existing).is_ok());
        let mut changed = ids.clone();changed.insert(format!("{id}.extra"));
        assert!(make(plan::Intent::UpdateInstall).check_setup_lookup(id, &changed, &BTreeMap::new(), &existing).is_err());
    }
    #[test] fn same_id_nested_relocation_stops_before_upload() {
        let id = "com.alaa.mirsa.TEAM";
        let child = format!("{id}.widget");
        let ids = BTreeSet::from([id.to_owned(), child.clone()]);
        for intent in [plan::Intent::FreshInstall, plan::Intent::UpdateInstall] {
            let paths = BTreeMap::from([(PathBuf::new(), id.into()),
                (PathBuf::from("PlugIns/A.appex"), child.clone())]);
            let original = Snapshot { main: id.into(), ids: ids.clone(), paths: paths.clone(),
                apps: HashMap::new(), intent };
            let mut current = Snapshot { main: id.into(), ids: ids.clone(), paths,
                apps: HashMap::new(), intent };
            assert!(original.same_setup_route(&current).is_ok());
            current.paths.remove(&PathBuf::from("PlugIns/A.appex"));
            current.paths.insert(PathBuf::from("PlugIns/B.appex"), child.clone());
            assert!(original.same_setup_route(&current).is_err());
            let mut apps = HashMap::new();
            if intent == plan::Intent::UpdateInstall {
                let entry = |id: &str| {
                    let mut e = identity(&format!("LEGACY.{id}"), "TEAM");
                    e.insert("keychain-access-groups".into(), Value::Array(vec![]));
                    e.insert("com.apple.security.application-groups".into(), Value::Array(vec![]));
                    let mut d = Dictionary::new();
                    d.insert("CFBundleIdentifier".into(), id.into());
                    d.insert("Entitlements".into(), e.into());
                    Value::Dictionary(d)
                };
                let mut main = entry(id);
                let mut plugins = Dictionary::new();
                plugins.insert(child.clone(), entry(&child));
                main.as_dictionary_mut().unwrap().insert("PlugIns".into(), plugins.into());
                apps.insert(id.into(), main);
            }
            assert!(original.check_setup_lookup(id, &ids, &original.paths, &apps).is_ok());
            assert!(original.check_setup_lookup(id, &ids, &current.paths, &apps).is_err());
        }
    }
    #[test] fn intent_is_explicit_and_unknown_is_not_sign_only() {
        assert!(parse_intent("signOnly").unwrap().is_none());
        assert_eq!(parse_intent("freshInstall").unwrap(), Some(plan::Intent::FreshInstall));
        assert_eq!(parse_intent("updateInstall").unwrap(), Some(plan::Intent::UpdateInstall));
        for value in ["", "update", "install", "UPDATEINSTALL", "unknown"] { assert!(parse_intent(value).is_err()); }
    }
    #[test] fn sign_only_never_requires_pairing_but_update_does() {
        let mut opts = crate::personal_sign::Options::default();
        assert!(capture_blocking(Path::new("/nonexistent"), &opts).unwrap().is_none());
        opts.install_intent = "updateInstall".into();
        assert!(capture_blocking(Path::new("/nonexistent"), &opts).is_err());
    }
    fn identity(app: &str, team: &str) -> Dictionary {
        let mut d = Dictionary::new();
        d.insert("application-identifier".into(), app.into());
        d.insert("com.apple.developer.team-identifier".into(), team.into()); d
    }
    fn entry(app: &str) -> Value {
        let mut d = Dictionary::new(); d.insert("Entitlements".into(), identity(app, "TEAM").into()); d.into()
    }
    #[test] fn snapshot_restores_main_and_each_extension_from_its_actual_profile() {
        for ids in [
            ["com.example.app", "com.example.app.extension"],
            ["com.alaa.mirsa.S72V3W2Y49", "com.alaa.mirsa.activity.S72V3W2Y49"],
        ] {
            let apps = ids.iter().map(|id| {
                let mut old = entry(&format!("OLD.{id}"));
                let e = old.as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
                e.insert("keychain-access-groups".into(), Value::Array(vec![format!("OLD.{id}.shared").into()]));
                e.insert("com.apple.security.application-groups".into(), Value::Array(vec![format!("group.historical.{id}").into()]));
                (id.to_string(), old)
            }).collect();
            let snapshot = Snapshot { paths: BTreeMap::new(), main: ids[0].into(), ids: ids.iter().map(|s| s.to_string()).collect(),
                apps, intent: plan::Intent::UpdateInstall };
            let groups = snapshot.registration_groups().unwrap();
            for id in ids {
                let selected = snapshot.apps[id].as_dictionary().unwrap()["Entitlements"].as_dictionary().unwrap();
                let planned = snapshot.apply(id, &identity(&format!("NEW.{id}"), "TEAM"), selected, "TEAM").unwrap();
                assert_eq!(planned["application-identifier"].as_string(), Some(format!("OLD.{id}").as_str()));
                assert_eq!(planned["keychain-access-groups"], selected["keychain-access-groups"]);
                assert_eq!(planned["com.apple.security.application-groups"], selected["com.apple.security.application-groups"]);
                assert_eq!(groups[id], vec![format!("group.historical.{id}")]);
            }
            let main_profile = snapshot.apps[ids[0]].as_dictionary().unwrap()["Entitlements"].as_dictionary().unwrap();
            assert!(snapshot.apply(ids[1], &identity(&format!("NEW.{}", ids[1]), "TEAM"), main_profile, "TEAM").is_err());
            assert!(snapshot.apply("com.example.unobserved", &Dictionary::new(), &Dictionary::new(), "TEAM").is_err());
        }
    }
    #[test] fn observed_registration_groups_and_team_are_strict() {
        // Confirmed main name, historical child fixture only, not device evidence.
        let main = "com.alaa.mirsa.S72V3W2Y49";
        let child = "com.alaa.mirsa.activity.S72V3W2Y49";
        let mut old = entry(&format!("OLD.{main}"));
        let ent = old.as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
        ent.insert("com.apple.security.application-groups".into(), Value::Array(vec!["group.old.not.derived".into()]));
        ent.insert("keychain-access-groups".into(), Value::Array(vec!["OLD.historical.shared".into()]));
        let mut snapshot = Snapshot { main: main.into(), ids: [main.into(), child.into()].into_iter().collect(),
            paths: BTreeMap::new(), apps: [(main.into(), old)].into_iter().collect(), intent: plan::Intent::UpdateInstall };
        assert!(snapshot.validate_registration_team("TEAM").is_ok());
        assert!(snapshot.validate_registration_team("OTHER").is_err());
        let map = snapshot.registration_groups().unwrap();
        assert_eq!(map[main], vec!["group.old.not.derived"]);
        assert!(!map.contains_key(child)); // No invented identity or groups.
        let selected = snapshot.apps[main].as_dictionary().unwrap()["Entitlements"].as_dictionary().unwrap().clone();
        for key in ["keychain-access-groups", "com.apple.security.application-groups"] {
            let mut denied = selected.clone();
            denied.remove(key);
            assert!(snapshot.apply(main, &selected, &denied, "TEAM").is_err());
        }
        let ent = snapshot.apps.get_mut(main).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
        ent.insert("com.apple.security.application-groups".into(), Value::Array(vec![]));
        assert!(snapshot.registration_groups().unwrap()[main].is_empty());
        let ent = snapshot.apps.get_mut(main).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
        ent.insert("com.apple.security.application-groups".into(), "invalid-metadata".into());
        assert!(snapshot.registration_groups().is_err());
        let ent = snapshot.apps.get_mut(main).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
        ent.insert("com.apple.security.application-groups".into(), Value::Array(vec![]));
        ent.insert("application-identifier".into(), "OLD.wrong.bundle".into());
        assert!(snapshot.registration_groups().is_err());
    }
    #[test] fn no_inference_from_prefix_or_main_identity_for_unknown_extension() {
        let id = "com.example.app";
        let snapshot = Snapshot { paths: BTreeMap::new(), main: id.into(), ids: [id.into(), format!("{id}.extension")].into_iter().collect(),
            apps: [(id.into(), entry("OLD.com.example.app"))].into_iter().collect(), intent: plan::Intent::UpdateInstall };
        assert!(snapshot.apply("com.example.app.extension", &identity("OLD.com.example.app.extension", "TEAM"),
            &identity("OLD.*", "TEAM"), "TEAM").is_err());
        let missing_team = Snapshot { paths: BTreeMap::new(), main: id.into(), ids: [id.into()].into_iter().collect(),
            apps: [(id.into(), Value::Dictionary(Dictionary::new()))].into_iter().collect(), intent: plan::Intent::UpdateInstall };
        assert!(missing_team.apply(id, &identity("OLD.com.example.app", "TEAM"), &identity("OLD.*", "TEAM"), "TEAM").is_err());
    }

    #[test] fn fresh_snapshot_cannot_bypass_selected_profile_capabilities_or_groups() {
        let id = "com.example.app";
        let snapshot = Snapshot { paths: BTreeMap::new(), main: id.into(), ids: [id.into()].into_iter().collect(), apps: HashMap::new(), intent: plan::Intent::FreshInstall };
        let selected = identity("PREFIX.com.example.app", "TEAM");
        assert!(snapshot.apply(id, &selected, &selected, "TEAM").is_ok());
        for key in ["com.apple.developer.networking.multicast", "keychain-access-groups", "com.apple.security.application-groups"] {
            let mut proposed = selected.clone();
            proposed.insert(key.into(), if key == "com.apple.developer.networking.multicast" { true.into() }
                else { Value::Array(vec!["ungranted.private.group".into()]) });
            assert!(snapshot.apply(id, &proposed, &selected, "TEAM").is_err());
        }
    }

    /// Exact identity installed on the owner's iPhone (8.544.44): free-provisioning
    /// keychain wildcard, team-scoped app group. An update must re-sign with exactly
    /// these values; the old strict parser treated `S72V3W2Y49.*` as unknown metadata.
    fn installed44() -> (String, Snapshot) {
        let main = "com.alaa.mirsa.S72V3W2Y49".to_string();
        let mut e = identity(&format!("S72V3W2Y49.{main}"), "S72V3W2Y49");
        e.insert("keychain-access-groups".into(), Value::Array(vec!["S72V3W2Y49.*".into()]));
        e.insert("com.apple.security.application-groups".into(),
            Value::Array(vec!["group.com.alaa.mirsa.S72V3W2Y49".into()]));
        let mut d = Dictionary::new(); d.insert("CFBundleIdentifier".into(), main.clone().into());
        d.insert("Entitlements".into(), e.into());
        let snapshot = Snapshot { paths: BTreeMap::new(), main: main.clone(), ids: [main.clone()].into_iter().collect(),
            apps: [(main.clone(), Value::Dictionary(d))].into_iter().collect(), intent: plan::Intent::UpdateInstall };
        (main, snapshot)
    }
    fn free_profile(team: &str, app: &str, group: &str) -> Dictionary {
        let mut p = identity(app, team);
        p.insert("keychain-access-groups".into(), Value::Array(vec![format!("{team}.*").into()]));
        p.insert("com.apple.security.application-groups".into(), Value::Array(vec![group.into()]));
        p.insert("get-task-allow".into(), true.into());
        p
    }
    #[test] fn update_over_44_keeps_wildcard_keychain_and_groups_exactly() {
        let (main, snapshot) = installed44();
        assert_eq!(snapshot.registration_groups().unwrap()[&main], vec!["group.com.alaa.mirsa.S72V3W2Y49"]);
        assert!(snapshot.validate_registration_team("S72V3W2Y49").is_ok());
        let profile = free_profile("S72V3W2Y49", &format!("S72V3W2Y49.{main}"), "group.com.alaa.mirsa.S72V3W2Y49");
        // Proposed = what the profile/signing pipeline would otherwise produce.
        let planned = snapshot.apply(&main, &profile, &profile, "S72V3W2Y49").unwrap();
        assert_eq!(planned["application-identifier"].as_string(), Some("S72V3W2Y49.com.alaa.mirsa.S72V3W2Y49"));
        assert_eq!(planned["com.apple.developer.team-identifier"].as_string(), Some("S72V3W2Y49"));
        assert_eq!(planned["keychain-access-groups"], Value::Array(vec!["S72V3W2Y49.*".into()]));
        assert_eq!(planned["com.apple.security.application-groups"],
            Value::Array(vec!["group.com.alaa.mirsa.S72V3W2Y49".into()]));
    }
    #[test] fn genuine_mismatch_still_stops_with_readable_field_and_values() {
        let (main, snapshot) = installed44();
        // Wrong team account: stop before Apple registration, naming both teams.
        let err = snapshot.validate_registration_team("ZZZZZ99999").unwrap_err();
        assert!(err.contains("installed S72V3W2Y49") && err.contains("ZZZZZ99999"), "{err}");
        // Profile that does not grant the installed app group.
        let profile = free_profile("S72V3W2Y49", &format!("S72V3W2Y49.{main}"), "group.other.S72V3W2Y49");
        let err = snapshot.apply(&main, &profile, &profile, "S72V3W2Y49").unwrap_err();
        assert!(err.starts_with(plan::PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity.update_signing_message()), "{err}");
        assert!(err.contains("app groups installed group.com.alaa.mirsa.S72V3W2Y49 vs profile allows group.other.S72V3W2Y49"), "{err}");
        assert!(err.ends_with("Differs (app groups installed group.com.alaa.mirsa.S72V3W2Y49 vs profile allows group.other.S72V3W2Y49)."), "{err}");
        assert!(!err.contains("[opaque]") && !err.contains("SelectedProfileDoesNotAuthorizeInstalledIdentity"));
        // Profile for another team.
        let profile = free_profile("ZZZZZ99999", &format!("ZZZZZ99999.{main}"), "group.com.alaa.mirsa.S72V3W2Y49");
        let err = snapshot.apply(&main, &profile, &profile, "ZZZZZ99999").unwrap_err();
        assert!(err.contains("team installed S72V3W2Y49 vs signing profile ZZZZZ99999"), "{err}");
        // Profile with explicit keychain group list that lacks the wildcard: stop, name both.
        let mut profile = free_profile("S72V3W2Y49", &format!("S72V3W2Y49.{main}"), "group.com.alaa.mirsa.S72V3W2Y49");
        profile.insert("keychain-access-groups".into(), Value::Array(vec![format!("S72V3W2Y49.{main}").into()]));
        let err = snapshot.apply(&main, &profile, &profile, "S72V3W2Y49").unwrap_err();
        assert!(err.contains("keychain groups installed S72V3W2Y49.* vs profile allows S72V3W2Y49.com.alaa.mirsa.S72V3W2Y49"), "{err}");
        // No word token >= 24 chars survives that the Swift privacy boundary would hide.
        for e in [err] {
            for token in e.split(|c: char| !(c.is_ascii_alphanumeric() || "_+/=-".contains(c))) {
                assert!(token.len() < 24, "token would be redacted: {token}");
            }
        }
    }
    #[test] fn unreadable_installed_keychain_value_is_named_not_opaque() {
        let (main, mut snapshot) = installed44();
        let ent = snapshot.apps.get_mut(&main).unwrap().as_dictionary_mut().unwrap()
            .get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
        ent.insert("keychain-access-groups".into(), Value::Array(vec!["S72V3W2Y49.*.bad*".into()]));
        let profile = free_profile("S72V3W2Y49", &format!("S72V3W2Y49.{main}"), "group.com.alaa.mirsa.S72V3W2Y49");
        let err = snapshot.apply(&main, &profile, &profile, "S72V3W2Y49").unwrap_err();
        assert!(err.contains("Installed app identity metadata is unknown."), "{err}");
        assert!(err.contains("installed keychain groups unreadable (found S72V3W2Y49.*.bad*)"), "{err}");
    }

}
