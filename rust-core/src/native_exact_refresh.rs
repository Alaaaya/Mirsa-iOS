//! Native self-renewal policy, intentionally separate from compatibility signing.
//! This module cannot obtain credentials, provision, revoke, uninstall or select
//! another application. Callers must supply a private COPY of the running bundle.
//! Device authority comes only from a successfully peer-authenticated tunnel.
use super::{nested, profile_with_verification, validate_key_certificate, validate_profile, Options, Verification};
use apple_codesign_quick::{BundleSigningSettings, ProvisioningProfile, RustCryptoCmsSigner};
use idevice_ffi::tunnel_provider::PinnedDeviceTunnel;
use plist::{Dictionary, Value};
use std::{collections::BTreeMap, path::Path, time::{SystemTime, UNIX_EPOCH}};
use x509_cert::der::Decode;

type Result<T> = std::result::Result<T, String>;
const FAILURE: &str = "Native self-renewal identity or profile authorization failed";
fn require(ok: bool) -> Result<()> { if ok { Ok(()) } else { Err(FAILURE.into()) } }
fn expiry(p: &ProvisioningProfile) -> Result<SystemTime> {
    p.plist().get("ExpirationDate").and_then(Value::as_date).map(SystemTime::from).ok_or_else(|| FAILURE.into())
}
fn concrete(v: &Value) -> bool {
    match v {
        Value::String(s) => !s.contains('*'),
        Value::Array(a) => a.iter().all(concrete),
        Value::Dictionary(d) => d.values().all(concrete),
        _ => true,
    }
}
/// Preserve ALL original entitlements, not just a list of familiar identity
/// keys. A profile-only grant is never added, an old grant is never dropped.
fn authorize_exact(id: &str, old: &Dictionary, profile: &ProvisioningProfile) -> Result<()> {
    require(nested::valid_id(id) && !old.is_empty())?;
    let app = old.get("application-identifier").and_then(Value::as_string).ok_or(FAILURE)?;
    let (prefix, suffix) = app.split_once('.').ok_or(FAILURE)?;
    require(!prefix.is_empty() && suffix == id && !app.contains('*'))?;
    let team = old.get("com.apple.developer.team-identifier").and_then(Value::as_string).ok_or(FAILURE)?;
    require(!team.is_empty() && team == profile.team_id())?;
    // An explicit profile identity is mandatory here. Broad wildcard matches
    // are sufficient for generic export but not for this self-only operation.
    require(profile.entitlements().get("application-identifier").and_then(Value::as_string) == Some(app))?;
    require(profile.entitlements().get("com.apple.developer.team-identifier").and_then(Value::as_string) == Some(team))?;
    for (key, requested) in old {
        require(concrete(requested) && profile.entitlements().get(key)
            .is_some_and(|allowed| nested::authorized(requested, allowed)))?;
    }
    Ok(())
}
fn authorize_renewal(old: &ProvisioningProfile, new: &ProvisioningProfile,
                     cert_expiry: SystemTime, now: SystemTime) -> Result<()> {
    let new_expiry = expiry(new)?;
    require(new_expiry > now && new_expiry > expiry(old)? && cert_expiry >= new_expiry)
}
fn unique_profile(id: &str, entitlements: &Dictionary, profiles: &[(Vec<u8>, ProvisioningProfile)]) -> Result<usize> {
    let matches: Vec<_> = profiles.iter().enumerate()
        .filter(|(_, (_, p))| authorize_exact(id, entitlements, p).is_ok()).map(|(i, _)| i).collect();
    require(matches.len() == 1)?;
    Ok(matches[0])
}
/// Non-installable candidate only. New profiles have been authenticated, but
/// this is NOT a cryptographic verification of source or output code. Installation
/// stays blocked until an immutable running/installed baseline, complete output
/// code/resource verifier and foreground approved handoff are implemented.
#[derive(serde::Serialize)]
pub(crate) struct CandidateArtifact {
    pub bundle_expirations: BTreeMap<String, (u64, u64)>,
    pub new_profile_verification: Verification,
    pub installation_allowed: bool,
    pub missing_proofs: Vec<&'static str>,
}
struct Identity {
    id: String,
    entitlements: Dictionary,
    profile: Vec<u8>,
    old_expiry: SystemTime,
}
fn seconds(t: SystemTime) -> Result<u64> {
    t.duration_since(UNIX_EPOCH).map(|d| d.as_secs()).map_err(|_| FAILURE.into())
}
fn read_profile(path: &Path) -> Result<Vec<u8>> {
    let meta = std::fs::symlink_metadata(path).map_err(|_| FAILURE)?;
    require(meta.is_file() && !meta.file_type().is_symlink() && meta.len() <= 256 * 1024)?;
    std::fs::read(path).map_err(|_| FAILURE.into())
}
/// Until every signed auxiliary object has an exact authorization policy,
/// refuse nonempty framework/dylib entitlements instead of stripping them.
fn authorize_auxiliary_entitlements(e: &Dictionary) -> Result<()> { require(e.is_empty()) }
fn macho(bytes: &[u8]) -> bool {
    matches!(bytes.get(..4), Some([0xfe,0xed,0xfa,0xce] | [0xce,0xfa,0xed,0xfe] |
        [0xfe,0xed,0xfa,0xcf] | [0xcf,0xfa,0xed,0xfe] | [0xca,0xfe,0xba,0xbe] |
        [0xbe,0xba,0xfe,0xca] | [0xca,0xfe,0xba,0xbf] | [0xbf,0xba,0xfe,0xca]))
}
fn require_complete_bundle_graph(files: &[std::path::PathBuf], known: &[std::path::PathBuf]) -> Result<()> {
    for file in files {
        if file.file_name().and_then(|s| s.to_str()) != Some("Info.plist") { continue; }
        let bundle = file.parent().ok_or(FAILURE)?;
        let directory = bundle.parent().and_then(Path::file_name).and_then(|s| s.to_str());
        if matches!(directory, Some("Frameworks" | "PlugIns" | "Watch" | "AppClips")) {
            // Same immediate-directory rule as the vendor signer's discovery,
            // regardless of suffix. Never silently omit a .bundle or custom ID.
            require(known.iter().any(|p| p == bundle))?;
        }
    }
    Ok(())
}
fn capture_code(files: &[std::path::PathBuf], nodes: &[nested::Node]) -> Result<BTreeMap<std::path::PathBuf, Dictionary>> {
    let executables: BTreeMap<_,_> = nodes.iter().map(|n| n.executable().map(|p| (p,n))).collect::<Result<_>>()?;
    let mut out = BTreeMap::new();
    for path in files.iter().filter(|p| p.is_file()) {
        let bytes = std::fs::read(path).map_err(|_| FAILURE)?;
        if !macho(&bytes) { continue; }
        let e = nested::read_entitlements(&bytes)?;
        match executables.get(path) {
            Some(node) if !node.framework => (),
            Some(_) => authorize_auxiliary_entitlements(&e)?,
            None => {
                require(path.extension().and_then(|s| s.to_str()) == Some("dylib"))?;
                authorize_auxiliary_entitlements(&e)?;
            }
        }
        out.insert(path.clone(), e);
    }
    require(executables.keys().all(|p| out.contains_key(p)))?;
    Ok(out)
}
/// No caller-controlled verification flags, cached UDID, legacy pairing path,
/// remapping options or credentials in diagnostic output exist at this boundary.
pub(crate) fn sign_copy(
    app: &Path, new_profiles: &[Vec<u8>], private_key_pkcs8: &[u8],
    certificate_der: &[u8], device: &PinnedDeviceTunnel,
) -> Result<CandidateArtifact> {
    sign_authenticated_copy(app, new_profiles, private_key_pkcs8, certificate_der,
        device.authenticated_udid(), SystemTime::now())
}
fn sign_authenticated_copy(
    app: &Path, new_profiles: &[Vec<u8>], key: &[u8], cert: &[u8], udid: &str, now: SystemTime,
) -> Result<CandidateArtifact> {
    use rsa::{pkcs8::DecodePrivateKey, traits::PublicKeyParts};
    require(!udid.is_empty() && !new_profiles.is_empty() && new_profiles.len() <= 128)?;
    // Reject permissive legacy PKCS1 and non-RSA2048 at this boundary.
    let rsa = rsa::RsaPrivateKey::from_pkcs8_der(key).map_err(|_| FAILURE)?;
    require(rsa.n().bits() == 2048)?;
    let x509 = x509_cert::Certificate::from_der(cert).map_err(|_| FAILURE)?;
    validate_key_certificate(key, &x509)?;
    let now_secs = seconds(now)?;
    require(now_secs >= x509.tbs_certificate.validity.not_before.to_unix_duration().as_secs()
        && now_secs < x509.tbs_certificate.validity.not_after.to_unix_duration().as_secs())?;
    let cert_expiry = UNIX_EPOCH + x509.tbs_certificate.validity.not_after.to_unix_duration();
    let meta = std::fs::symlink_metadata(app).map_err(|_| FAILURE)?;
    require(meta.is_dir() && !meta.file_type().is_symlink())?;
    let opts = Options::default();
    // walk rejects any symlink in the tree, before even reading identities.
    let mut files = vec![];
    crate::ipa_editor::walk(app, &mut files)?;
    let encryption = crate::ipa_editor::signing_encryption(app, &opts)?;
    require(!encryption.main_encrypted && encryption.embedded_encrypted == 0)?;
    let mut nodes = nested::inventory(app, &opts)?;
    require(nodes.iter().any(|n| n.path == app))?;
    require_complete_bundle_graph(&files, &nodes.iter().map(|n| n.path.clone()).collect::<Vec<_>>())?;
    let original_code = capture_code(&files, &nodes)?;
    let mut profiles = Vec::new();
    for (index, data) in new_profiles.iter().enumerate() {
        require(!data.is_empty() && data.len() <= 256 * 1024)?;
        let (p, v) = profile_with_verification(data, index)?;
        require(v.profile_verification == "verified")?;
        validate_profile(&p, cert, udid, now)?;
        // Even byte-identical duplicate candidates are ambiguous here.
        profiles.push((data.clone(), p));
    }
    let mut identities = BTreeMap::new();
    let mut assignments = BTreeMap::new();
    let mut receipts = BTreeMap::new();
    let mut team: Option<String> = None;
    for n in &nodes {
        if n.framework { continue; }
        let executable = n.executable()?;
        let bytes = std::fs::read(&executable).map_err(|_| FAILURE)?;
        let entitlements = nested::read_entitlements(&bytes)?;
        let old_data = read_profile(&n.path.join("embedded.mobileprovision"))?;
        // The installed profile is historical state, not new authorization.
        // It may be expired, but must still parse and cover the exact identity.
        let old = ProvisioningProfile::parse(&old_data).map_err(|_| FAILURE)?;
        authorize_exact(&n.id, &entitlements, &old)?;
        let index = unique_profile(&n.id, &entitlements, &profiles)?;
        let new = &profiles[index].1;
        authorize_renewal(&old, new, cert_expiry, now)?;
        if let Some(t) = &team { require(t == new.team_id())?; }
        else { team = Some(new.team_id().to_owned()); }
        receipts.insert(n.id.clone(), (seconds(expiry(&old)?)?, seconds(expiry(new)?)?));
        assignments.insert(n.id.clone(), index);
        identities.insert(n.id.clone(), Identity {
            id: n.id.clone(), entitlements,
            profile: profiles[index].0.clone(), old_expiry: expiry(&old)?,
        });
    }
    require(!identities.is_empty())?;
    for file in files.iter().filter(|f| f.is_file()) { nested::check_macho_file(file)?; }
    let team = team.ok_or(FAILURE)?;
    let signer = RustCryptoCmsSigner::from_der(key, cert, profiles[0].1.certificate_chain_der())
        .map_err(|_| FAILURE)?;
    // No rewrite(), prepare_app_groups(), constrain(), removal or ReuseMain.
    // Every validation above completes before the first modification.
    nodes.sort_by_key(|n| std::cmp::Reverse(n.path.components().count()));
    let entitlement_map: BTreeMap<_, _> = identities.values()
        .map(|i| (i.id.clone(), i.entitlements.clone())).collect();
    let main = nodes.iter().find(|n| n.path == app).ok_or(FAILURE)?;
    let mut settings = BundleSigningSettings::new(&team,
        entitlement_map.get(&main.id).ok_or(FAILURE)?.clone(), Some(&signer));
    settings.entitlements_by_bundle_id = entitlement_map.clone();
    for (id, index) in &assignments {
        settings.embedded_mobileprovisions_by_bundle_id.insert(id.clone(), &profiles[*index].0);
    }
    settings.embedded_mobileprovision = assignments.get(&main.id).map(|i| profiles[*i].0.as_slice());
    apple_codesign_quick::sign_bundle(app, &settings).map_err(|_| FAILURE)?;
    let final_nodes = nested::inventory(app, &opts)?;
    require(final_nodes.len() == nodes.len())?;
    for node in &final_nodes {
        let original = nodes.iter().find(|n| n.path == node.path).ok_or(FAILURE)?;
        require(node.id == original.id && node.info == original.info && node.framework == original.framework)?;
        if let Some(before) = identities.get(&node.id) {
            require(nested::read_entitlements(&std::fs::read(node.executable()?).map_err(|_| FAILURE)?)? == before.entitlements)?;
            let data = read_profile(&node.path.join("embedded.mobileprovision"))?;
            require(data == before.profile)?;
            let p = ProvisioningProfile::parse(&data).map_err(|_| FAILURE)?;
            require(expiry(&p)? > before.old_expiry)?;
        }
    }
    let mut final_files = vec![];
    crate::ipa_editor::walk(app, &mut final_files)?;
    require_complete_bundle_graph(&final_files, &final_nodes.iter().map(|n| n.path.clone()).collect::<Vec<_>>())?;
    require(capture_code(&final_files, &final_nodes)? == original_code)?;
    Ok(CandidateArtifact { bundle_expirations: receipts,
        installation_allowed: false,
        missing_proofs: vec!["trusted-running-installed-baseline", "output-code-cms-resource-verification", "foreground-approved-native-credentials"],
        new_profile_verification: Verification {
        profile_verification: "verified".into(), device_authorization: "checked".into(), warnings: vec![],
    }})
}

