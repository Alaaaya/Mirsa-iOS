//! Pure update-signing plan. Inputs must be observed installed metadata, never
//! source-IPA identity masquerading as an installed snapshot. No device mutation.
use super::{authorized, field, identifier, shown, shown_set, Identity, APP, TEAM, KEYCHAIN, GROUPS};
use plist::{Dictionary, Value};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Intent { SignOnly, FreshInstall, UpdateInstall }

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum PlanError {
    BundleChangeNeedsExplicitIntent,
    InstalledMetadataUnknown,
    ExistingInstallNeedsUpdateIntent,
    InstalledIdentityDoesNotMatchBundle,
    SelectedProfileDoesNotAuthorizeInstalledIdentity,
}

impl PlanError {
    /// Fixed diagnostic text only. Never include installed or profile values.
    /// Short words survive the Swift privacy boundary without a token allowlist.
    pub(super) fn update_signing_message(self) -> &'static str {
        match self {
            Self::BundleChangeNeedsExplicitIntent =>
                "Update signing stopped to preserve existing data: A bundle change needs explicit intent. Nothing was uninstalled.",
            Self::InstalledMetadataUnknown =>
                "Update signing stopped to preserve existing data: Installed app identity metadata is unknown. Nothing was uninstalled.",
            Self::ExistingInstallNeedsUpdateIntent =>
                "Update signing stopped to preserve existing data: An existing app needs update intent. Nothing was uninstalled.",
            Self::InstalledIdentityDoesNotMatchBundle =>
                "Update signing stopped to preserve existing data: Installed app identity does not match the bundle. Nothing was uninstalled.",
            Self::SelectedProfileDoesNotAuthorizeInstalledIdentity =>
                "Update signing stopped to preserve existing data: The selected profile does not allow the installed app identity. Nothing was uninstalled.",
        }
    }
}

/// This is intentionally NOT Deserialize. A caller must supply the snapshot
/// obtained through the paired read-only installation-proxy Lookup channel.
pub(super) struct ObservedNode<'a> {
    pub bundle_id: &'a str,
    pub installed: Option<&'a Value>,
    pub lookup_succeeded: bool,
}

fn replace_groups(out: &mut Dictionary, key: &str, values: &std::collections::BTreeSet<String>) {
    if values.is_empty() { out.remove(key); }
    else { out.insert(key.into(), Value::Array(values.iter().cloned().map(Value::String).collect())); }
}

