//! Read-only, fail-closed identity preflight on the owned FINAL signed snapshot.
//! A match is observed metadata, not a promise of OS acceptance or data access.
//! No identity is rewritten here. Profile grants are checked, never invented.
#[path = "install_identity_plan.rs"]
pub(super) mod plan;
#[path = "install_signing_snapshot.rs"]
pub(crate) mod signing;
#[path = "fresh_registration51.rs"]
mod fresh_registration51;
#[path = "setup_install_route45.rs"]
mod setup_route45;
#[path = "install_receipt66.rs"]
pub(crate) mod receipts;
#[path = "install_parent_only71.rs"]
mod parent_only;
use super::nested;
use crate::exploit::{AppDeviceTunnel, Logger};
use plist::{Dictionary, Value};
use std::{collections::{BTreeSet, HashMap}, path::{Path, PathBuf}};

const APP: &str = "application-identifier";
const TEAM: &str = "com.apple.developer.team-identifier";
const KEYCHAIN: &str = "keychain-access-groups";
const GROUPS: &str = "com.apple.security.application-groups";
const UNKNOWN: &str = "unknown";

fn identifier(s: &str) -> Option<String> {
    (!s.is_empty() && s.len() <= 200 && s.bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-')))
        .then(|| s.to_owned())
}
fn field(d: &Dictionary, key: &str) -> Option<String> {
    d.get(key)?.as_string().and_then(identifier)
}
/// Keychain access groups may legitimately be the free-provisioning team
/// wildcard `TEAMID.*` (exactly what an installed Mirsa 8.544.44 carries).
/// Only a single trailing `.*` after a strict identifier is accepted; the
/// wildcard is preserved verbatim, never expanded or invented.
fn access_group(s: &str) -> Option<String> {
    match s.strip_suffix(".*") {
        Some(prefix) if !prefix.is_empty() && s.len() <= 200
            && prefix.bytes().all(|b| b.is_ascii_alphanumeric()) => Some(s.to_owned()),
        Some(_) => None,
        None => identifier(s),
    }
}
fn groups(d: &Dictionary, key: &str) -> Option<BTreeSet<String>> {
    // Application groups stay strict; only keychain groups accept `PREFIX.*`.
    let parse: fn(&str) -> Option<String> = if key == KEYCHAIN { access_group } else { identifier };
    match d.get(key) {
        None => Some(BTreeSet::new()),
        Some(Value::Array(a)) if a.len() <= 256 =>
            a.iter().map(|v| v.as_string().and_then(parse)).collect(),
        _ => None,
    }
}
/// Bounded, user-readable rendering of an observed identity value. Values are
/// identifiers (bundle, team, groups), never credentials; anything outside the
/// identifier alphabet is dropped so no free text can ride along.
fn shown(value: Option<&str>) -> String {
    match value {
        None => "unknown".into(),
        Some(v) => {
            let clean: String = v.chars().filter(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '*')).take(120).collect();
            if clean.is_empty() { "unknown".into() } else { clean }
        }
    }
}
fn shown_set(value: Option<&BTreeSet<String>>) -> String {
    match value {
        None => "unreadable".into(),
        Some(s) if s.is_empty() => "none".into(),
        Some(s) => s.iter().take(8).map(|v| shown(Some(v))).collect::<Vec<_>>().join(" + "),
    }
}
/// Human wording for preflight reason codes (no long camel-case tokens, which
/// the Swift privacy boundary would replace with an opaque marker).
fn reason_text(reason: &str) -> &'static str {
    match reason {
        "identityMismatch" => "app identity or team differs from the installed app",
        "identityMetadataMissing" => "installed or signed identity metadata is missing",
        "dataAccessGroupsChanged" => "keychain or app groups differ from the installed app",
        "dataAccessGroupsUnknown" => "keychain or app groups are unreadable",
        "extensionMetadataMissing" => "an extension is not installed with this identity",
        "signedMetadataMissing" | "signedEntitlementsUnknown" | "signedExecutableUnknown" =>
            "the signed build has unreadable identity metadata",
        "signedProfileUnknown" | "signedProfileDoesNotAuthorizeIdentity" =>
            "the signing profile does not allow the installed identity",
        "lookupUnavailable" => "installed app metadata could not be read",
        _ => "identity metadata is unknown",
    }
}
#[derive(Clone, Default, Debug)]
struct Identity {
    app: Option<String>,
    team: Option<String>,
    keychain: Option<BTreeSet<String>>,
    groups: Option<BTreeSet<String>>,
}
impl Identity {
    fn entitlements(e: &Dictionary) -> Self {
        Self { app: field(e, APP), team: field(e, TEAM),
            keychain: groups(e, KEYCHAIN), groups: groups(e, GROUPS) }
    }
    fn installed(v: &Value) -> Self {
        let Some(d) = v.as_dictionary() else { return Self::default() };
        let e = d.get("Entitlements").and_then(Value::as_dictionary);
        let mut i = e.map(Self::entitlements).unwrap_or_default();
        // Only explicit OS metadata. Never infer team from app prefix, profile,
        // container paths, bundle ID, or keychain/application group names.
        let root_app = field(d, "ApplicationIdentifier");
        let root_team = field(d, "TeamIdentifier").or_else(||
            d.get("TeamIdentifier").and_then(Value::as_array)
                .filter(|a| a.len() == 1).and_then(|a| a[0].as_string()).and_then(identifier));
        i.app = corroborate(i.app, root_app);
        i.team = corroborate(i.team, root_team);
        i
    }
}
fn corroborate(a: Option<String>, b: Option<String>) -> Option<String> {
    match (a, b) {
        (Some(a), Some(b)) if a != b => None,
        (Some(a), _) | (_, Some(a)) => Some(a),
        _ => None,
    }
}
fn group_status(a: &Option<BTreeSet<String>>, b: &Option<BTreeSet<String>>) -> &'static str {
    match (a, b) { (Some(a), Some(b)) if a == b => "unchanged",
        (Some(_), Some(_)) => "changed", _ => "unknown" }
}
#[derive(Debug, PartialEq)]
enum Decision { NewInstall, ObservedMatch, StopMismatch, StopUnknown }
impl Decision {
    fn label(&self) -> &'static str { match self {
        Self::NewInstall => "newInstall", Self::ObservedMatch => "observedMatch",
        Self::StopMismatch => "stopMismatch", Self::StopUnknown => "stopUnknown",
    }}
}
fn compare(old: Option<&Identity>, new: &Identity, existing_main: bool) -> (Decision, &'static str) {
    let Some(old) = old else {
        return if existing_main { (Decision::StopUnknown, "extensionMetadataMissing") }
            else if new.app.is_some() && new.team.is_some() {
                (Decision::NewInstall, "notInstalled")
            } else { (Decision::StopUnknown, "signedMetadataMissing") };
    };
    // A known conflict wins even if the other field is unavailable.
    if [&old.app, &old.team].into_iter().zip([&new.app, &new.team])
        .any(|(a,b)| matches!((a,b), (Some(a),Some(b)) if a != b)) {
        return (Decision::StopMismatch, "identityMismatch");
    }
    if old.app.is_none() || old.team.is_none() || new.app.is_none() || new.team.is_none() {
        return (Decision::StopUnknown, "identityMetadataMissing");
    }
    match (group_status(&old.keychain, &new.keychain), group_status(&old.groups, &new.groups)) {
        ("changed", _) | (_, "changed") => (Decision::StopMismatch, "dataAccessGroupsChanged"),
        ("unknown", _) | (_, "unknown") => (Decision::StopUnknown, "dataAccessGroupsUnknown"),
        _ => (Decision::ObservedMatch, "identityAndGroupsObserved"),
    }
}
fn envelope(id: &str, old: Option<&Identity>, new: &Identity, decision: &Decision, reason: &str) -> String {
    let missing = Identity::default();
    let old = old.unwrap_or(&missing);
    format!("MIRSA_IDENTITY43|{}", serde_json::json!({
        "bundleIdentity": identifier(id).as_deref().unwrap_or(UNKNOWN),
        "oldAppIdentity": old.app.as_deref().unwrap_or(UNKNOWN),
        "newAppIdentity": new.app.as_deref().unwrap_or(UNKNOWN),
        "oldSigningTeam": old.team.as_deref().unwrap_or(UNKNOWN),
        "newSigningTeam": new.team.as_deref().unwrap_or(UNKNOWN),
        "decision": decision.label(), "reason": reason,
        "keychainGroups": group_status(&old.keychain, &new.keychain),
        "applicationGroups": group_status(&old.groups, &new.groups),
    }))
}
struct Signed { id: String, relative_path: PathBuf, identity: Identity }
fn authorized(id: &str, e: &Dictionary, allowed: &Dictionary, profile_team: &str) -> bool {
    let i = Identity::entitlements(e);
    i.app.as_deref().and_then(|a| a.split_once('.')).is_some_and(|(prefix, suffix)|
        nested::valid_id(prefix) && suffix == id)
        && i.team.as_deref() == Some(profile_team)
        && field(allowed, TEAM).as_deref() == Some(profile_team)
        && e.iter().all(|(k,v)| allowed.get(k).is_some_and(|a|
            nested::authorized(v,a)
                || (k == "get-task-allow" && *v == Value::Boolean(false) && *a == Value::Boolean(true))))
        && i.keychain.is_some() && i.groups.is_some()
}
fn read_profile_checked(path: &Path) -> Result<apple_codesign_quick::ProvisioningProfile, &'static str> {
    let meta = std::fs::symlink_metadata(path).map_err(|_| "signedProfileUnknown")?;
    if !meta.is_file() || meta.file_type().is_symlink() || meta.len() > 2 * 1024 * 1024 {
        return Err("signedProfileUnknown");
    }
    let bytes = std::fs::read(path).map_err(|_| "signedProfileUnknown")?;
    apple_codesign_quick::ProvisioningProfile::parse(&bytes).map_err(|_| "signedProfileUnknown")
}
fn signed_identity_for_node(root: &Path, node: &nested::Node) -> Result<(Signed, apple_codesign_quick::ProvisioningProfile, Dictionary), &'static str> {
    let executable = node.executable().map_err(|_| "signedExecutableUnknown")?;
    let e = nested::read_entitlements_from_path(&executable).map_err(|_| "signedEntitlementsUnknown")?;
    let profile = read_profile_checked(&node.path.join("embedded.mobileprovision"))?;
    if !authorized(&node.id, &e, profile.entitlements(), profile.team_id()) {
        return Err("signedProfileDoesNotAuthorizeIdentity");
    }
    let identity = Identity::entitlements(&e);
    if identity.app.is_none() || identity.team.is_none() {
        return Err("signedMetadataMissing");
    }
    let relative_path = node.path.strip_prefix(root)
        .map_err(|_| "signedInventoryUnknown")?.to_path_buf();
    Ok((Signed { id: node.id.clone(), relative_path, identity }, profile, e))
}
fn signed_identities(root: &Path) -> Result<Vec<Signed>, &'static str> {
    let nodes = nested::inventory(root, &super::Options::default())
        .map_err(|_| "signedInventoryUnknown")?;
    let mut result = Vec::new();
    for node in nodes.into_iter().filter(|n| !n.framework) {
        let (signed, _, _) = signed_identity_for_node(root, &node)?;
        result.push(signed);
    }
    if result.is_empty() { return Err("signedInventoryUnknown"); }
    // Inventory is root-first today, but never make identity decisions from
    // that incidental ordering. Resolve the containing app explicitly.
    let root_info = Value::from_file(root.join("Info.plist")).map_err(|_| "signedInventoryUnknown")?;
    let root_id = root_info.as_dictionary().and_then(|d| d.get("CFBundleIdentifier"))
        .and_then(Value::as_string).ok_or("signedInventoryUnknown")?;
    root_first(&mut result, root_id)?;
    Ok(result)
}
fn root_first(result: &mut [Signed], root_id: &str) -> Result<(), &'static str> {
    let index = result.iter().position(|s| s.id == root_id).ok_or("signedInventoryUnknown")?;
    result.swap(0, index);
    Ok(())
}
fn installed<'a>(apps: &'a HashMap<String, Value>, id: &str, main: &str) -> Option<&'a Value> {
    if let Some(v) = apps.get(id) { return Some(v); }
    // Some OS versions include extensions only under their containing app.
    let plugins = apps.get(main)?.as_dictionary()?.get("PlugIns")?;
    match plugins {
        Value::Dictionary(d) => d.get(id),
        Value::Array(a) => a.iter().find(|v| v.as_dictionary()
            .and_then(|d| d.get("CFBundleIdentifier")).and_then(Value::as_string) == Some(id)),
        _ => None,
    }
}
/// Only native self-renewal may fill an OS-omitted extension entry. The trust
/// root is the executing binary's installed bundle, never the mutable signing
/// copy, a downloaded IPA, a caller-supplied path or a profile's broad grants.
fn recover_self_extensions(root: &Path, apps: &mut HashMap<String, Value>) -> Result<(), String> {
    let fail = |reason: &str| format!("Self renewal stopped to preserve existing data: {reason}. Nothing was uninstalled.");
    if !cfg!(target_os = "ios") {
        return Err(fail("the executing installed bundle is unavailable"));
    }
    let executable = std::env::current_exe().and_then(std::fs::canonicalize)
        .map_err(|_| fail("the executing installed bundle is unavailable"))?;
    let running = executable.parent().filter(|p| p.extension().and_then(|s| s.to_str()) == Some("app"))
        .ok_or_else(|| fail("the executing installed bundle is unavailable"))?;
    recover_self_extensions_for_running(root, running, Some(&executable), apps)
}
fn recover_self_extensions_for_running(
    root: &Path,
    running: &Path,
    running_exe: Option<&Path>,
    apps: &mut HashMap<String, Value>,
) -> Result<(), String> {
    let fail = |reason: &str| format!("Self renewal stopped to preserve existing data: {reason}. Nothing was uninstalled.");
    let running_nodes = nested::inventory_bundles(running, &super::Options::default())
        .map_err(|_| fail("the installed bundle inventory is unreadable"))?;
    let running_main = running_nodes.iter().find(|n| n.path == running)
        .ok_or_else(|| fail("the installed main bundle is unknown"))?;
    if let Some(exe) = running_exe {
        if running_main.executable().and_then(|p| std::fs::canonicalize(p).map_err(|e| e.to_string()))
            .map_err(|_| fail("the installed executable is unknown"))? != exe {
            return Err(fail("the installed executable differs"));
        }
    }
    let candidates = nested::inventory_bundles(root, &super::Options::default())
        .map_err(|_| fail("the renewal inventory is unreadable"))?;
    let candidate_paths = candidates.iter().filter(|n| !n.framework).map(|n| {
        let path = n.path.strip_prefix(root).map_err(|_| fail("the renewal bundle path differs"))?;
        Ok((path.to_path_buf(), n.id.clone()))
    }).collect::<Result<std::collections::BTreeMap<_, _>, String>>()?;
    let running_paths = running_nodes.iter().filter(|n| !n.framework).map(|n| {
        let path = n.path.strip_prefix(running).map_err(|_| fail("the installed bundle path differs"))?;
        Ok((path.to_path_buf(), n.id.clone()))
    }).collect::<Result<std::collections::BTreeMap<_, _>, String>>()?;
    if candidate_paths != running_paths || candidates.iter().find(|n| n.path == root)
        .map(|n| n.id.as_str()) != Some(running_main.id.as_str()) {
        return Err(fail("the renewal bundle IDs or nested locations differ from the executing app"));
    }
    let (main_signed, main_profile, _) = signed_identity_for_node(running, running_main)
        .map_err(|code| fail(&format!("the installed signed identity is unreadable or unauthorized (main {code})")))?;
    let main = &main_signed.id;
    let main_prefix = main_signed.identity.app.as_deref()
        .and_then(|a| a.split_once('.')).map(|(p, _)| p)
        .ok_or_else(|| fail("the installed main prefix is unknown"))?;
    let main_metadata = apps.get(main).ok_or_else(|| fail("the installed main app was not observed on the paired device"))?;
    let old_main = Identity::installed(main_metadata);
    if compare(Some(&old_main), &main_signed.identity, true).0 != Decision::ObservedMatch {
        return Err(fail("the paired device main identity or data access groups differ or are unknown"));
    }
    // Validate the entire observation before adding anything. Existing Lookup
    // entries win, including conflicts/unreadable entries. Only absent direct
    // PlugIns/*.appex metadata can be recovered, never unrelated apps or nodes.
    let mut missing = Vec::new();
    for ext_node in running_nodes.iter().filter(|n| !n.framework && n.path != running) {
        let ext_rel = ext_node.path.strip_prefix(running)
            .map_err(|_| fail("the extension path is outside the installed app"))?.to_path_buf();
        let ext_signed = match signed_identity_for_node(running, ext_node) {
            Ok((signed, _, _)) => signed,
            Err(code @ ("signedProfileUnknown" | "signedProfileDoesNotAuthorizeIdentity")) => {
                // External/a-Shell ReuseMain installs may sign an own PlugIns/*.appex child with
                // the main profile or without a separate profile. Verify its executable signature,
                // team, and groups strictly against the authenticated main app before accepting.
                let components = ext_rel.components().collect::<Vec<_>>();
                let is_child_appex = components.len() == 2
                    && components[0].as_os_str() == "PlugIns"
                    && ext_rel.extension().and_then(|v| v.to_str()) == Some("appex")
                    && ext_node.id.starts_with(&format!("{main}."));
                if !is_child_appex {
                    return Err(fail(&format!("the installed signed identity is unreadable or unauthorized ({code})")));
                }
                let exe = ext_node.executable().map_err(|_| fail("the extension executable is unknown"))?;
                let ext_e = nested::read_entitlements_from_path(&exe)
                    .map_err(|_| fail("the installed signed identity is unreadable or unauthorized (signedEntitlementsUnknown)"))?;
                let ext_prof = match std::fs::symlink_metadata(ext_node.path.join("embedded.mobileprovision")) {
                    Ok(_) => read_profile_checked(&ext_node.path.join("embedded.mobileprovision"))
                        .map_err(|c| fail(&format!("the installed signed identity is unreadable or unauthorized ({c})")))?,
                    Err(_) => main_profile.clone(),
                };
                let ext_identity = Identity::entitlements(&ext_e);
                let reuse_app_matches = ext_identity.app.as_deref().and_then(|a| a.split_once('.'))
                    .is_some_and(|(p, s)| p == main_prefix && (s == ext_node.id || s == main));
                let rest_authorized = ext_e.iter().all(|(k, v)| {
                    k == APP || ext_prof.entitlements().get(k).is_some_and(|a|
                        nested::authorized(v, a)
                            || (k == "get-task-allow" && *v == Value::Boolean(false) && *a == Value::Boolean(true)))
                });
                let groups_subset = match (&ext_identity.groups, &main_signed.identity.groups) {
                    (Some(eg), Some(mg)) => eg.is_subset(mg),
                    _ => false,
                };
                if ext_identity.team.as_deref() != old_main.team.as_deref()
                    || Some(ext_prof.team_id()) != old_main.team.as_deref()
                    || field(ext_prof.entitlements(), TEAM).as_deref() != old_main.team.as_deref()
                    || ext_identity.keychain.is_none()
                    || !reuse_app_matches || !rest_authorized || !groups_subset {
                    return Err(fail(&format!("the installed signed identity is unreadable or unauthorized ({code})")));
                }
                let recovered = Identity {
                    app: Some(format!("{main_prefix}.{}", ext_node.id)),
                    team: old_main.team.clone(),
                    keychain: ext_identity.keychain,
                    groups: ext_identity.groups,
                };
                Signed { id: ext_node.id.clone(), relative_path: ext_rel.clone(), identity: recovered }
            }
            Err(code) => {
                return Err(fail(&format!("the installed signed identity is unreadable or unauthorized ({code})")));
            }
        };
        let mut entries = Vec::new();
        if let Some(value) = apps.get(&ext_signed.id) { entries.push(value); }
        if let Some(plugins) = apps.get(main).and_then(Value::as_dictionary).and_then(|d| d.get("PlugIns")) {
            match plugins {
                Value::Dictionary(d) => { if let Some(value) = d.get(&ext_signed.id) { entries.push(value); } }
                Value::Array(a) => entries.extend(a.iter().filter(|v| v.as_dictionary()
                    .and_then(|d| d.get("CFBundleIdentifier")).and_then(Value::as_string) == Some(ext_signed.id.as_str()))),
                _ => return Err(fail("observed extension inventory is unreadable")),
            }
        }
        for value in &entries {
            let old = Identity::installed(value);
            let reported_id = value.as_dictionary().and_then(|d| d.get("CFBundleIdentifier"));
            if reported_id.is_some_and(|id| id.as_string() != Some(ext_signed.id.as_str()))
                || compare(Some(&old), &ext_signed.identity, true).0 != Decision::ObservedMatch {
                return Err(fail("observed extension identity or data access groups differ or are unknown"));
            }
        }
        if entries.is_empty() {
            let components = ext_signed.relative_path.components().collect::<Vec<_>>();
            if components.len() != 2 || components[0].as_os_str() != "PlugIns"
                || ext_signed.relative_path.extension().and_then(|v| v.to_str()) != Some("appex") {
                return Err(fail("missing metadata is not an own PlugIns extension"));
            }
            let mut e = Dictionary::new();
            e.insert(APP.into(), ext_signed.identity.app.clone().ok_or_else(|| fail("the extension app identity is unknown"))?.into());
            e.insert(TEAM.into(), ext_signed.identity.team.clone().ok_or_else(|| fail("the extension team is unknown"))?.into());
            for (key, groups) in [(KEYCHAIN, &ext_signed.identity.keychain), (GROUPS, &ext_signed.identity.groups)] {
                let groups = groups.as_ref().ok_or_else(|| fail("the extension data access groups are unknown"))?;
                // Explicit empty arrays retain the observed absence of groups.
                e.insert(key.into(), Value::Array(groups.iter().cloned().map(Value::String).collect()));
            }
            let mut entry = Dictionary::new();
            entry.insert("CFBundleIdentifier".into(), ext_signed.id.clone().into());
            entry.insert("Entitlements".into(), e.into());
            missing.push((ext_signed.id.clone(), Value::Dictionary(entry)));
        }
    }
    for (id, value) in missing { apps.insert(id, value); }
    Ok(())
}
/// Owner rule (a-Shell parity): a Mirsa extension whose record Lookup omitted
/// for an a-Shell-installed parent is compared against the parent's observed
/// identity. Decisions use the raw Lookup only; existing records always win.
fn admit_parent_only(signed: &[Signed], apps: &mut HashMap<String, Value>, logger: &Logger) {
    let Some(main) = signed.first() else { return };
    let mut admitted = Vec::new();
    for s in signed.iter().skip(1) {
        if installed(apps, &s.id, &main.id).is_some() { continue; }
        let candidate = parent_only::Candidate { id: &s.id, relative_path: &s.relative_path,
            team: s.identity.team.as_deref(), groups: s.identity.groups.as_ref() };
        match parent_only::admit(apps, true, &main.id, main.identity.team.as_deref(), &candidate) {
            Ok(value) => admitted.push((s.id.clone(), value)),
            Err(r) => logger.log(format!("parent-only extension rule refused for {}: {}", shown(Some(&s.id)), r.text())),
        }
    }
    for (id, value) in admitted {
        logger.log(format!("parent-only extension rule: {} checked against its installed parent", shown(Some(&id))));
        apps.insert(id, value);
    }
}
fn stop(logger: &Logger, reason: &'static str) -> String {
    logger.log(envelope(UNKNOWN, None, &Identity::default(), &Decision::StopUnknown, reason));
    "Installation stopped to preserve existing data. Identity metadata is unknown or not authorized. A decision is needed; nothing was uninstalled.".to_owned()
}
/// Which field differs, installed value versus the value this update would sign.
fn preflight_detail(id: &str, old: Option<&Identity>, new: &Identity, reason: &str) -> String {
    let base = format!("Bundle {} stopped because {}.", shown(Some(id)), reason_text(reason));
    let Some(old) = old else { return base };
    let mut diffs = Vec::new();
    if old.app != new.app { diffs.push(format!("app identity installed {} vs update {}", shown(old.app.as_deref()), shown(new.app.as_deref()))); }
    if old.team != new.team { diffs.push(format!("team installed {} vs update {}", shown(old.team.as_deref()), shown(new.team.as_deref()))); }
    if old.keychain != new.keychain || old.keychain.is_none() {
        diffs.push(format!("keychain groups installed {} vs update {}", shown_set(old.keychain.as_ref()), shown_set(new.keychain.as_ref())));
    }
    if old.groups != new.groups || old.groups.is_none() {
        diffs.push(format!("app groups installed {} vs update {}", shown_set(old.groups.as_ref()), shown_set(new.groups.as_ref())));
    }
    if diffs.is_empty() { base } else { format!("{base} Differs ({}).", diffs.join("; ")) }
}
pub(crate) async fn preflight(root: &Path, tunnel: &mut AppDeviceTunnel, logger: &Logger) -> Result<(), String> {
    preflight_with_setup(root, tunnel, logger, None, false).await
}
pub(crate) async fn preflight_setup(root: &Path, tunnel: &mut AppDeviceTunnel, logger: &Logger,
    expected: &signing::Snapshot) -> Result<(), String> {
    preflight_with_setup(root, tunnel, logger, Some(expected), false).await
}
// Called only after the installed-running-bundle identity preflight succeeds.
// Collect every non-framework profile, including extensions. Fail closed before
// any misagent mutation when a node/team/expiry is outside this Mirsa renewal.
pub(crate) fn self_renew_profiles(root: &Path, team: &str) -> Result<Vec<Vec<u8>>, String> {
    let nodes = signed_identities(root).map_err(|r| r.to_owned())?;
    let main = nodes[0].id.clone();
    let expected = format!("com.alaa.mirsa.{team}");
    if main != "com.alaa.mirsa" && main != expected {
        return Err("Profile-only renewal is restricted to Mirsa itself.".into());
    }
    let prefix = format!("{main}.");
    let now = std::time::SystemTime::now();
    let mut profiles = Vec::new();
    for node in nodes {
        if (node.id != main && !node.id.starts_with(&prefix)) || node.identity.team.as_deref() != Some(team) {
            return Err("Self-renewal profile identity or team differs.".into());
        }
        let path = root.join(&node.relative_path).join("embedded.mobileprovision");
        let profile = read_profile_checked(&path).map_err(str::to_owned)?;
        let expiry = profile.plist().get("ExpirationDate").and_then(Value::as_date)
            .map(std::time::SystemTime::from);
        if !expiry.is_some_and(|date| date > now) {
            return Err("Self-renewal profile is expired or missing its expiry.".into());
        }
        profiles.push(std::fs::read(path).map_err(|e| format!("Read renewal profile: {e}"))?);
    }
    Ok(profiles)
}