#[cfg(test)]
mod tests {
    use super::*;
    fn profile(id: &str, expiry_secs: u64, team: &str) -> ProvisioningProfile {
        // Synthetic CMS wrapper only. Policy tests do not grant Apple trust.
        use cms::{content_info::ContentInfo, signed_data::SignedData};
        use x509_cert::der::{asn1::OctetString, Encode};
        let mut ci = ContentInfo::from_der(include_bytes!("../tests/cms-fixtures/valid-test.der")).unwrap();
        let mut sd = ci.content.decode_as::<SignedData>().unwrap();
        let mut d = Dictionary::new();
        d.insert("TeamIdentifier".into(), Value::Array(vec![Value::String(team.into())]));
        d.insert("ExpirationDate".into(), Value::Date((UNIX_EPOCH + std::time::Duration::from_secs(expiry_secs)).into()));
        d.insert("Entitlements".into(), Value::Dictionary(entitlements(id, team)));
        let mut data = vec![];
        Value::Dictionary(d).to_writer_xml(&mut data).unwrap();
        sd.encap_content_info.econtent = Some(x509_cert::der::Any::from_der(
            &OctetString::new(data).unwrap().to_der().unwrap()).unwrap());
        ci.content = x509_cert::der::Any::from_der(&sd.to_der().unwrap()).unwrap();
        ProvisioningProfile::parse(&ci.to_der().unwrap()).unwrap()
    }
    fn entitlements(id: &str, team: &str) -> Dictionary {
        let mut d = Dictionary::new();
        d.insert("application-identifier".into(), format!("{team}.{id}").into());
        d.insert("com.apple.developer.team-identifier".into(), team.into());
        d
    }
    #[test] fn auxiliary_framework_and_dylib_entitlements_are_not_stripped() {
        assert!(authorize_auxiliary_entitlements(&Dictionary::new()).is_ok());
        for key in ["get-task-allow", "keychain-access-groups", "com.apple.security.application-groups"] {
            let mut entitlements = Dictionary::new();
            entitlements.insert(key.into(), true.into());
            assert!(authorize_auxiliary_entitlements(&entitlements).is_err());
        }
    }
    #[test] fn vendor_discovered_custom_executable_bundle_is_rejected() {
        let known = vec![std::path::PathBuf::from("/Mirsa.app/Frameworks/A.framework")];
        let normal = std::path::PathBuf::from("/Mirsa.app/Frameworks/A.framework/Info.plist");
        assert!(require_complete_bundle_graph(&[normal], &known).is_ok());
        for folder in ["Frameworks", "PlugIns", "Watch", "AppClips"] {
            let untracked = std::path::PathBuf::from(format!("/Mirsa.app/{folder}/Untracked.custom/Info.plist"));
            assert!(require_complete_bundle_graph(&[untracked], &known).is_err());
        }
    }
    #[test] fn preserve_exact_identity_no_fallback() {
        let p = profile("com.test.app", 2000, "TEAM");
        assert!(authorize_exact("com.test.app", &entitlements("com.test.app", "TEAM"), &p).is_ok());
        for (id, team) in [("com.other.app", "TEAM"), ("com.test.app", "OTHER")] {
            assert!(authorize_exact(id, &entitlements(id, team), &p).is_err());
        }
        assert!(authorize_exact("com.test.app", &Dictionary::new(), &p).is_err());
        assert!(authorize_exact("com.test.app", &entitlements("com.test.app", "TEAM"), &profile("*", 2000, "TEAM")).is_err());
    }
    #[test] fn groups_and_capabilities_must_not_drop_or_remap() {
        let p = profile("com.test.app", 2000, "TEAM");
        for key in ["keychain-access-groups", "com.apple.security.application-groups", "unknown-capability"] {
            let mut old = entitlements("com.test.app", "TEAM");
            old.insert(key.into(), Value::Array(vec![Value::String("group.original".into())]));
            assert!(authorize_exact("com.test.app", &old, &p).is_err());
        }
    }
    #[test] fn each_extension_must_advance_expiry_under_certificate() {
        let at = |s| UNIX_EPOCH + std::time::Duration::from_secs(s);
        let old = profile("com.test.app", 2000, "TEAM");
        assert!(authorize_renewal(&old, &profile("com.test.app", 2100, "TEAM"), at(2200), at(1000)).is_ok());
        for (expiry, certificate, now) in [(2000, 2200, 1000), (1999, 2200, 1000), (2100, 2099, 1000), (2100, 2200, 2100)] {
            assert!(authorize_renewal(&old, &profile("com.test.app", expiry, "TEAM"), at(certificate), at(now)).is_err());
        }
        let extension = profile("com.test.app.widget", 2000, "TEAM");
        assert!(authorize_renewal(&extension, &profile("com.test.app.widget", 2000, "TEAM"), at(2200), at(1000)).is_err());
    }
    #[test] fn duplicate_profiles_rejected_no_first_candidate_choice() {
        let e = entitlements("com.test.app", "TEAM");
        let p = || (vec![], profile("com.test.app", 2000, "TEAM"));
        assert_eq!(unique_profile("com.test.app", &e, &[p()]).unwrap(), 0);
        assert!(unique_profile("com.test.app", &e, &[p(), p()]).is_err());
        assert!(unique_profile("com.test.app.widget", &entitlements("com.test.app.widget", "TEAM"), &[p()]).is_err());
    }
    #[test] fn no_profile_or_untrusted_profile_never_mutates_copy() {
        // No key, tunnel or profile fixtures grant native authority.
        let dir = tempfile::tempdir().unwrap();
        let app = dir.path().join("Mirsa.app");
        std::fs::create_dir(&app).unwrap();
        let marker = app.join("marker");
        std::fs::write(&marker, b"unchanged").unwrap();
        assert!(sign_authenticated_copy(&app, &[], b"", b"", "", UNIX_EPOCH).is_err());
        assert_eq!(std::fs::read(marker).unwrap(), b"unchanged");
    }
}
