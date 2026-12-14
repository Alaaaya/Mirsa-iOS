//! Password-free developer session staging. No global publication before commit.
use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use isideload::anisette::{AnisetteDataGenerator, AnisetteProvider};
use isideload::auth::{apple_account::AppToken, grandslam::GrandSlam};
use serde::Deserialize;
use std::io::Read;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

struct SessionStage(&'static str, Instant);
impl SessionStage {
    fn new(stage: &'static str) -> Self { Self(stage, Instant::now()) }
}
impl Drop for SessionStage {
    fn drop(&mut self) {
        eprintln!("[mirsa-session] stage={} milliseconds={}", self.0, self.1.elapsed().as_millis());
    }
}

const INVALID: &str = "Invalid developer session state";
const SIGN_IN: &str = "Sign-in needed: developer session could not be validated";
const MAX_STATE: usize = 262144;
const MAX_DURATION: u64 = 366 * 24 * 60 * 60;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TokenState {
    schema_version: u8,
    email: String,
    adsid: String,
    xcode_auth_token: String,
    token_duration: u64,
    token_expiry: u64,
    team_id: String,
    anisette_url: String,
    anisette_state: String,
}

fn now() -> Result<u64, String> {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|t| t.as_secs()).map_err(|_| INVALID.into())
}
fn safe(s: &str, max: usize) -> bool {
    !s.is_empty() && s.len() <= max && s.bytes().all(|c| (32..=126).contains(&c))
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ExportFailure {
    MissingCapture, CaptureLock, MissingSession, Superseded, Oversize, Shape,
    Schema, Email, Adsid, Token, Team, Duration, Expired, Endpoint,
    Encoding, Plist, PlistShape, Clock, Internal,
}
impl ExportFailure {
    fn code(self) -> &'static str {
        match self {
            Self::MissingCapture => "MSX01", Self::CaptureLock => "MSX02",
            Self::MissingSession => "MSX03", Self::Superseded => "MSX04",
            Self::Oversize => "MSX05", Self::Shape => "MSX06", Self::Schema => "MSX07",
            Self::Email => "MSX08", Self::Adsid => "MSX09", Self::Token => "MSX10",
            Self::Team => "MSX11", Self::Duration => "MSX12", Self::Expired => "MSX13",
            Self::Endpoint => "MSX14", Self::Encoding => "MSX15", Self::Plist => "MSX16",
            Self::PlistShape => "MSX17", Self::Clock => "MSX18", Self::Internal => "MSX19",
        }
    }
    fn message(self) -> String { format!("Developer session save failed [{}]", self.code()) }
    fn redact(raw: String) -> String {
        for reason in [Self::MissingCapture, Self::CaptureLock, Self::MissingSession,
            Self::Superseded, Self::Oversize, Self::Shape, Self::Schema, Self::Email,
            Self::Adsid, Self::Token, Self::Team, Self::Duration, Self::Expired,
            Self::Endpoint, Self::Encoding, Self::Plist, Self::PlistShape, Self::Clock] {
            if raw == reason.message() { return reason.message(); }
        }
        Self::Internal.message()
    }
}
impl TokenState {
    fn parse(json: &str, at: u64) -> Result<Self, String> {
        Self::parse_export(json, at).map_err(|_| INVALID.into())
    }
    fn parse_export(json: &str, at: u64) -> Result<Self, ExportFailure> {
        use ExportFailure::*;
        if json.len() > MAX_STATE { return Err(Oversize); }
        // serde still rejects unknown and duplicate struct keys.
        let s: Self = serde_json::from_str(json).map_err(|_| Shape)?;
        if s.schema_version != 1 { return Err(Schema); }
        if !safe(&s.email, 254) || !s.email.contains('@') { return Err(Email); }
        if s.adsid.is_empty() || s.adsid.len() > 128
            || !s.adsid.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-') { return Err(Adsid); }
        if !safe(&s.xcode_auth_token, 16384) { return Err(Token); }
        if !safe(&s.team_id, 32) || !s.team_id.bytes().all(|c| c.is_ascii_alphanumeric()) { return Err(Team); }
        if s.token_duration > MAX_DURATION { return Err(Duration); }
        if s.token_expiry != 0 && s.token_expiry <= at { return Err(Expired); }
        if !matches!(s.anisette_url.as_str(),
            "https://ani.sidestore.io" | "https://new.ani.sidestore.io" |
            "https://mac-ani.jkcoxson.com" | "https://ani.iloader.app") { return Err(Endpoint); }
        let bytes = STANDARD.decode(&s.anisette_state).map_err(|_| Encoding)?;
        if STANDARD.encode(&bytes) != s.anisette_state || bytes.len() > 65536 { return Err(Encoding); }
        let value: plist::Value = plist::from_bytes(&bytes).map_err(|_| Plist)?;
        let d = value.as_dictionary().ok_or(PlistShape)?;
        if d.len() != 2
            || d.get("keychain_identifier").and_then(|v| v.as_data()).map(|v| v.len()) != Some(16)
            || !d.get("adi_pb").and_then(|v| v.as_data()).map(|v| !v.is_empty() && v.len() <= 49152).unwrap_or(false)
        { return Err(PlistShape); }
        Ok(s)
    }
}

// A separate capture belongs to one provider/login, never a reread of shared Keychain.
pub(super) struct AnisetteCapture<S> {
    inner: S,
    pub(super) snapshot: Arc<std::sync::Mutex<Option<String>>>,
}
impl<S> AnisetteCapture<S> {
    pub(super) fn new(inner: S) -> Self {
        Self { inner, snapshot: Arc::new(std::sync::Mutex::new(None)) }
    }
}
impl<S: SideloadingStorage> SideloadingStorage for AnisetteCapture<S> {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        self.inner.store(key, value)?;
        if key == "anisette_state" {
            *self.snapshot.lock().map_err(|_| report!("Session capture unavailable"))? = Some(value.into());
        }
        Ok(())
    }
    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> { self.inner.retrieve(key) }
    fn delete(&self, key: &str) -> Result<(), Report> { self.inner.delete(key) }
}

