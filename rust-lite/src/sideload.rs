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
use std::sync::OnceLock;

use isideload::anisette::remote_v3::RemoteV3AnisetteProvider;
use isideload::auth::apple_account::{
    AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse,
};
use isideload::dev::app_ids::AppIdsApi;

use isideload::dev::developer_session::DeveloperSession;
use isideload::dev::devices::DevicesApi;
use isideload::dev::teams::{DeveloperTeam, TeamsApi};
use isideload::sideload::builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior};
use isideload::sideload::sideloader::Sideloader;
use isideload::sideload::{SideloaderBuilder, TeamSelection};
use isideload::util::callbacks::{
    ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox,
};
use isideload::util::storage::SideloadingStorage;
use rootcause::prelude::*;
use tokio::sync::Mutex as AsyncMutex;

use crate::connection::{self as exploit, AppDeviceTunnel, Logger};
use crate::ffi_util::{cstr, opt_str};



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

impl SwiftStorage {
 fn raw(&self,key:&str)->Result<Option<String>,Report>{
  let get=self.0.get.ok_or_else(||report!("storage not configured"))?;
  let k=CString::new(key).map_err(|_|report!("bad storage key"))?;
  let p=get(self.0.ctx,k.as_ptr());if p.is_null(){return Ok(None)}
  let s=unsafe{CStr::from_ptr(p)}.to_str().map(str::to_owned);
  unsafe{libc::free(p as *mut c_void)};
  let s=s.map_err(|_|report!("Invalid storage encoding"))?;
  Ok(if s.is_empty(){None}else{Some(s)})
 }
}
impl SideloadingStorage for SwiftStorage {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        let committed=self.raw(crate::secure_transfer::STORAGE_KEY)?;
        if crate::secure_transfer::reserved_key(key,committed.as_deref()).map_err(|_|report!("Invalid imported identity"))? {return Err(report!("Imported key cannot be overwritten"))}
        let set = self.0.set.ok_or_else(|| report!("storage not configured"))?;
        let k = CString::new(key).map_err(|e| report!("bad key: {e}"))?;
        let v = CString::new(value).map_err(|e| report!("bad value: {e}"))?;
        set(self.0.ctx, k.as_ptr(), v.as_ptr());
        let saved = self.retrieve(key)?;
        if saved.as_deref().unwrap_or("") != value { return Err(report!("Keychain save verification failed")); }
        Ok(())
    }

    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        if key!=crate::secure_transfer::STORAGE_KEY {
            let committed=self.raw(crate::secure_transfer::STORAGE_KEY)?;
            if let Some(k)=crate::secure_transfer::imported_key(key,committed.as_deref()).map_err(|_|report!("Imported key use denied"))?{return Ok(Some(k))}
        }
        self.raw(key)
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
    email: String,
    team: DeveloperTeam,
    sideloader: Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>,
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