/// Preserve the observed old identity only when this exact selected profile
/// authorizes every resulting entitlement. A failed plan never returns a
/// replacement/fresh identity. Sign-only is deliberately not update intent.
pub(super) fn plan(
    intent: Intent,
    observed: &ObservedNode<'_>,
    final_bundle_id: &str,
    explicit_bundle_change: bool,
    proposed: &Dictionary,
    selected_profile: &Dictionary,
    selected_profile_team: &str,
) -> Result<Dictionary, PlanError> {
    if identifier(observed.bundle_id).is_none() || identifier(final_bundle_id).is_none() {
        return Err(PlanError::InstalledMetadataUnknown);
    }
    if observed.bundle_id != final_bundle_id && !explicit_bundle_change {
        return Err(PlanError::BundleChangeNeedsExplicitIntent);
    }
    if intent == Intent::SignOnly { return Ok(proposed.clone()); }
    if !observed.lookup_succeeded { return Err(PlanError::InstalledMetadataUnknown); }
    if intent == Intent::FreshInstall {
        if observed.installed.is_some() { return Err(PlanError::ExistingInstallNeedsUpdateIntent); }
        return if authorized(final_bundle_id, proposed, selected_profile, selected_profile_team) {
            Ok(proposed.clone())
        } else { Err(PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity) };
    }
    // An explicit update cannot turn an absent result into fresh-install intent.
    let old = observed.installed.map(Identity::installed).ok_or(PlanError::InstalledMetadataUnknown)?;
    let old_app = old.app.as_deref().ok_or(PlanError::InstalledMetadataUnknown)?;
    let old_team = old.team.as_deref().ok_or(PlanError::InstalledMetadataUnknown)?;
    let keychain = old.keychain.as_ref().ok_or(PlanError::InstalledMetadataUnknown)?;
    let groups = old.groups.as_ref().ok_or(PlanError::InstalledMetadataUnknown)?;
    // Even an explicitly requested rename is not an in-place update of the old
    // app. It requires separate fresh-install intent, never a wildcard rewrite.
    if observed.bundle_id != final_bundle_id ||
        old_app.split_once('.').map(|(_, suffix)| suffix) != Some(observed.bundle_id) {
        return Err(PlanError::InstalledIdentityDoesNotMatchBundle);
    }
    let mut result = proposed.clone();
    result.insert(APP.into(), old_app.into());
    result.insert(TEAM.into(), old_team.into());
    replace_groups(&mut result, KEYCHAIN, keychain);
    replace_groups(&mut result, GROUPS, groups);
    if !authorized(final_bundle_id, &result, selected_profile, selected_profile_team) ||
        field(selected_profile, TEAM).as_deref() != Some(old_team) {
        return Err(PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity);
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ent(app: &str, team: &str) -> Dictionary {
        let mut d = Dictionary::new();
        d.insert(APP.into(), app.into()); d.insert(TEAM.into(), team.into()); d
    }
    fn observed(e: Dictionary) -> Value {
        let mut d = Dictionary::new(); d.insert("Entitlements".into(), e.into()); d.into()
    }
    #[test]
    fn authorized_installed_legacy_prefix_is_preserved_not_regenerated() {
        let old = observed(ent("LEGACY.com.example.app", "ACTUALTEAM"));
        let node = ObservedNode { bundle_id: "com.example.app", installed: Some(&old), lookup_succeeded: true };
        let out = plan(Intent::UpdateInstall, &node, node.bundle_id, false,
            &ent("NEW.com.example.app", "ACTUALTEAM"), &ent("LEGACY.com.example.*", "ACTUALTEAM"), "ACTUALTEAM").unwrap();
        assert_eq!(out[APP].as_string(), Some("LEGACY.com.example.app"));
        assert_eq!(out[TEAM].as_string(), Some("ACTUALTEAM"));
    }
    #[test]
    fn unapproved_old_identity_never_falls_back_to_profile_identity() {
        let old = observed(ent("OLD.com.example.app", "TEAM"));
        let node = ObservedNode { bundle_id: "com.example.app", installed: Some(&old), lookup_succeeded: true };
        assert_eq!(plan(Intent::UpdateInstall, &node, node.bundle_id, false,
            &ent("NEW.com.example.app", "TEAM"), &ent("NEW.*", "TEAM"), "TEAM").unwrap_err(),
            PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity);
    }
    #[test]
    fn old_team_never_changes_to_match_profile() {
        let old = observed(ent("PREFIX.com.example.app", "OLD"));
        let node = ObservedNode { bundle_id: "com.example.app", installed: Some(&old), lookup_succeeded: true };
        assert!(plan(Intent::UpdateInstall, &node, node.bundle_id, false,
            &ent("PREFIX.com.example.app", "NEW"), &ent("PREFIX.*", "NEW"), "NEW").is_err());
    }
    #[test]
    fn unknown_update_does_not_become_fresh_install() {
        for lookup_succeeded in [false, true] {
            let node = ObservedNode { bundle_id: "com.example.app", installed: None, lookup_succeeded };
            assert_eq!(plan(Intent::UpdateInstall, &node, node.bundle_id, false,
                &Dictionary::new(), &Dictionary::new(), "TEAM").unwrap_err(), PlanError::InstalledMetadataUnknown);
        }
    }
    #[test]
    fn offline_sign_only_stays_distinct_from_update() {
        let node = ObservedNode { bundle_id: "com.example.app", installed: None, lookup_succeeded: false };
        let proposed = ent("PROFILE.com.example.app", "TEAM");
        assert_eq!(plan(Intent::SignOnly, &node, node.bundle_id, false, &proposed, &Dictionary::new(), "TEAM").unwrap(), proposed);
        assert!(plan(Intent::FreshInstall, &node, node.bundle_id, false, &proposed, &Dictionary::new(), "TEAM").is_err());
    }
    #[test]
    fn wildcard_grant_does_not_rewrite_existing_bundle_without_intent() {
        let node = ObservedNode { bundle_id: "com.example.app", installed: None, lookup_succeeded: true };
        assert_eq!(plan(Intent::FreshInstall, &node, "com.other.app", false,
            &Dictionary::new(), &ent("PREFIX.*", "TEAM"), "TEAM").unwrap_err(), PlanError::BundleChangeNeedsExplicitIntent);
    }
    #[test]
    fn explicit_fresh_install_never_overwrites_existing_app() {
        let old = observed(ent("PREFIX.com.example.app", "TEAM"));
        let node = ObservedNode { bundle_id: "com.example.app", installed: Some(&old), lookup_succeeded: true };
        assert_eq!(plan(Intent::FreshInstall, &node, node.bundle_id, false,
            &Dictionary::new(), &Dictionary::new(), "TEAM").unwrap_err(), PlanError::ExistingInstallNeedsUpdateIntent);
    }
    #[test]
    fn observed_groups_are_preserved_only_with_exact_profile_grants() {
        let mut old_ent = ent("LEGACY.com.example.app.ext", "TEAM");
        old_ent.insert(KEYCHAIN.into(), Value::Array(vec!["LEGACY.shared".into()]));
        old_ent.insert(GROUPS.into(), Value::Array(vec!["group.old".into()]));
        let old = observed(old_ent.clone());
        let node = ObservedNode { bundle_id: "com.example.app.ext", installed: Some(&old), lookup_succeeded: true };
        let out = plan(Intent::UpdateInstall, &node, node.bundle_id, false,
            &ent("NEW.com.example.app.ext", "TEAM"), &old_ent, "TEAM").unwrap();
        assert_eq!(out[KEYCHAIN], old_ent[KEYCHAIN]);
        assert_eq!(out[GROUPS], old_ent[GROUPS]);
        old_ent.remove(GROUPS);
        assert!(plan(Intent::UpdateInstall, &node, node.bundle_id, false,
            &Dictionary::new(), &old_ent, "TEAM").is_err());
    }
    #[test]
    fn root_only_fields_and_conflicting_metadata_stay_unknown() {
        let mut metadata = Dictionary::new();
        metadata.insert("ApplicationIdentifier".into(), "PREFIX.com.example.app".into());
        metadata.insert("TeamIdentifier".into(), "TEAM".into());
        let value = Value::Dictionary(metadata);
        let node = ObservedNode { bundle_id: "com.example.app", installed: Some(&value), lookup_succeeded: true };
        assert_eq!(plan(Intent::UpdateInstall, &node, node.bundle_id, false,
            &Dictionary::new(), &Dictionary::new(), "TEAM").unwrap_err(), PlanError::InstalledMetadataUnknown);
    }
    #[test] fn diagnostic_details_preserve_every_complete_fixed_reason() {
        for error in [
            PlanError::BundleChangeNeedsExplicitIntent,
            PlanError::InstalledMetadataUnknown,
            PlanError::ExistingInstallNeedsUpdateIntent,
            PlanError::InstalledIdentityDoesNotMatchBundle,
            PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity,
        ] {
            let fixed = error.update_signing_message();
            for detail in [None, Some(String::new()), Some("bundle installed com.example.old vs update com.example.new".into())] {
                let rendered = with_detail(fixed.to_owned(), detail.clone());
                assert!(rendered.starts_with(fixed));
                if detail.as_ref().is_some_and(|d| !d.is_empty()) {
                    assert!(rendered.contains("Differs (bundle installed"));
                } else {
                    assert_eq!(rendered, fixed);
                }
            }
        }
    }

    #[test] fn fresh_install_authorizes_all_capabilities_and_groups_with_selected_profile() {
        let id = "com.example.app";
        let node = ObservedNode { bundle_id: id, installed: None, lookup_succeeded: true };
        let selected = ent("PREFIX.com.example.app", "TEAM");
        assert!(plan(Intent::FreshInstall, &node, id, false, &selected, &selected, "TEAM").is_ok());
        for key in ["com.apple.developer.networking.multicast", KEYCHAIN, GROUPS] {
            let mut proposed = selected.clone();
            proposed.insert(key.into(), if key == "com.apple.developer.networking.multicast" { true.into() }
                else { Value::Array(vec!["ungranted.private.group".into()]) });
            assert_eq!(plan(Intent::FreshInstall, &node, id, false, &proposed, &selected, "TEAM").unwrap_err(),
                PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity);
        }
        assert!(plan(Intent::FreshInstall, &node, id, false, &selected, &selected, "OTHERTEAM").is_err());
        assert!(plan(Intent::FreshInstall, &node, id, false, &ent("OTHER.com.example.app", "TEAM"), &selected, "TEAM").is_err());
    }

}

