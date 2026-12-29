//! On-device sideloader for AirCard ("Apps" tab).
//!
//! Built on two MIT-licensed crates:
//!   * isideload (github.com/nab138/isideload): Apple ID login (GSA/SRP + 2FA),
//!     anisette, free development certificate / App ID / provisioning profile
//!     management, and bundle signing (via apple-codesign-quick, LGPL-2.1+).
//!   * idevice (github.com/jkcoxson/idevice): AFC + installation_proxy over the
//!     loopback RSD/Lockdown tunnel that AirCard already opens for its other
//!     features (see `exploit::connect_tunnel`).
//!
//! No code from SideStore, AltStore, SideInstaller or LiveContainer is used.
//!
//! Secrets never live on disk here: every value isideload wants to persist
//! (anisette state, the certificate private key, ...) goes through a key/value
//! store implemented by the Swift side on top of the iOS Keychain.

use std::ffi::{c_char, c_void, CStr, CString};
use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};

use isideload::anisette::remote_v3::RemoteV3AnisetteProvider;
use isideload::auth::apple_account::{
    AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse,
};
use isideload::dev::app_ids::AppIdsApi;
use isideload::dev::certificates::{CertificatesApi, DevelopmentCertificate};
use isideload::dev::developer_session::DeveloperSession;
use isideload::dev::devices::DevicesApi;
use isideload::dev::teams::{DeveloperTeam, TeamsApi};
use isideload::sideload::builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior};
use isideload::sideload::cert_identity::CertificateIdentity;
use isideload::sideload::sideloader::Sideloader;
use isideload::sideload::{SideloaderBuilder, TeamSelection};
use isideload::util::callbacks::{
    ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox, MaxCertsCallbackFuture,
};
use isideload::util::storage::SideloadingStorage;
use rootcause::prelude::*;
use tokio::sync::Mutex as AsyncMutex;

use crate::exploit::{self, AppDeviceTunnel, Logger};
use crate::ffi_util::{cstr, opt_str};

mod activation;
mod store_install;
mod token_session;

const MACHINE_NAME: &str = "Mirsa";

// AFC PublicStaging and Apple session signing must not overlap between callers.
fn install_lock() -> &'static AsyncMutex<()> {
    static LOCK: OnceLock<AsyncMutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| AsyncMutex::new(()))
}

// ---------------------------------------------------------------------------
// FFI types

/// Key/value store implemented by Swift on top of the Keychain.
/// `get` returns a malloc'd C string (freed here with `free`) or NULL.
/// `set` with an empty value deletes the key.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct ALKeyValueStore {
    pub ctx: *mut c_void,
    pub get: Option<extern "C" fn(ctx: *mut c_void, key: *const c_char) -> *mut c_char>,
    pub set: Option<extern "C" fn(ctx: *mut c_void, key: *const c_char, value: *const c_char)>,
}
unsafe impl Send for ALKeyValueStore {}
unsafe impl Sync for ALKeyValueStore {}

/// Blocking prompt into Swift. Receives a JSON description of what is needed
/// and returns a malloc'd answer string (freed here), or NULL to abort.
///   2FA answers:      "code:123456" | "sms:<id>" | "devices" | "resend" | "abort"
///   max-certs answer: comma separated certificate serials to revoke, or "" to abort
pub type ALPromptCb = Option<extern "C" fn(ctx: *mut c_void, json: *const c_char) -> *mut c_char>;

/// Progress callback: fraction 0...1 and a short stage label.
pub type ALProgressCb = Option<extern "C" fn(ctx: *mut c_void, fraction: f64, stage: *const c_char)>;

#[derive(Clone, Copy)]
struct SendPtr(usize);
unsafe impl Send for SendPtr {}
unsafe impl Sync for SendPtr {}

// ---------------------------------------------------------------------------
// Keychain-backed storage

#[derive(Clone, Copy)]
struct SwiftStorage(ALKeyValueStore);

impl SideloadingStorage for SwiftStorage {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        let set = self.0.set.ok_or_else(|| report!("storage not configured"))?;
        let k = CString::new(key).map_err(|e| report!("bad key: {e}"))?;
        let v = CString::new(value).map_err(|e| report!("bad value: {e}"))?;
        set(self.0.ctx, k.as_ptr(), v.as_ptr());
        Ok(())
    }

    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        let get = self.0.get.ok_or_else(|| report!("storage not configured"))?;
        let k = CString::new(key).map_err(|e| report!("bad key: {e}"))?;
        let p = get(self.0.ctx, k.as_ptr());
        if p.is_null() {
            return Ok(None);
        }
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
        unsafe { libc::free(p as *mut c_void) };
        Ok(if s.is_empty() { None } else { Some(s) })
    }

    fn delete(&self, key: &str) -> Result<(), Report> {
        self.store(key, "")
    }
}

static STORAGE: OnceLock<std::sync::Mutex<Option<SwiftStorage>>> = OnceLock::new();

fn storage() -> Result<SwiftStorage, String> {
    STORAGE
        .get_or_init(|| std::sync::Mutex::new(None))
        .lock()
        .map_err(|_| "storage lock poisoned".to_string())?
        .ok_or_else(|| "Keychain storage was not configured (al_sl_set_storage)".to_string())
}

// ---------------------------------------------------------------------------
// Session

struct Session {
    imported_token_expiry: Option<u64>,
    export_state: Option<(activation::Lease, String)>,
    export_failure: Option<token_session::ExportFailure>,
    email: String,
    team: DeveloperTeam,
    sideloader: Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>,
    identity: Option<Arc<CertificateIdentity>>,
    prompt: SendPtr,
    prompt_ctx: SendPtr,
}

static SESSION: OnceLock<AsyncMutex<Option<Session>>> = OnceLock::new();
fn session_lock() -> &'static AsyncMutex<Option<Session>> {
    SESSION.get_or_init(|| AsyncMutex::new(None))
}

static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
fn runtime() -> &'static tokio::runtime::Runtime {
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .thread_stack_size(16 * 1024 * 1024)
            .thread_name("mirsa-sideload")
            .build()
            .expect("tokio runtime")
    })
}

fn init_crypto() {
    static ONCE: OnceLock<()> = OnceLock::new();
    ONCE.get_or_init(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();
    });
}

/// Call a Swift prompt on a blocking thread and return its answer.
async fn ask(prompt: SendPtr, ctx: SendPtr, json: String) -> Option<String> {
    tokio::task::spawn_blocking(move || {
        let cb: extern "C" fn(*mut c_void, *const c_char) -> *mut c_char =
            unsafe { std::mem::transmute(prompt.0) };
        let c = CString::new(json).ok()?;
        let p = cb(ctx.0 as *mut c_void, c.as_ptr());
        if p.is_null() {
            return None;
        }
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
        unsafe { libc::free(p as *mut c_void) };
        Some(s)
    })
    .await
    .ok()
    .flatten()
}

fn max_certs_box(prompt: SendPtr, ctx: SendPtr) -> MaxCertsCallbackBox {
    Box::new(move |certs: Vec<DevelopmentCertificate>| -> MaxCertsCallbackFuture {
        Box::pin(async move {
            let list: Vec<serde_json::Value> = certs
                .iter()
                .map(|c| {
                    serde_json::json!({
                        "name": c.name.clone().unwrap_or_default(),
                        "machine_name": c.machine_name.clone().unwrap_or_default(),
                        "serial": c.serial_number.clone().unwrap_or_default(),
                    })
                })
                .collect();
            let json = serde_json::json!({ "kind": "max_certs", "certs": list }).to_string();
            match ask(prompt, ctx, json).await {
                Some(a) if !a.trim().is_empty() => Ok(Some(
                    a.split(',').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect(),
                )),
                _ => Ok(None),
            }
        })
    })
}

fn build_sideloader(
    dev_session: DeveloperSession,
    email: &str,
    store: SwiftStorage,
    prompt: SendPtr,
    ctx: SendPtr,
) -> Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox> {
    SideloaderBuilder::<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>::new(
        dev_session,
        email.to_string(),
    )
    .team_selection(TeamSelection::First)
    .max_certs_behavior(MaxCertsBehavior::Prompt(max_certs_box(prompt, ctx)))
    .extensions_behavior(ExtensionsBehaviorSelection::Fixed(ExtensionsBehavior::ReuseMain))
    .storage(Box::new(store))
    .machine_name(MACHINE_NAME.to_string())
    .delete_app_after_install(true)
    .build()
}

fn err_string(e: impl std::fmt::Display) -> String {
    format!("{e}")
}