fn build_sideloader(
    dev_session: DeveloperSession,
    email: &str,
    store: SwiftStorage,
    _prompt: SendPtr,
    _ctx: SendPtr,
) -> Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox> {
    SideloaderBuilder::<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>::new(
        dev_session,
        email.to_string(),
    )
    .team_selection(TeamSelection::First)
    .max_certs_behavior(MaxCertsBehavior::Error)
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
    email: String,
    password: String,
    anisette_url: Option<String>,
    prompt: SendPtr,
    ctx: SendPtr,
) -> Result<serde_json::Value, String> {
    init_crypto();
    let store = storage()?;

    let mut provider = RemoteV3AnisetteProvider::default()
        .map_err(err_string)?
        .set_storage(Box::new(store))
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
    let mut dev_session = DeveloperSession::from_account(&mut account)
        .await
        .map_err(|e| format!("Developer session failed: {e}"))?;

    let own_team = crate::policy::own_identity()?.team;
    let teams = dev_session
        .list_teams()
        .await
        .map_err(|e| format!("Could not list developer teams: {e}"))?;
    let team = teams
        .into_iter()
        .find(|t| t.team_id == own_team)
        .ok_or_else(|| "Apple ID does not contain the Setup provisioning team".to_string())?;

    persist_session(&account, &email, &team.team_id, store)?;
    let sideloader = build_sideloader(dev_session, &email, store, prompt, ctx);
    let info = serde_json::json!({
        "email": email,
        "name": format!("{first} {last}").trim().to_string(),
        "team_id": team.team_id,
        "team_name": team.name.clone().unwrap_or_default(),
        "team_type": team.r#type.clone().unwrap_or_default(),
    });

    *session_lock().lock().await = Some(Session {
        email,
        team,
        sideloader,
    });
    Ok(info)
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

async fn install(
    pairing_path: String,
    app_path: String,
    device_name: String,
    logger: &Logger,
    progress: impl Fn(f64, &str) + Send + Sync + Clone + 'static,
) -> Result<serde_json::Value, String> {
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
    let mut tunnel = exploit::connect_tunnel(&pairing, logger).await?;
    let apps = tunnel.connect_installation_proxy(logger).await?.get_apps(Some("User"),None).await.map_err(|e|format!("Installed app lookup failed: {e}"))?;
    let own = crate::policy::own_identity()?;
    let plan = crate::policy::installed_plan(&apps, &own)?;
    crate::policy::rewrite(&prepared, &plan)?;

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

    let mut guard = session_lock().lock().await;
    let s = guard.as_mut().ok_or_else(|| "Not signed in".to_string())?;
    let team = s.team.clone();
    if team.team_id != own.team { return Err("Session team does not match Setup".into()); }
    // Validate again at use time against the CURRENT installed profile and clock.
    // UDID is obtained from the authenticated tunnel above, never the pairing blob.
    let committed=storage()?.raw(crate::secure_transfer::STORAGE_KEY).map_err(|_|"Import storage unavailable")?;
    let _import_guard=if let Some(json)=committed {
        let p=crate::secure_transfer::validate(&json,&crate::secure_transfer::own_profile()?)?;
        crate::secure_transfer::binding(&p,&s.email,&team.team_id,&udid)?;
        Some(crate::secure_transfer::authorize(p)?)
    }else{None};
    progress(0.08, "Registering device");
    s.sideloader
        .get_dev_session()
        .ensure_device_registered(&team, &name, &udid, None)
        .await
        .map_err(|e| format!("Could not register this iPhone with your team: {e}"))?;

    s.sideloader.set_keychain_groups(plan.groups);
    progress(0.12, "Signing");
    let p2 = progress.clone();
    let (signed, _special) = s
        .sideloader
        .sign_app(
            prepared,
            Some(team.clone()),
            false,
            Some(move |f: f32| {
                let p3 = p2.clone();
                async move { p3(0.12 + f as f64 * 0.38, "Signing") }
            }),
            None,
            Some(&udid),
        )
        .await
        .map_err(|e| format!("Signing failed: {e}"))?;
    drop(guard);

    let info = read_info(&signed);
    let bundle_id = info.get("CFBundleIdentifier").and_then(|v| v.as_string()).unwrap_or_default().to_string();
    let expires = profile_expiry(&signed);

    progress(0.5, "Installing");
    let p4 = progress.clone();
    let cb = move |pct: u64| p4(0.5 + (pct as f64 / 100.0) * 0.5, "Installing");
    let res = match tunnel {
        AppDeviceTunnel::Rsd { mut adapter, mut handshake } => {
            isideload::sideload::install::install_app_rsd(&mut adapter, &mut handshake, &signed, cb).await
        }
        AppDeviceTunnel::Lockdown { provider, .. } => {
            isideload::sideload::install::install_app(&provider, &signed, cb).await
        }
    };
    // workspace owns only this operation; retained through the complete AFC upload.
    res.map_err(|e| format!("Install failed: {e}"))?;
    progress(1.0, "Done");

    Ok(serde_json::json!({
        "bundle_id": bundle_id,
        "name": info.get("CFBundleDisplayName").or_else(|| info.get("CFBundleName")).and_then(|v| v.as_string()).unwrap_or_default(),
        "version": info.get("CFBundleShortVersionString").and_then(|v| v.as_string()).unwrap_or_default(),
        "expires": expires,
        "team_id": team.team_id,
    }))
}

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
#[no_mangle]
pub unsafe extern "C" fn al_sl_login(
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
    let prompt = SendPtr(cb as usize);
    let c = SendPtr(ctx as usize);
    let res = guarded("al_sl_login", move || {
        runtime().block_on(login(email, password, Some(url), prompt, c))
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
    runtime().block_on(async { *session_lock().lock().await = None });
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
        runtime().block_on(install(pairing, app, dev, &logger, progress))
    });
    write_result(res, out_json, out_error)
}

const SESSION_KEY:&str="mirsa.session.v1";
#[derive(serde::Serialize,serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct SavedSession {schema:u32,email:String,spd:String,team:String,created_at:u64,#[serde(skip_serializing_if="Option::is_none")] bundle:Option<String>}
fn now()->u64 {std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs()}
fn decode_session(json:&str,team:&str)->Result<(SavedSession,plist::Dictionary),String>{
 use base64::Engine;
 if json.len()>1024*1024{return Err("Session too large".into())}
 let saved:SavedSession=serde_json::from_str(json).map_err(|_|"Malformed session schema")?;
 if saved.schema!=1 || saved.team!=team || saved.email.is_empty() || saved.email.len()>320 || saved.created_at>now()+300 || now().saturating_sub(saved.created_at)>3600 {return Err("Session schema, team or age invalid".into())}
 if let Some(b)=&saved.bundle { if b!="com.alaa.mirsa" && b!=&format!("com.alaa.mirsa.{team}") && b!=&format!("com.alaa.mirsa.setup.{team}") && b!="com.alaa.mirsa.setup" {return Err("Session bundle mismatch".into())}}
 let bytes=base64::engine::general_purpose::STANDARD.decode(&saved.spd).map_err(|_|"Invalid session encoding")?;
 let spd=plist::Value::from_reader(std::io::Cursor::new(bytes)).map_err(|_|"Invalid session plist")?.into_dictionary().ok_or("Session must contain a dictionary")?;
 for key in ["adsid","GsIdmsToken"] {if spd.get(key).and_then(plist::Value::as_string).is_none(){return Err("No reusable Apple session in handoff; sign in required".into())}}
 if spd.get("sk").and_then(plist::Value::as_data).is_none() || spd.get("c").and_then(plist::Value::as_data).is_none() {return Err("Session signing fields missing".into())}
 Ok((saved,spd))
}
fn persist_session(account:&AppleAccount,email:&str,team:&str,store:SwiftStorage)->Result<(),String>{
 use base64::Engine;
 let mut bytes=Vec::new();
 plist::Value::Dictionary(account.spd.clone().ok_or("Apple session missing")?).to_writer_binary(&mut bytes).map_err(err_string)?;
 let saved=SavedSession{schema:1,email:email.into(),spd:base64::engine::general_purpose::STANDARD.encode(bytes),team:team.into(),created_at:now(),bundle:None};
 store.store(SESSION_KEY,&serde_json::to_string(&saved).map_err(err_string)?).map_err(err_string)
}
async fn restore(json:String,prompt:SendPtr,ctx:SendPtr)->Result<serde_json::Value,String>{
 init_crypto(); let store=storage()?;let own=crate::policy::own_identity()?;
 let (saved,spd)=decode_session(&json,&own.team)?;
 let provider=RemoteV3AnisetteProvider::default().map_err(err_string)?.set_storage(Box::new(store)).set_serial_number("0".into());
 let mut account=AppleAccount::builder(&saved.email).anisette_provider(provider).build().await.map_err(err_string)?;
 account.spd=Some(spd);
 let mut dev_session=DeveloperSession::from_account(&mut account).await.map_err(|_|"Saved session expired. Sign in again.")?;
 let team=dev_session.list_teams().await.map_err(err_string)?.into_iter().find(|t|t.team_id==own.team).ok_or("Saved session team unavailable")?;
 persist_session(&account,&saved.email,&team.team_id,store)?;
 let info=serde_json::json!({"email":saved.email,"team_id":team.team_id});
 let sideloader=build_sideloader(dev_session,&saved.email,store,prompt,ctx);
 *session_lock().lock().await=Some(Session{email:saved.email,team,sideloader});
 Ok(info)
}
#[no_mangle]
pub unsafe extern "C" fn al_sl_restore_session(json:*const c_char,prompt_cb:ALPromptCb,ctx:*mut c_void,out_json:*mut *mut c_char,out_error:*mut *mut c_char)->i32{
 let json=opt_str(json,""); let Some(cb)=prompt_cb else{return write_result(Err("prompt callback required".into()),out_json,out_error)};
 let p=SendPtr(cb as usize);let c=SendPtr(ctx as usize);
 write_result(guarded("al_sl_restore_session",move||runtime().block_on(restore(json,p,c))),out_json,out_error)
}
#[cfg(test)] mod session_tests{
 use super::*;
 #[test] fn malformed(){assert!(decode_session("{}","TEAM").is_err());}
 #[test] fn wrongteam(){let s=SavedSession{schema:1,email:"a@b.c".into(),spd:"".into(),team:"OTHER".into(),created_at:now(),bundle:None};assert!(decode_session(&serde_json::to_string(&s).unwrap(),"TEAM").is_err());}
}
#[cfg(test)] mod handoff_regressions {
 use super::*; use base64::Engine;
 #[test] fn empty_spd_cannot_become_a_session(){
  let mut bytes=Vec::new();plist::Value::Dictionary(plist::Dictionary::new()).to_writer_binary(&mut bytes).unwrap();
  let saved=SavedSession{schema:1,email:"a@example.invalid".into(),spd:base64::engine::general_purpose::STANDARD.encode(bytes),team:"A1B2C3D4E5".into(),created_at:now(),bundle:None};
  assert!(decode_session(&serde_json::to_string(&saved).unwrap(),"A1B2C3D4E5").is_err());
 }
 #[test] fn password_field_is_not_accepted(){assert!(decode_session(r#"{"schema":1,"email":"a@example.invalid","spd":"","team":"A1B2C3D4E5","created_at":0,"password":"not-accepted"}"#,"A1B2C3D4E5").is_err());}
}
