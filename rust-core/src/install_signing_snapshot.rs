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
    candidate_extensions: bool,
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
        let current = Snapshot { main: main.into(), ids: ids.clone(), paths: paths.clone(), apps: HashMap::new(), intent, candidate_extensions: false };
        self.same_setup_route(&current)?;
        if let Some(old) = self.apps.get(main) {
            let new = apps.get(main).ok_or("Setup installed main identity disappeared.")?;
            let a = super::Identity::installed(old); let b = super::Identity::installed(new);
            if a.app != b.app || a.team != b.team || a.keychain != b.keychain || a.groups != b.groups {
                return Err("Setup installed main identity changed. Nothing was uninstalled.".into());
            }
        }
        Ok(())
    }
    pub(crate) fn allows_candidate_extension(&self, id: &str, apps: &HashMap<String, Value>) -> bool {
        self.candidate_extensions && self.intent == plan::Intent::UpdateInstall
            && id != self.main && self.ids.contains(id)
            && installed(&self.apps, id, &self.main).is_none()
            && installed(apps, id, &self.main).is_none()
    }
    /// Configure Apple's registrations from observed data before requesting profiles.
    /// This does not authorize signing; apply() still checks each selected profile.
    pub(crate) fn validate_registration_team(&self, team: &str) -> Result<(), String> {
        for id in &self.ids {
            if let Some(value) = installed(&self.apps, id, &self.main) {
                if super::Identity::installed(value).team.as_deref() != Some(team) {
                    return Err("Update signing stopped [profile_team]: selected account differs from the installed team. Nothing was uninstalled.".into());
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
    pub(crate) fn is_update(&self) -> bool { self.intent == plan::Intent::UpdateInstall }
    pub(crate) fn apply(&self, id: &str, proposed: &Dictionary,
        selected: &Dictionary, team: &str) -> Result<Dictionary, String> {
        if !self.ids.contains(id) { return Err("Update signing stopped: bundle was not in the observed inventory.".into()); }
        let observed = plan::ObservedNode { bundle_id: id,
            installed: installed(&self.apps, id, &self.main), lookup_succeeded: true };
        let intent = if self.allows_candidate_extension(id, &self.apps) {
            let main_team = self.apps.get(&self.main).map(super::Identity::installed)
                .and_then(|i| i.team).ok_or("Setup installed main team is unknown.")?;
            if main_team != team { return Err("Selected extension profile team differs from installed main team.".into()); }
            plan::Intent::FreshInstall
        } else { self.intent };
        plan::plan(intent, &observed, id, false, proposed, selected, team)
            .map_err(|e| {
                let reason = observed.installed.map(super::Identity::installed).map(|old| {
                    if old.team.as_deref() != Some(team) || super::field(selected, super::TEAM).as_deref() != old.team.as_deref() { "profile_team" }
                    else if !old.app.as_ref().is_some_and(|v| selected.get(super::APP).is_some_and(|a| nested::authorized(&Value::String(v.clone()), a))) { "profile_app_identifier" }
                    else if !old.keychain.as_ref().is_some_and(|v| v.iter().all(|g| selected.get(super::KEYCHAIN).is_some_and(|a| nested::authorized(&Value::Array(vec![g.clone().into()]), a)))) { "profile_keychain_groups" }
                    else if !old.groups.as_ref().is_some_and(|v| v.iter().all(|g| selected.get(super::GROUPS).is_some_and(|a| nested::authorized(&Value::Array(vec![g.clone().into()]), a)))) { "profile_app_groups" }
                    else { "profile_other" }
                }).unwrap_or("profile_candidate");
                format!("{} [{}]", e.update_signing_message(), reason)
            })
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
    let mut nodes = nested::inventory(root, opts)?;
    let original = nodes.iter().find(|n| n.path == root).ok_or("Signed main bundle is unknown.")?.id.clone();
    if requested == "updateInstall" && !opts.bundle_id.is_empty() && opts.bundle_id != original {
        return Err("An in-place update cannot rename the installed bundle. Choose a separate fresh installation.".into());
    }
    let hint = if opts.bundle_id.is_empty() { original.clone() } else { opts.bundle_id.clone() };
    let mut client = tunnel.connect_installation_proxy(logger).await
        .map_err(|_| "Update signing stopped: actual installed metadata is unavailable. Nothing was changed.")?;
    // Setup must see all potential main targets. Filtering by the packaged hint
    // would turn an older installed identity into an accidental fresh install.
    let lookup_ids = if requested == "setupInstall45" { None } else {
        let mapping = nested::id_map(&nodes, &original, &hint)?;
        Some(nodes.iter().filter(|n| !n.framework).map(|n| mapping[&n.id].clone()).collect())
    };
    let apps = client.get_apps(Some("Any"), lookup_ids).await
        .map_err(|_| "Update signing stopped: actual installed metadata is unavailable. Nothing was changed.")?;
    let target = if requested == "setupInstall45" {
        super::setup_route45::discover(&hint, &apps)?
    } else { hint };
    let mapping = nested::id_map(&nodes, &original, &target)?;
    let ids: BTreeSet<String> = nodes.iter().filter(|n| !n.framework)
        .map(|n| mapping[&n.id].clone()).collect();
    let paths = nodes.iter().filter(|n| !n.framework).map(|n| {
        let path = n.path.strip_prefix(root)
            .map_err(|_| "Setup installation stopped: bundle path is outside the owned root.")?;
        Ok((path.to_path_buf(), mapping[&n.id].clone()))
    }).collect::<Result<BTreeMap<_, _>, String>>()?;
    let intent = if requested == "setupInstall45" {
        super::setup_route45::select(&target, &ids, Ok(&apps))?
    } else { intent.unwrap_or_else(|| if apps.contains_key(&target) {
        plan::Intent::UpdateInstall
    } else { plan::Intent::FreshInstall }) };
    // Decide update-vs-fresh BEFORE upstream certificate/profile registration.
    if intent == plan::Intent::UpdateInstall && !apps.contains_key(&target) {
        return Err("Update signing stopped: installed identity is unknown. An explicit update is not a fresh installation.".into());
    }
    if intent == plan::Intent::FreshInstall && apps.contains_key(&target) {
        return Err("Fresh installation stopped: this bundle is already installed. Choose an in-place update explicitly.".into());
    }
    // Rewrite only the disposable owned app, only after Lookup and policy pass,
    // and before any Apple registration/profile request. Reuse nested ref logic.
    if requested == "setupInstall45" && target != original {
        for node in &mut nodes { nested::rewrite(node, &mapping)?; }
    }
    Ok(Some(Snapshot { main: target.clone(), ids, paths, apps, intent, candidate_extensions: requested == "setupInstall45" }))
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
            ids: ids.iter().map(|id| id.to_string()).collect(), apps: HashMap::new(), intent, candidate_extensions: false };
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
        let make = |intent| Snapshot { paths: BTreeMap::new(), main: id.into(), ids: ids.clone(), apps: HashMap::new(), intent, candidate_extensions: false };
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
                apps: HashMap::new(), intent, candidate_extensions: false };
            let mut current = Snapshot { main: id.into(), ids: ids.clone(), paths,
                apps: HashMap::new(), intent, candidate_extensions: false };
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
                apps, intent: plan::Intent::UpdateInstall, candidate_extensions: false };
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
    #[test] fn no_inference_from_prefix_or_main_identity_for_unknown_extension() {
        let id = "com.example.app";
        let snapshot = Snapshot { paths: BTreeMap::new(), main: id.into(), ids: [id.into(), format!("{id}.extension")].into_iter().collect(),
            apps: [(id.into(), entry("OLD.com.example.app"))].into_iter().collect(), intent: plan::Intent::UpdateInstall, candidate_extensions: false };
        assert!(snapshot.apply("com.example.app.extension", &identity("OLD.com.example.app.extension", "TEAM"),
            &identity("OLD.*", "TEAM"), "TEAM").is_err());
        let missing_team = Snapshot { paths: BTreeMap::new(), main: id.into(), ids: [id.into()].into_iter().collect(),
            apps: [(id.into(), Value::Dictionary(Dictionary::new()))].into_iter().collect(), intent: plan::Intent::UpdateInstall, candidate_extensions: false };
        assert!(missing_team.apply(id, &identity("OLD.com.example.app", "TEAM"), &identity("OLD.*", "TEAM"), "TEAM").is_err());
    }

    #[test] fn setup_main_only_uses_candidate_profile_without_fabricating_installed_child() {
        let main = "com.alaa.mirsa.TEAM";
        let child = format!("{main}.widget");
        let mut old = entry(&format!("OLD.{main}"));
        old.as_dictionary_mut().unwrap().insert("CFBundleIdentifier".into(), main.into());
        let e = old.as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
        e.insert("keychain-access-groups".into(), Value::Array(vec![]));
        e.insert("com.apple.security.application-groups".into(), Value::Array(vec![]));
        let snapshot = Snapshot { paths: BTreeMap::new(), main: main.into(),
            ids: [main.into(), child.clone()].into_iter().collect(),
            apps: [(main.into(), old)].into_iter().collect(),
            intent: plan::Intent::UpdateInstall, candidate_extensions: true };
        let selected = identity(&format!("OLD.{child}"), "TEAM");
        assert!(snapshot.apply(&child, &selected, &selected, "TEAM").is_ok());
        assert!(snapshot.allows_candidate_extension(&child, &snapshot.apps));
        assert!(!snapshot.allows_candidate_extension(main, &snapshot.apps));
        assert!(!snapshot.allows_candidate_extension("com.foreign.widget", &snapshot.apps));
        assert!(snapshot.apply(&child, &selected, &selected, "OTHER").is_err());
        let mut excessive = selected.clone(); excessive.insert("ungranted-capability".into(), true.into());
        assert!(snapshot.apply(&child, &excessive, &selected, "TEAM").is_err());
        let mut apps = snapshot.apps.clone();
        assert!(snapshot.check_setup_lookup(main, &snapshot.ids, &snapshot.paths, &apps).is_ok());
        apps.get_mut(main).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap()
            .as_dictionary_mut().unwrap().insert("keychain-access-groups".into(), Value::Array(vec!["changed.group".into()]));
        assert!(snapshot.check_setup_lookup(main, &snapshot.ids, &snapshot.paths, &apps).is_err());
    }
    #[test] fn suffixed_lookup_identity_registers_exact_groups_before_profiles() {
        let main = "com.example.app.ABC123";
        let child = format!("{main}.widget");
        let mut old = entry(&format!("ABC123.{main}"));
        let e = old.as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap();
        e.insert("keychain-access-groups".into(), Value::Array(vec![format!("ABC123.{main}").into()]));
        e.insert("com.apple.security.application-groups".into(), Value::Array(vec!["group.historical.shared".into()]));
        let snapshot = Snapshot { main: main.into(), ids: [main.into(), child.clone()].into_iter().collect(),
            paths: BTreeMap::new(), apps: [(main.into(), old)].into_iter().collect(),
            intent: plan::Intent::UpdateInstall, candidate_extensions: true };
        assert!(snapshot.validate_registration_team("TEAM").is_ok());
        assert!(snapshot.validate_registration_team("OTHER").unwrap_err().contains("profile_team"));
        let groups = snapshot.registration_groups().unwrap();
        assert_eq!(groups[main], vec!["group.historical.shared"]);
        assert!(!groups.contains_key(&child)); // New child gets its own profile, no forged Lookup.
        let mut profile = identity(&format!("ABC123.{main}"), "TEAM");
        profile.insert("keychain-access-groups".into(), Value::Array(vec!["ABC123.*".into()]));
        profile.insert("com.apple.security.application-groups".into(), Value::Array(vec!["group.historical.shared".into()]));
        let signed = snapshot.apply(main, &profile, &profile, "TEAM").unwrap();
        assert_eq!(signed["application-identifier"].as_string(), Some(format!("ABC123.{main}").as_str()));
        profile.insert("application-identifier".into(), format!("ABC123.{main}.ABC123").into());
        let diagnostic = snapshot.apply(main, &profile, &profile, "TEAM").unwrap_err();
        assert!(diagnostic.contains("profile_app_identifier"));
        assert!(!diagnostic.contains(main));
        profile.insert("application-identifier".into(), format!("ABC123.{main}").into());
        profile.remove("keychain-access-groups");
        assert!(snapshot.apply(main, &profile, &profile, "TEAM").unwrap_err().contains("profile_keychain_groups"));
        let mut broken = snapshot;
        broken.apps.insert(main.into(), entry("ABC123.com.other.app"));
        assert!(broken.registration_groups().is_err());
    }
    #[test] fn fresh_snapshot_cannot_bypass_selected_profile_capabilities_or_groups() {
        let id = "com.example.app";
        let snapshot = Snapshot { paths: BTreeMap::new(), main: id.into(), ids: [id.into()].into_iter().collect(), apps: HashMap::new(), intent: plan::Intent::FreshInstall, candidate_extensions: false };
        let selected = identity("PREFIX.com.example.app", "TEAM");
        assert!(snapshot.apply(id, &selected, &selected, "TEAM").is_ok());
        for key in ["com.apple.developer.networking.multicast", "keychain-access-groups", "com.apple.security.application-groups"] {
            let mut proposed = selected.clone();
            proposed.insert(key.into(), if key == "com.apple.developer.networking.multicast" { true.into() }
                else { Value::Array(vec!["ungranted.private.group".into()]) });
            assert!(snapshot.apply(id, &proposed, &selected, "TEAM").is_err());
        }
    }

}