async fn login(
    activation_lease: activation::Lease,
    email: String,
    password: String,
    anisette_url: Option<String>,
    prompt: SendPtr,
    ctx: SendPtr,
) -> Result<serde_json::Value, String> {
    activation::apply(activation_lease, || ())?;
    init_crypto();
    let store = storage()?;

    let capture = token_session::AnisetteCapture::new(store);
    let captured = capture.snapshot.clone();
    let export_url = anisette_url.clone().filter(|u| !u.is_empty())
        .unwrap_or_else(|| "https://ani.iloader.app".into());
    let mut provider = RemoteV3AnisetteProvider::default()
        .map_err(err_string)?
        .set_storage(Box::new(capture))
        .set_serial_number("0".to_string());
    if let Some(url) = anisette_url.filter(|u| !u.is_empty()) {
        provider = provider.set_url(&url);
    }

    let two_fa = move |params: TwoFactorCallbackParams| async move {
        let mut v = serde_json::to_value(&params).unwrap_or_default();
        if let Some(obj) = v.as_object_mut() {
            obj.insert("kind".into(), "two_factor".into());
        }
        let answer = ask(prompt, ctx, v.to_string()).await.unwrap_or_default();
        let a = answer.trim();
        Ok(if let Some(code) = a.strip_prefix("code:") {
            TwoFactorCallbackResponse::SubmitCode(code.trim().to_string())
        } else if let Some(id) = a.strip_prefix("sms:") {
            TwoFactorCallbackResponse::SendSms(id.trim().parse().unwrap_or(0))
        } else if a == "devices" {
            TwoFactorCallbackResponse::SendToDevices
        } else if a == "resend" {
            TwoFactorCallbackResponse::ResendCode
        } else {
            TwoFactorCallbackResponse::Abort
        })
    };

    let mut account = AppleAccount::builder(&email)
        .anisette_provider(provider)
        .login(&password, two_fa)
        .await
        .map_err(|e| format!("Apple ID sign-in failed: {e}"))?;

    let (first, last) = account.get_name().unwrap_or_default();
    // Same single xcode token request as DeveloperSession::from_account, captured before move.
    let token = account.get_app_token("xcode.auth").await
        .map_err(|_| "Developer session failed".to_string())?;
    let adsid = account.spd.as_ref().and_then(|d| d.get("adsid"))
        .and_then(|v| v.as_string()).ok_or("Developer session failed")?.to_string();
    let mut dev_session = DeveloperSession::new(token.clone(), adsid.clone(),
        account.grandslam_client.clone(), account.anisette_generator.clone());

    let teams = dev_session
        .list_teams()
        .await
        .map_err(|e| format!("Could not list developer teams: {e}"))?;
    let team = teams
        .into_iter()
        .next()
        .ok_or_else(|| "This Apple ID has no developer team".to_string())?;

    // A bad/unsupported snapshot must not discard a successful manual login.
    // Explicit export later reports failure without replaying the password.
    let (export_state, export_failure) = match token_session::capture_export(
        &captured, &email, &adsid, &token, &team.team_id, &export_url) {
        Ok(json) => (Some((activation_lease, json)), None),
        Err(reason) => (None, Some(reason)),
    };
    let sideloader = build_sideloader(dev_session, &email, store, prompt, ctx);
    let info = serde_json::json!({
        "email": email,
        "name": format!("{first} {last}").trim().to_string(),
        "team_id": team.team_id,
        "team_name": team.name.clone().unwrap_or_default(),
        "team_type": team.r#type.clone().unwrap_or_default(),
    });

    let mut active = session_lock().lock().await;
    activation::apply(activation_lease, || *active = Some(Session {
        imported_token_expiry: None,
        export_state,
        export_failure,
        email,
        team,
        sideloader,
        identity: None,
        prompt,
        prompt_ctx: ctx,
    }))?;
    Ok(info)
}

async fn identity(s: &mut Session) -> Result<Arc<CertificateIdentity>, String> {
    if let Some(id) = &s.identity {
        return Ok(id.clone());
    }
    let store = storage()?;
    let behavior: MaxCertsBehavior<MaxCertsCallbackBox> =
        MaxCertsBehavior::Prompt(max_certs_box(s.prompt, s.prompt_ctx));
    let id = CertificateIdentity::retrieve(
        MACHINE_NAME,
        &s.email,
        s.sideloader.get_dev_session(),
        &s.team,
        &store,
        &behavior,
    )
    .await
    .map_err(|e| format!("Could not get the development certificate: {e}"))?;
    let id = Arc::new(id);
    s.identity = Some(id.clone());
    Ok(id)
}

/// Explicit signing intent. Restoring or inspecting an imported session must
/// remain read-only; only a caller about to sign should prepare its identity.
async fn prepare_signing_identity() -> Result<serde_json::Value, String> {
    let mut guard = session_lock().lock().await;
    let s = guard.as_mut().ok_or_else(|| "Not signed in".to_string())?;
    // Imported expiry 0 means unknown (the restore path uses the same convention).
    // Reject a known-expired token before identity() can load or create a cert.
    if let Some(expiry) = s.imported_token_expiry.filter(|expiry| *expiry != 0) {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_err(|_| "Sign-in needed: developer session could not be validated".to_string())?
            .as_secs();
        if expiry <= now {
            return Err("Sign-in needed: developer session could not be validated".into());
        }
    }
    let id = identity(s).await?;
    Ok(serde_json::json!({
        "email": s.email,
        "team_id": s.team.team_id,
        "team_name": s.team.name.clone().unwrap_or_default(),
        "team_type": s.team.r#type.clone().unwrap_or_default(),
        "certificate_loaded": true,
        "cert_serial": id.get_serial_number(),
        "cert_expires": time_to_unix(&id.certificate.tbs_certificate.validity.not_after),
    }))
}

fn time_to_unix(t: &x509_cert::time::Time) -> u64 {
    t.to_unix_duration().as_secs()
}

async fn account_info() -> Result<serde_json::Value, String> {
    let mut guard = session_lock().lock().await;
    let s = guard.as_mut().ok_or_else(|| "Not signed in".to_string())?;
    if s.imported_token_expiry.is_some() {
        return token_session::refresh_imported(&mut guard).await;
    }
    let id = identity(s).await?;
    let team = s.team.clone();
    let ids = s
        .sideloader
        .get_dev_session()
        .list_app_ids(&team, None)
        .await
        .map_err(|e| format!("Could not list App IDs: {e}"))?;
    let app_ids: Vec<serde_json::Value> = ids
        .app_ids
        .iter()
        .map(|a| {
            serde_json::json!({
                "identifier": a.identifier,
                "name": a.name,
                "expires": a.expiration_date.map(|d| {
                    std::time::SystemTime::from(d)
                        .duration_since(std::time::UNIX_EPOCH)
                        .map(|x| x.as_secs())
                        .unwrap_or(0)
                }),
            })
        })
        .collect();
    // Is the certificate we sign with still active on Apple's side? A revoked
    // certificate keeps already-installed apps running for a while, but iOS
    // refuses any new code signed with it (what LiveContainer reports as
    // "Certificate: Revoked").
    let want = id.get_serial_number().trim_start_matches('0').to_uppercase();
    let cert_status = match s.sideloader.get_dev_session().list_all_development_certs(&team, None).await {
        Ok(list) => {
            let found = list.iter().any(|c| {
                c.serial_number.as_deref().unwrap_or("").trim_start_matches('0').to_uppercase() == want
            });
            let others: Vec<String> = list
                .iter()
                .map(|c| format!("{} ({})", c.serial_number.clone().unwrap_or_default(), c.machine_name.clone().unwrap_or_default()))
                .collect();
            serde_json::json!({ "active": found, "on_account": others })
        }
        Err(e) => serde_json::json!({ "error": format!("{e}") }),
    };
    Ok(serde_json::json!({
        "cert_status": cert_status,
        "email": s.email,
        "team_id": team.team_id,
        "team_name": team.name.clone().unwrap_or_default(),
        "cert_serial": id.get_serial_number(),
        "cert_expires": time_to_unix(&id.certificate.tbs_certificate.validity.not_after),
        "app_ids_available": ids.available_quantity,
        "app_ids_max": ids.max_quantity,
        "app_ids": app_ids,
    }))
}

fn profile_expiry(bundle_dir: &Path) -> Option<u64> {
    let data = std::fs::read(bundle_dir.join("embedded.mobileprovision")).ok()?;
    let profile = apple_codesign_quick::ProvisioningProfile::parse(&data).ok()?;
    match profile.plist().get("ExpirationDate")? {
        plist::Value::Date(d) => std::time::SystemTime::from(*d)
            .duration_since(std::time::UNIX_EPOCH)
            .ok()
            .map(|d| d.as_secs()),
        _ => None,
    }
}

fn read_info(bundle_dir: &Path) -> plist::Dictionary {
    plist::Value::from_file(bundle_dir.join("Info.plist"))
        .ok()
        .and_then(|v| v.into_dictionary())
        .unwrap_or_default()
}

/// Copy already-extracted inputs too. The caller may close its sheet, but this
/// operation owns all bytes AFC will read. Existing walk rejects links/special
/// files and bounds count/depth, avoiding a second archive parser.
fn snapshot_app(workspace: &crate::install_workspace::InstallWorkspace, source: &Path) -> Result<PathBuf, String> {
    let metadata = std::fs::symlink_metadata(source)
        .map_err(|e| format!("Preparing extracted app: {e}"))?;
    if metadata.file_type().is_symlink() || !metadata.is_dir() {
        return Err("Preparing extracted app: expected a real app directory".into());
    }
    let mut paths = Vec::new();
    crate::ipa_editor::walk(source, &mut paths)
        .map_err(|e| format!("Preparing extracted app: {e}"))?;
    let target = workspace.root().join("Owned.app");
    std::fs::create_dir(&target).map_err(|e| format!("Preparing extracted app: {e}"))?;
    let mut total = 0u64;
    for path in paths {
        let relative = path.strip_prefix(source).map_err(|_| "Preparing extracted app: invalid relative path")?;
        let output = target.join(relative);
        let meta = std::fs::symlink_metadata(&path).map_err(|e| format!("Preparing extracted app: {e}"))?;
        if meta.is_dir() {
            std::fs::create_dir_all(output).map_err(|e| format!("Preparing extracted app: {e}"))?;
        } else {
            // Same IPA budget as the signing path: a real App Store app
            // extracts to several GiB (TikTok 47.9.0 is 4-6 GiB), so the old
            // hardcoded 512 MiB / 4 GiB pair would reject it again here after
            // signing succeeded.
            if !meta.is_file() || meta.file_type().is_symlink() {
                return Err("Preparing extracted app: invalid file type".into());
            }
            if meta.len() > crate::ipa_editor::IPA_FILE_LIMIT {
                let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("?");
                return Err(format!("Preparing extracted app: file '{name}' is {} (limit {})", crate::ipa_editor::human_bytes(meta.len()), crate::ipa_editor::human_bytes(crate::ipa_editor::IPA_FILE_LIMIT)));
            }
            total = total.checked_add(meta.len()).ok_or("Preparing extracted app: size limit exceeded")?;
            if total > crate::ipa_editor::IPA_TOTAL_LIMIT { return Err(format!("Preparing extracted app: total {} is over the {} limit", crate::ipa_editor::human_bytes(total), crate::ipa_editor::human_bytes(crate::ipa_editor::IPA_TOTAL_LIMIT))); }
            std::fs::copy(&path, output).map_err(|e| format!("Preparing extracted app: {e}"))?;
        }
    }
    Ok(target)
}

// A relay can disappear between apps in a batch. Retry only the installed
// self-renew intent, with bounded authenticated connection attempts.
async fn connect_self_renew_tunnel67(pairing: &[u8], logger: &Logger) -> Result<AppDeviceTunnel, String> {
    match exploit::connect_tunnel(pairing, logger).await {
        Ok(tunnel) => Ok(tunnel),
        Err(first) => {
            logger.log("self-renew67: device connection failed; retrying authenticated tunnel once");
            tokio::time::sleep(std::time::Duration::from_millis(300)).await;
            exploit::connect_tunnel(pairing, logger).await.map_err(|last| {
                format!("{last} (self-renew reconnect also failed; initial error: {first})")
            })
        }
    }
}