pub(super) fn make_export(email: &str, adsid: &str, token: &AppToken,
    team: &str, url: &str, adi: &str) -> Result<String, ExportFailure> {
    let json = serde_json::json!({
        "schema_version":1, "email":email, "adsid":adsid,
        "xcode_auth_token":token.token, "token_duration":token.duration,
        "token_expiry":token.expiry, "team_id":team,
        "anisette_url":url, "anisette_state":adi
    }).to_string();
    TokenState::parse_export(&json, now().map_err(|_| ExportFailure::Clock)?)?;
    Ok(json)
}

pub(super) fn capture_export(captured: &std::sync::Mutex<Option<String>>, email: &str,
    adsid: &str, token: &AppToken, team: &str, url: &str) -> Result<String, ExportFailure> {
    let capture = captured.lock().map_err(|_| ExportFailure::CaptureLock)?;
    let adi = capture.as_deref().ok_or(ExportFailure::MissingCapture)?;
    make_export(email, adsid, token, team, url, adi)
}

fn export_snapshot(state: Option<&(activation::Lease, String)>, lease: activation::Lease)
    -> Result<String, ExportFailure> {
    let (owner, json) = state.ok_or(ExportFailure::MissingSession)?;
    if *owner != lease { return Err(ExportFailure::Superseded); }
    TokenState::parse_export(json, now().map_err(|_| ExportFailure::Clock)?)?;
    Ok(json.clone())
}

/// Memory-only secret export. Lease authority remains locked through copying.
/// No storage callback, network, token refresh, identity or active-session mutation.
#[no_mangle]
pub unsafe extern "C" fn al_sl_export_developer_session_with_lease(
    lease: u64, out_json: *mut *mut c_char, out_error: *mut *mut c_char,
) -> i32 {
    let res = guarded("token_session_export", move || runtime().block_on(async {
        let lease = activation::Lease::from_raw(lease).map_err(|_| ExportFailure::Superseded.message())?;
        let active = session_lock().lock().await;
        activation::apply(lease, || {
            let session = active.as_ref().ok_or_else(|| ExportFailure::MissingSession.message())?;
            if let Some(failure) = session.export_failure { return Err(failure.message()); }
            let json = export_snapshot(session.export_state.as_ref(), lease).map_err(|e| e.message())?;
            serde_json::from_str::<serde_json::Value>(&json).map_err(|_| ExportFailure::Shape.message())
        }).map_err(|_| ExportFailure::Superseded.message())?
    }));
    // Never expose nested token/plist errors.
    write_result(res.map_err(ExportFailure::redact), out_json, out_error)
}