/// Preserve the complete fixed reason before adding identifier-only details.
pub(super) fn with_detail(fixed: String, detail: Option<String>) -> String {
    match detail {
        Some(d) if !d.is_empty() => format!("{fixed} Differs ({d})."),
        _ => fixed,
    }
}

/// Describe the first concrete difference behind a failed plan. Pure; reads
/// only the observed installed metadata, the proposed entitlements and the
/// selected profile that plan() already received.
pub(super) fn explain(
    error: PlanError,
    observed: &ObservedNode<'_>,
    final_bundle_id: &str,
    proposed: &Dictionary,
    selected_profile: &Dictionary,
    selected_profile_team: &str,
) -> Option<String> {
    let old = observed.installed.map(Identity::installed);
    let new = Identity::entitlements(proposed);
    let allowed = Identity::entitlements(selected_profile);
    let mut out = Vec::new();
    match error {
        PlanError::BundleChangeNeedsExplicitIntent | PlanError::InstalledIdentityDoesNotMatchBundle => {
            out.push(format!("bundle installed {} vs update {}", shown(Some(observed.bundle_id)), shown(Some(final_bundle_id))));
            if let Some(app) = old.as_ref().and_then(|o| o.app.as_deref()) {
                if app.split_once('.').map(|(_, s)| s) != Some(observed.bundle_id) {
                    out.push(format!("installed app identity {} does not end with that bundle", shown(Some(app))));
                }
            }
        }
        PlanError::ExistingInstallNeedsUpdateIntent => {
            out.push(format!("bundle {} is already installed", shown(Some(final_bundle_id))));
        }
        PlanError::InstalledMetadataUnknown => match old.as_ref() {
            None => out.push(format!("no installed metadata for bundle {}", shown(Some(observed.bundle_id)))),
            Some(o) => {
                if o.app.is_none() { out.push("installed app identity is unreadable".into()); }
                if o.team.is_none() { out.push("installed team is unreadable".into()); }
                if o.keychain.is_none() {
                    let raw = observed.installed.and_then(|v| v.as_dictionary())
                        .and_then(|d| d.get("Entitlements")).and_then(|e| e.as_dictionary())
                        .and_then(|e| e.get(KEYCHAIN)).and_then(|v| v.as_array())
                        .map(|a| a.iter().filter_map(|v| v.as_string()).map(|v| shown(Some(v))).collect::<Vec<_>>().join(" + "));
                    out.push(format!("installed keychain groups unreadable (found {})", raw.unwrap_or_else(|| "a non-list value".into())));
                }
                if o.groups.is_none() { out.push("installed app groups are unreadable".into()); }
            }
        },
        PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity => {
            let o = old.unwrap_or_default();
            let profile_team = field(selected_profile, TEAM);
            if o.team.is_some() && profile_team.as_deref() != o.team.as_deref() {
                out.push(format!("team installed {} vs signing profile {}", shown(o.team.as_deref()), shown(profile_team.as_deref())));
            } else if selected_profile_team != profile_team.as_deref().unwrap_or("") {
                out.push(format!("signing account team {} vs profile team {}", shown(Some(selected_profile_team)), shown(profile_team.as_deref())));
            }
            let app_ok = |want: Option<&str>| match (want, selected_profile.get(APP)) {
                (Some(w), Some(a)) => super::nested::authorized(&Value::String(w.into()), a),
                _ => false,
            };
            if o.app.is_some() && !app_ok(o.app.as_deref()) {
                out.push(format!("app identity installed {} vs profile allows {}", shown(o.app.as_deref()), shown(allowed.app.as_deref().or(field(selected_profile, APP).as_deref()))));
            }
            for (key, label, installed_set) in [(KEYCHAIN, "keychain groups", o.keychain.as_ref()), (GROUPS, "app groups", o.groups.as_ref())] {
                let Some(set) = installed_set else { continue };
                if set.is_empty() { continue; }
                let request = Value::Array(set.iter().cloned().map(Value::String).collect());
                let granted = selected_profile.get(key)
                    .is_some_and(|a| super::nested::authorized(&request, a));
                if !granted {
                    let profile_set = if key == KEYCHAIN { allowed.keychain.as_ref() } else { allowed.groups.as_ref() };
                    out.push(format!("{label} installed {} vs profile allows {}", shown_set(Some(set)), shown_set(profile_set)));
                }
            }
            for (k, _) in proposed.iter() {
                if out.len() >= 4 { break; }
                if [APP, TEAM, KEYCHAIN, GROUPS].contains(&k.as_str()) { continue; }
                if selected_profile.get(k).is_none() {
                    out.push(format!("entitlement {} is not in the signing profile", shown(Some(k))));
                }
            }
            if out.is_empty() && new.app.is_none() { out.push("this update has no app identity".into()); }
        }
    }
    if out.is_empty() { None } else { Some(out.join("; ")) }
}