async fn install(
    pairing_path: String,
    app_path: String,
    device_name: String,
    install_intent: String,
    logger: &Logger,
    progress: impl Fn(f64, &str) + Send + Sync + Clone + 'static,
) -> Result<serde_json::Value, String> {
    let return_when_accepted = install_intent == "selfRenew60";
    // Same strict paired identity/signing checks as the foreground renewal.
    let install_intent = if return_when_accepted { "selfRenew54".to_string() } else { install_intent };
    let _install_guard = install_lock().lock().await;
    let workspace = crate::install_workspace::InstallWorkspace::new()?;
    let prepared = if Path::new(&app_path).extension().and_then(|e| e.to_str()) == Some("app") {
        snapshot_app(&workspace, Path::new(&app_path))?
    } else {
        let source = workspace.snapshot(Path::new(&app_path))?;
        let extraction = workspace.root().join("unpacked");
        crate::ipa_editor::extract_zip(&source, &extraction)
            .map_err(|e| format!("Preparing app archive: {e}"))?;
        workspace.single_app(&extraction)?
    };
    let pairing = std::fs::read(&pairing_path).map_err(|e| format!("Read pairing file: {e}"))?;
    progress(0.02, "Connecting to device");
    let mut tunnel = match install_intent.as_str() {
        "selfRenew54" => connect_self_renew_tunnel67(&pairing, logger).await?,
        _ => exploit::connect_tunnel(&pairing, logger).await?,
    };

    // Work out the device UDID (needed to register it with the team).
    let (udid, name) = match &tunnel {
        AppDeviceTunnel::Rsd { handshake, .. } => {
            let udid = handshake
                .properties
                .get("UniqueDeviceID")
                .and_then(|v| v.as_string())
                .map(|s| s.to_string())
                .ok_or_else(|| "Device did not report its UDID over RSD".to_string())?;
            let name = handshake
                .properties
                .get("DeviceName")
                .and_then(|v| v.as_string())
                .map(|s| s.to_string())
                .unwrap_or(device_name.clone());
            (udid, name)
        }
        AppDeviceTunnel::Lockdown { provider, .. } => {
            let info = isideload::util::device::IdeviceInfo::from_device(provider)
                .await
                .map_err(|e| format!("Could not read device info: {e}"))?;
            (info.udid, info.name)
        }
    };

    let mut identity_snapshot = crate::personal_sign::install_identity::signing::capture(
        &prepared, &crate::personal_sign::Options::default(), &install_intent, &mut tunnel, logger).await?
        .ok_or("Install identity intent is unknown.")?;
    let mut guard = session_lock().lock().await;
    let s = guard.as_mut().ok_or_else(|| "Not signed in".to_string())?;
    let team = s.team.clone();
    // The selected authenticated runtime team, never a Swift account hint or
    // hardcoded suffix. The session lock fences team changes through signing.
    if install_intent != "setupInstall45" {
        if identity_snapshot.normalize_fresh_registration(&prepared, &team.team_id)? {
            // Re-observe FINAL targets. The ordinary install route already
            // discovers update intent from Lookup; retain that behavior so a
            // later renewal of the original raw IPA targets this same app.
            // Explicit fresh intent must still reject any existing target.
            let final_intent = if install_intent == "install" { "install" } else { "freshInstall" };
            identity_snapshot = crate::personal_sign::install_identity::signing::capture(
                &prepared, &crate::personal_sign::Options::default(), final_intent, &mut tunnel, logger).await?
                .ok_or("Fresh registration identity is unknown.")?;
        }
        identity_snapshot.validate_fresh_registration(&team.team_id)?;
    }
    let observed_groups = identity_snapshot.registration_groups()?;
    let identity_planner = |id: &str, profile: &apple_codesign_quick::ProvisioningProfile, proposed: &plist::Dictionary| {
        identity_snapshot.apply(id, proposed, profile.entitlements(), profile.team_id())
            .map_err(|e| rootcause::report!("{e}"))
    };

    identity_snapshot.validate_registration_team(&team.team_id)?;
    progress(0.08, "Registering device");
    s.sideloader
        .get_dev_session()
        .ensure_device_registered(&team, &name, &udid, None)
        .await
        .map_err(|e| format!("Could not register this iPhone with your team: {e}"))?;

    progress(0.12, "Signing");
    let p2 = progress.clone();
    let (signed, _special) = s
        .sideloader
        .sign_app_with_identity_plan(
            prepared,
            Some(team.clone()),
            false,
            Some(move |f: f32| {
                let p3 = p2.clone();
                async move { p3(0.12 + f as f64 * 0.38, "Signing") }
            }),
            None,
            Some(&udid),
            Some(&identity_planner),
            Some(&observed_groups),
        )
        .await
        .map_err(|e| format!("Signing failed: {e}"))?;
    drop(guard);

    let info = read_info(&signed);
    let bundle_id = info.get("CFBundleIdentifier").and_then(|v| v.as_string()).unwrap_or_default().to_string();
    let expires = profile_expiry(&signed);
    if install_intent == "setupInstall45" {
        crate::personal_sign::install_identity::preflight_setup(&signed, &mut tunnel, logger, &identity_snapshot).await?;
    } else if install_intent == "selfRenew54" {
        // Signing may outlive a cellular relay session. Release it before
        // authenticating a new tunnel; never keep two device relays alive.
        drop(tunnel);
        tunnel = connect_self_renew_tunnel67(&pairing, logger).await?;
        crate::personal_sign::install_identity::preflight_self_renew(&signed, &mut tunnel, logger).await?;
    } else {
        crate::personal_sign::install_identity::preflight(&signed, &mut tunnel, logger).await?;
    }

    // Prefer profile-only renewal. An unavailable/stalled misagent service
    // falls back to the existing native full installer, not to a success claim.
    if install_intent == "selfRenew54" {
        let profiles = crate::personal_sign::install_identity::self_renew_profiles(&signed, &team.team_id)?;
        progress(0.5, "Installing");
        let selected: Vec<&[u8]> = profiles.iter().map(Vec::as_slice).collect();
        let profile_result = tokio::time::timeout(std::time::Duration::from_secs(20), async {
            install_profiles_on_tunnel(&mut tunnel, &selected).await?;
            Ok::<(), String>(())
        }).await;
        if matches!(profile_result, Ok(Ok(()))) {
            progress(1.0, "Done");
            return Ok(serde_json::json!({
                "install_accepted": true,
                "profile_only": true,
                "bundle_id": bundle_id,
                "name": "Mirsa",
                "version": info.get("CFBundleShortVersionString").and_then(|v| v.as_string()).unwrap_or_default(),
                "expires": expires,
                "team_id": team.team_id,
            }));
        }
        logger.log("self-renew67: profile service did not complete; retrying with native full install");
        // The timeout future and misagent client have been dropped. Reconnect
        // and repeat the SAME identity preflight before uploading signed bytes.
        // Identity/signing/profile authorization failures above never fall back.
        drop(tunnel);
        tunnel = connect_self_renew_tunnel67(&pairing, logger).await?;
        crate::personal_sign::install_identity::preflight_self_renew(&signed, &mut tunnel, logger).await?;
    }

    // .66 evidence is historical only. Generic apps never gain a profile-only
    // route from it. Setup/self-update cannot mint before relaunch/readback.
    use crate::personal_sign::install_identity::receipts;
    let receipt_key = receipts::storage_key(&udid, &bundle_id, &team.team_id);
    let receipt_store = if matches!(install_intent.as_str(), "install" | "freshInstall") && !return_when_accepted {
        storage().ok().filter(|store| {
            // Invalidate BEFORE replacing the app. Read back because the Swift
            // Keychain callback has no error return. Stale evidence is not reused.
            store.delete(&receipt_key).is_ok()
                && matches!(store.retrieve(&receipt_key), Ok(None))
        })
    } else { None };
    let receipt_candidate = if receipt_store.is_some() {
        receipts::prepare(&signed, &udid, &team.team_id).ok()
    } else { None };
    progress(0.5, "Installing");
    let p4 = progress.clone();
    let cb = move |pct: u64| p4(0.5 + (pct as f64 / 100.0) * 0.5, "Installing");
    let res = match &mut tunnel {
        AppDeviceTunnel::Rsd { adapter, handshake } => {
            isideload::sideload::install::install_app_rsd_mode(adapter, handshake, &signed, cb, return_when_accepted).await
        }
        AppDeviceTunnel::Lockdown { provider, .. } => {
            isideload::sideload::install::install_app_mode(provider, &signed, cb, return_when_accepted).await
        }
    };
    // The pinned native pipeline awaits recursive AFC upload and closes each
    // remote file before installation_proxy receives only PublicStaging/<name>.
    // No child/local file consumer survives process death. The durable workspace
    // lease remains held through this entire future; host-only next-start recovery
    // can reclaim it even if self replacement prevents Rust Drop / Swift defer.
    // Evidence: vendor/isideload/src/sideload/install.rs install_app + install_app_rsd,
    // afc_upload_dir. This does not assert either Instagram crash theory.
    res.map_err(|e| {
        let reason = e.to_string();
        if let Some(line) = crate::install_proxy_diagnostic::envelope(&reason) { logger.log(line); }
        format!("Install failed: {reason}")
    })?;
    // Only the awaited Complete path reaches this point. Obtain a NEW Lookup
    // on the same authenticated device tunnel; never reuse preflight metadata.
    let historical_receipt: Option<String> = if let (Some(candidate), Some(store)) = (receipt_candidate, receipt_store) {
        async {
            let mut client = tunnel.connect_installation_proxy(logger).await.ok()?;
            let apps = client.get_apps(Some("Any"), Some(candidate.ids())).await.ok()?;
            let receipt = receipts::finish(candidate, &signed, &apps, !return_when_accepted).ok()?;
            store.store(&receipt_key, &receipt).ok()?;
            if store.retrieve(&receipt_key).ok().flatten().as_deref() != Some(receipt.as_str()) {
                let _ = store.delete(&receipt_key);
                return None;
            }
            Some(receipt)
        }.await
    } else { None };
    let receipt_status = if historical_receipt.is_some() { "historical_only" } else { "not_recorded" };
    if !return_when_accepted { progress(1.0, "Done"); }

    Ok(serde_json::json!({
        "install_receipt_status": receipt_status,
        "profile_only_eligibility": receipts::eligibility(historical_receipt.as_deref()),
        "install_accepted": return_when_accepted,
        "bundle_id": bundle_id,
        "name": info.get("CFBundleDisplayName").or_else(|| info.get("CFBundleName")).and_then(|v| v.as_string()).unwrap_or_default(),
        "version": info.get("CFBundleShortVersionString").and_then(|v| v.as_string()).unwrap_or_default(),
        "expires": expires,
        "team_id": team.team_id,
    }))
}

