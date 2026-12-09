//! Read-only Setup decision from paired Lookup, before any signing mutation.
//! No caller-supplied groups, inferred prefix, or recovery/fresh fallback.
use super::{plan, installed, Identity, APP, TEAM, KEYCHAIN, GROUPS};
use plist::{Dictionary, Value};
use std::collections::{BTreeSet, HashMap};
const STOP: &str = "Setup installation stopped: installed identity or nested inventory is unknown. Nothing was uninstalled.";

fn explicit_identity(value: &Value, id: &str) -> Result<(), String> {
    let d = value.as_dictionary().ok_or(STOP)?;
    if d.get("CFBundleIdentifier").and_then(Value::as_string) != Some(id) { return Err(STOP.into()); }
    let e = d.get("Entitlements").and_then(Value::as_dictionary).ok_or(STOP)?;
    // Missing groups are unknown, not a declaration of empty groups.
    for key in [KEYCHAIN, GROUPS] {
        if !matches!(e.get(key), Some(Value::Array(_))) { return Err(STOP.into()); }
    }
    let old = Identity::installed(value);
    if old.app.as_deref().and_then(|s| s.split_once('.')).map(|(_, s)| s) != Some(id)
        || old.team.is_none() || old.keychain.is_none() || old.groups.is_none()
        || !e.contains_key(APP) || !e.contains_key(TEAM) { return Err(STOP.into()); }
    Ok(())
}

pub(super) fn select(target: &str, ids: &BTreeSet<String>,
    apps: Result<&HashMap<String, Value>, ()>) -> Result<plan::Intent, String> {
    let team = target.strip_prefix("com.alaa.mirsa.").filter(|s| !s.is_empty()
        && s.bytes().all(|b| b.is_ascii_alphanumeric())).ok_or(STOP)?;
    if team.len() > 64 || !ids.contains(target) || ids.iter().any(|id|
        id != target && !id.starts_with(&format!("{target}."))) { return Err(STOP.into()); }
    let apps = apps.map_err(|_| STOP)?;
    let Some(main) = apps.get(target) else {
        // Orphaned observed nested metadata is not proof of a fresh target.
        if ids.iter().any(|id| apps.contains_key(id)) { return Err(STOP.into()); }
        return Ok(plan::Intent::FreshInstall);
    };
    explicit_identity(main, target)?;
    let main_dict = main.as_dictionary().ok_or(STOP)?;
    let plugins = main_dict.get("PlugIns").ok_or(STOP)?;
    let mut observed = BTreeSet::from([target.to_owned()]);
    let mut plugin_values = HashMap::new();
    let mut add = |id: &str, value: &Value| -> Result<(), String> {
        if !observed.insert(id.to_owned()) { return Err(STOP.into()); }
        explicit_identity(value, id)?;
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
    if observed != *ids { return Err(STOP.into()); }
    for id in ids {
        let value = installed(apps, id, target).ok_or(STOP)?;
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
