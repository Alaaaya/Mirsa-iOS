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
        && e.iter().all(|(k,v)| allowed.get(k).is_some_and(|a| nested::authorized(v,a)))
        && i.keychain.is_some() && i.groups.is_some()
}
fn signed_identities(root: &Path) -> Result<Vec<Signed>, &'static str> {
    let nodes = nested::inventory(root, &super::Options::default())
        .map_err(|_| "signedInventoryUnknown")?;
    let mut result = Vec::new();
    for node in nodes.into_iter().filter(|n| !n.framework) {
        let executable = node.executable().map_err(|_| "signedExecutableUnknown")?;
        let bytes = crate::ipa_editor::read_macho_ro(&executable).map_err(|_| "signedExecutableUnknown")?;
        let e = nested::read_entitlements(&bytes).map_err(|_| "signedEntitlementsUnknown")?;
        let profile_path = node.path.join("embedded.mobileprovision");
        let meta = std::fs::symlink_metadata(&profile_path).map_err(|_| "signedProfileUnknown")?;
        if !meta.is_file() || meta.file_type().is_symlink() || meta.len() > 256 * 1024 {
            return Err("signedProfileUnknown");
        }
        let bytes = std::fs::read(profile_path).map_err(|_| "signedProfileUnknown")?;
        let profile = apple_codesign_quick::ProvisioningProfile::parse(&bytes).map_err(|_| "signedProfileUnknown")?;
        if !authorized(&node.id, &e, profile.entitlements(), profile.team_id()) {
            return Err("signedProfileDoesNotAuthorizeIdentity");
        }
        let identity = Identity::entitlements(&e);
        if identity.app.is_none() || identity.team.is_none() {
            return Err("signedMetadataMissing");
        }
        let relative_path = node.path.strip_prefix(root)
            .map_err(|_| "signedInventoryUnknown")?.to_path_buf();
        result.push(Signed { id: node.id, relative_path, identity });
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
    let running_nodes = nested::inventory(running, &super::Options::default())
        .map_err(|_| fail("the installed bundle inventory is unreadable"))?;
    let running_main = running_nodes.iter().find(|n| n.path == running)
        .ok_or_else(|| fail("the installed main bundle is unknown"))?;
    if running_main.executable().and_then(|p| std::fs::canonicalize(p).map_err(|e| e.to_string()))
        .map_err(|_| fail("the installed executable is unknown"))? != executable {
        return Err(fail("the installed executable differs"));
    }
    let candidates = nested::inventory(root, &super::Options::default())
        .map_err(|_| fail("the renewal inventory is unreadable"))?;
    let candidate_paths = candidates.iter().filter(|n| !n.framework).map(|n| {
        let path = n.path.strip_prefix(root).map_err(|_| fail("the renewal bundle path differs"))?;
        Ok((path.to_path_buf(), n.id.clone()))
    }).collect::<Result<std::collections::BTreeMap<_, _>, String>>()?;
    // Reads effective Mach-O signed entitlements for main and each child, and
    // checks their own embedded profiles only as authorization constraints.
    // Wildcard profile app/keychain grants are NEVER used as effective values.
    let observed = signed_identities(running).map_err(|_| fail("the installed signed identity is unreadable or unauthorized"))?;
    let running_paths = observed.iter().map(|s| (s.relative_path.clone(), s.id.clone()))
        .collect::<std::collections::BTreeMap<_, _>>();
    if candidate_paths != running_paths || candidates.iter().find(|n| n.path == root)
        .map(|n| n.id.as_str()) != Some(running_main.id.as_str()) {
        return Err(fail("the renewal bundle IDs or nested locations differ from the executing app"));
    }
    let main = &observed[0].id;
    let main_metadata = apps.get(main).ok_or_else(|| fail("the installed main app was not observed on the paired device"))?;
    let old_main = Identity::installed(main_metadata);
    if compare(Some(&old_main), &observed[0].identity, true).0 != Decision::ObservedMatch {
        return Err(fail("the paired device main identity or data access groups differ or are unknown"));
    }
    // Validate the entire observation before adding anything. Existing Lookup
    // entries win, including conflicts/unreadable entries. Only absent direct
    // PlugIns/*.appex metadata can be recovered, never unrelated apps or nodes.
    let mut missing = Vec::new();
    for s in observed.iter().skip(1) {
        let mut entries = Vec::new();
        if let Some(value) = apps.get(&s.id) { entries.push(value); }
        if let Some(plugins) = apps.get(main).and_then(Value::as_dictionary).and_then(|d| d.get("PlugIns")) {
            match plugins {
                Value::Dictionary(d) => { if let Some(value) = d.get(&s.id) { entries.push(value); } }
                Value::Array(a) => entries.extend(a.iter().filter(|v| v.as_dictionary()
                    .and_then(|d| d.get("CFBundleIdentifier")).and_then(Value::as_string) == Some(s.id.as_str()))),
                _ => return Err(fail("observed extension inventory is unreadable")),
            }
        }
        for value in &entries {
            let old = Identity::installed(value);
            let reported_id = value.as_dictionary().and_then(|d| d.get("CFBundleIdentifier"));
            if reported_id.is_some_and(|id| id.as_string() != Some(s.id.as_str()))
                || compare(Some(&old), &s.identity, true).0 != Decision::ObservedMatch {
                return Err(fail("observed extension identity or data access groups differ or are unknown"));
            }
        }
        if entries.is_empty() {
            let components = s.relative_path.components().collect::<Vec<_>>();
            if components.len() != 2 || components[0].as_os_str() != "PlugIns"
                || s.relative_path.extension().and_then(|v| v.to_str()) != Some("appex") {
                return Err(fail("missing metadata is not an own PlugIns extension"));
            }
            let mut e = Dictionary::new();
            e.insert(APP.into(), s.identity.app.clone().ok_or_else(|| fail("the extension app identity is unknown"))?.into());
            e.insert(TEAM.into(), s.identity.team.clone().ok_or_else(|| fail("the extension team is unknown"))?.into());
            for (key, groups) in [(KEYCHAIN, &s.identity.keychain), (GROUPS, &s.identity.groups)] {
                let groups = groups.as_ref().ok_or_else(|| fail("the extension data access groups are unknown"))?;
                // Explicit empty arrays retain the observed absence of groups.
                e.insert(key.into(), Value::Array(groups.iter().cloned().map(Value::String).collect()));
            }
            let mut entry = Dictionary::new();
            entry.insert("CFBundleIdentifier".into(), s.id.clone().into());
            entry.insert("Entitlements".into(), e.into());
            missing.push((s.id.clone(), Value::Dictionary(entry)));
        }
    }
    for (id, value) in missing { apps.insert(id, value); }
    Ok(())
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
}