async fn uninstall(pairing_path: String, bundle_id: String, logger: &Logger) -> Result<(), String> {
    use idevice::services::installation_proxy::InstallationProxyClient;
    use idevice::{IdeviceService, RsdService};
    let pairing = std::fs::read(&pairing_path).map_err(|e| format!("Read pairing file: {e}"))?;
    let tunnel = exploit::connect_tunnel(&pairing, logger).await?;
    let mut client = match tunnel {
        AppDeviceTunnel::Rsd { mut adapter, mut handshake } => {
            InstallationProxyClient::connect_rsd(&mut adapter, &mut handshake)
                .await
                .map_err(|e| format!("installation_proxy: {e:?}"))?
        }
        AppDeviceTunnel::Lockdown { provider, .. } => InstallationProxyClient::connect(&provider)
            .await
            .map_err(|e| format!("installation_proxy: {e:?}"))?,
    };
    client
        .uninstall(bundle_id, None)
        .await
        .map_err(|e| format!("Uninstall failed: {e:?}"))
}

// ---------------------------------------------------------------------------
// Container signing (JIT-less): sign guest Mach-O files with our dev cert

fn signer_for(id: &CertificateIdentity) -> Result<apple_codesign_quick::RustCryptoCmsSigner, String> {
    use x509_cert::der::Decode;
    let chain = [
        isideload::sideload::cert_identity::APPLE_WWDR_G3_CERTIFICATE_DER,
        isideload::sideload::cert_identity::APPLE_ROOT,
    ]
    .iter()
    .map(|d| x509_cert::Certificate::from_der(d).map_err(|e| format!("bad bundled CA cert: {e}")))
    .collect::<Result<Vec<_>, _>>()?;
    Ok(apple_codesign_quick::RustCryptoCmsSigner::new(
        id.private_key.clone(),
        id.certificate.clone(),
        chain,
    ))
}

/// The CMS signer for container code: the certificate chain built from this
/// app's own provisioning profile, like the real-app signer (falls back to the
/// bundled Apple CAs when there is no profile).
fn container_signer(id: &CertificateIdentity) -> Result<apple_codesign_quick::RustCryptoCmsSigner, String> {
    Ok(match std::env::current_exe().ok()
        .and_then(|e| e.parent().map(|p| p.join("embedded.mobileprovision")))
        .and_then(|p| std::fs::read(p).ok())
        .and_then(|d| apple_codesign_quick::ProvisioningProfile::parse(&d).ok())
        .and_then(|prof| id.profile_to_certificate_chain(&prof).ok())
    {
        Some(chain) => apple_codesign_quick::RustCryptoCmsSigner::new(
            id.private_key.clone(), id.certificate.clone(), chain),
        None => signer_for(id)?,
    })
}


/// Designated requirement like zsign/codesign:
/// identifier "<id>" and anchor apple generic and
/// certificate leaf[subject.CN] = "<cn>" and certificate 1[field.1.2.840.113635.100.6.2.1] exists
fn designated_requirement(ident: &str, cn: &str) -> Vec<u8> {
    fn be(v: &mut Vec<u8>, x: u32) { v.extend_from_slice(&x.to_be_bytes()); }
    fn data(v: &mut Vec<u8>, d: &[u8]) {
        be(v, d.len() as u32);
        v.extend_from_slice(d);
        while v.len() % 4 != 0 { v.push(0); }
    }
    let mut e = Vec::new();
    be(&mut e, 1); // kind: expression form
    be(&mut e, 6); be(&mut e, 2); data(&mut e, ident.as_bytes()); // and(ident, ...)
    be(&mut e, 6); be(&mut e, 15); // and(anchor apple generic, ...)
    be(&mut e, 6); // and(
    be(&mut e, 11); be(&mut e, 0); data(&mut e, b"subject.CN"); be(&mut e, 1); data(&mut e, cn.as_bytes());
    be(&mut e, 14); be(&mut e, 1); data(&mut e, &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 0x06, 0x02, 0x01]); be(&mut e, 0);
    let mut req = Vec::new();
    be(&mut req, 0xfade0c00); be(&mut req, (8 + e.len()) as u32); req.extend_from_slice(&e);
    let mut out = Vec::new();
    be(&mut out, 0xfade0c01); be(&mut out, (20 + req.len()) as u32); be(&mut out, 1);
    be(&mut out, 3); be(&mut out, 20);
    out.extend_from_slice(&req);
    out
}

fn leaf_common_name(id: &CertificateIdentity) -> String {
    use x509_cert::der::asn1::{PrintableStringRef, Utf8StringRef};
    for rdn in id.certificate.tbs_certificate.subject.0.iter() {
        for atv in rdn.0.iter() {
            if atv.oid.to_string() == "2.5.4.3" {
                if let Ok(s) = atv.value.decode_as::<Utf8StringRef>() { return s.as_str().to_string(); }
                if let Ok(s) = atv.value.decode_as::<PrintableStringRef>() { return s.as_str().to_string(); }
            }
        }
    }
    String::new()
}

/// Signs one Mach-O file as-is (no patching) with the container signer.
async fn container_sign_file(path: String, ident: String) -> Result<serde_json::Value, String> {
    let (id, team_id) = {
        let mut guard = session_lock().lock().await;
        let s = guard.as_mut().ok_or_else(|| "Sign in with your Apple ID first".to_string())?;
        (identity(s).await?, s.team.team_id.clone())
    };
    tokio::task::spawn_blocking(move || -> Result<serde_json::Value, String> {
        let signer = container_signer(&id)?;
        let empty = plist::Dictionary::new();
        let req = designated_requirement(&ident, &leaf_common_name(&id));
        let mut cfg = apple_codesign_quick::MachOSigningConfig::new(&ident, &team_id, &empty, Some(&signer));
        cfg.requirements = Some(&req);
        cfg.omit_entitlements = true;
        apple_codesign_quick::sign_macho_file(std::path::Path::new(&path), &cfg)
            .map_err(|e| format!("Signing failed: {e}"))?;
        Ok(serde_json::json!({ "ok": true }))
    })
    .await
    .map_err(|e| format!("signing task failed: {e}"))?
}

async fn container_sign(app_dir: String, host_ident: Option<String>) -> Result<serde_json::Value, String> {
    let (id, team_id) = {
        let mut guard = session_lock().lock().await;
        let s = guard.as_mut().ok_or_else(|| "Sign in with your Apple ID first".to_string())?;
        (identity(s).await?, s.team.team_id.clone())
    };
    let dir = PathBuf::from(&app_dir);
    let serial = id.get_serial_number();
    let team = team_id.clone();
    tokio::task::spawn_blocking(move || -> Result<serde_json::Value, String> {
        let signer = container_signer(&id)?;
        let cn = leaf_common_name(&id);
        let prepared = crate::container::prepare_bundle(&dir)?;
        // Like zsign/LiveContainer: put the host's provisioning profile in the
        // guest bundle, so iOS can find the profile for the developer signature.
        if let Some(prof) = std::env::current_exe().ok()
            .and_then(|e| e.parent().map(|p| p.join("embedded.mobileprovision")))
            .and_then(|p| std::fs::read(p).ok())
        {
            let _ = std::fs::write(dir.join("embedded.mobileprovision"), prof);
        }
        let empty = plist::Dictionary::new();
        let mut signed = 0usize;
        for (path, ident) in &prepared.macho_files {
            // iOS validates a free developer signature against the host app's
            // provisioning profile, whose App ID is the host's bundle id, so
            // every guest Mach-O is signed under the host's identifier.
            let ident: &str = host_ident.as_deref().unwrap_or(ident.as_str());
            let req = designated_requirement(ident, &cn);
            let mut cfg = apple_codesign_quick::MachOSigningConfig::new(ident, &team, &empty, Some(&signer));
            cfg.requirements = Some(&req);
        cfg.omit_entitlements = true;
            apple_codesign_quick::sign_macho_file(path, &cfg)
                .map_err(|e| format!("Signing {} failed: {e}", path.display()))?;
            signed += 1;
        }
        Ok(serde_json::json!({
            "executable": prepared.executable.to_string_lossy(),
            "signed_files": signed,
            "cert_serial": serial,
            "team_id": team,
        }))
    })
    .await
    .map_err(|e| format!("signing task failed: {e}"))?
}

// ---------------------------------------------------------------------------
// FFI surface

fn write_result(
    res: Result<serde_json::Value, String>,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    unsafe {
        match res {
            Ok(v) => {
                if !out_json.is_null() {
                    *out_json = cstr(v.to_string());
                }
                0
            }
            Err(e) => {
                if !out_error.is_null() {
                    *out_error = cstr(e);
                }
                1
            }
        }
    }
}

/// Run `f` on a dedicated thread with a large stack. Swift Concurrency and GCD
/// threads have ~512 KB of stack, which the signing + install futures overflow
/// (a stack overflow kills the whole app, it cannot be caught).
fn guarded<F>(name: &str, f: F) -> Result<serde_json::Value, String>
where
    F: FnOnce() -> Result<serde_json::Value, String> + std::panic::UnwindSafe + Send + 'static,
{
    let label = name.to_string();
    let handle = std::thread::Builder::new()
        .name(label.clone())
        .stack_size(32 * 1024 * 1024)
        .spawn(move || match std::panic::catch_unwind(f) {
            Ok(r) => r,
            Err(e) => Err(format!("Rust panic in {label}: {e:?}")),
        })
        .map_err(|e| format!("Failed to start worker for {name}: {e}"))?;
    handle.join().unwrap_or_else(|e| Err(format!("Worker for {name} crashed: {e:?}")))
}

/// Configure the Keychain-backed store. Call once at launch.
#[no_mangle]
pub extern "C" fn al_sl_set_storage(store: ALKeyValueStore) -> i32 {
    if let Ok(mut g) = STORAGE.get_or_init(|| std::sync::Mutex::new(None)).lock() {
        *g = Some(SwiftStorage(store));
        0
    } else {
        1
    }
}