pub(crate) async fn preflight_self_renew(root: &Path, tunnel: &mut AppDeviceTunnel, logger: &Logger) -> Result<(), String> {
    preflight_with_setup(root, tunnel, logger, None, true).await
}
async fn preflight_with_setup(root: &Path, tunnel: &mut AppDeviceTunnel, logger: &Logger,
    expected: Option<&signing::Snapshot>, self_renew: bool) -> Result<(), String> {
    let signed = signed_identities(root).map_err(|r| stop(logger, r))?;
    let main = &signed[0].id;
    let mut client = tunnel.connect_installation_proxy(logger).await
        .map_err(|_| stop(logger, "lookupUnavailable"))?;
    let mut apps = client.get_apps(Some("Any"), Some(signed.iter().map(|s| s.id.clone()).collect()))
        .await.map_err(|_| stop(logger, "lookupUnavailable"))?;
    if self_renew { recover_self_extensions(root, &mut apps)?; }
    else if expected.is_none() { admit_parent_only(&signed, &mut apps, logger); }
    if let Some(expected) = expected {
        // Strict route/inventory and signed identity checks consume ONE Lookup.
        let ids = signed.iter().map(|s| s.id.clone()).collect();
        let paths = signed.iter().map(|s| (s.relative_path.clone(), s.id.clone())).collect();
        expected.check_setup_lookup(main, &ids, &paths, &apps)?;
    }
    let mut blocked: Option<String> = None;
    for s in &signed {
        let old = installed(&apps, &s.id, main).map(Identity::installed);
        let (decision, reason) = compare(old.as_ref(), &s.identity, apps.contains_key(main));
        logger.log(envelope(&s.id, old.as_ref(), &s.identity, &decision, reason));
        if blocked.is_none() && matches!(decision, Decision::StopMismatch | Decision::StopUnknown) {
            blocked = Some(preflight_detail(&s.id, old.as_ref(), &s.identity, reason));
        }
    }
    if let Some(detail) = blocked {
        return Err(format!("Installation stopped to preserve existing data. {detail} A decision is needed; nothing was uninstalled."));
    }
    // Scope only. Apple trust, signature, expiry and device authorization remain
    // enforced by installation_proxy. Never report this as verified compatibility.
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ent(app: &str, team: &str) -> Dictionary {
        let mut d = Dictionary::new();
        d.insert(APP.into(), app.into()); d.insert(TEAM.into(), team.into()); d
    }
    fn identity(app: &str, team: &str) -> Identity { Identity::entitlements(&ent(app, team)) }
    #[test]
    fn preflight_over_ashell_parent_compares_signed_extension_with_parent_identity() {
        use parent_only::tests::{ashell_apps, EXT, GROUP, PARENT, TEAMID};
        let logger = Logger { cb: None, ctx: std::ptr::null_mut() };
        let signed_identity = |app: &str, team: &str, group: &str| {
            let mut e = ent(app, team);
            e.insert(KEYCHAIN.into(), Value::Array(vec![format!("{TEAMID}.*").into()]));
            e.insert(GROUPS.into(), Value::Array(vec![group.into()]));
            Identity::entitlements(&e)
        };
        let main = Signed { id: PARENT.into(), relative_path: PathBuf::new(),
            identity: signed_identity(&format!("{TEAMID}.{PARENT}"), TEAMID, GROUP) };
        let ext = |team: &str, group: &str, rel: &str| Signed { id: EXT.into(), relative_path: PathBuf::from(rel),
            identity: signed_identity(&format!("{team}.{EXT}"), team, group) };
        // Allowed: same team, same app group, nested in PlugIns.
        let mut apps = ashell_apps();
        let signed = [main, ext(TEAMID, GROUP, "PlugIns/MirsaLiveActivity.appex")];
        admit_parent_only(&signed, &mut apps, &logger);
        let old = installed(&apps, EXT, PARENT).map(Identity::installed);
        assert_eq!(compare(old.as_ref(), &signed[1].identity, true).0, Decision::ObservedMatch);
        assert_eq!(compare(Some(&Identity::installed(&apps[PARENT])), &signed[0].identity, true).0, Decision::ObservedMatch);
        // Blocking: other team, other group, outside PlugIns -> still extensionMetadataMissing.
        for (team, group, rel) in [("ZZZZZ99999", GROUP, "PlugIns/MirsaLiveActivity.appex"),
                                   (TEAMID, "group.other", "PlugIns/MirsaLiveActivity.appex"),
                                   (TEAMID, GROUP, "MirsaLiveActivity.appex")] {
            let mut apps = ashell_apps();
            let signed = [Signed { id: PARENT.into(), relative_path: PathBuf::new(),
                identity: signed_identity(&format!("{TEAMID}.{PARENT}"), TEAMID, GROUP) }, ext(team, group, rel)];
            admit_parent_only(&signed, &mut apps, &logger);
            assert!(installed(&apps, EXT, PARENT).is_none());
            assert_eq!(compare(None, &signed[1].identity, true), (Decision::StopUnknown, "extensionMetadataMissing"));
        }
    }
    #[test]
    fn legacy_prefix_is_not_the_team() {
        let i = identity("LEGACY.com.example.app", "ACTUALTEAM");
        assert_eq!(compare(Some(&i), &i, true).0, Decision::ObservedMatch);
        assert_eq!(i.team.as_deref(), Some("ACTUALTEAM"));
    }
    #[test]
    fn app_conflict_stops_even_when_team_matches() {
        let a = identity("OLD.com.example.app", "TEAM");
        let b = identity("NEW.com.example.app", "TEAM");
        assert_eq!(compare(Some(&a), &b, true).0, Decision::StopMismatch);
    }
    #[test]
    fn team_conflict_stops_even_when_app_matches() {
        let a = identity("PREFIX.com.example.app", "OLD");
        let b = identity("PREFIX.com.example.app", "NEW");
        assert_eq!(compare(Some(&a), &b, true).0, Decision::StopMismatch);
    }
    #[test]
    fn conflict_wins_over_another_unknown_field() {
        let mut a = identity("OLD.com.example.app", "TEAM"); a.team = None;
        let b = identity("NEW.com.example.app", "TEAM");
        assert_eq!(compare(Some(&a), &b, true).0, Decision::StopMismatch);
    }
    #[test]
    fn missing_lookup_entitlements_are_not_compatible() {
        let i = Identity::installed(&Value::Dictionary(Dictionary::new()));
        assert_eq!(compare(Some(&i), &identity("PREFIX.com.example.app", "TEAM"), true).0, Decision::StopUnknown);
    }
    #[test]
    fn explicit_top_level_fields_do_not_invent_groups() {
        let mut d = Dictionary::new();
        d.insert("ApplicationIdentifier".into(), "PREFIX.com.example.app".into());
        d.insert("TeamIdentifier".into(), "TEAM".into());
        let i = Identity::installed(&Value::Dictionary(d));
        assert_eq!(i.team.as_deref(), Some("TEAM"));
        assert_eq!(compare(Some(&i), &identity("PREFIX.com.example.app", "TEAM"), true).1, "dataAccessGroupsUnknown");
    }
    #[test]
    fn absence_of_team_is_never_filled_from_prefix() {
        let mut d = ent("PREFIX.com.example.app", "TEAM"); d.remove(TEAM);
        let mut lookup = Dictionary::new(); lookup.insert("Entitlements".into(), d.into());
        let i = Identity::installed(&lookup.into()); assert!(i.team.is_none());
    }
    #[test]
    fn explicit_conflicting_sources_become_unknown() {
        let mut d = Dictionary::new();
        d.insert("Entitlements".into(), ent("PREFIX.com.example.app", "TEAM").into());
        d.insert("TeamIdentifier".into(), "OTHER".into());
        assert!(Identity::installed(&d.into()).team.is_none());
    }
    #[test]
    fn actual_group_difference_is_separate_data_access_risk() {
        let a = identity("PREFIX.com.example.app", "TEAM");
        let mut b = a.clone(); b.keychain = Some(["PREFIX.shared".into()].into());
        assert_eq!(compare(Some(&a), &b, true).1, "dataAccessGroupsChanged");
        let line = envelope("com.example.app", Some(&a), &b, &Decision::StopMismatch, "dataAccessGroupsChanged");
        assert!(line.contains(r#""keychainGroups":"changed""#));
        assert!(!line.contains("PREFIX.shared"));
    }
    #[test]
    fn app_group_change_also_stops() {
        let a = identity("PREFIX.com.example.app", "TEAM");
        let mut b = a.clone(); b.groups = Some(["group.example".into()].into());
        assert_eq!(compare(Some(&a), &b, true).0, Decision::StopMismatch);
    }
    #[test]
    fn fresh_install_is_not_an_inferred_update() {
        assert_eq!(compare(None, &identity("PREFIX.com.example.app", "TEAM"), false).0, Decision::NewInstall);
        assert_eq!(compare(None, &identity("PREFIX.com.example.app", "TEAM"), true).0, Decision::StopUnknown);
    }
    #[test]
    fn malformed_fields_and_oversize_values_are_unknown_not_truncated() {
        for value in ["bad\nvalue".to_owned(), "x".repeat(201), "bad_*".into(), String::new(), "é".into()] {
            assert!(identifier(&value).is_none());
        }
        assert_eq!(identifier(&"a".repeat(200)).unwrap().len(), 200);
    }
    #[test]
    fn profile_legacy_prefix_and_wildcard_grants_are_exactly_checked() {
        let e = ent("LEGACY.com.example.app", "TEAM");
        let mut profile = ent("LEGACY.com.example.*", "TEAM");
        assert!(authorized("com.example.app", &e, &profile, "TEAM"));
        assert!(!authorized("com.example.other", &e, &profile, "TEAM"));
        profile.insert(APP.into(), "TEAM.*".into());
        assert!(!authorized("com.example.app", &e, &profile, "TEAM"));
    }
    #[test]
    fn profile_does_not_authorize_old_team_or_groups_by_accident() {
        let mut e = ent("PREFIX.com.example.app", "OLD");
        let profile = ent("PREFIX.com.example.app", "NEW");
        assert!(!authorized("com.example.app", &e, &profile, "NEW"));
        e.insert(TEAM.into(), "NEW".into());
        e.insert(KEYCHAIN.into(), Value::Array(vec!["PREFIX.shared".into()]));
        assert!(!authorized("com.example.app", &e, &profile, "NEW"));
    }
    #[test]
    fn missing_and_wildcard_output_identity_stop() {
        let mut e = ent("PREFIX.*", "TEAM");
        let p = e.clone();
        assert!(!authorized("com.example.app", &e, &p, "TEAM"));
        e.remove(APP);
        assert!(!authorized("com.example.app", &e, &p, "TEAM"));
    }
    #[test]
    fn lookup_nested_extension_uses_only_exact_observed_key() {
        let mut main = Dictionary::new();
        let mut plugin = Dictionary::new();
        plugin.insert("CFBundleIdentifier".into(), "com.example.app.ext".into());
        plugin.insert("Entitlements".into(), ent("PREFIX.com.example.app.ext", "TEAM").into());
        main.insert("PlugIns".into(), Value::Array(vec![plugin.into()]));
        let apps = HashMap::from([("com.example.app".into(), main.into())]);
        let found = installed(&apps, "com.example.app.ext", "com.example.app").unwrap();
        assert_eq!(Identity::installed(found).team.as_deref(), Some("TEAM"));
        assert!(installed(&apps, "com.example.app.other", "com.example.app").is_none());
    }
    #[test]
    fn safe_envelope_is_single_line_allowlisted_and_explicit_unknown() {
        let line = envelope("bad\nname", None, &Identity::default(), &Decision::StopUnknown, "lookupUnavailable");
        let json: serde_json::Value = serde_json::from_str(line.strip_prefix("MIRSA_IDENTITY43|").unwrap()).unwrap();
        assert_eq!(json.as_object().unwrap().len(), 9);
        assert_eq!(json["bundleIdentity"], "unknown");
        assert_eq!(json["oldAppIdentity"], "unknown");
        assert!(!line.contains('\n'));
    }
    #[test]
    fn main_is_resolved_even_with_extension_first() {
        let mut v = vec![Signed { relative_path: "PlugIns/Ext.appex".into(), id: "com.example.app.ext".into(), identity: Identity::default() },
            Signed { relative_path: PathBuf::new(), id: "com.example.app".into(), identity: Identity::default() }];
        root_first(&mut v, "com.example.app").unwrap();
        assert_eq!(v[0].id, "com.example.app");
        assert!(root_first(&mut v, "com.missing").is_err());
    }
    #[test]
    fn no_mutation_api_in_preflight_and_final_snapshot_used_by_both_routes() {
        let source = include_str!("install_identity.rs").split("#[cfg(test)]").next().unwrap();
        for api in [".uninstall(", "remove_file(", "remove_dir", ".write(", "write_all(", "sign_app("] {
            assert!(!source.contains(api), "{api}");
        }
        let flow = include_str!("sideload.rs");
        assert_eq!(flow.matches("install_identity::preflight(&signed, &mut tunnel, logger).await?").count(), 2);
    }

    fn der_tlv_test(tag: u8, body: &[u8]) -> Vec<u8> {
        let mut out = vec![tag];
        if body.len() < 128 { out.push(body.len() as u8); }
        else {
            let len_bytes = (body.len() as u32).to_be_bytes();
            let first = len_bytes.iter().position(|b| *b != 0).unwrap_or(3);
            let sig = &len_bytes[first..];
            out.push(0x80 | sig.len() as u8);
            out.extend_from_slice(sig);
        }
        out.extend_from_slice(body);
        out
    }
    fn der_val_test(v: &Value) -> Vec<u8> {
        match v {
            Value::Boolean(b) => der_tlv_test(0x01, &[if *b { 0xff } else { 0x00 }]),
            Value::String(s) => der_tlv_test(0x0c, s.as_bytes()),
            Value::Array(arr) => {
                let body: Vec<u8> = arr.iter().flat_map(der_val_test).collect();
                der_tlv_test(0x30, &body)
            }
            _ => panic!("unsupported test der value"),
        }
    }
    fn der_ent_blob_test(d: &Dictionary) -> Vec<u8> {
        let mut pairs: Vec<(&str, Vec<u8>)> = d.iter().map(|(k, v)| {
            let mut pair = der_tlv_test(0x0c, k.as_bytes());
            pair.extend_from_slice(&der_val_test(v));
            (k.as_str(), der_tlv_test(0x30, &pair))
        }).collect();
        pairs.sort_by(|a, b| a.0.as_bytes().cmp(b.0.as_bytes()));
        let dict_body: Vec<u8> = pairs.into_iter().flat_map(|(_, p)| p).collect();
        let mut env = der_tlv_test(0x02, &[1]);
        env.extend_from_slice(&der_tlv_test(0xb0, &dict_body));
        let wrapped = der_tlv_test(0x70, &env);
        let mut blob = Vec::new();
        blob.extend_from_slice(&0xfade7172u32.to_be_bytes());
        blob.extend_from_slice(&((8 + wrapped.len()) as u32).to_be_bytes());
        blob.extend_from_slice(&wrapped);
        blob
    }
    fn build_signed_macho(xml: Option<&Dictionary>, der: Option<&Dictionary>) -> Vec<u8> {
        let mut blobs: Vec<(u32, Vec<u8>)> = Vec::new();
        if let Some(d) = xml {
            let mut body = Vec::new();
            Value::Dictionary(d.clone()).to_writer_xml(&mut body).unwrap();
            let mut blob = Vec::new();
            blob.extend_from_slice(&0xfade7171u32.to_be_bytes());
            blob.extend_from_slice(&((8 + body.len()) as u32).to_be_bytes());
            blob.extend_from_slice(&body);
            blobs.push((5, blob));
        }
        if let Some(d) = der {
            blobs.push((7, der_ent_blob_test(d)));
        }
        let table_len = 12 + blobs.len() * 8;
        let payload_len: usize = blobs.iter().map(|(_, b)| b.len()).sum();
        let super_len = table_len + payload_len;
        let mut superblob = Vec::with_capacity(super_len);
        superblob.extend_from_slice(&0xfade0cc0u32.to_be_bytes());
        superblob.extend_from_slice(&(super_len as u32).to_be_bytes());
        superblob.extend_from_slice(&(blobs.len() as u32).to_be_bytes());
        let mut off = table_len;
        for (kind, b) in &blobs {
            superblob.extend_from_slice(&kind.to_be_bytes());
            superblob.extend_from_slice(&(off as u32).to_be_bytes());
            off += b.len();
        }
        for (_, b) in &blobs { superblob.extend_from_slice(b); }

        let sig_off = 32usize + 16usize; // header + 16-byte LC_CODE_SIGNATURE
        let mut macho = Vec::new();
        macho.extend_from_slice(&0xfeedfacfu32.to_le_bytes());
        macho.extend_from_slice(&0x0100000cu32.to_le_bytes()); // CPU_TYPE_ARM64
        macho.extend_from_slice(&0u32.to_le_bytes());
        macho.extend_from_slice(&2u32.to_le_bytes()); // MH_EXECUTE
        macho.extend_from_slice(&1u32.to_le_bytes()); // ncmds
        macho.extend_from_slice(&16u32.to_le_bytes()); // sizeofcmds
        macho.extend_from_slice(&0u32.to_le_bytes());
        macho.extend_from_slice(&0u32.to_le_bytes());
        // LC_CODE_SIGNATURE
        macho.extend_from_slice(&0x1du32.to_le_bytes());
        macho.extend_from_slice(&16u32.to_le_bytes());
        macho.extend_from_slice(&(sig_off as u32).to_le_bytes());
        macho.extend_from_slice(&(superblob.len() as u32).to_le_bytes());
        macho.extend_from_slice(&superblob);
        macho
    }

    fn build_cms_profile(team: &str, allowed: &Dictionary) -> Vec<u8> {
        use cms::{content_info::ContentInfo, signed_data::SignedData};
        use x509_cert::der::{asn1::OctetString, Decode, Encode};
        let mut ci = ContentInfo::from_der(include_bytes!("../tests/cms-fixtures/valid-test.der")).unwrap();
        let mut sd = ci.content.decode_as::<SignedData>().unwrap();
        let mut plist = Dictionary::new();
        plist.insert("TeamIdentifier".into(), Value::Array(vec![Value::String(team.into())]));
        plist.insert("Entitlements".into(), Value::Dictionary(allowed.clone()));
        let mut xml = Vec::new();
        Value::Dictionary(plist).to_writer_xml(&mut xml).unwrap();
        sd.encap_content_info.econtent = Some(x509_cert::der::Any::from_der(
            &OctetString::new(xml).unwrap().to_der().unwrap()).unwrap());
        ci.content = x509_cert::der::Any::from_der(&sd.to_der().unwrap()).unwrap();
        ci.to_der().unwrap()
    }

    fn write_bundle_node(dir: &Path, id: &str, exe_name: &str, xml_ent: Option<&Dictionary>, der_ent: Option<&Dictionary>, profile_bytes: Option<&[u8]>) {
        std::fs::create_dir_all(dir).unwrap();
        let mut info = Dictionary::new();
        info.insert("CFBundleIdentifier".into(), id.into());
        info.insert("CFBundleExecutable".into(), exe_name.into());
        Value::Dictionary(info).to_file_xml(dir.join("Info.plist")).unwrap();
        std::fs::write(dir.join(exe_name), build_signed_macho(xml_ent, der_ent)).unwrap();
        if let Some(p) = profile_bytes {
            std::fs::write(dir.join("embedded.mobileprovision"), p).unwrap();
        }
    }

    #[test]
    fn self_renew_recovers_reuse_main_and_der_only_entitlements_with_get_task_allow_false() {
        let base = std::env::temp_dir().join(format!("mirsa-self-renew-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let running = base.join("running/Mirsa.app");
        let root = base.join("copy/Mirsa.app");
        let team = "S72V3W2Y49";
        let main_id = "com.alaa.mirsa";
        let ext_id = "com.alaa.mirsa.liveactivity";

        let mut profile_allowed = ent(&format!("{team}.{main_id}"), team);
        profile_allowed.insert(KEYCHAIN.into(), Value::Array(vec![format!("{team}.*").into()]));
        profile_allowed.insert(GROUPS.into(), Value::Array(vec!["group.com.alaa.mirsa".into()]));
        profile_allowed.insert("get-task-allow".into(), Value::Boolean(true));
        let profile_bytes = build_cms_profile(team, &profile_allowed);

        // Installed main app signed with DER-only entitlements and get-task-allow=false.
        let mut main_e = ent(&format!("{team}.{main_id}"), team);
        main_e.insert(KEYCHAIN.into(), Value::Array(vec![format!("{team}.*").into()]));
        main_e.insert(GROUPS.into(), Value::Array(vec!["group.com.alaa.mirsa".into()]));
        main_e.insert("get-task-allow".into(), Value::Boolean(false));
        write_bundle_node(&running, main_id, "Mirsa", None, Some(&main_e), Some(&profile_bytes));

        // Child PlugIns/MirsaLiveActivity.appex installed with ReuseMain (main profile / main app id).
        write_bundle_node(
            &running.join("PlugIns/MirsaLiveActivity.appex"),
            ext_id,
            "MirsaLiveActivity",
            None,
            Some(&main_e),
            Some(&profile_bytes),
        );

        // Renewal copy has matching structure.
        write_bundle_node(&root, main_id, "Mirsa", Some(&main_e), Some(&main_e), Some(&profile_bytes));
        write_bundle_node(
            &root.join("PlugIns/MirsaLiveActivity.appex"),
            ext_id,
            "MirsaLiveActivity",
            Some(&main_e),
            Some(&main_e),
            Some(&profile_bytes),
        );

        let mut lookup_main = Dictionary::new();
        lookup_main.insert("CFBundleIdentifier".into(), main_id.into());
        lookup_main.insert("Entitlements".into(), main_e.clone().into());
        let mut apps = HashMap::from([(main_id.to_owned(), Value::Dictionary(lookup_main))]);

        recover_self_extensions_for_running(&root, &running, None, &mut apps).unwrap();
        let ext_entry = apps.get(ext_id).expect("extension entry must be recovered");
        let recovered = Identity::installed(ext_entry);
        assert_eq!(recovered.app.as_deref(), Some("S72V3W2Y49.com.alaa.mirsa.liveactivity"));
        assert_eq!(recovered.team.as_deref(), Some("S72V3W2Y49"));
        assert_eq!(recovered.groups.as_ref().unwrap().iter().collect::<Vec<_>>(), vec!["group.com.alaa.mirsa"]);

        // Without its own profile on .appex too (e.g. stripped/reused without copy), still recovers safely.
        std::fs::remove_file(running.join("PlugIns/MirsaLiveActivity.appex/embedded.mobileprovision")).unwrap();
        apps.remove(ext_id);
        recover_self_extensions_for_running(&root, &running, None, &mut apps).unwrap();
        assert_eq!(Identity::installed(apps.get(ext_id).unwrap()).app.as_deref(), Some("S72V3W2Y49.com.alaa.mirsa.liveactivity"));

        // Foreign team on main/child or rogue appex still fails closed with actionable reason.
        let mut rogue = ent("OTHERTEAM.com.alaa.mirsa.liveactivity", "OTHERTEAM");
        rogue.insert(KEYCHAIN.into(), Value::Array(vec!["OTHERTEAM.*".into()]));
        rogue.insert(GROUPS.into(), Value::Array(vec![]));
        write_bundle_node(
            &running.join("PlugIns/MirsaLiveActivity.appex"),
            ext_id,
            "MirsaLiveActivity",
            Some(&rogue),
            None,
            None,
        );
        apps.remove(ext_id);
        let err = recover_self_extensions_for_running(&root, &running, None, &mut apps).unwrap_err();
        assert!(err.contains("signedProfileUnknown") || err.contains("unauthorized"), "unexpected error: {err}");

        let _ = std::fs::remove_dir_all(&base);
    }
}