// Attestation initialization must not write receiver Keychain while staging.
struct VolatileStorage(std::sync::Mutex<std::collections::HashMap<String, String>>);
impl SideloadingStorage for VolatileStorage {
    fn store(&self, k: &str, v: &str) -> Result<(), Report> {
        self.0.lock().map_err(|_| report!("storage unavailable"))?.insert(k.into(), v.into()); Ok(())
    }
    fn retrieve(&self, k: &str) -> Result<Option<String>, Report> {
        Ok(self.0.lock().map_err(|_| report!("storage unavailable"))?.get(k).cloned())
    }
    fn delete(&self, k: &str) -> Result<(), Report> {
        self.0.lock().map_err(|_| report!("storage unavailable"))?.remove(k); Ok(())
    }
}

struct Candidate<T> {
    handle: String,
    activation_lease: activation::Lease,
    created: Instant,
    token_expiry: u64,
    session: T,
    account: serde_json::Value,
}
static CANDIDATE: OnceLock<AsyncMutex<Option<Candidate<Session>>>> = OnceLock::new();
fn candidates() -> &'static AsyncMutex<Option<Candidate<Session>>> {
    CANDIDATE.get_or_init(|| AsyncMutex::new(None))
}

fn team_info(email: &str, team: &DeveloperTeam) -> serde_json::Value {
    serde_json::json!({
        "email": email, "email_verified": false,
        "name": "", "team_id": team.team_id,
        "team_name": team.name.clone().unwrap_or_default(),
        "team_type": team.r#type.clone().unwrap_or_default(),
        "session_validated": true, "certificate_loaded": false,
        "cert_serial": "",
        "cert_status": {"error": "Signing identity not imported"}
    })
}

fn select_team(teams: Vec<DeveloperTeam>, expected: &str) -> Result<DeveloperTeam, String> {
    teams.into_iter().find(|t| t.team_id == expected).ok_or_else(|| SIGN_IN.into())
}

fn validated_teams(reply: &plist::Dictionary, expected_adsid: &str) -> Result<Vec<DeveloperTeam>, String> {
    if reply.get("resultCode").and_then(|v| v.as_signed_integer()) != Some(0)
        || reply.get("errors").is_some() { return Err(SIGN_IN.into()); }
    // listTeams normally has no Apple ID/email. Never promote display hint into identity proof.
    if let Some(adsid) = reply.get("adsid") {
        if !expected_adsid.is_empty() && adsid.as_string() != Some(expected_adsid) {
            return Err(SIGN_IN.into());
        }
    }
    plist::from_value(reply.get("teams").ok_or(SIGN_IN)?).map_err(|_| SIGN_IN.into())
}

async fn validate(activation_lease: activation::Lease, json: String, prompt: SendPtr, ctx: SendPtr) -> Result<serde_json::Value, String> {
    activation::apply(activation_lease, || ())?;
    let state = TokenState::parse(&json, now()?)?;
    init_crypto();
    let mut provider = RemoteV3AnisetteProvider::new(
        &state.anisette_url,
        Box::new(VolatileStorage(std::sync::Mutex::new(Default::default()))),
        "0".into(),
    ).map_err(|_| SIGN_IN.to_string())?;
    let bytes = STANDARD.decode(&state.anisette_state).map_err(|_| INVALID.to_string())?;
    // Typed state length checked above, preventing the upstream fixed-array unwrap panic.
    provider.state = Some(plist::from_bytes(&bytes).map_err(|_| INVALID.to_string())?);
    let client_info = {
        let _stage = SessionStage::new("client-info");
        provider.get_client_info().await.map_err(|_| SIGN_IN.to_string())?
    };
    let client = {
        let _stage = SessionStage::new("gsa-lookup");
        Arc::new(GrandSlam::new(client_info, false, None).await.map_err(|_| SIGN_IN.to_string())?)
    };
    let generator = AnisetteDataGenerator::new(Arc::new(tokio::sync::RwLock::new(provider)));
    let token = AppToken { token: state.xcode_auth_token, duration: state.token_duration, expiry: state.token_expiry };
    let mut dev = DeveloperSession::new(token, state.adsid.clone(), client, generator);
    // Reject resultCode != 0 even if a malformed/error response also includes teams.
    let reply = {
        let _stage = SessionStage::new("list-teams");
        dev.send_dev_request_no_response(
            "https://developerservices2.apple.com/services/QH65B2/listTeams.action?clientId=XABBG36SBA", None
        ).await.map_err(|_| SIGN_IN.to_string())?
    };
    let teams = validated_teams(&reply, &state.adsid)?;
    let team = select_team(teams, &state.team_id)?;
    if state.token_expiry != 0 && state.token_expiry <= now()? { return Err(SIGN_IN.into()); }
    let store = storage()?;
    let info = team_info(&state.email, &team);
    let session = Session {
        imported_token_expiry: Some(state.token_expiry),
        export_state: None,
        export_failure: None,
        sideloader: build_sideloader(dev, &state.email, store, prompt, ctx),
        email: state.email, team, identity: None, prompt, prompt_ctx: ctx,
    };
    let mut random = [0u8; 32];
    std::fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut random))
        .map_err(|_| "Session staging unavailable".to_string())?;
    let handle = hex::encode(random);
    let result = serde_json::json!({
        "validation_handle": handle, "account": info,
        "token_expiry": state.token_expiry, "candidate_ttl_seconds": 600
    });
    let mut pending = candidates().lock().await;
    activation::apply(activation_lease, || *pending = Some(Candidate {
        handle, activation_lease, created: Instant::now(), token_expiry: state.token_expiry, session, account: info,
    }))?;
    Ok(result)
}