/// Sign in with an Apple ID. BLOCKS (network + 2FA prompt) — call off the main thread.
/// Reserve on the intent-owning thread BEFORE dispatch/await, for both auth sources and signout.
#[no_mangle]
pub extern "C" fn al_sl_begin_account_operation() -> u64 {
    activation::begin().map(|lease| lease.raw()).unwrap_or(0)
}

/// Compatibility entrypoint. Async Swift owners must reserve and use the lease-aware API.
#[no_mangle]
pub unsafe extern "C" fn al_sl_login(
    email: *const c_char, password: *const c_char, anisette_url: *const c_char,
    prompt_cb: ALPromptCb, ctx: *mut c_void,
    out_json: *mut *mut c_char, out_error: *mut *mut c_char,
) -> i32 {
    let lease = al_sl_begin_account_operation();
    al_sl_login_with_lease(lease, email, password, anisette_url, prompt_cb, ctx, out_json, out_error)
}

#[no_mangle]
pub unsafe extern "C" fn al_sl_login_with_lease(
    lease: u64,
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    prompt_cb: ALPromptCb,
    ctx: *mut c_void,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let email = opt_str(email, "");
    let password = opt_str(password, "");
    let url = opt_str(anisette_url, "");
    let Some(cb) = prompt_cb else {
        return write_result(Err("prompt callback required".into()), out_json, out_error);
    };
    let activation_lease = match activation::Lease::from_raw(lease) {
        Ok(lease) => lease,
        Err(error) => return write_result(Err(error), out_json, out_error),
    };
    let prompt = SendPtr(cb as usize);
    let c = SendPtr(ctx as usize);
    let res = guarded("al_sl_login", move || {
        runtime().block_on(login(activation_lease, email, password, Some(url), prompt, c))
    });
    write_result(res, out_json, out_error)
}

/// 1 when a session is active.
#[no_mangle]
pub extern "C" fn al_sl_is_logged_in() -> i32 {
    runtime().block_on(async { session_lock().lock().await.is_some() as i32 })
}

/// Drop the in-memory session (Keychain values are cleared by Swift).
#[no_mangle]
pub extern "C" fn al_sl_logout() {
    let lease = al_sl_begin_account_operation();
    let _ = al_sl_logout_with_lease(lease);
}

/// Returns0 only if this still-current intent clears the account; stale signout is a no-op.
#[no_mangle]
pub extern "C" fn al_sl_logout_with_lease(lease: u64) -> i32 {
    let Ok(lease) = activation::Lease::from_raw(lease) else { return 1; };
    match runtime().block_on(token_session::logout(lease)) {
        Ok(()) => 0, Err(_) => 1,
    }
}

/// Explicitly load/create the active session's signing identity. BLOCKS.
/// Uses the configured certificate prompt; never logs in or retries a login.
#[no_mangle]
pub unsafe extern "C" fn al_sl_prepare_signing_identity(
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let res = guarded("al_sl_prepare_signing_identity", || {
        runtime().block_on(prepare_signing_identity())
    });
    write_result(res, out_json, out_error)
}

/// Team, certificate and App ID quota as JSON. BLOCKS.
#[no_mangle]
pub unsafe extern "C" fn al_sl_account_info(out_json: *mut *mut c_char, out_error: *mut *mut c_char) -> i32 {
    let res = guarded("al_sl_account_info", || runtime().block_on(account_info()));
    write_result(res, out_json, out_error)
}

/// Sign `app_path` (.ipa or .app) with the free dev cert and install it as a
/// real app over the loopback tunnel. BLOCKS.
#[no_mangle]
pub unsafe extern "C" fn al_sl_install(
    pairing_path: *const c_char,
    app_path: *const c_char,
    device_name: *const c_char,
    progress_cb: ALProgressCb,
    log_cb: exploit::ALLogCallback,
    ctx: *mut c_void,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let pairing = opt_str(pairing_path, "");
    let app = opt_str(app_path, "");
    let dev = opt_str(device_name, "iPhone");
    let c = SendPtr(ctx as usize);
    let pcb = progress_cb.map(|f| SendPtr(f as usize));
    let res = guarded("al_sl_install", move || {
        let logger = Logger { cb: log_cb, ctx: c.0 as *mut c_void };
        let progress = move |f: f64, stage: &str| {
            if let Some(p) = pcb {
                let cb: extern "C" fn(*mut c_void, f64, *const c_char) = unsafe { std::mem::transmute(p.0) };
                if let Ok(s) = CString::new(stage) {
                    cb(c.0 as *mut c_void, f, s.as_ptr());
                }
            }
        };
        runtime().block_on(install(pairing, app, dev, "install".into(), &logger, progress))
    });
    write_result(res, out_json, out_error)
}

/// Explicit update/fresh boundary for the native Apple-ID install pipeline.
/// No uninstall, replacement override, or cached identity fallback is provided.
#[no_mangle]
pub unsafe extern "C" fn al_sl_install_intent43(
    pairing_path: *const c_char,
    app_path: *const c_char,
    device_name: *const c_char,
    install_intent: *const c_char,
    progress_cb: ALProgressCb,
    log_cb: exploit::ALLogCallback,
    ctx: *mut c_void,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let pairing = opt_str(pairing_path, "");
    let app = opt_str(app_path, "");
    let dev = opt_str(device_name, "iPhone");
    let intent = opt_str(install_intent, "updateInstall");
    let c = SendPtr(ctx as usize);
    let pcb = progress_cb.map(|f| SendPtr(f as usize));
    let res = guarded("al_sl_install_intent43", move || {
        if !matches!(intent.as_str(), "freshInstall" | "updateInstall" | "setupInstall45" | "selfRenew54" | "selfRenew60") {
            return Err("Explicit install intent must be freshInstall, updateInstall, setupInstall45 or selfRenew54.".into());
        }
        let logger = Logger { cb: log_cb, ctx: c.0 as *mut c_void };
        let progress = move |f: f64, stage: &str| {
            if let Some(p) = pcb {
                let cb: extern "C" fn(*mut c_void, f64, *const c_char) = unsafe { std::mem::transmute(p.0) };
                if let Ok(s) = CString::new(stage) {
                    cb(c.0 as *mut c_void, f, s.as_ptr());
                }
            }
        };
        runtime().block_on(install(pairing, app, dev, intent, &logger, progress))
    });
    write_result(res, out_json, out_error)
}

/// Install an ALREADY SIGNED .app directory (e.g. signed with an imported
/// P12 + profile) over the tunnel. No Apple ID session, no device
/// registration, no signing. installation_proxy still enforces the embedded
/// profile (device UDID, expiry, cert validity); nothing is bypassed.
/// Never deletes anything: the caller owns `app_path`.
fn validate_signed_app(app_path: &str) -> Result<PathBuf, String> {
    let p = PathBuf::from(app_path);
    if !p.is_absolute() {
        return Err("Signed app path must be absolute".into());
    }
    let meta = std::fs::symlink_metadata(&p).map_err(|e| format!("Signed app not found: {e}"))?;
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return Err("Signed app must be a real .app folder".into());
    }
    if p.extension().and_then(|e| e.to_str()) != Some("app") {
        return Err("Signed app folder must end in .app".into());
    }
    let child = |name: &str, dir: bool, max: u64| -> Result<(), String> {
        let m = std::fs::symlink_metadata(p.join(name)).map_err(|_| format!("Signed app is missing {name}"))?;
        if m.file_type().is_symlink() || m.is_dir() != dir {
            return Err(format!("{name} has an invalid type"));
        }
        if !dir && (m.len() == 0 || m.len() > max) {
            return Err(format!("{name} has an invalid size"));
        }
        Ok(())
    };
    child("Info.plist", false, 4 * 1024 * 1024)?;
    child("_CodeSignature", true, 0)?;
    child("embedded.mobileprovision", false, 1024 * 1024)?;
    Ok(p)
}

async fn install_signed(
    pairing_path: String,
    app_path: String,
    logger: &Logger,
    progress: impl Fn(f64, &str) + Send + Sync + Clone + 'static,
) -> Result<serde_json::Value, String> {
    let _install_guard = install_lock().lock().await;
    let source = validate_signed_app(&app_path)?;
    let workspace = crate::install_workspace::InstallWorkspace::new()?;
    let signed = snapshot_app(&workspace, &source)?;
    let pairing = std::fs::read(&pairing_path).map_err(|e| format!("Read pairing file: {e}"))?;
    let info = read_info(&signed);
    let bundle_id = info.get("CFBundleIdentifier").and_then(|v| v.as_string()).unwrap_or_default().to_string();
    if bundle_id.is_empty() {
        return Err("Signed app has no bundle identifier".into());
    }
    let expires = profile_expiry(&signed);
    if let Some(e) = expires {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        if e <= now {
            return Err("The provisioning profile in this app has expired".into());
        }
    }
    progress(0.0, "Connecting");
    let mut tunnel = exploit::connect_tunnel(&pairing, logger).await?;
    crate::personal_sign::install_identity::preflight(&signed, &mut tunnel, logger).await?;
    // Only real transfer/install callbacks report "Installing" with a fraction.
    let p4 = progress.clone();
    let cb = move |pct: u64| p4((pct as f64 / 100.0).min(1.0), "Installing");
    let res = match tunnel {
        AppDeviceTunnel::Rsd { mut adapter, mut handshake } => {
            isideload::sideload::install::install_app_rsd(&mut adapter, &mut handshake, &signed, cb).await
        }
        AppDeviceTunnel::Lockdown { provider, .. } => {
            isideload::sideload::install::install_app(&provider, &signed, cb).await
        }
    };
    res.map_err(|e| {
        let reason = e.to_string();
        if let Some(line) = crate::install_proxy_diagnostic::envelope(&reason) { logger.log(line); }
        format!("Install failed: {reason}")
    })?;
    progress(1.0, "Done");
    Ok(serde_json::json!({
        "bundle_id": bundle_id,
        "name": info.get("CFBundleDisplayName").or_else(|| info.get("CFBundleName")).and_then(|v| v.as_string()).unwrap_or_default(),
        "version": info.get("CFBundleShortVersionString").and_then(|v| v.as_string()).unwrap_or_default(),
        "expires": expires,
    }))
}

