//! Owner rule for an extension whose installed record is missing during an
//! update. Mirrors the a-Shell installer's `parent-only-unreported-extension-v1`
//! policy (vendor/mirsa_ashell/parent_compat.py in the .69 a-Shell payload):
//! an a-Shell-installed Mirsa (8.544.69) is reported by installation_proxy
//! Lookup as the parent app only, with no `PlugIns` entry for its Live Activity.
//!
//! The missing extension is admitted ONLY when:
//! - the Lookup itself succeeded;
//! - exactly one installed parent with the expected Mirsa id was observed;
//! - the parent's own metadata is complete and self-consistent
//!   (`application-identifier` == `TEAM.<parent id>`, team, keychain, app groups);
//! - the parent reports no extensions at all (returned metadata is never hidden);
//! - the parent's team equals the signing team (when known) and the
//!   extension's team (when the extension carries one);
//! - the extension's app groups (when known) equal the parent's app groups;
//! - the extension id is `<parent id>.<suffix>` and it lives directly in the
//!   parent's `PlugIns/*.appex`.
//!
//! Anything else keeps the pre-existing "Installed app identity metadata is
//! unknown" stop. Nothing is deleted or uninstalled here, no container path is
//! read, and an extension record that IS present is never replaced.
//! The admitted entry is a proposal derived from the parent's observed identity,
//! explicitly marked, never an installed observation of the extension.
use super::{identifier, installed, Identity, APP, GROUPS, KEYCHAIN, TEAM};
use plist::{Dictionary, Value};
use std::{collections::{BTreeSet, HashMap}, path::{Component, Path}};

pub(super) const POLICY: &str = "parent-only-unreported-extension-v1";
pub(super) const MARKER: &str = "MirsaParentOnlyPolicy";
const SOURCE: &str = "com.alaa.mirsa";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Refusal {
    ParentLookupFailed,
    ExtensionRecordPresent,
    ParentMissing,
    ParentNotUnique,
    ParentNotMirsa,
    ParentReportsExtensions,
    ParentIdentityUnreadable,
    TeamDiffers,
    AppGroupDiffers,
    ExtensionTeamDiffers,
    ExtensionNotNested,
    ExtensionOutsidePlugIns,
}

impl Refusal {
    /// Short fixed words only; no camel-case tokens for the Swift privacy boundary.
    pub(super) fn text(self) -> &'static str {
        match self {
            Self::ParentLookupFailed => "parent lookup failed",
            Self::ExtensionRecordPresent => "extension record is present",
            Self::ParentMissing => "parent app is not installed",
            Self::ParentNotUnique => "parent app is not unique",
            Self::ParentNotMirsa => "parent is not Mirsa",
            Self::ParentReportsExtensions => "parent reports other extensions",
            Self::ParentIdentityUnreadable => "parent identity is incomplete",
            Self::TeamDiffers => "team differs from the parent",
            Self::AppGroupDiffers => "app group differs from the parent",
            Self::ExtensionTeamDiffers => "extension team differs from the parent",
            Self::ExtensionNotNested => "extension id is not under the parent id",
            Self::ExtensionOutsidePlugIns => "extension is not in the parent PlugIns",
        }
    }
}

/// The extension as found inside the IPA (capture) or as signed (preflight).
pub(super) struct Candidate<'a> {
    pub id: &'a str,
    /// Bundle path relative to the parent .app root.
    pub relative_path: &'a Path,
    /// Team carried by the extension's own signature, when it has one.
    pub team: Option<&'a str>,
    /// App groups carried by the extension's own signature, when known.
    pub groups: Option<&'a BTreeSet<String>>,
}

fn mirsa_parent(id: &str) -> bool {
    id == SOURCE || id.strip_prefix(SOURCE).and_then(|s| s.strip_prefix('.'))
        .is_some_and(|t| t.len() == 10 && t.bytes().all(|b| b.is_ascii_alphanumeric()))
}

fn direct_plugin(path: &Path) -> bool {
    let parts = path.components().collect::<Vec<_>>();
    parts.len() == 2
        && matches!(parts[0], Component::Normal(p) if p == "PlugIns")
        && matches!(parts[1], Component::Normal(_))
        && path.extension().and_then(|e| e.to_str()) == Some("appex")
}

fn reported_id(v: &Value) -> Option<&str> {
    v.as_dictionary().and_then(|d| d.get("CFBundleIdentifier")).and_then(Value::as_string)
}