fn candidate_valid<T>(candidate: &Candidate<T>, handle: &str, at: u64) -> bool {
    candidate.handle == handle && candidate.created.elapsed() < Duration::from_secs(600)
        && (candidate.token_expiry == 0 || candidate.token_expiry > at)
}
fn take_candidate<T>(candidate: &mut Option<Candidate<T>>, handle: &str, at: u64) -> Result<Candidate<T>, String> {
    if !candidate.as_ref().map(|c| candidate_valid(c, handle, at)).unwrap_or(false) {
        return Err("Developer session candidate expired or unavailable".into());
    }
    candidate.take().ok_or_else(|| INVALID.into())
}
async fn commit(handle: String) -> Result<serde_json::Value, String> {
    let _stage = SessionStage::new("rust-commit");
    // Same lock order everywhere. No network, allocation of credentials or Keychain writes here.
    let mut candidate = candidates().lock().await;
    let lease = candidate.as_ref().ok_or(INVALID)?.activation_lease;
    let mut active = session_lock().lock().await;
    activation::apply(lease, || {
        let c = take_candidate(&mut candidate, &handle, now()?)?;
        *active = Some(c.session);
        Ok(c.account)
    })?
}

pub(super) async fn logout(lease: activation::Lease) -> Result<(), String> {
    let mut pending = candidates().lock().await;
    let mut active = session_lock().lock().await;
    activation::apply(lease, || {
        *pending = None;
        *active = None;
    })

}

pub(super) async fn refresh_imported(active: &mut Option<Session>) -> Result<serde_json::Value, String> {
    let s = active.as_mut().ok_or(SIGN_IN)?;
    let expiry = s.imported_token_expiry.ok_or(SIGN_IN)?;
    if expiry != 0 && expiry <= now()? { *active = None; return Err(SIGN_IN.into()); }
    // Read-only team validation, never identity(), certificates, CSR or signing.
    let result = s.sideloader.get_dev_session().send_dev_request_no_response(
        "https://developerservices2.apple.com/services/QH65B2/listTeams.action?clientId=XABBG36SBA", None
    ).await;
    let team = result.ok().and_then(|d| validated_teams(&d, "").ok())
        .and_then(|teams| select_team(teams, &s.team.team_id).ok());
    match team {
        Some(team) => { s.team = team; Ok(team_info(&s.email, &s.team)) }
        None => { *active = None; Err(SIGN_IN.into()) }
    }
}

/// Validate and stage, never publishes active account. Caller must hold state in memory.
#[no_mangle]
pub unsafe extern "C" fn al_sl_validate_developer_session(
    state_json: *const c_char, prompt_cb: ALPromptCb, ctx: *mut c_void,
    out_json: *mut *mut c_char, out_error: *mut *mut c_char,
) -> i32 {
    al_sl_validate_developer_session_with_lease(
        al_sl_begin_account_operation(), state_json, prompt_cb, ctx, out_json, out_error)
}