#[no_mangle]
pub unsafe extern "C" fn al_sl_install_signed(
    pairing_path: *const c_char,
    app_path: *const c_char,
    progress_cb: ALProgressCb,
    log_cb: exploit::ALLogCallback,
    ctx: *mut c_void,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let pairing = opt_str(pairing_path, "");
    let app = opt_str(app_path, "");
    let c = SendPtr(ctx as usize);
    let pcb = progress_cb.map(|f| SendPtr(f as usize));
    let res = guarded("al_sl_install_signed", move || {
        let logger = Logger { cb: log_cb, ctx: c.0 as *mut c_void };
        let progress = move |f: f64, stage: &str| {
            if let Some(p) = pcb {
                let cb: extern "C" fn(*mut c_void, f64, *const c_char) = unsafe { std::mem::transmute(p.0) };
                if let Ok(s) = CString::new(stage) {
                    cb(c.0 as *mut c_void, f, s.as_ptr());
                }
            }
        };
        runtime().block_on(install_signed(pairing, app, &logger, progress))
    });
    write_result(res, out_json, out_error)
}

/// Install an App Store (FairPlay) .ipa UNMODIFIED: no extraction, no signing,
/// no decryption. The package's own iTunesMetadata/sinf go to installation_proxy;
/// iOS decides whether the purchase is valid for this device. BLOCKS.
#[no_mangle]
pub unsafe extern "C" fn al_sl_install_store_ipa(
    pairing_path: *const c_char,
    ipa_path: *const c_char,
    progress_cb: ALProgressCb,
    log_cb: exploit::ALLogCallback,
    ctx: *mut c_void,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let pairing = opt_str(pairing_path, "");
    let ipa = opt_str(ipa_path, "");
    let c = SendPtr(ctx as usize);
    let pcb = progress_cb.map(|f| SendPtr(f as usize));
    let res = guarded("al_sl_install_store_ipa", move || {
        let logger = Logger { cb: log_cb, ctx: c.0 as *mut c_void };
        let progress = move |f: f64, stage: &str| {
            if let Some(p) = pcb {
                let cb: extern "C" fn(*mut c_void, f64, *const c_char) = unsafe { std::mem::transmute(p.0) };
                if let Ok(s) = CString::new(stage) {
                    cb(c.0 as *mut c_void, f, s.as_ptr());
                }
            }
        };
        runtime().block_on(store_install::install_store_ipa(pairing, ipa, &logger, progress))
    });
    write_result(res, out_json, out_error)
}

/// Uninstall a real app by bundle id over the tunnel. BLOCKS.
#[no_mangle]
pub unsafe extern "C" fn al_sl_uninstall(
    pairing_path: *const c_char,
    bundle_id: *const c_char,
    log_cb: exploit::ALLogCallback,
    ctx: *mut c_void,
    out_error: *mut *mut c_char,
) -> i32 {
    let pairing = opt_str(pairing_path, "");
    let bid = opt_str(bundle_id, "");
    let c = SendPtr(ctx as usize);
    let res = guarded("al_sl_uninstall", move || {
        let logger = Logger { cb: log_cb, ctx: c.0 as *mut c_void };
        runtime()
            .block_on(uninstall(pairing, bid, &logger))
            .map(|_| serde_json::Value::Null)
    });
    write_result(res, std::ptr::null_mut(), out_error)
}

/// Prepare an extracted guest .app for the container (Mach-O -> dylib patch)
/// and sign every Mach-O in it with the session's dev certificate. BLOCKS.
#[no_mangle]
pub unsafe extern "C" fn al_container_sign(
    app_dir: *const c_char,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let dir = opt_str(app_dir, "");
    let res = guarded("al_container_sign", move || runtime().block_on(container_sign(dir, None)));
    write_result(res, out_json, out_error)
}

/// Same as `al_container_sign`, signing every Mach-O under `ident`
/// (the host app's bundle id). BLOCKS.
#[no_mangle]
pub unsafe extern "C" fn al_container_sign_as(
    app_dir: *const c_char,
    ident: *const c_char,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let dir = opt_str(app_dir, "");
    let id = opt_str(ident, "");
    let host = if id.is_empty() { None } else { Some(id) };
    let res = guarded("al_container_sign_as", move || runtime().block_on(container_sign(dir, host)));
    write_result(res, out_json, out_error)
}

#[no_mangle]
pub unsafe extern "C" fn al_container_sign_file(
    path: *const c_char,
    ident: *const c_char,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let p = opt_str(path, "");
    let id = opt_str(ident, "");
    let res = guarded("al_container_sign_file", move || runtime().block_on(container_sign_file(p, id)));
    write_result(res, out_json, out_error)
}

// ---------------------------------------------------------------------------
// Device tools over the same tunnel: battery, storage, provisioning profiles,
// crash logs and the Media folder (AFC). Each call opens its own tunnel.

async fn dev_connect<T>(tunnel: &mut AppDeviceTunnel) -> Result<T, String>
where
    T: idevice::RsdService + idevice::IdeviceService,
{
    match tunnel {
        AppDeviceTunnel::Rsd { adapter, handshake } => handshake
            .connect::<T>(adapter)
            .await
            .map_err(|e| format!("{}: {e:?}", T::rsd_service_name())),
        AppDeviceTunnel::Lockdown { provider, .. } => T::connect(&*provider)
            .await
            .map_err(|e| format!("{}: {e:?}", T::service_name())),
    }
}

/// Install only the already-authorized public profiles used by personal signing.
/// Uses the same RSD/Lockdown misagent connector as the device profile tools.
pub(crate) async fn install_personal_profiles(pairing: &[u8], profiles: &[&[u8]]) -> Result<(), String> {
    let _guard = install_lock().lock().await;
    let logger = Logger { cb: None, ctx: std::ptr::null_mut() };
    let mut tunnel = exploit::connect_tunnel(pairing, &logger).await?;
    install_profiles_on_tunnel(&mut tunnel, profiles).await
}

// Caller already owns install_lock. Reuse the connected tunnel rather than
// recursively taking that lock or opening another relay connection.
async fn install_profiles_on_tunnel(tunnel: &mut AppDeviceTunnel, profiles: &[&[u8]]) -> Result<(), String> {
    use idevice::services::misagent::MisagentClient;
    let mut client: MisagentClient = dev_connect(tunnel).await?;
    let mut installed = client.copy_all().await.map_err(|e| format!("misagent: {e:?}"))?;
    for profile in profiles {
        if installed.iter().any(|p| p.as_slice() == *profile) { continue; }
        client.install(profile.to_vec()).await.map_err(|e| format!("misagent install: {e:?}"))?;
        installed.push(profile.to_vec());
    }
    Ok(())
}

fn plist_to_json(v: &plist::Value) -> serde_json::Value {
    use serde_json::Value as J;
    match v {
        plist::Value::Dictionary(d) => J::Object(d.iter().map(|(k, v)| (k.clone(), plist_to_json(v))).collect()),
        plist::Value::Array(a) => J::Array(a.iter().map(plist_to_json).collect()),
        plist::Value::Boolean(b) => J::Bool(*b),
        plist::Value::Integer(i) => i
            .as_signed()
            .map(|x| J::from(x))
            .or_else(|| i.as_unsigned().map(J::from))
            .unwrap_or(J::Null),
        plist::Value::Real(f) => J::from(*f),
        plist::Value::String(s) => J::String(s.clone()),
        plist::Value::Date(d) => J::String(d.to_xml_format()),
        plist::Value::Data(d) => J::String(format!("<{} bytes>", d.len())),
        _ => J::Null,
    }
}

/// The plist embedded in a CMS-signed .mobileprovision.
fn profile_plist(bytes: &[u8]) -> Option<plist::Dictionary> {
    let start = bytes.windows(5).position(|w| w == b"<?xml")?;
    let end_tag = b"</plist>";
    let end = bytes.windows(end_tag.len()).rposition(|w| w == end_tag)? + end_tag.len();
    plist::from_bytes::<plist::Dictionary>(&bytes[start..end]).ok()
}

