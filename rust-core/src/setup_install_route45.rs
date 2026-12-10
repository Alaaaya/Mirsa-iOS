//! Read-only Setup decision from paired Lookup, before any signing mutation.
//! Installed main identity is authoritative; candidate extensions use their own profiles.
use super::{plan, installed, nested, Identity, APP, TEAM, KEYCHAIN, GROUPS};
use plist::{Dictionary, Value};
use std::collections::{BTreeSet, HashMap};
const STOP: &str = "Setup installation stopped: installed main identity is unknown. Nothing was uninstalled.";

fn explicit_identity(value: &Value, id: &str) -> Result<(), String> {
    let d = value.as_dictionary().ok_or(STOP)?;
    if d.get("CFBundleIdentifier").and_then(Value::as_string) != Some(id) { return Err(STOP.into()); }
    let e = d.get("Entitlements").and_then(Value::as_dictionary).ok_or(STOP)?;
    // Validate each representation BEFORE corroboration: malformed explicit
    // metadata must never be repaired by a valid value from another location.
    fn parse(v: &Value) -> Option<&str> { v.as_string().filter(|s| nested::valid_id(s)) }
    let app = e.get(APP).and_then(parse).ok_or(STOP)?;
    let team = e.get(TEAM).and_then(parse).ok_or(STOP)?;
    if app.split_once('.').map(|(_, suffix)| suffix) != Some(id) {
        return Err(STOP.into());
    }
    if let Some(root) = d.get("ApplicationIdentifier") {
        if parse(root).ok_or(STOP)? != app { return Err(STOP.into()); }
    }
    if let Some(root) = d.get("TeamIdentifier") {
        let root_team = match root {
            Value::Array(a) if a.len() == 1 => parse(&a[0]),
            _ => parse(root),
        }.ok_or(STOP)?;
        if root_team != team { return Err(STOP.into()); }
    }
    // Missing groups are unknown, not a declaration of empty groups.
    for key in [KEYCHAIN, GROUPS] {
        if !matches!(e.get(key), Some(Value::Array(_))) { return Err(STOP.into()); }
    }
    let old = Identity::installed(value);
    if old.app.as_deref().and_then(|s| s.split_once('.')).map(|(_, s)| s) != Some(id)
        || old.team.is_none() || old.keychain.is_none() || old.groups.is_none() { return Err(STOP.into()); }
    Ok(())
}

/// The packaged team suffix is only a hint. Successful unfiltered Lookup is
/// authoritative, including older exact bundle names. Never choose between apps.
pub(super) fn discover(hint: &str, apps: &HashMap<String, Value>) -> Result<String, String> {
    const BASE: &str = "com.alaa.mirsa";
    fn main_id(id: &str) -> bool {
        id == BASE || (id != "com.alaa.mirsa.setup" && id.strip_prefix("com.alaa.mirsa.").is_some_and(|s|
            !s.is_empty() && s.len() <= 64 && s.bytes().all(|b| b.is_ascii_alphanumeric())))
    }
    if !main_id(hint) { return Err(STOP.into()); }
    let candidates: Vec<_> = apps.iter().filter(|(id, _)| main_id(id)).collect();
    match candidates.as_slice() {
        [] => Ok(hint.into()),
        [(id, value)] => { explicit_identity(value, id)?; Ok((*id).clone()) },
        _ => Err("Setup installation stopped [target_ambiguous]: multiple installed main apps were observed. Nothing was uninstalled.".into()),
    }
}

pub(super) fn select(target: &str, ids: &BTreeSet<String>,
    apps: Result<&HashMap<String, Value>, ()>) -> Result<plan::Intent, String> {
    let suffix = target.strip_prefix("com.alaa.mirsa.").filter(|s| !s.is_empty()
        && s.bytes().all(|b| b.is_ascii_alphanumeric()));
    let apps = apps.map_err(|_| STOP)?;
    let observed_team = apps.get(target).map(Identity::installed).and_then(|i| i.team);
    let team = observed_team.as_deref().or(suffix).ok_or(STOP)?;
    if team.len() > 64 || !ids.contains(target) || ids.iter().any(|id|
        id != target && !id.starts_with(&format!("{target}."))) { return Err(STOP.into()); }
    let Some(main) = apps.get(target) else {
        // Orphaned observed nested metadata is not proof of a fresh target.
        if ids.iter().any(|id| apps.contains_key(id)) { return Err(STOP.into()); }
        return Ok(plan::Intent::FreshInstall);
    };
    explicit_identity(main, target)?;
    let main_dict = main.as_dictionary().ok_or(STOP)?;
    if Identity::installed(main).team.as_deref() != Some(team) { return Err(STOP.into()); }
    // Lookup often omits nested inventory. Candidate IDs come only from the
    // owned IPA rebase, never from an invented installed-extension snapshot.
    let Some(plugins) = main_dict.get("PlugIns") else {
        for id in ids.iter().filter(|id| id.as_str() != target) {
            if let Some(value) = apps.get(id) {
                explicit_identity(value, id)?;
                if Identity::installed(value).team.as_deref() != Some(team) { return Err(STOP.into()); }
            }
        }
        return Ok(plan::Intent::UpdateInstall);
    };
    let mut observed = BTreeSet::from([target.to_owned()]);
    let mut plugin_values = HashMap::new();
    let mut add = |id: &str, value: &Value| -> Result<(), String> {
        if !observed.insert(id.to_owned()) { return Err(STOP.into()); }
        explicit_identity(value, id)?;
        if Identity::installed(value).team.as_deref() != Some(team) { return Err(STOP.into()); }
        plugin_values.insert(id.to_owned(), Identity::installed(value));
        Ok(())
    };
    match plugins {
        Value::Dictionary(d) => for (id, value) in d { add(id, value)?; },
        Value::Array(a) => for value in a {
            let id = value.as_dictionary().and_then(|d| d.get("CFBundleIdentifier"))
                .and_then(Value::as_string).ok_or(STOP)?;
            add(id, value)?;
        },
        _ => return Err(STOP.into()),
    }
    if observed.iter().any(|id| id != target && !id.starts_with(&format!("{target}."))) { return Err(STOP.into()); }
    for id in ids {
        let Some(value) = installed(apps, id, target) else { continue };
        explicit_identity(value, id)?;
        if let Some(plugin) = plugin_values.get(id) {
            let a = Identity::installed(value);
            let b = plugin;
            if a.app != b.app || a.team != b.team || a.keychain != b.keychain || a.groups != b.groups {
                return Err(STOP.into());
            }
        }
        // Every observed node must be on the selected generic target's team.
        if Identity::installed(value).team.as_deref() != Some(team) { return Err(STOP.into()); }
    }
    Ok(plan::Intent::UpdateInstall)
}