/// Pure decision. Returns the parent-derived proposed identity for the missing
/// extension, or the first refusal. Never mutates `apps`.
pub(super) fn admit(
    apps: &HashMap<String, Value>,
    lookup_succeeded: bool,
    parent_id: &str,
    signing_team: Option<&str>,
    ext: &Candidate<'_>,
) -> Result<Value, Refusal> {
    if !lookup_succeeded { return Err(Refusal::ParentLookupFailed); }
    if installed(apps, ext.id, parent_id).is_some() { return Err(Refusal::ExtensionRecordPresent); }
    let parent = apps.get(parent_id).ok_or(Refusal::ParentMissing)?;
    // Exactly one observed parent: the keyed entry, and no other entry (under
    // any key) claiming the same id. A keyed entry naming another id conflicts.
    if reported_id(parent).is_some_and(|id| id != parent_id) { return Err(Refusal::ParentNotUnique); }
    let claims = apps.iter().filter(|(k, v)| k.as_str() == parent_id || reported_id(v) == Some(parent_id)).count();
    if claims != 1 { return Err(Refusal::ParentNotUnique); }
    if !mirsa_parent(parent_id) { return Err(Refusal::ParentNotMirsa); }
    let meta = parent.as_dictionary().ok_or(Refusal::ParentIdentityUnreadable)?;
    match meta.get("PlugIns") {
        None => {}
        Some(Value::Dictionary(d)) if d.is_empty() => {}
        Some(Value::Array(a)) if a.is_empty() => {}
        Some(_) => return Err(Refusal::ParentReportsExtensions),
    }
    let old = Identity::installed(parent);
    let (Some(app), Some(team), Some(keychain), Some(groups)) =
        (old.app.as_deref(), old.team.as_deref(), old.keychain.as_ref(), old.groups.as_ref())
        else { return Err(Refusal::ParentIdentityUnreadable) };
    if app != format!("{team}.{parent_id}") || groups.is_empty() || keychain.is_empty() {
        return Err(Refusal::ParentIdentityUnreadable);
    }
    if signing_team.is_some_and(|t| t != team) { return Err(Refusal::TeamDiffers); }
    let tail = ext.id.strip_prefix(parent_id).and_then(|t| t.strip_prefix('.'));
    if !tail.is_some_and(|t| identifier(t).is_some() && t.split('.').all(|p| !p.is_empty()))
        || identifier(ext.id).is_none() {
        return Err(Refusal::ExtensionNotNested);
    }
    if !direct_plugin(ext.relative_path) { return Err(Refusal::ExtensionOutsidePlugIns); }
    if ext.team.is_some_and(|t| t != team) { return Err(Refusal::ExtensionTeamDiffers); }
    if ext.groups.is_some_and(|g| g != groups) { return Err(Refusal::AppGroupDiffers); }
    let mut e = Dictionary::new();
    e.insert(APP.into(), format!("{team}.{}", ext.id).into());
    e.insert(TEAM.into(), team.into());
    e.insert(KEYCHAIN.into(), Value::Array(keychain.iter().cloned().map(Value::String).collect()));
    e.insert(GROUPS.into(), Value::Array(groups.iter().cloned().map(Value::String).collect()));
    let mut entry = Dictionary::new();
    entry.insert("CFBundleIdentifier".into(), ext.id.into());
    entry.insert(MARKER.into(), POLICY.into());
    entry.insert("Entitlements".into(), e.into());
    Ok(Value::Dictionary(entry))
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;
    use std::path::PathBuf;
    pub(crate) const TEAMID: &str = "S72V3W2Y49";
    pub(crate) const PARENT: &str = "com.alaa.mirsa.S72V3W2Y49";
    pub(crate) const EXT: &str = "com.alaa.mirsa.S72V3W2Y49.liveactivity.S72V3W2Y49";
    pub(crate) const EXT_ASHELL: &str = "com.alaa.mirsa.S72V3W2Y49.liveactivity";
    pub(crate) const GROUP: &str = "group.com.alaa.mirsa.S72V3W2Y49";

    /// Exactly what installation_proxy reports for an a-Shell-installed .69:
    /// the parent with complete identity and NO `PlugIns` key.
    pub(crate) fn ashell_parent(team: &str, group: &str) -> Value {
        let mut e = Dictionary::new();
        e.insert(APP.into(), format!("{team}.{PARENT}").into());
        e.insert(TEAM.into(), team.into());
        e.insert(KEYCHAIN.into(), Value::Array(vec![format!("{team}.*").into()]));
        e.insert(GROUPS.into(), Value::Array(vec![group.into()]));
        e.insert("get-task-allow".into(), true.into());
        let mut d = Dictionary::new();
        d.insert("CFBundleIdentifier".into(), PARENT.into());
        d.insert("Path".into(), "/private/var/containers/Bundle/Application/X/Mirsa.app".into());
        d.insert("Entitlements".into(), e.into());
        Value::Dictionary(d)
    }
    pub(crate) fn ashell_apps() -> HashMap<String, Value> {
        HashMap::from([(PARENT.to_owned(), ashell_parent(TEAMID, GROUP))])
    }
    fn path() -> PathBuf { PathBuf::from("PlugIns/MirsaLiveActivity.appex") }
    fn cand<'a>(id: &'a str, p: &'a Path) -> Candidate<'a> {
        Candidate { id, relative_path: p, team: None, groups: None }
    }

    #[test] fn ashell_installed_parent_admits_nested_extension_with_parent_identity() {
        let p = path();
        for id in [EXT, EXT_ASHELL] {
            let v = admit(&ashell_apps(), true, PARENT, Some(TEAMID), &cand(id, &p)).unwrap();
            let i = Identity::installed(&v);
            assert_eq!(i.app.as_deref(), Some(format!("{TEAMID}.{id}").as_str()));
            assert_eq!(i.team.as_deref(), Some(TEAMID));
            assert_eq!(i.groups, Some(BTreeSet::from([GROUP.to_owned()])));
            assert_eq!(i.keychain, Some(BTreeSet::from([format!("{TEAMID}.*")])));
            assert_eq!(v.as_dictionary().unwrap()[MARKER].as_string(), Some(POLICY));
        }
        // Signed extension with the same team and app group is also admitted.
        let g = BTreeSet::from([GROUP.to_owned()]);
        let c = Candidate { id: EXT, relative_path: &p, team: Some(TEAMID), groups: Some(&g) };
        assert!(admit(&ashell_apps(), true, PARENT, Some(TEAMID), &c).is_ok());
        // An unknown signing team (capture time) defers to later strict checks.
        assert!(admit(&ashell_apps(), true, PARENT, None, &cand(EXT, &p)).is_ok());
    }
    #[test] fn parent_lookup_failed_blocks() {
        let p = path();
        assert_eq!(admit(&ashell_apps(), false, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentLookupFailed);
    }
    #[test] fn parent_missing_blocks() {
        let p = path();
        assert_eq!(admit(&HashMap::new(), true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentMissing);
        // Another Mirsa id installed is not the expected parent.
        let other = HashMap::from([("com.alaa.mirsa.ZZZZZ99999".to_owned(), ashell_parent(TEAMID, GROUP))]);
        assert_eq!(admit(&other, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentMissing);
    }
    #[test] fn duplicate_or_conflicting_parent_blocks() {
        let p = path();
        let mut apps = ashell_apps();
        apps.insert("com.alaa.mirsa.S72V3W2Y49.copy".into(), ashell_parent(TEAMID, GROUP));
        assert_eq!(admit(&apps, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentNotUnique);
        let mut apps = ashell_apps();
        apps.get_mut(PARENT).unwrap().as_dictionary_mut().unwrap()
            .insert("CFBundleIdentifier".into(), "com.alaa.mirsa".into());
        assert_eq!(admit(&apps, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentNotUnique);
    }
    #[test] fn non_mirsa_parent_blocks() {
        let p = PathBuf::from("PlugIns/Share.appex");
        let mut parent = ashell_parent(TEAMID, GROUP);
        let d = parent.as_dictionary_mut().unwrap();
        d.insert("CFBundleIdentifier".into(), "com.example.app".into());
        d.get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap()
            .insert(APP.into(), format!("{TEAMID}.com.example.app").into());
        let apps = HashMap::from([("com.example.app".to_owned(), parent)]);
        assert_eq!(admit(&apps, true, "com.example.app", Some(TEAMID), &cand("com.example.app.share", &p)).unwrap_err(), Refusal::ParentNotMirsa);
    }
    #[test] fn team_differs_blocks() {
        let p = path();
        assert_eq!(admit(&ashell_apps(), true, PARENT, Some("ZZZZZ99999"), &cand(EXT, &p)).unwrap_err(), Refusal::TeamDiffers);
        // Parent application-identifier prefix not its own team: incomplete/conflicting.
        let mut apps = ashell_apps();
        apps.get_mut(PARENT).unwrap().as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap()
            .as_dictionary_mut().unwrap().insert(APP.into(), format!("OTHERTEAM1.{PARENT}").into());
        assert_eq!(admit(&apps, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentIdentityUnreadable);
        // Conflicting root TeamIdentifier makes the team unknown, never inferred.
        let mut apps = ashell_apps();
        apps.get_mut(PARENT).unwrap().as_dictionary_mut().unwrap().insert("TeamIdentifier".into(), "ZZZZZ99999".into());
        assert_eq!(admit(&apps, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentIdentityUnreadable);
    }
    #[test] fn app_group_differs_blocks() {
        let p = path();
        let g = BTreeSet::from(["group.com.alaa.mirsa.OTHER".to_owned()]);
        let c = Candidate { id: EXT, relative_path: &p, team: Some(TEAMID), groups: Some(&g) };
        assert_eq!(admit(&ashell_apps(), true, PARENT, Some(TEAMID), &c).unwrap_err(), Refusal::AppGroupDiffers);
        let none = BTreeSet::new();
        let c = Candidate { id: EXT, relative_path: &p, team: Some(TEAMID), groups: Some(&none) };
        assert_eq!(admit(&ashell_apps(), true, PARENT, Some(TEAMID), &c).unwrap_err(), Refusal::AppGroupDiffers);
        // Parent without an app group is incomplete, never filled in.
        let apps = HashMap::from([(PARENT.to_owned(), {
            let mut v = ashell_parent(TEAMID, GROUP);
            v.as_dictionary_mut().unwrap().get_mut("Entitlements").unwrap().as_dictionary_mut().unwrap()
                .insert(GROUPS.into(), Value::Array(vec![]));
            v })]);
        assert_eq!(admit(&apps, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentIdentityUnreadable);
    }
    #[test] fn extension_from_another_team_blocks() {
        let p = path();
        let c = Candidate { id: EXT, relative_path: &p, team: Some("ZZZZZ99999"), groups: None };
        assert_eq!(admit(&ashell_apps(), true, PARENT, Some(TEAMID), &c).unwrap_err(), Refusal::ExtensionTeamDiffers);
    }
    #[test] fn extension_not_nested_or_wrong_prefix_blocks() {
        let p = path();
        for id in ["com.alaa.mirsa.liveactivity", "com.alaa.mirsa.S72V3W2Y49liveactivity",
                   "com.other.S72V3W2Y49.liveactivity", "com.alaa.mirsa.S72V3W2Y49."] {
            assert_eq!(admit(&ashell_apps(), true, PARENT, Some(TEAMID), &cand(id, &p)).unwrap_err(),
                Refusal::ExtensionNotNested, "{id}");
        }
        // The parent's own id as an "extension" is blocked too: its existing
        // record wins before any nesting decision, exactly as before the rule.
        assert_eq!(admit(&ashell_apps(), true, PARENT, Some(TEAMID), &cand(PARENT, &p)).unwrap_err(),
            Refusal::ExtensionRecordPresent);
    }
    #[test] fn extension_outside_plugins_blocks() {
        for rel in ["MirsaLiveActivity.appex", "Frameworks/MirsaLiveActivity.appex",
                    "PlugIns/Deep/MirsaLiveActivity.appex", "PlugIns/MirsaLiveActivity.app",
                    "Watch/MirsaLiveActivity.appex", "PlugIns/../MirsaLiveActivity.appex"] {
            let p = PathBuf::from(rel);
            assert_eq!(admit(&ashell_apps(), true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(),
                Refusal::ExtensionOutsidePlugIns, "{rel}");
        }
    }
    #[test] fn returned_extension_metadata_is_never_hidden_by_the_policy() {
        let p = path();
        // Extension listed under the parent: strict path as before.
        let mut apps = ashell_apps();
        let mut plugins = Dictionary::new();
        plugins.insert(EXT.into(), Value::Dictionary(Dictionary::new()));
        apps.get_mut(PARENT).unwrap().as_dictionary_mut().unwrap().insert("PlugIns".into(), plugins.into());
        assert_eq!(admit(&apps, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ExtensionRecordPresent);
        // Parent reports a different extension: conflict, keep blocking.
        let mut apps = ashell_apps();
        let mut plugins = Dictionary::new();
        plugins.insert("com.alaa.mirsa.S72V3W2Y49.other".into(), Value::Dictionary(Dictionary::new()));
        apps.get_mut(PARENT).unwrap().as_dictionary_mut().unwrap().insert("PlugIns".into(), plugins.into());
        assert_eq!(admit(&apps, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ParentReportsExtensions);
        // Top-level extension record present: strict path as before.
        let mut apps = ashell_apps();
        apps.insert(EXT.into(), Value::Dictionary(Dictionary::new()));
        assert_eq!(admit(&apps, true, PARENT, Some(TEAMID), &cand(EXT, &p)).unwrap_err(), Refusal::ExtensionRecordPresent);
    }
    #[test] fn refusal_text_survives_privacy_boundary() {
        for r in [Refusal::ParentLookupFailed, Refusal::ExtensionRecordPresent, Refusal::ParentMissing,
                  Refusal::ParentNotUnique, Refusal::ParentNotMirsa, Refusal::ParentReportsExtensions,
                  Refusal::ParentIdentityUnreadable, Refusal::TeamDiffers, Refusal::AppGroupDiffers,
                  Refusal::ExtensionTeamDiffers, Refusal::ExtensionNotNested, Refusal::ExtensionOutsidePlugIns] {
            for token in r.text().split(' ') { assert!(token.len() < 24); }
        }
    }
}