async fn dev_tool(pairing_path: String, kind: String, arg: String, out_path: String, logger: &Logger) -> Result<serde_json::Value, String> {
    use idevice::services::afc::{AfcClient, opcode::AfcFopenMode};
    use idevice::services::crashreportcopymobile::CrashReportCopyMobileClient;
    use idevice::services::diagnostics_relay::DiagnosticsRelayClient;
    use idevice::services::installation_proxy::InstallationProxyClient;
    use idevice::services::misagent::MisagentClient;
    use serde_json::json;

    let pairing = std::fs::read(&pairing_path).map_err(|e| format!("Read pairing file: {e}"))?;
    let mut tunnel = exploit::connect_tunnel(&pairing, logger).await?;

    match kind.as_str() {
        "battery" => {
            let mut c: DiagnosticsRelayClient = dev_connect(&mut tunnel).await?;
            let io = c
                .ioregistry(None, None, Some("IOPMPowerSource"))
                .await
                .map_err(|e| format!("IORegistry: {e:?}"))?;
            let gas = c.gasguage().await.ok().flatten();
            let _ = c.goodbye().await;
            Ok(json!({
                "ioreg": io.map(|d| plist_to_json(&plist::Value::Dictionary(d))),
                "gasgauge": gas.map(|d| plist_to_json(&plist::Value::Dictionary(d))),
            }))
        }
        "storage" => {
            let mut c: InstallationProxyClient = dev_connect(&mut tunnel).await?;
            let opts = plist::Value::Dictionary({
                let mut d = plist::Dictionary::new();
                d.insert("ApplicationType".into(), "User".into());
                d.insert(
                    "ReturnAttributes".into(),
                    plist::Value::Array(
                        ["CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName", "CFBundleShortVersionString", "CFBundleVersion", "ApplicationType", "StaticDiskUsage", "DynamicDiskUsage"]
                            .iter()
                            .map(|s| plist::Value::String(s.to_string()))
                            .collect(),
                    ),
                );
                d
            });
            let apps = c.browse(Some(opts)).await.map_err(|e| format!("Browse: {e:?}"))?;
            Ok(serde_json::Value::Array(apps.iter().map(plist_to_json).collect()))
        }
        "profiles" => {
            let mut c: MisagentClient = dev_connect(&mut tunnel).await?;
            let all = c.copy_all().await.map_err(|e| format!("misagent: {e:?}"))?;
            let list: Vec<serde_json::Value> = all
                .iter()
                .filter_map(|b| profile_plist(b))
                .map(|d| {
                    let get = |k: &str| d.get(k).map(plist_to_json).unwrap_or(serde_json::Value::Null);
                    json!({
                        "uuid": get("UUID"),
                        "name": get("Name"),
                        "appIDName": get("AppIDName"),
                        "team": get("TeamName"),
                        "expires": get("ExpirationDate"),
                        "created": get("CreationDate"),
                    })
                })
                .collect();
            Ok(serde_json::Value::Array(list))
        }
        "profile_remove" => {
            let mut c: MisagentClient = dev_connect(&mut tunnel).await?;
            c.remove(&arg).await.map_err(|e| format!("misagent remove: {e:?}"))?;
            Ok(serde_json::Value::Null)
        }
        "crashes" => {
            if let AppDeviceTunnel::Lockdown { provider, .. } = &tunnel {
                let _ = idevice::services::crashreportcopymobile::flush_reports(provider).await;
            }
            let mut c: CrashReportCopyMobileClient = dev_connect(&mut tunnel).await?;
            let dir = if arg.is_empty() { None } else { Some(arg.as_str()) };
            let names = c.ls(dir).await.map_err(|e| format!("crash list: {e:?}"))?;
            Ok(json!(names.into_iter().filter(|n| n != "." && n != "..").collect::<Vec<_>>()))
        }
        "crash_remove" => {
            let names: Vec<String> = serde_json::from_str(&arg)
                .map_err(|e| format!("Invalid crash log selection: {e}"))?;
            // Only direct report names, never directories or arbitrary AFC paths.
            if names.is_empty() || names.iter().any(|n| n.is_empty() || n == "." || n == ".."
                || n.contains('/') || n.contains('\\') || n.contains('\0')) {
                return Err("Invalid crash log name".into());
            }
            let mut c: CrashReportCopyMobileClient = dev_connect(&mut tunnel).await?;
            for name in names {
                c.remove(name).await.map_err(|e| format!("crash remove: {e:?}"))?;
            }
            Ok(json!({ "removed": true }))
        }
        "crash_pull" => {
            let mut c: CrashReportCopyMobileClient = dev_connect(&mut tunnel).await?;
            let bytes = c.pull(arg.clone()).await.map_err(|e| format!("crash pull: {e:?}"))?;
            std::fs::write(&out_path, &bytes).map_err(|e| format!("write: {e}"))?;
            Ok(json!({ "size": bytes.len() }))
        }
        "afc_ls" => {
            let mut c: AfcClient = dev_connect(&mut tunnel).await?;
            let path = if arg.is_empty() { "/".to_string() } else { arg.clone() };
            let names = c.list_dir(path.clone()).await.map_err(|e| format!("list: {e:?}"))?;
            let mut out = Vec::new();
            for n in names.into_iter().filter(|n| n != "." && n != "..") {
                let full = if path.ends_with('/') { format!("{path}{n}") } else { format!("{path}/{n}") };
                let (dir, size, modified) = match c.get_file_info(full.clone()).await {
                    Ok(i) => (i.st_ifmt == "S_IFDIR", i.size, i.modified.to_string()),
                    Err(_) => (false, 0, String::new()),
                };
                out.push(json!({ "name": n, "path": full, "dir": dir, "size": size, "modified": modified }));
            }
            Ok(serde_json::Value::Array(out))
        }
        "afc_pull" => {
            let mut c: AfcClient = dev_connect(&mut tunnel).await?;
            let mut f = c.open(arg.clone(), AfcFopenMode::RdOnly).await.map_err(|e| format!("open: {e:?}"))?;
            let bytes = f.read_entire().await.map_err(|e| format!("read: {e:?}"))?;
            let _ = f.close().await;
            std::fs::write(&out_path, &bytes).map_err(|e| format!("write: {e}"))?;
            Ok(json!({ "size": bytes.len() }))
        }
        "afc_remove" => {
            let mut c: AfcClient = dev_connect(&mut tunnel).await?;
            c.remove(arg.clone()).await.map_err(|e| format!("remove: {e:?}"))?;
            Ok(serde_json::Value::Null)
        }
        // Read the installed app's embedded.mobileprovision after a bulk renew.
        // Lookup gives the on-device bundle Path; expiry comes from that file,
        // never from the installer's reported date.
        "app_provision" => installed_app_provision(&mut tunnel, &arg).await,
        other => Err(format!("unknown tool {other}")),
    }
}

fn valid_installed_bundle_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 255
        && !id.starts_with('.')
        && !id.contains("..")
        && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-')
}

fn valid_installed_app_path(path: &str) -> bool {
    if path.is_empty() || path.len() > 1024 || path.contains('\0') || path.contains("..") {
        return false;
    }
    let normalized = path.strip_prefix("/private").unwrap_or(path);
    normalized.starts_with("/var/containers/Bundle/Application/")
        && normalized.ends_with(".app")
        && normalized.bytes().filter(|b| *b == b'/').count() >= 6
}

fn provision_expiry_unix(bytes: &[u8]) -> Result<(u64, Option<String>), String> {
    if bytes.is_empty() || bytes.len() > 1024 * 1024 {
        return Err("embedded.mobileprovision has an invalid size".into());
    }
    let plist = profile_plist(bytes).ok_or_else(|| "Could not parse embedded.mobileprovision".to_string())?;
    let expires = match plist.get("ExpirationDate") {
        Some(plist::Value::Date(date)) => std::time::SystemTime::from(*date)
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .map_err(|_| "embedded.mobileprovision ExpirationDate is invalid".to_string())?,
        _ => return Err("embedded.mobileprovision has no ExpirationDate".into()),
    };
    if expires == 0 {
        return Err("embedded.mobileprovision ExpirationDate is invalid".into());
    }
    let uuid = plist.get("UUID").and_then(|v| v.as_string()).map(str::to_owned);
    Ok((expires, uuid))
}

fn read_installed_provision_bytes(app_path: &str) -> Result<Vec<u8>, String> {
    let mut candidates = vec![std::path::PathBuf::from(app_path)];
    if let Some(stripped) = app_path.strip_prefix("/private") {
        candidates.push(std::path::PathBuf::from(stripped));
    } else if app_path.starts_with("/var/") {
        candidates.push(std::path::PathBuf::from(format!("/private{app_path}")));
    }
    let mut last = "Could not read embedded.mobileprovision from the installed app.".to_string();
    for root in candidates {
        let path = root.join("embedded.mobileprovision");
        match std::fs::symlink_metadata(&path) {
            Ok(meta) => {
                if meta.file_type().is_symlink() || !meta.is_file() {
                    last = "embedded.mobileprovision is missing or not a regular file.".into();
                    continue;
                }
                if meta.len() == 0 || meta.len() > 1024 * 1024 {
                    last = "embedded.mobileprovision has an invalid size".into();
                    continue;
                }
                match std::fs::read(&path) {
                    Ok(bytes) => return Ok(bytes),
                    Err(_) => {
                        last = "Could not read embedded.mobileprovision from the installed app.".into();
                    }
                }
            }
            Err(_) => {
                last = "Could not read embedded.mobileprovision from the installed app.".into();
            }
        }
    }
    Err(last)
}

async fn installed_app_provision(
    tunnel: &mut AppDeviceTunnel,
    bundle_id: &str,
) -> Result<serde_json::Value, String> {
    use idevice::services::installation_proxy::InstallationProxyClient;
    if !valid_installed_bundle_id(bundle_id) {
        return Err("Invalid bundle identifier.".into());
    }
    let mut client: InstallationProxyClient = dev_connect(tunnel).await?;
    let apps = client
        .get_apps(Some("Any"), Some(vec![bundle_id.to_string()]))
        .await
        .map_err(|e| format!("Could not look up the installed app: {e:?}"))?;
    let info = apps
        .get(bundle_id)
        .and_then(|v| v.as_dictionary())
        .ok_or_else(|| "The app is not installed on this iPhone.".to_string())?;
    let path = info
        .get("Path")
        .and_then(|v| v.as_string())
        .ok_or_else(|| "The installed app has no bundle path.".to_string())?;
    if !valid_installed_app_path(path) {
        return Err("The installed app bundle path is not usable.".into());
    }
    let bytes = read_installed_provision_bytes(path)?;
    let (expires, uuid) = provision_expiry_unix(&bytes)?;
    Ok(serde_json::json!({
        "bundle_id": bundle_id,
        "expires": expires,
        "uuid": uuid,
    }))
}

/// Device tools (see dev_tool). BLOCKS. Returns 0 and JSON in out_json, or 1 and out_error.
#[no_mangle]
pub unsafe extern "C" fn al_dev_tool(
    pairing_path: *const c_char,
    kind: *const c_char,
    arg: *const c_char,
    out_path: *const c_char,
    out_json: *mut *mut c_char,
    out_error: *mut *mut c_char,
) -> i32 {
    let pairing = opt_str(pairing_path, "");
    let kind = opt_str(kind, "");
    let arg = opt_str(arg, "");
    let out = opt_str(out_path, "");
    let res = guarded("al_dev_tool", move || {
        let logger = Logger { cb: None, ctx: std::ptr::null_mut() };
        runtime().block_on(dev_tool(pairing, kind, arg, out, &logger))
    });
    write_result(res, out_json, out_error)
}


#[cfg(test)]
mod install_signed_tests {
    use super::validate_signed_app;
    use std::fs;

    fn make(root: &std::path::Path, files: &[&str]) -> std::path::PathBuf {
        let app = root.join("T.app");
        fs::create_dir_all(app.join("_CodeSignature")).unwrap();
        for f in files {
            fs::write(app.join(f), b"x").unwrap();
        }
        app
    }

