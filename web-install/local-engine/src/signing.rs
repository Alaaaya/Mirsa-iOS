//! Interactive source-only on-device signing. Never invoked by the desktop CLI.
use crate::{archive::VerifiedIpa, emit, err, pairing, private::State, secure_storage::{SecureStorage, ScopedStorage}, Result};
use apple_codesign_quick::ProvisioningProfile;
use isideload::{
    anisette::remote_v3::RemoteV3AnisetteProvider,
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::developer_session::{CertificatesApi, DeveloperSession, DeveloperTeam, DevicesApi, TeamsApi},
    sideload::{builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior}, cert_identity::CertificateIdentity, install::install_app_rsd, SideloaderBuilder},
    util::{callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox}, storage::SideloadingStorage},
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{future::Ready, path::{Path, PathBuf}, sync::Arc, time::{Duration, SystemTime}};
use x509_cert::der::Encode;
use zeroize::Zeroizing;

const BUNDLE: &str = "com.alaa.mirsa";
const MACHINE: &str = "Mirsa Open Minis local";
const RECEIPT: &str = "mirsa/identity-v1";

fn storage_error() -> crate::Error { err("PRIVATE_STORAGE", "Private local storage failed. No secret details were logged.") }
fn digest(data: &[u8]) -> String { format!("{:x}", Sha256::digest(data)) }
fn input(prompt: &str) -> Result<Zeroizing<String>> {
    let value = rpassword::prompt_password(prompt).map_err(|_| err("LOCAL_TERMINAL", "A local controlling terminal is required. Redirected input is not accepted."))?;
    if value.len() > 4096 { return Err(err("LOCAL_INPUT", "Local input is too long.")); }
    Ok(Zeroizing::new(value))
}
fn display_text(s: &str) -> String {
    s.chars().filter(|c| !c.is_control()).take(120).collect()
}
fn consent(url: &str) -> Result<()> {
    eprintln!("SOURCE-ONLY EXPERIMENT. Device pairing, sign/install and refresh have not passed an iPhone test.");
    eprintln!("Third-party anisette service: {url}");
    eprintln!("This service receives sensitive device/provisioning material, including identifier and adi_pb, websocket spim/ptm/tk, and possible resync sim/device_id/md_lu. It is not Apple or Mirsa.");
    eprintln!("Our code does not send your password, 2FA code or IPA to this service. Account-related provisioning material DOES reach this third party. Apple login/provisioning requests go to Apple over TLS. Nothing is uploaded to Mirsa.");
    eprintln!("Private Apple session, certificate key and anisette state are saved locally with mode 0600, not encrypted. Password is never saved. Existing Apple certificates are never automatically revoked.");
    eprintln!("Apple may register this device, create app IDs/profiles and a certificate. Refresh reuses the recorded account, team and certificate. The same bundle ID alone does not guarantee compatibility with a prior signing team or keychain groups. We never uninstall to force installation.");
    if input("Type AGREE to continue (input hidden): ")?.as_str() != "AGREE" {
        return Err(err("CONSENT_REQUIRED", "Third-party anisette and Apple changes were not approved."));
    }
    Ok(())
}
fn service_url(value: Option<String>) -> Result<String> {
    let value = value.ok_or_else(|| err("ANISETTE_URL_REQUIRED", "Specify an explicit trusted HTTPS --anisette-url. No default third party is contacted."))?;
    let parsed = url::Url::parse(&value).map_err(|_| err("ANISETTE_URL", "Invalid anisette URL."))?;
    if parsed.scheme() != "https" || parsed.host_str().is_none() || !parsed.username().is_empty()
        || parsed.password().is_some() || parsed.query().is_some() || parsed.fragment().is_some() {
        return Err(err("ANISETTE_URL", "Anisette requires HTTPS with no credentials, query or fragment."));
    }
    Ok(parsed.as_str().trim_end_matches('/').to_owned())
}
async fn two_factor(p: TwoFactorCallbackParams) -> std::result::Result<TwoFactorCallbackResponse, rootcause::Report> {
    use rootcause::prelude::*;
    eprintln!("Apple verification is required. Enter a code, 'devices', 'resend', 'sms ID', or 'abort'.");
    if p.last_error.is_some() { eprintln!("The previous Apple verification attempt was rejected."); }
    for number in p.numbers {
        eprintln!("SMS {} {}", number.id, display_text(&number.number_with_dial_code));
    }
    let answer = input("Apple verification (hidden): ").map_err(|_| report!("Local verification input unavailable"))?;
    match answer.trim() {
        "abort" | "" => Ok(TwoFactorCallbackResponse::Abort),
        "devices" => Ok(TwoFactorCallbackResponse::SendToDevices),
        "resend" => Ok(TwoFactorCallbackResponse::ResendCode),
        s if s.starts_with("sms ") => {
            let id = s[4..].parse::<u32>().map_err(|_| report!("Invalid SMS selection"))?;
            Ok(TwoFactorCallbackResponse::SendSms(id))
        }
        s if s.len() == 6 && s.bytes().all(|b| b.is_ascii_digit()) => Ok(TwoFactorCallbackResponse::SubmitCode(s.to_owned())),
        _ => bail!("Invalid verification input"),
    }
}
#[derive(Serialize, Deserialize, Clone, Debug)]
struct Identity {
    schema: u8,
    email_hash: String,
    team_id: String,
    udid: String,
    bundle_id: String,
    certificate_sha256: String,
    profile_uuid: String,
    expires_at: String,
    /// True only after installation_proxy explicitly reports Complete.
    installed: bool,
}
fn load_identity(store: &SecureStorage) -> Result<Option<Identity>> {
    store.retrieve(RECEIPT).map_err(|_| storage_error())?.map(|s| {
        let identity: Identity = serde_json::from_str(&s).map_err(|_| err("IDENTITY_STATE", "Saved identity is invalid."))?;
        if identity.schema != 1 || identity.bundle_id != BUNDLE || identity.team_id.is_empty()
            || identity.udid.is_empty() || identity.certificate_sha256.len() != 64 {
            return Err(err("IDENTITY_STATE", "Saved identity is incompatible."));
        }
        Ok(identity)
    }).transpose()
}
fn save_identity(store: &SecureStorage, identity: &Identity) -> Result<()> {
    let json = serde_json::to_string(identity).map_err(|_| storage_error())?;
    store.store(RECEIPT, &json).map_err(|_| storage_error())
}
async fn authenticate(email: &str, state: Arc<State>, url: String) -> Result<DeveloperSession> {
    let store = SecureStorage(state.clone());
    let server_key = format!("anisette/{}", digest(url.as_bytes()));
    let serial = match store.retrieve(&server_key).map_err(|_| storage_error())? {
        Some(s) => s,
        None => {
            // Stable local synthetic anisette serial, not an invented device UDID.
            let s = uuid::Uuid::new_v4().simple().to_string();
            store.store(&server_key, &s).map_err(|_| storage_error())?;
            s
        }
    };
    let provider = RemoteV3AnisetteProvider::new(&url, Box::new(ScopedStorage { store: SecureStorage(state.clone()), scope: server_key.clone() }), serial)
        .map_err(|_| err("ANISETTE_INIT", "Cannot initialize the explicitly selected anisette service."))?;
    let mut account = AppleAccount::builder(email).anisette_provider(provider)
        .err_429_retries(Some(2)).build().await
        .map_err(|_| err("APPLE_SESSION_INIT", "Apple/anisette session initialization failed. No private response was logged."))?;
    let session_key = format!("session/{}", digest(email.as_bytes()));
    if let Some(saved) = store.retrieve(&session_key).map_err(|_| storage_error())? {
        let spd: plist::Dictionary = plist::from_bytes(saved.as_bytes())
            .map_err(|_| err("SESSION_STATE", "Saved session is invalid."))?;
        account.spd = Some(spd);
        if let Ok(session) = DeveloperSession::from_account(&mut account).await {
            return Ok(session);
        }
        eprintln!("Saved Apple session expired or was rejected. Sign in locally again.");
        account.spd = None;
    }
    let password = input("Apple ID password (hidden, never saved): ")?;
    account.login(password.as_str(), two_factor).await
        .map_err(|_| err("APPLE_LOGIN", "Apple login or verification failed. No credentials were logged."))?;
    drop(password);
    let session = DeveloperSession::from_account(&mut account).await
        .map_err(|_| err("APPLE_DEVELOPER_SESSION", "Apple developer session could not be created."))?;
    let spd = account.spd.as_ref().ok_or_else(|| err("APPLE_SESSION_STATE", "Apple did not return reusable session state."))?;
    let mut xml = Vec::new();
    plist::to_writer_xml(&mut xml, spd).map_err(|_| storage_error())?;
    let xml = Zeroizing::new(String::from_utf8(xml).map_err(|_| storage_error())?);
    store.store(&session_key, xml.as_str()).map_err(|_| storage_error())?;
    Ok(session)
}
fn select_team(teams: Vec<DeveloperTeam>, old: Option<&Identity>) -> Result<DeveloperTeam> {
    if let Some(old) = old {
        return teams.into_iter().find(|t| t.team_id == old.team_id)
            .ok_or_else(|| err("REFRESH_TEAM", "Recorded Apple developer team is unavailable. No replacement was selected."));
    }
    if teams.len() == 1 { return Ok(teams.into_iter().next().unwrap()); }
    if teams.is_empty() { return Err(err("APPLE_TEAMS", "No developer team is available.")); }
    for (i, team) in teams.iter().enumerate() {
        eprintln!("{}  {}  {}", i + 1, display_text(&team.team_id), display_text(team.name.as_deref().unwrap_or("Unnamed")));
    }
    let selection = input("Developer team number (hidden): ")?.parse::<usize>()
        .map_err(|_| err("APPLE_TEAM_SELECTION", "Invalid developer team selection."))?;
    teams.into_iter().nth(selection.checked_sub(1).ok_or_else(|| err("APPLE_TEAM_SELECTION", "Invalid team selection."))?)
        .ok_or_else(|| err("APPLE_TEAM_SELECTION", "Invalid developer team selection."))
}
#[derive(Debug)]
struct ProfileInfo {
    uuid: String,
    expires: SystemTime,
    expires_string: String,
}
fn validate_profile(dict: &plist::Dictionary, bundle: &str, team: &str, udid: &str, cert: &str) -> Result<ProfileInfo> {
    let fail = || err("PROFILE_IDENTITY", "Signed provisioning profile does not match the recorded app, team, device or certificate.");
    let ent = dict.get("Entitlements").and_then(plist::Value::as_dictionary).ok_or_else(fail)?;
    let appid = format!("{team}.{bundle}");
    if ent.get("application-identifier").and_then(plist::Value::as_string) != Some(appid.as_str())
        || ent.get("com.apple.developer.team-identifier").and_then(plist::Value::as_string) != Some(team)
        || !dict.get("TeamIdentifier").and_then(plist::Value::as_array).is_some_and(|a| a.iter().any(|v| v.as_string() == Some(team)))
        || !dict.get("ProvisionedDevices").and_then(plist::Value::as_array).is_some_and(|a| a.iter().any(|v| v.as_string() == Some(udid)))
        || !dict.get("DeveloperCertificates").and_then(plist::Value::as_array).is_some_and(|a| a.iter().any(|v| v.as_data().is_some_and(|d| digest(d) == cert))) {
        return Err(fail());
    }
    let expiration = dict.get("ExpirationDate").and_then(plist::Value::as_date).ok_or_else(fail)?;
    let expires: SystemTime = expiration.into();
    if expires <= SystemTime::now() + Duration::from_secs(60) {
        return Err(err("PROFILE_EXPIRED", "Signed provisioning profile has expired or expires too soon."));
    }
    let uuid = dict.get("UUID").and_then(plist::Value::as_string).filter(|s| !s.is_empty()).ok_or_else(fail)?.to_owned();
    Ok(ProfileInfo { uuid, expires, expires_string: expiration.to_xml_format() })
}
fn signed_identity(app: &Path, bundle: &str, team: &str, udid: &str, cert: &str) -> Result<ProfileInfo> {
    let dict = plist::Value::from_file(app.join("Info.plist")).map_err(|_| err("SIGNED_INFO", "Cannot read signed Info.plist."))?;
    if dict.as_dictionary().and_then(|d| d.get("CFBundleIdentifier")).and_then(plist::Value::as_string) != Some(bundle) {
        return Err(err("SIGNED_BUNDLE_CHANGED", "Signer changed the bundle identifier. Installation was refused to protect existing app data."));
    }
    let data = std::fs::read(app.join("embedded.mobileprovision")).map_err(|_| err("SIGNED_PROFILE", "Signed provisioning profile is missing."))?;
    let profile = ProvisioningProfile::parse(&data).map_err(|_| err("SIGNED_PROFILE", "Signed provisioning profile cannot be parsed."))?;
    validate_profile(profile.plist(), bundle, team, udid, cert)
}
fn validate_extensions(root: &Path, team: &str, udid: &str, cert: &str, earliest: &mut ProfileInfo) -> Result<()> {
    // Only inspect app/appex bundles. Frameworks carry signatures, not their own profiles.
    for entry in std::fs::read_dir(root).map_err(|_| err("SIGNED_BUNDLE", "Cannot inspect signed app bundles."))? {
        let path = entry.map_err(|_| err("SIGNED_BUNDLE", "Cannot inspect signed app bundles."))?.path();
        let m = std::fs::symlink_metadata(&path).map_err(|_| err("SIGNED_BUNDLE", "Cannot inspect signed app bundles."))?;
        if m.file_type().is_symlink() { return Err(err("SIGNED_SYMLINK", "Signed bundle unexpectedly contains a symlink.")); }
        if !m.is_dir() { continue; }
        if path.extension().is_some_and(|v| v == "appex" || v == "app") {
            let info = plist::Value::from_file(path.join("Info.plist")).map_err(|_| err("SIGNED_INFO", "Cannot read signed extension identity."))?;
            let bundle = info.as_dictionary().and_then(|d| d.get("CFBundleIdentifier")).and_then(plist::Value::as_string)
                .filter(|s| s.starts_with(&format!("{BUNDLE}."))).ok_or_else(|| err("SIGNED_EXTENSION", "Signed extension is outside the Mirsa bundle identity."))?;
            let extension = signed_identity(&path, bundle, team, udid, cert)?;
            if extension.expires < earliest.expires {
                earliest.expires = extension.expires;
                earliest.expires_string = extension.expires_string;
            }
        }
        validate_extensions(&path, team, udid, cert, earliest)?;
    }
    Ok(())
}
pub async fn install(ipa: PathBuf, sha256: String, state_dir: PathBuf, refresh: bool, anisette_url: Option<String>, port: u16) -> Result<()> {
    // main enforces ARM64+opt-in before any file access, terminal prompt or network.
    let verified = VerifiedIpa::open(&ipa, &sha256)?;
    if verified.bundle_id != BUNDLE {
        return Err(err("MIRSA_BUNDLE_REQUIRED", "Only com.alaa.mirsa is supported. No new bundle identity will be substituted."));
    }
    let url = service_url(anisette_url)?;
    let state = Arc::new(State::open(&state_dir)?);
    let _lock = state.lock()?;
    let store = SecureStorage(state.clone());
    let previous = load_identity(&store)?;
    if refresh && previous.is_none() { return Err(err("REFRESH_IDENTITY", "Refresh requires a previously saved local signing identity.")); }
    // Establish real device identity before asking for any Apple credentials.
    let connection = pairing::connect(&state, port).await?;
    let udid = connection.handshake.properties.get("UniqueDeviceID").and_then(plist::Value::as_string)
        .filter(|s| !s.is_empty()).ok_or_else(|| err("DEVICE_IDENTITY", "Authenticated RSD did not provide a UniqueDeviceID. No guessed UDID is accepted."))?.to_owned();
    let device_name = connection.handshake.properties.get("DeviceName").and_then(plist::Value::as_string)
        .unwrap_or("Mirsa on-device iPhone").to_owned();
    if previous.as_ref().is_some_and(|p| p.udid != udid) {
        return Err(err("REFRESH_DEVICE", "Pairing is for a different device. Saved signing identity was not changed."));
    }
    drop(connection);
    consent(&url)?;
    // rustls provider is explicit to avoid ring/aws-lc ambiguity, TLS checks remain enabled.
    let _ = rustls::crypto::ring::default_provider().install_default();
    let email = match store.retrieve("mirsa/account-email").map_err(|_| storage_error())? {
        Some(email) => email,
        None => input("Apple ID email (hidden): ")?.trim().to_owned(),
    };
    if email.is_empty() || email.len() > 254 || !email.contains('@') {
        return Err(err("APPLE_EMAIL", "A valid local Apple ID email is required."));
    }
    let email_hash = digest(email.as_bytes());
    if previous.as_ref().is_some_and(|p| p.email_hash != email_hash) {
        return Err(err("REFRESH_ACCOUNT", "Saved Apple account does not match the recorded identity."));
    }
    let mut session = authenticate(&email, state.clone(), url).await?;
    let teams = session.list_teams().await.map_err(|_| err("APPLE_TEAMS", "Cannot list Apple developer teams."))?;
    let team = select_team(teams, previous.as_ref())?;
    if let Some(old) = &previous {
        if store.retrieve_data(&format!("{email_hash}/key")).map_err(|_| storage_error())?.is_none() {
            return Err(err("REFRESH_PRIVATE_KEY", "The original private key is missing. No replacement certificate will be created."));
        }
        let certs = session.list_ios_certs(&team).await.map_err(|_| err("REFRESH_CERTIFICATE", "Cannot check the original certificate. Refresh stopped."))?;
        if !certs.iter().any(|c| c.machine_name.as_deref() == Some(MACHINE) && c.machine_id.is_some()
            && c.cert_content.as_ref().is_some_and(|d| digest(d.as_ref()) == old.certificate_sha256)) {
            return Err(err("REFRESH_CERTIFICATE", "The original certificate is missing or revoked. No replacement or revocation was attempted."));
        }
    }
    session.ensure_device_registered(&team, &device_name, &udid, None).await
        .map_err(|_| err("APPLE_DEVICE_REGISTRATION", "Apple device registration failed."))?;
    // The patched upstream refuses certificate creation once this identity was established.
    let max_certs: MaxCertsBehavior<MaxCertsCallbackBox> = MaxCertsBehavior::Error;
    let identity = CertificateIdentity::retrieve(MACHINE, &email, &mut session, &team, &store, &max_certs).await
        .map_err(|_| err("APPLE_CERTIFICATE", "Cannot reuse/create the local certificate. Existing certificates were not revoked; certificate limits require your decision."))?;
    let cert_der = identity.certificate.to_der().map_err(|_| err("APPLE_CERTIFICATE", "Cannot read signing certificate."))?;
    let fingerprint = digest(&cert_der);
    drop(identity);
    if previous.as_ref().is_some_and(|p| p.certificate_sha256 != fingerprint) {
        return Err(err("REFRESH_CERTIFICATE_CHANGED", "Signing identity changed. Installation was refused."));
    }
    store.store("mirsa/require-existing-certificate", "true").map_err(|_| storage_error())?;
    store.store("mirsa/account-email", &email).map_err(|_| storage_error())?;
    let app = verified.extract_private()?;
    let mut sideloader: isideload::sideload::sideloader::Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox> =
        SideloaderBuilder::new(session, email)
            .machine_name(MACHINE.to_owned()).storage(Box::new(SecureStorage(state.clone())))
            .max_certs_behavior(MaxCertsBehavior::Error)
            .extensions_behavior(ExtensionsBehaviorSelection::Fixed(ExtensionsBehavior::RegisterAll))
            .delete_app_after_install(false).build();
    eprintln!("Signing Mirsa locally. No app data is uploaded to Mirsa.");
    let (signed, _) = sideloader.sign_app(app, Some(team.clone()), false, None::<fn(f32) -> Ready<()>>, None, Some(&udid)).await
        .map_err(|_| err("LOCAL_SIGNING", "Local signing/provisioning failed. Nothing was installed and no certificate was revoked."))?;
    let mut profile = signed_identity(&signed, BUNDLE, &team.team_id, &udid, &fingerprint)?;
    validate_extensions(&signed, &team.team_id, &udid, &fingerprint, &mut profile)?;
    let mut receipt = Identity {
        schema: 1, email_hash, team_id: team.team_id.clone(), udid: udid.clone(), bundle_id: BUNDLE.to_owned(),
        certificate_sha256: fingerprint, profile_uuid: profile.uuid, expires_at: profile.expires_string, installed: false,
    };
    // Persist before device side effects. Failure after Complete is reported distinctly.
    save_identity(&store, &receipt)?;
    let mut connection = pairing::connect(&state, port).await?;
    if connection.handshake.properties.get("UniqueDeviceID").and_then(plist::Value::as_string) != Some(udid.as_str()) {
        return Err(err("INSTALL_DEVICE_CHANGED", "Device identity changed before installation. Installation was refused."));
    }
    // A unique AFC basename avoids stale PublicStaging trees on retry/refresh.
    // The outer .app directory name is not the bundle identifier or signed resource.
    let upload = signed.with_file_name(format!("Mirsa-{}.app", uuid::Uuid::new_v4()));
    std::fs::rename(&signed, &upload).map_err(|_| err("LOCAL_UPLOAD_PATH", "Cannot prepare a unique local installation path."))?;
    eprintln!("Installing the signed bundle over the saved LocalDevVPN pairing. Developer Mode/trust may be required on device.");
    let installed = tokio::time::timeout(Duration::from_secs(900),
        install_app_rsd(&mut connection.handle, &mut connection.handshake, &upload, |_| {})).await;
    match installed {
        Ok(Ok(())) => {}
        Ok(Err(_)) | Err(_) => return Err(err("INSTALL_NOT_CONFIRMED", "Device installation did not confirm completion. Check the device before retrying. No uninstall was attempted.")),
    }
    receipt.installed = true;
    if save_identity(&store, &receipt).is_err() {
        emit(json!({"ok":false,"stage":"installed_receipt_failed","installed":true,"bundle_id":BUNDLE,
            "expires_at":receipt.expires_at,"message":"Device confirmed install, but the local receipt update failed."}));
        return Ok(());
    }
    emit(json!({"ok":true,"stage":"installed","installed":true,"bundle_id":BUNDLE,
        "expires_at":receipt.expires_at,"profile_uuid":receipt.profile_uuid,"refresh":previous.is_some(),
        "automatic_refresh":false}));
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    fn profile() -> plist::Dictionary {
        let mut d = plist::Dictionary::new();
        let mut e = plist::Dictionary::new();
        e.insert("application-identifier".into(), format!("TEAM.{BUNDLE}").into());
        e.insert("com.apple.developer.team-identifier".into(), "TEAM".into());
        d.insert("Entitlements".into(), e.into());
        d.insert("TeamIdentifier".into(), vec![plist::Value::String("TEAM".into())].into());
        d.insert("ProvisionedDevices".into(), vec![plist::Value::String("UDID".into())].into());
        d.insert("DeveloperCertificates".into(), vec![plist::Value::Data(b"cert".to_vec())].into());
        d.insert("UUID".into(), "PROFILE".into());
        d.insert("ExpirationDate".into(), plist::Date::from(SystemTime::now() + Duration::from_secs(3600)).into());
        d
    }
    #[test]
    fn profile_identity_and_real_expiry() {
        let p = profile();
        let good = validate_profile(&p, BUNDLE, "TEAM", "UDID", &digest(b"cert")).unwrap();
        assert!(good.expires > SystemTime::now());
        for (bundle, team, device, cert) in [("other", "TEAM", "UDID", digest(b"cert")), (BUNDLE, "OTHER", "UDID", digest(b"cert")), (BUNDLE, "TEAM", "OTHER", digest(b"cert")), (BUNDLE, "TEAM", "UDID", digest(b"bad"))] {
            assert!(validate_profile(&p, bundle, team, device, &cert).is_err());
        }
        let mut expired = p;
        expired.insert("ExpirationDate".into(), plist::Date::from(SystemTime::UNIX_EPOCH).into());
        assert_eq!(validate_profile(&expired, BUNDLE, "TEAM", "UDID", &digest(b"cert")).unwrap_err().code, "PROFILE_EXPIRED");
    }
    #[test]
    fn no_implicit_anisette_and_https_only() {
        assert!(service_url(None).is_err());
        for bad in ["http://ani.example", "https://u:p@ani.example", "https://ani.example/?token=x", "https://ani.example/#x"] {
            assert!(service_url(Some(bad.into())).is_err());
        }
        assert_eq!(service_url(Some("https://ani.example".into())).unwrap(), "https://ani.example");
        assert_eq!(service_url(Some("https://ani.example/prefix///".into())).unwrap(), "https://ani.example/prefix");
    }
    #[test]
    fn refuse_silent_bundle_suffix_change() {
        let temp = tempfile::tempdir().unwrap();
        let mut info = plist::Dictionary::new();
        info.insert("CFBundleIdentifier".into(), format!("{BUNDLE}.TEAM").into());
        plist::to_file_xml(temp.path().join("Info.plist"), &info).unwrap();
        assert_eq!(signed_identity(temp.path(), BUNDLE, "TEAM", "UDID", "cert").unwrap_err().code, "SIGNED_BUNDLE_CHANGED");
    }
}