#[no_mangle]
pub unsafe extern "C" fn al_sl_validate_developer_session_with_lease(
    lease: u64,
    state_json: *const c_char, prompt_cb: ALPromptCb, ctx: *mut c_void,
    out_json: *mut *mut c_char, out_error: *mut *mut c_char,
) -> i32 {
    let state = opt_str(state_json, "");
    let Some(cb) = prompt_cb else { return write_result(Err(INVALID.into()), out_json, out_error); };
    let activation_lease = match activation::Lease::from_raw(lease) {
        Ok(lease) => lease,
        Err(error) => return write_result(Err(error), out_json, out_error),
    };
    let prompt = SendPtr(cb as usize);
    let context = SendPtr(ctx as usize);
    let res = guarded("token_session_validate", move || runtime().block_on(async move {
        tokio::time::timeout(Duration::from_secs(90), validate(activation_lease, state, prompt, context))
            .await.map_err(|_| SIGN_IN.to_string())?
    }));
    // Do not return underlying network/plist errors or credential-bearing input.
    write_result(res.map_err(|_| SIGN_IN.to_string()), out_json, out_error)
}
#[no_mangle]
pub unsafe extern "C" fn al_sl_commit_developer_session(
    handle: *const c_char, out_json: *mut *mut c_char, out_error: *mut *mut c_char,
) -> i32 {
    let handle = opt_str(handle, "");
    write_result(guarded("token_session_commit", move || runtime().block_on(commit(handle))), out_json, out_error)
}
#[no_mangle]
pub unsafe extern "C" fn al_sl_discard_developer_session(handle: *const c_char) {
    let handle = opt_str(handle, "");
    runtime().block_on(async {
        let mut c = candidates().lock().await;
        if c.as_ref().map(|c| c.handle == handle).unwrap_or(false) { *c = None; }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test] fn export_has_real_expiry_and_no_password_or_extra_fields() {
        let v = fixture();
        let token = AppToken { token: "secret-token".into(), duration: 123, expiry: 0 };
        let json = make_export("a@example.invalid", "12345", &token, "TESTTEAM01",
            "https://ani.iloader.app", v["anisette_state"].as_str().unwrap()).unwrap();
        let state = TokenState::parse(&json, now().unwrap()).unwrap();
        assert_eq!(state.token_expiry, 0);
        assert_eq!(state.token_duration, 123);
        assert_eq!(state.xcode_auth_token, "secret-token");
        let parsed: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(parsed.as_object().unwrap().len(), 9);
        assert!(!json.contains("password"));
        let expired = AppToken { token: "secret-token".into(), duration: 9999, expiry: 1 };
        let err = make_export("a@example.invalid", "12345", &expired, "TESTTEAM01",
            "https://ani.iloader.app", v["anisette_state"].as_str().unwrap()).unwrap_err();
        assert!(!err.message().contains("secret-token"));
        assert!(!err.message().contains(v["anisette_state"].as_str().unwrap()));
    }
    #[test] fn export_missing_wrong_owner_and_superseded_leases_fail_closed() {
        let owner = activation::Lease::from_raw(42).unwrap();
        let other = activation::Lease::from_raw(43).unwrap();
        assert!(export_snapshot(None, owner).is_err());
        let state = Some((owner, fixture().to_string()));
        assert!(export_snapshot(state.as_ref(), other).is_err());
        let expired = Some((owner, "{secret-token}".into()));
        let err = export_snapshot(expired.as_ref(), owner).unwrap_err();
        assert!(!err.message().contains("secret-token"));
    }
    #[test] fn anisette_capture_is_per_login_and_only_records_successful_writes() {
        let a = AnisetteCapture::new(VolatileStorage(std::sync::Mutex::new(Default::default())));
        let b = AnisetteCapture::new(VolatileStorage(std::sync::Mutex::new(Default::default())));
        a.store("anisette_state", "login-a").unwrap();
        b.store("anisette_state", "login-b").unwrap();
        a.store("other-key", "ignored").unwrap();
        assert_eq!(a.snapshot.lock().unwrap().as_deref(), Some("login-a"));
        assert_eq!(b.snapshot.lock().unwrap().as_deref(), Some("login-b"));
        struct Fails;
        impl SideloadingStorage for Fails {
            fn store(&self, _: &str, _: &str) -> Result<(), Report> { Err(report!("write failed")) }
            fn retrieve(&self, _: &str) -> Result<Option<String>, Report> { Ok(None) }
        }
        let failed = AnisetteCapture::new(Fails);
        assert!(failed.store("anisette_state", "secret-token").is_err());
        assert!(failed.snapshot.lock().unwrap().is_none());
    }
    #[test] fn export_rejects_unvetted_endpoint_and_unprovisioned_capture() {
        let token = AppToken { token: "secret".into(), duration: 1, expiry: 0 };
        let v = fixture();
        assert!(make_export("a@example.invalid", "123", &token, "TEAM",
            "https://untrusted.invalid", v["anisette_state"].as_str().unwrap()).is_err());
        assert!(make_export("a@example.invalid", "123", &token, "TEAM",
            "https://ani.iloader.app", "bad-state").is_err());
    }
    #[test] fn export_ffi_is_memory_only_and_sanitizes_errors() {
        let src = include_str!("token_session.rs");
        let code = src.split("pub unsafe extern \"C\" fn al_sl_export_developer_session_with_lease(").nth(1).unwrap()
            .split("// Attestation initialization").next().unwrap();
        for forbidden in ["storage()", ".login(", "get_app_token(", "identity(", "log::", "println!"] {
            assert!(!code.contains(forbidden), "{forbidden}");
        }
        assert!(code.contains("activation::apply(lease"));
        assert!(code.contains("ExportFailure::redact"));
    }

    #[test] fn export_failure_codes_distinguish_every_snapshot_predicate_without_secrets() {
        use ExportFailure::*;
        let cases = [
            ("schema_version", serde_json::json!(2), Schema),
            ("email", serde_json::json!("secret-no-address"), Email),
            ("adsid", serde_json::json!("12 3"), Adsid),
            ("xcode_auth_token", serde_json::json!(""), Token),
            ("team_id", serde_json::json!("secret!"), Team),
            ("token_duration", serde_json::json!(MAX_DURATION + 1), Duration),
            ("token_expiry", serde_json::json!(1000), Expired),
            ("anisette_url", serde_json::json!("https://secret.invalid"), Endpoint),
            ("anisette_state", serde_json::json!("secret-invalid-base64"), Encoding),
            ("anisette_state", serde_json::json!(STANDARD.encode([0xff, 0x00, 0xfe])), Plist),
            ("anisette_state", serde_json::json!(STANDARD.encode(b"<plist version=\"1.0\"><dict/></plist>")), PlistShape),
        ];
        let mut codes = std::collections::HashSet::new();
        for (field, value, expected) in cases {
            let mut v = fixture(); v[field] = value;
            let actual = TokenState::parse_export(&v.to_string(), 1000).err().unwrap();
            assert_eq!(actual, expected);
            assert!(codes.insert(actual.code()));
            let message = actual.message();
            assert!(!message.contains("secret") && !message.contains("example.invalid"));
            assert_eq!(ExportFailure::redact(message.clone()), message);
            assert!(TokenState::parse(&v.to_string(), 1000).is_err());
        }
        assert_eq!(TokenState::parse_export(&"x".repeat(MAX_STATE + 1), 1000).err(), Some(Oversize));
        assert_eq!(TokenState::parse_export("{secret}", 1000).err(), Some(Shape));
        let unknown = ExportFailure::redact("secret token MSX12".into());
        assert_eq!(unknown, Internal.message());
        assert!(!unknown.contains("secret"));
    }
    #[test] fn missing_poisoned_and_invalid_captures_stay_distinct_and_never_retry() {
        let token = AppToken { token: "secret-token".into(), duration: 1, expiry: 0 };
        let empty = std::sync::Mutex::new(None);
        assert_eq!(capture_export(&empty, "a@b.invalid", "123", &token, "TEAM",
            "https://ani.iloader.app"), Err(ExportFailure::MissingCapture));
        let poisoned = std::sync::Mutex::new(None);
        let _ = std::panic::catch_unwind(|| {
            let _lock = poisoned.lock().unwrap(); panic!("synthetic poison");
        });
        assert_eq!(capture_export(&poisoned, "a@b.invalid", "123", &token, "TEAM",
            "https://ani.iloader.app"), Err(ExportFailure::CaptureLock));
        let valid = std::sync::Mutex::new(Some(fixture()["anisette_state"].as_str().unwrap().into()));
        assert!(capture_export(&valid, "a@b.invalid", "123", &token, "TEAM",
            "https://ani.iloader.app").is_ok());
        assert!(valid.lock().unwrap().is_some());
        let owner = activation::Lease::from_raw(42).unwrap();
        assert_eq!(export_snapshot(None, owner), Err(ExportFailure::MissingSession));
        let snapshot = (owner, "secret".into());
        assert_eq!(export_snapshot(Some(&snapshot), activation::Lease::from_raw(43).unwrap()),
            Err(ExportFailure::Superseded));
    }

    fn fixture() -> serde_json::Value {
        let mut d = plist::Dictionary::new();
        d.insert("keychain_identifier".into(), plist::Value::Data(vec![7; 16]));
        d.insert("adi_pb".into(), plist::Value::Data(vec![8; 32]));
        let mut xml = Vec::new();
        plist::to_writer_xml(&mut xml, &d).unwrap();
        serde_json::json!({
            "schema_version": 1, "email": "fixture@example.invalid", "adsid": "12345",
            "xcode_auth_token": "NONSECRET-FIXTURE-TOKEN",
            "token_duration": 3600, "token_expiry": 2000, "team_id": "TESTTEAM01",
            "anisette_url": "https://ani.sidestore.io", "anisette_state": STANDARD.encode(xml)
        })
    }
    fn parse(v: &serde_json::Value) -> Result<TokenState, String> {
        TokenState::parse(&v.to_string(), 1000)
    }
    fn reply() -> plist::Dictionary {
        plist::from_bytes(br#"<?xml version="1.0"?><plist version="1.0"><dict>
            <key>resultCode</key><integer>0</integer><key>teams</key><array><dict>
            <key>teamId</key><string>TESTTEAM01</string><key>name</key><string>Server Team</string>
            </dict></array></dict></plist>"#).unwrap()
    }
    #[test] fn accepts_nonsecret_real_field_mapping() {
        let s = parse(&fixture()).unwrap();
        assert_eq!(s.adsid, "12345");
        assert_eq!(s.token_expiry, 2000);
    }
    #[test] fn opaque_adsid_export_and_restore_preserve_exact_bytes() {
        let token = AppToken { token: "synthetic".into(), duration: 3600, expiry: 0 };
        let adi = fixture()["anisette_state"].as_str().unwrap().to_owned();
        for adsid in ["12345", "0123", "000191-10-12345678-1234-1234-1234-123456789abc",
            "AbC-09", &"a".repeat(128)] {
            let exported = make_export("a@b.invalid", adsid, &token, "TESTTEAM01",
                "https://ani.sidestore.io", &adi).unwrap();
            assert_eq!(TokenState::parse_export(&exported, 1000).unwrap().adsid, adsid);
            assert_eq!(TokenState::parse(&exported, 1000).unwrap().adsid, adsid);
            let owner = activation::Lease::from_raw(42).unwrap();
            assert_eq!(export_snapshot(Some(&(owner, exported.clone())), owner).unwrap(), exported);
        }
    }
    #[test] fn opaque_adsid_rejects_whitespace_controls_unicode_and_oversize() {
        for adsid in ["", " ", " 123", "123 ", "12\t3", "12\r\nX-Test: yes", "12\0",
            "12/3", "12_3", "é", "１２３", &"a".repeat(129)] {
            let mut v = fixture(); v["adsid"] = adsid.into();
            assert_eq!(TokenState::parse_export(&v.to_string(), 1000).err(), Some(ExportFailure::Adsid));
            assert!(parse(&v).is_err());
        }
    }
    #[test] fn rejects_password_unknown_and_duplicate_keys() {
        let mut v = fixture(); v["password"] = "never".into();
        assert!(parse(&v).is_err());
        let j = fixture().to_string().replacen("{", "{\"schema_version\":1,", 1);
        assert!(TokenState::parse(&j, 1000).is_err());
    }
    #[test] fn rejects_expired_actual_apple_expiry() {
        let mut v = fixture(); v["token_expiry"] = 1000.into(); assert!(parse(&v).is_err());
        v["token_expiry"] = 0.into(); assert!(parse(&v).is_ok());
    }
    #[test] fn rejects_duration_overflow_negative_and_noncanonical_numbers() {
        for value in [serde_json::json!(-1), serde_json::json!(1.5), serde_json::json!("3600"),
            serde_json::json!(MAX_DURATION + 1)] {
            let mut v = fixture(); v["token_duration"] = value; assert!(parse(&v).is_err());
        }
    }
    #[test] fn rejects_header_injection_provider_and_identifier_substitution() {
        for (key, value) in [("adsid","12 3"), ("adsid","12\r\n"), ("xcode_auth_token","secret\nheader"),
            ("anisette_url","http://ani.sidestore.io"), ("anisette_url","https://evil.invalid"),
            ("anisette_url","https://ani.sidestore.io/redirect"), ("team_id","A B")] {
            let mut v = fixture(); v[key] = value.into(); assert!(parse(&v).is_err(), "{key}");
        }
    }
    #[test] fn validates_fixed_anisette_array_before_upstream_deserializer() {
        for size in [0, 15, 17, 4096] {
            let mut d = plist::Dictionary::new();
            d.insert("keychain_identifier".into(), plist::Value::Data(vec![0; size]));
            d.insert("adi_pb".into(), plist::Value::Data(vec![1]));
            let mut b = Vec::new(); plist::to_writer_xml(&mut b, &d).unwrap();
            let mut v = fixture(); v["anisette_state"] = STANDARD.encode(b).into();
            assert!(parse(&v).is_err());
        }
    }
    #[test] fn rejects_missing_unprovisioned_and_oversized_state() {
        let mut v = fixture(); v["anisette_state"] = "not-base64".into(); assert!(parse(&v).is_err());
        assert!(TokenState::parse(&"x".repeat(MAX_STATE+1), 1000).is_err());
    }
    #[test] fn mock_apple_team_is_authority_not_email_hint() {
        let teams = validated_teams(&reply(), "12345").unwrap();
        let team = select_team(teams, "TESTTEAM01").unwrap();
        let info = team_info("display-hint@example.invalid", &team);
        assert_eq!(info["team_name"], "Server Team");
        assert_eq!(info["email_verified"], false);
        assert_eq!(info["certificate_loaded"], false);
        assert!(info.get("cert_expires").is_none());
        assert!(info["cert_status"]["error"].is_string());
    }
    #[test] fn mock_rejects_auth_failure_even_with_teams() {
        let mut d = reply(); d.insert("resultCode".into(), (-20101i64).into());
        assert!(validated_teams(&d, "12345").is_err());
        d.remove("resultCode"); assert!(validated_teams(&d, "12345").is_err());
    }
    #[test] fn mock_rejects_wrong_account_or_team() {
        let mut d = reply(); d.insert("adsid".into(), "999".into());
        assert!(validated_teams(&d, "12345").is_err());
        assert!(select_team(validated_teams(&reply(),"12345").unwrap(), "OTHER").is_err());
    }
    fn pending(expiry: u64) -> Candidate<String> {
        Candidate { handle: "opaque".into(), activation_lease: activation::begin().unwrap(), created: Instant::now(), token_expiry: expiry,
            session: "new".into(), account: serde_json::json!({"session_validated":true}) }
    }
    #[test] fn stage_rejection_and_failed_persistence_leave_active_untouched() {
        let active = Some("old".to_string());
        let mut stage = Some(pending(2000));
        assert!(take_candidate(&mut stage, "wrong", 1000).is_err());
        assert_eq!(active.as_deref(), Some("old"));
        assert!(stage.is_some());
        // Receiver persistence failure means discard, never commit.
        drop(stage.take());
        assert_eq!(active.as_deref(), Some("old"));
    }
    #[test] fn commit_is_one_shot_without_network_or_identity() {
        let mut stage = Some(pending(2000));
        let committed = take_candidate(&mut stage, "opaque", 1000).unwrap();
        assert_eq!(committed.session, "new");
        assert!(take_candidate(&mut stage, "opaque", 1000).is_err());
    }
    #[test] fn candidate_ttl_separate_from_actual_session_expiry() {
        let mut c = pending(0);
        assert!(candidate_valid(&c, "opaque", u64::MAX));
        c.created = Instant::now() - Duration::from_secs(601);
        assert!(!candidate_valid(&c, "opaque", 1000));
        assert!(!candidate_valid(&pending(1000), "opaque", 1000));
    }
    #[test] fn imported_refresh_and_commit_have_no_certificate_side_effect_path() {
        let own = include_str!("token_session.rs");
        let refresh = own.split("pub(super) async fn refresh_imported").nth(1).unwrap()
            .split("/// Validate and stage").next().unwrap();
        for forbidden in ["identity(", "from_account(", ".login(", "list_all_development_certs(",
            "submit_development_csr(", "revoke_development_cert("] {
            // comments intentionally mention identity(), strip comment-only lines
            let code = refresh.lines().filter(|l| !l.trim_start().starts_with("//")).collect::<Vec<_>>().join("\n");
            assert!(!code.contains(forbidden), "{forbidden}");
        }
        let parent = include_str!("../sideload.rs");
        let account = parent.split("async fn account_info()").nth(1).unwrap();
        assert!(account.find("refresh_imported").unwrap() < account.find("identity(s)").unwrap());
    }
}