    fn tmp(n: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("mirsa-sig-{n}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn accepts_complete_app_and_rejects_relative() {
        let d = tmp("ok");
        let app = make(&d, &["Info.plist", "embedded.mobileprovision"]);
        assert!(validate_signed_app(app.to_str().unwrap()).is_ok());
        assert!(validate_signed_app("T.app").is_err());
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn rejects_missing_required_files() {
        let d = tmp("miss");
        let app = make(&d, &["Info.plist"]);
        assert!(validate_signed_app(app.to_str().unwrap()).is_err());
        let d2 = tmp("miss2");
        let app2 = make(&d2, &["embedded.mobileprovision"]);
        assert!(validate_signed_app(app2.to_str().unwrap()).is_err());
        let _ = fs::remove_dir_all(&d);
        let _ = fs::remove_dir_all(&d2);
    }

    #[cfg(unix)]
    #[test]
    fn rejects_symlinks() {
        let d = tmp("sym");
        let app = make(&d, &["Info.plist", "embedded.mobileprovision"]);
        fs::remove_file(app.join("embedded.mobileprovision")).unwrap();
        fs::write(d.join("real"), b"x").unwrap();
        std::os::unix::fs::symlink(d.join("real"), app.join("embedded.mobileprovision")).unwrap();
        assert!(validate_signed_app(app.to_str().unwrap()).is_err());
        let link = d.join("L.app");
        std::os::unix::fs::symlink(&app, &link).unwrap();
        assert!(validate_signed_app(link.to_str().unwrap()).is_err());
        let _ = fs::remove_dir_all(&d);
    }

    #[test]
    fn rejects_non_app_and_empty_files() {
        let d = tmp("bad");
        let other = d.join("X.bundle");
        fs::create_dir_all(&other).unwrap();
        assert!(validate_signed_app(other.to_str().unwrap()).is_err());
        let app = make(&d, &["Info.plist", "embedded.mobileprovision"]);
        fs::write(app.join("Info.plist"), b"").unwrap();
        assert!(validate_signed_app(app.to_str().unwrap()).is_err());
        let _ = fs::remove_dir_all(&d);
    }
}

#[cfg(test)]
mod install_serialization_tests {
    #[test]
    fn manual_and_background_install_share_one_exclusive_gate() {
        let runtime = tokio::runtime::Runtime::new().unwrap();
        runtime.block_on(async {
            let active = super::install_lock().lock().await;
            assert!(super::install_lock().try_lock().is_err());
            drop(active);
            assert!(super::install_lock().try_lock().is_ok());
        });
    }
}

#[cfg(test)]
mod owned_install_input_tests {
    use super::*;
    use crate::install_workspace::InstallWorkspace;
    use std::{fs, io::Write};
    #[test]
    fn shared_quick_install_basename_has_independent_hardened_extractions() {
        let source_owner = InstallWorkspace::new().unwrap();
        let ipa = source_owner.root().join("original.ipa");
        let file = fs::File::create(&ipa).unwrap();
        let mut zip = zip::ZipWriter::new(file);
        zip.start_file("Payload/T.app/Info.plist", zip::write::SimpleFileOptions::default()).unwrap();
        zip.write_all(b"fixture").unwrap(); zip.finish().unwrap();
        let first=InstallWorkspace::new().unwrap(); let next=InstallWorkspace::new().unwrap();
        let a=first.snapshot(&ipa).unwrap(); let b=next.snapshot(&ipa).unwrap();
        crate::ipa_editor::extract_zip(&a,&first.root().join("unpacked")).unwrap();
        crate::ipa_editor::extract_zip(&b,&next.root().join("unpacked")).unwrap();
        let current=next.single_app(&next.root().join("unpacked")).unwrap();
        drop(first);
        assert_eq!(fs::read(current.join("Info.plist")).unwrap(),b"fixture");
        assert!(ipa.exists());
    }
    #[test]
    fn signed_app_snapshot_survives_caller_cleanup_and_preserves_source() {
        let caller=InstallWorkspace::new().unwrap();
        let app=caller.root().join("Signed.app");
        fs::create_dir_all(app.join("_CodeSignature")).unwrap();
        fs::write(app.join("Info.plist"),b"metadata").unwrap();
        fs::write(app.join("_CodeSignature/CodeResources"),b"seal").unwrap();
        let install=InstallWorkspace::new().unwrap();
        let owned=snapshot_app(&install,&app).unwrap();
        assert!(app.exists()); drop(caller);
        assert_eq!(fs::read(owned.join("_CodeSignature/CodeResources")).unwrap(),b"seal");
    }
}

#[cfg(test)]
mod prepare_signing_identity_tests {
    fn source() -> &'static str {
        include_str!("sideload.rs").split("#[cfg(test)]").next().unwrap()
    }

    fn body<'a>(source: &'a str, start: &str, end: &str) -> &'a str {
        source.split_once(start).unwrap().1.split_once(end).unwrap().0
    }

    #[test]
    fn explicit_prepare_is_serialized_and_uses_existing_identity_pipeline() {
        let code = body(source(), "async fn prepare_signing_identity()", "fn time_to_unix");
        assert!(code.contains("session_lock().lock().await"));
        assert!(code.contains("guard.as_mut().ok_or_else("));
        assert!(code.contains("identity(s).await?"));
        assert!(code.find("session_lock()").unwrap() < code.find("identity(s)").unwrap());
        for forbidden in ["login(", "refresh_imported", "list_app_ids", "list_all_development_certs",
                          "build_sideloader", "get_app_token", "al_sl_begin_account_operation"] {
            assert!(!code.contains(forbidden), "prepare must not invoke {forbidden}");
        }
    }

    #[test]
    fn known_expired_imported_token_is_rejected_before_any_identity_lookup() {
        let code = body(source(), "async fn prepare_signing_identity()", "fn time_to_unix");
        assert!(code.contains("s.imported_token_expiry.filter(|expiry| *expiry != 0)"));
        assert!(code.contains("duration_since(std::time::UNIX_EPOCH)"));
        assert!(code.contains("if expiry <= now"));
        assert!(code.contains("Sign-in needed: developer session could not be validated"));
        assert!(code.find("if expiry <= now").unwrap() < code.find("identity(s).await?").unwrap());
    }

    #[test]
    fn explicit_prepare_returns_actual_current_team_and_certificate() {
        let code = body(source(), "async fn prepare_signing_identity()", "fn time_to_unix");
        for field in [
            "\"email\": s.email", "\"team_id\": s.team.team_id",
            "\"team_name\": s.team.name", "\"team_type\": s.team.r#type",
            "\"certificate_loaded\": true", "\"cert_serial\": id.get_serial_number()",
            "\"cert_expires\": time_to_unix(&id.certificate.tbs_certificate.validity.not_after)",
        ] {
            assert!(code.contains(field), "missing real identity field {field}");
        }
    }

    #[test]
    fn imported_account_info_remains_read_only_before_identity_lookup() {
        let code = body(source(), "async fn account_info()", "fn profile_expiry");
        let branch = code.find("if s.imported_token_expiry.is_some()").unwrap();
        let refresh = code.find("return token_session::refresh_imported(&mut guard).await;").unwrap();
        let identity = code.find("identity(s).await?").unwrap();
        assert!(branch < refresh && refresh < identity);
        let imported = include_str!("sideload/token_session.rs");
        let refresh_body = imported.split_once("pub(super) async fn refresh_imported(").unwrap().1;
        assert!(!refresh_body.split("#[cfg(test)]").next().unwrap().contains("identity(s).await"));
        assert!(imported.contains("identity: None"));
    }

    #[test]
    fn explicit_prepare_ffi_matches_header_and_existing_result_ownership() {
        let code = body(source(), "pub unsafe extern \"C\" fn al_sl_prepare_signing_identity(",
                        "/// Team, certificate");
        assert!(code.contains("out_json: *mut *mut c_char"));
        assert!(code.contains("out_error: *mut *mut c_char"));
        assert!(code.contains("guarded(\"al_sl_prepare_signing_identity\","));
        assert!(code.contains("runtime().block_on(prepare_signing_identity())"));
        assert!(code.contains("write_result(res, out_json, out_error)"));
        assert!(include_str!("../include/airlift.h").contains(
            "int32_t al_sl_prepare_signing_identity(char **out_json, char **out_error);"));
    }
}

#[cfg(test)]
mod installed_provision_tests {
    use super::{provision_expiry_unix, read_installed_provision_bytes, valid_installed_app_path, valid_installed_bundle_id};

    fn provision(expiry: &str, uuid: &str) -> Vec<u8> {
        format!(
            "CMS-HEADER<?xml version=\"1.0\" encoding=\"UTF-8\"?>\
             <!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\
             <plist version=\"1.0\"><dict>\
             <key>ExpirationDate</key><date>{expiry}</date>\
             <key>UUID</key><string>{uuid}</string>\
             </dict></plist>CMS-TRAILER"
        )
        .into_bytes()
    }

    #[test]
    fn parses_expiry_from_embedded_mobileprovision_bytes() {
        let bytes = provision("2030-01-02T03:04:05Z", "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE");
        let (expires, uuid) = provision_expiry_unix(&bytes).unwrap();
        assert!(expires > 1_800_000_000);
        assert_eq!(uuid.as_deref(), Some("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"));
    }

    #[test]
    fn rejects_provision_without_expiry() {
        let bytes = b"<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>UUID</key><string>x</string></dict></plist>";
        assert!(provision_expiry_unix(bytes).is_err());
    }

    #[test]
    fn accepts_real_installed_bundle_paths_only() {
        assert!(valid_installed_bundle_id("com.example.app.TEAMID"));
        assert!(!valid_installed_bundle_id("../etc/passwd"));
        assert!(!valid_installed_bundle_id("com.example/app"));
        assert!(valid_installed_app_path(
            "/private/var/containers/Bundle/Application/01234567-89AB-CDEF-0123-456789ABCDEF/Demo.app"
        ));
        assert!(valid_installed_app_path(
            "/var/containers/Bundle/Application/01234567-89AB-CDEF-0123-456789ABCDEF/Demo.app"
        ));
        assert!(!valid_installed_app_path("/tmp/Demo.app"));
        assert!(!valid_installed_app_path(
            "/private/var/containers/Bundle/Application/../Demo.app"
        ));
    }

    #[test]
    fn reads_regular_provision_and_rejects_symlink() {
        let root = std::env::temp_dir().join(format!("mirsa-prov-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let app = root.join("Demo.app");
        std::fs::create_dir_all(&app).unwrap();
        let bytes = provision("2031-06-07T08:09:10Z", "11111111-2222-3333-4444-555555555555");
        std::fs::write(app.join("embedded.mobileprovision"), &bytes).unwrap();
        assert_eq!(read_installed_provision_bytes(app.to_str().unwrap()).unwrap(), bytes);
        #[cfg(unix)]
        {
            std::fs::remove_file(app.join("embedded.mobileprovision")).unwrap();
            std::fs::write(root.join("real"), &bytes).unwrap();
            std::os::unix::fs::symlink(root.join("real"), app.join("embedded.mobileprovision")).unwrap();
            assert!(read_installed_provision_bytes(app.to_str().unwrap()).is_err());
        }
        let _ = std::fs::remove_dir_all(&root);
    }
}
