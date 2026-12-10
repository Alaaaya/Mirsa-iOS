//! Profile-constrained personal signing. No network or Apple-ID mutation.
use apple_codesign_quick::{ProvisioningProfile, BundleSigningSettings, CodeResourcesMaps, RustCryptoCmsSigner};
use base64::Engine;
use x509_cert::der::Decode;
use std::{path::{Path, PathBuf}, collections::{BTreeMap, HashMap}, time::{SystemTime, UNIX_EPOCH}};
#[path = "personal_nested.rs"]
mod nested;
#[path = "install_identity.rs"]
pub(crate) mod install_identity;
#[path = "incoming_ipa.rs"]
pub(crate) mod incoming_ipa;
#[path = "personal_cms.rs"]
mod cms_verify;
#[path = "native_exact_refresh.rs"]
pub(crate) mod exact_refresh;
#[path = "native_automatic_handoff.rs"]
pub(crate) mod automatic_handoff;
fn err(e: impl std::fmt::Display) -> String { e.to_string() }
pub fn matches_id(pattern: &str, id: &str) -> bool {
    if let Some(prefix) = pattern.strip_suffix('*') {
        !prefix.contains('*') && id.starts_with(prefix)
    } else { pattern == id }
}
// Profiles authorize identities; they never supply a replacement identity.
fn resolved_bundle_id(pattern: &str, original: &str) -> Result<String, String> {
    let (prefix, allowed) = pattern.split_once('.')
        .ok_or("معرّف التطبيق في البروفايل غير صالح.")?;
    let valid = |value: &str| !value.is_empty() && value.split('.').all(|part|
        !part.is_empty() && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-'));
    if !valid(prefix) || !valid(original) {
        return Err("معرّف التطبيق أو البروفايل غير صالح.".into());
    }
    if pattern.contains('*') {
        let scope = allowed.strip_suffix('*').ok_or("نمط معرّف البروفايل غير مدعوم.")?;
        if scope.contains('*') || (!scope.is_empty() &&
            (!scope.ends_with('.') || !valid(scope.trim_end_matches('.')))) {
            return Err("نمط معرّف البروفايل غير مدعوم.".into());
        }
        if !matches_id(pattern, &format!("{prefix}.{original}")) {
            return Err("البروفايل ما بيسمح بمعرّف هالتطبيق.".into());
        }
        Ok(original.to_owned())
    } else if valid(allowed) && allowed == original {
        Ok(original.to_owned())
    } else {
        Err("البروفايل ما بيسمح بمعرّف هالتطبيق. استخدم بروفايل مطابق أو غيّر المعرّف صراحةً.".into())
    }
}

// Shared by signing and regressions: no fallback to a different app's exact ID.
fn main_identity(patterns: &[&str], original: &str, custom: &str) -> Result<(usize, String), String> {
    let requested = if custom.is_empty() { original } else { custom };
    let chosen = nested::select_profile(patterns, requested)
        .ok_or("البروفايل ما بيسمح بمعرّف هالتطبيق. استخدم بروفايل مطابق أو غيّر المعرّف صراحةً.")?;
    Ok((chosen, resolved_bundle_id(patterns[chosen], requested)?))
}

// Compatibility: keep the app's own ID; fall back to the first (selected) profile when none covers it.
// Never rewrites the ID, never widens entitlements (they are still checked against the profile).
fn compat_main_identity(patterns: &[&str], original: &str, custom: &str, strict: bool) -> Result<(usize, String, bool), String> {
    match main_identity(patterns, original, custom) {
        Ok((i, id)) => Ok((i, id, false)),
        Err(e) if strict || patterns.is_empty() => Err(e),
        Err(e) => {
            let requested = if custom.is_empty() { original } else { custom };
            if !nested::valid_id(requested) { return Err(e); }
            Ok((0, requested.to_owned(), true))
        }
    }
}
fn compat_app_identifier(pattern: &str, prefix: &str, id: &str) -> String {
    if pattern.contains('*') { format!("{prefix}.{id}") } else { pattern.to_owned() }
}

// CMS authenticity is best effort per owner policy. Authorization is checked
// separately and remains mandatory. No request flag can fabricate verification.
#[derive(Default, serde::Serialize)]
pub(crate) struct Verification {
    pub profile_verification: String,
    pub device_authorization: String,
    pub warnings: Vec<serde_json::Value>,
}
pub(crate) fn profile_with_verification(bytes: &[u8], index: usize) -> Result<(ProvisioningProfile, Verification), String> {
    if bytes.is_empty() || bytes.len() > 256*1024 { return Err("حجم البروفايل غير صالح.".into()); }
    let parsed = ProvisioningProfile::parse(bytes).map_err(|_| "البروفايل غير صالح.")?;
    let verified = cms_verify::verify(bytes).ok().filter(|v| {
        plist::Value::from_reader(std::io::Cursor::new(&v.content)).ok()
            .and_then(|p| p.as_dictionary().cloned()).as_ref() == Some(parsed.plist())
    });
    let trusted = verified.as_ref().is_some_and(|v| {
        #[cfg(target_os = "ios")]
        unsafe {
            extern "C" { fn mirsa_verify_profile_signer_chain(signer: *const u8, signer_len: usize, chain: *const u8, chain_len: usize) -> i32; }
            mirsa_verify_profile_signer_chain(v.signer.as_ptr(),v.signer.len(),v.chain.as_ptr(),v.chain.len()) == 1
        }
        #[cfg(not(target_os = "ios"))]
        { let _ = v; false }
    });
    let mut status = Verification { profile_verification: if trusted { "verified" } else { "unverified" }.into(), warnings: vec![], device_authorization: "not_checked".into() };
    if !trusted { status.warnings.push(serde_json::json!({"code":"profile_cms_unverified", "message":"تحذير: ما قدرنا نتحقق من توقيع البروفايل وثقة Apple. التوقيع رح يكمل، بس البروفايل غير موثّق.","profile_index":index})); }
    Ok((parsed,status))
}
#[derive(serde::Deserialize)]
pub(crate) struct Options {
    #[serde(default)] pub allow_encrypted_signing: bool,
    #[serde(default)] pub profiles: Vec<String>,
    /// Explicit user override only. Empty preserves the IPA identity.
    #[serde(default)] pub bundle_id: String,
    #[serde(default)] pub pairing_path: String,
    /// Separate detached/offline signing from an explicitly requested install.
    #[serde(default = "default_install_intent")] pub install_intent: String,
    #[serde(default)] pub cached_only: bool,
    #[serde(default)] pub cached_udid: String,
    /// Off by default. When true, a profile that does not cover an app's ID is rejected
    /// (old behavior). When false (compatibility), the app keeps its own CFBundleIdentifier and
    /// the selected profile's authorized identity/entitlements are used.
    #[serde(default)] pub strict_profile: bool,
    #[serde(default)] pub merge_entitlements: bool,
    /// Explicit no-profile output, not a bypass of profile authorization.
    #[serde(default)] pub omit_embedded_profile: bool,
    #[serde(default)] pub remove_extensions: bool,
    #[serde(default)] pub remove_watch: bool,
    #[serde(default)] pub remove_app_clips: bool,
    /// Optional plist of extra entitlements for the MAIN app only; still constrained by its profile.
    #[serde(default)] pub custom_entitlements_path: String,
}

/// Capture before the native pipeline edits bundle files or replaces signatures.
pub(crate) fn original_entitlements(app: &Path) -> Result<BTreeMap<String, plist::Dictionary>, String> {
    let mut result = BTreeMap::new();
    for node in nested::inventory(app, &Options::default())? {
        if node.framework { continue; }
        let executable = node.executable()?;
        let bytes = crate::ipa_editor::read_macho_ro(&executable)?;
        result.insert(node.id, nested::read_entitlements(&bytes)?);
    }
    Ok(result)
}

pub(crate) fn merge_native_entitlements(id: &str, profile: &ProvisioningProfile,
    original: &plist::Dictionary) -> Result<plist::Dictionary, String> {
    let allowed = profile.entitlements();
    let pattern = allowed.get("application-identifier").and_then(plist::Value::as_string)
        .ok_or("Selected profile has no application identifier.")?;
    let (prefix, _) = pattern.split_once('.').ok_or("Selected profile identity is invalid.")?;
    if !matches_id(pattern, &format!("{prefix}.{id}")) {
        return Err("Selected profile does not authorize this bundle identity.".into());
    }
    // Native callbacks are per-bundle. Preserve exact groups, or replace only
    // an explicit old team component. Never choose arbitrary per-bundle groups
    // that could split shared storage between an app and its extensions.
    let old_team = original.get("com.apple.developer.team-identifier").and_then(plist::Value::as_string);
    let mut groups = BTreeMap::new();
    if let Some(values) = original.get("com.apple.security.application-groups").and_then(plist::Value::as_array) {
        for old in values.iter().filter_map(plist::Value::as_string) {
            let candidate = old_team.filter(|old_team| nested::valid_id(old_team))
                .and_then(|team| old.strip_prefix(&format!("group.{team}.")))
                .map(|tail| format!("group.{}.{tail}", profile.team_id()));
            let authorized = |s: &str| allowed.get("com.apple.security.application-groups")
                .is_some_and(|a| nested::authorized(&plist::Value::Array(vec![s.into()]), a));
            let mapped = if authorized(old) { Some(old.to_owned()) }
                else { candidate.filter(|s| authorized(s)) };
            groups.insert(old.to_owned(), mapped);
        }
    }
    nested::merge_with_profile(original, allowed, prefix, id, profile.team_id(), &BTreeMap::new(), &groups).map(|v| v.0)
}

fn default_install_intent() -> String { "signOnly".into() }
impl Default for Options {
    fn default() -> Self { serde_json::from_str("{}").expect("default signing options") }
}

struct Profile { data: Vec<u8>, parsed: ProvisioningProfile }
pub(crate) fn validate_profile(p: &ProvisioningProfile, cert: &[u8], udid: &str, now: SystemTime) -> Result<(), String> {
    validate_profile_device(p, cert, Some(udid), now)
}
fn validate_profile_device(p: &ProvisioningProfile, cert: &[u8], device: Option<&str>, now: SystemTime) -> Result<(), String> {
    let udid = device.unwrap_or("");
    if device.is_some() && (udid.is_empty() || udid.len() > 128 || !udid.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')) {
        return Err("وصل الجهاز الحقيقي أولاً للحصول على UDID والتحقق من البروفايل.".into());
    }
    let expiry: SystemTime = p.plist().get("ExpirationDate").and_then(plist::Value::as_date)
        .ok_or("البروفايل بلا تاريخ صلاحية.")?.into();
    if expiry <= now { return Err("انتهت صلاحية البروفايل.".into()); }
    let created: SystemTime = p.plist().get("CreationDate").and_then(plist::Value::as_date)
        .ok_or("البروفايل بلا تاريخ إنشاء.")?.into();
    if created > now { return Err("البروفايل لسا ما بلشت صلاحيته.".into()); }
    if device.is_some() && p.plist().get("ProvisionsAllDevices").and_then(plist::Value::as_boolean) != Some(true) && !p.plist().get("ProvisionedDevices").and_then(plist::Value::as_array)
            .is_some_and(|ds| ds.iter().any(|d| d.as_string().is_some_and(|s| s.eq_ignore_ascii_case(udid)))) {
        return Err("هالجهاز مو مضاف بالبروفايل. أضف UDID الجهاز واستورد البروفايل الجديد.".into());
    }
    if !p.plist().get("DeveloperCertificates").and_then(plist::Value::as_array)
        .is_some_and(|cs| cs.iter().any(|c| c.as_data() == Some(cert))) {
        return Err("الشهادة ما بتطابق هالبروفايل.".into());
    }
    if p.entitlements().get("com.apple.developer.team-identifier").and_then(plist::Value::as_string)
        .is_some_and(|t| t != p.team_id()) { return Err("فريق البروفايل غير متطابق.".into()); }
    Ok(())
}
fn validate_key_certificate(key: &[u8], cert: &x509_cert::Certificate) -> Result<(),String> {
    use rsa::{pkcs8::DecodePrivateKey, pkcs1::{DecodeRsaPrivateKey, DecodeRsaPublicKey}};
    let private = rsa::RsaPrivateKey::from_pkcs8_der(key)
        .or_else(|_| rsa::RsaPrivateKey::from_pkcs1_der(key)).map_err(|_| "المفتاح الخاص RSA غير صالح.")?;
    let algorithm = &cert.tbs_certificate.subject_public_key_info.algorithm;
    if algorithm.oid.to_string() != "1.2.840.113549.1.1.1" || algorithm.parameters.as_ref().is_some_and(|p| {
        use x509_cert::der::Encode;
        p.to_der().ok().as_deref() != Some(&[5,0])
    }) { return Err("نوع المفتاح العام بالشهادة غير مدعوم. استخدم شهادة RSA.".into()); }
    let bits = cert.tbs_certificate.subject_public_key_info.subject_public_key.as_bytes().ok_or("الشهادة غير صالحة.")?;
    let public = rsa::RsaPublicKey::from_pkcs1_der(bits).map_err(|_| "شهادة RSA غير صالحة.")?;
    if public != rsa::RsaPublicKey::from(&private) { return Err("المفتاح الخاص ما بيطابق الشهادة المختارة.".into()); }
    Ok(())
}
const PAIRING_LIMIT: u64 = 4 * 1024 * 1024;
pub(crate) fn pairing_structure(bytes: &[u8]) -> Result<(), String> {
    use plist::stream::{Event, Reader};
    if bytes.is_empty() || bytes.len() as u64 > PAIRING_LIMIT {
        return Err("حجم ملف الاقتران غير صالح.".into());
    }
    let mut depth = 0usize;
    for (count, event) in Reader::new(std::io::Cursor::new(bytes)).enumerate() {
        if count >= 65_536 { return Err("ملف الاقتران معقّد زيادة.".into()); }
        match event.map_err(|_| "ملف الاقتران غير صالح.".to_owned())? {
            Event::StartArray(_) | Event::StartDictionary(_) => {
                depth += 1;
                if depth > 32 { return Err("ملف الاقتران متداخل زيادة.".into()); }
            }
            Event::EndCollection => { depth = depth.checked_sub(1).ok_or("ملف الاقتران غير صالح.")?; }
            _ => {}
        }
    }
    if depth != 0 { return Err("ملف الاقتران غير مكتمل.".into()); }
    Ok(())
}
pub(crate) fn read_pairing(path: &str) -> Result<Vec<u8>, String> {
    use std::io::Read;
    let meta = std::fs::symlink_metadata(path).map_err(|_| "تعذّر قراءة ملف الاقتران.")?;
    if !meta.is_file() || meta.len() > PAIRING_LIMIT { return Err("ملف الاقتران غير صالح أو حجمه كبير.".into()); }
    let file = std::fs::File::open(path).map_err(|_| "تعذّر قراءة ملف الاقتران.")?;
    if !file.metadata().map_err(err)?.is_file() { return Err("ملف الاقتران غير صالح.".into()); }
    let mut bytes = Vec::new();
    file.take(PAIRING_LIMIT + 1).read_to_end(&mut bytes).map_err(|_| "تعذّر قراءة ملف الاقتران.")?;
    pairing_structure(&bytes)?;
    Ok(bytes)
}
pub(crate) fn actual_udid(pairing_path: &str) -> Result<String,String> {
    // This API is blocking. Swift calls it on a detached worker, but direct
    // callers must not nest block_on in an active Tokio runtime. Return an
    // actionable error instead of relying on the outer FFI panic handler.
    if tokio::runtime::Handle::try_current().is_ok() {
        return Err("تعذّر التحقق من الجهاز ضمن مهمة شبكة شغّالة. أعد المحاولة من عامل توقيع مستقل.".into());
    }
    if pairing_path.is_empty() { return Err("وصل الجهاز وفعّل الاقتران أولاً للتحقق من UDID الحقيقي.".into()); }
    let bytes = read_pairing(pairing_path)?;
    let logger = crate::exploit::Logger { cb: None, ctx: std::ptr::null_mut() };
    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build().map_err(err)?;
    rt.block_on(async {
        let tunnel = crate::exploit::connect_tunnel(&bytes,&logger).await?;
        let id = match &tunnel {
            crate::exploit::AppDeviceTunnel::Rsd { handshake,.. } => handshake.properties.get("UniqueDeviceID").and_then(|v|v.as_string()).map(str::to_owned).ok_or("الجهاز ما رجّع UDID حقيقي.".to_owned())?,
            crate::exploit::AppDeviceTunnel::Lockdown { provider,.. } => isideload::util::device::IdeviceInfo::from_device(provider).await.map_err(err)?.udid,
        };
        if id.is_empty() { return Err("الجهاز ما رجّع UDID حقيقي.".into()); }
        Ok(id)
    })
}
pub fn sign(app: &Path, profile_path: &Path, key: &str, cert: &str) -> Result<(), String> {
    sign_with_options(app, profile_path, key, cert, &Options::default()).map(|_| ())
}
/// Bounded plist import. Dangerous identity keys are ignored; profile authorization is enforced later by constrain().
pub(crate) fn custom_entitlements(path: &str) -> Result<plist::Dictionary, String> {
    let meta = std::fs::metadata(path).map_err(|_| "ملف الصلاحيات غير موجود.")?;
    if meta.len() > 64 * 1024 { return Err("ملف الصلاحيات كبير جداً.".into()); }
    let data = std::fs::read(path).map_err(err)?;
    pairing_structure(&data).map_err(|_| "ملف الصلاحيات معقّد أو غير صالح.")?;
    let value: plist::Value = plist::from_bytes(&data).map_err(|_| "ملف الصلاحيات غير صالح.")?;
    let mut dict = value.into_dictionary().ok_or("ملف الصلاحيات لازم يكون قاموس.")?;
    if dict.len() > 256 { return Err("عدد الصلاحيات كبير جداً.".into()); }
    for k in ["application-identifier", "com.apple.developer.team-identifier", "get-task-allow", "com.apple.private.security.no-container"] { dict.remove(k); }
    Ok(dict)
}
pub(crate) fn sign_with_options(app: &Path, profile_path: &Path, key: &str, cert: &str, opts: &Options) -> Result<Verification, String> {
    // Reject links even for direct local requests, before trusting app paths.
    if std::fs::symlink_metadata(app).map_err(err)?.file_type().is_symlink() {
        return Err("روابط الملفات غير مدعومة.".into());
    }
    let mut files = Vec::new(); crate::ipa_editor::walk(app, &mut files)?;
    let decoder = base64::engine::general_purpose::STANDARD;
    let cert = decoder.decode(cert).map_err(|_| "بيانات الشهادة غير صالحة.")?;
    let x509 = x509_cert::Certificate::from_der(&cert).map_err(|_| "الشهادة غير صالحة.")?;
    let key = decoder.decode(key).map_err(|_| "المفتاح الخاص غير صالح.")?;
    validate_key_certificate(&key, &x509)?;
    let now = SystemTime::now();
    let secs = now.duration_since(UNIX_EPOCH).map_err(err)?.as_secs();
    if secs < x509.tbs_certificate.validity.not_before.to_unix_duration().as_secs()
        || secs >= x509.tbs_certificate.validity.not_after.to_unix_duration().as_secs() {
        return Err("الشهادة منتهية أو لسا ما بلشت صلاحيتها.".into());
    }
    if opts.profiles.len() > 128 { return Err("عدد البروفايلات كبير جداً.".into()); }
    let mut paths = vec![profile_path.to_path_buf()];
    paths.extend(opts.profiles.iter().map(PathBuf::from));
    paths.dedup();
    let target_udid = signing_udid(opts, actual_udid)?;
    let mut profiles = Vec::new();
    let mut status = Verification { profile_verification: "verified".into(), warnings: vec![], device_authorization: "not_checked".into() };
    for (index,path) in paths.into_iter().enumerate() {
        let metadata = std::fs::metadata(&path).map_err(|_| "ملف البروفايل غير موجود.")?;
        if metadata.len() > 256 * 1024 { return Err("حجم البروفايل كبير جداً.".into()); }
        let data = std::fs::read(path).map_err(|_| "تعذّر قراءة البروفايل.")?;
        let (parsed,verification) = profile_with_verification(&data,index)?;
        if verification.profile_verification != "verified" { status.profile_verification = "unverified".into(); }
        status.warnings.extend(verification.warnings);
        validate_profile_device(&parsed, &cert, if target_udid.is_empty() { None } else { Some(&target_udid) }, now)?;
        profiles.push(Profile { data, parsed });
    }
    let encryption = crate::ipa_editor::signing_encryption(app, opts)?;
    if encryption.main_encrypted || encryption.embedded_encrypted > 0 {
        if !opts.allow_encrypted_signing {return Err("Encryption warning requires explicit consent before signing.".into())}
        status.warnings.push(serde_json::json!({"code":"encryption_accepted","message":"Encrypted code was kept unchanged. Signing does not decrypt it; iOS may reject installation or launch."}));
    }
    let installed_identity_plan = install_identity::signing::capture_blocking(app, opts)?;
    let mut nodes = nested::inventory(app, opts)?;
    let main = nodes.iter().position(|n| n.path == app).ok_or("التطبيق الرئيسي مو موجود.")?;
    let main_original = nodes[main].id.clone();
    let main_patterns: Vec<_> = profiles.iter().map(|p| p.parsed.entitlements().get("application-identifier").and_then(plist::Value::as_string).unwrap_or("")).collect();
    let (chosen, new_main, main_compat) = compat_main_identity(&main_patterns, &main_original, &opts.bundle_id, opts.strict_profile)?;
    if main_compat {
        status.warnings.push(serde_json::json!({"code":"profile_id_compat","message":"وضع التوافق: البروفايل ما بيغطّي معرّف التطبيق، فضل المعرّف الأصلي وانوقّع بصلاحيات البروفايل. قبول iOS للتثبيت غير مضمون."}));
    }
    let mapping = nested::id_map(&nodes, &main_original, &new_main)?;
    let team = profiles[chosen].parsed.team_id();
    let mut assignments = BTreeMap::new();
    let mut entitlements = BTreeMap::new();
    let mut pending = Vec::new();
    for node in &nodes {
        if node.framework { continue; }
        let id = mapping.get(&node.id).ok_or("معرّف تطبيق غير موجود.")?;
        let patterns: Vec<_> = profiles.iter().map(|p| p.parsed.entitlements().get("application-identifier")
            .and_then(plist::Value::as_string).unwrap_or("")).collect();
        let (index, fallback) = match nested::select_profile(&patterns, id) {
            Some(i) => (i, false),
            None if !opts.strict_profile => (chosen, true),
            None => return Err(format!("ما في بروفايل صالح للتطبيق {id}. استورد بروفايله أو احذف الإضافة من الخيارات.")),
        };
        let p = &profiles[index].parsed;
        if p.team_id() != team { return Err(format!("فريق البروفايل مختلف للتطبيق {id}.")); }
        let executable = node.executable().map_err(|e| nested::file_error(app, &node.path, e))?;
        // Stream the entitlements read: fs::read loaded the whole executable
        // into RAM (hundreds of MB for TikTok) just to parse its small
        // signature blob. read_macho_ro maps big files from disk instead
        // (Patch #72, S-3) — no tempfile copy, the check only inspects.
        let bytes = crate::ipa_editor::read_macho_ro(&executable).map_err(|e| nested::file_error(app, &executable, e))?;
        let mut requested = if opts.merge_entitlements {
            nested::read_entitlements(&bytes).map_err(|e| nested::file_error(app, &executable, e))?
        } else { plist::Dictionary::new() };
        if node.path == app && !opts.custom_entitlements_path.is_empty() {
            for (k, v) in custom_entitlements(&opts.custom_entitlements_path)? { requested.insert(k, v); }
        }
        nested::prepare_app_groups(&mut requested, p.entitlements());
        pending.push((id.clone(), index, fallback, requested));
    }
    let group_pairs: Vec<_> = pending.iter().map(|(_, index, _, request)|
        (request, profiles[*index].parsed.entitlements())).collect();
    let group_plan = nested::app_group_plan(&group_pairs);
    for (id, index, fallback, requested) in pending {
        let p = &profiles[index].parsed;
        let pattern = p.entitlements().get("application-identifier").and_then(plist::Value::as_string)
            .ok_or("معرّف البروفايل غير صالح.")?;
        let prefix = pattern.split_once('.').ok_or("معرّف البروفايل غير صالح.")?.0;
        let (constrained, dropped) = nested::merge_with_profile(&requested, p.entitlements(), prefix, &id, team, &mapping, &group_plan)
            .map_err(|e| format!("{id} - {e}"))?;
        if !dropped.is_empty() {
            status.warnings.push(serde_json::json!({"code":"entitlements_dropped","message":dropped.join(", "), "bundle_id":id, "entitlements":dropped}));
        }
        let mut constrained = constrained;
        if fallback {
            constrained.insert("application-identifier".into(), compat_app_identifier(pattern, prefix, &id).into());
        }
        if let Some(plan) = &installed_identity_plan {
            constrained = plan.apply(&id, &constrained, p.entitlements(), p.team_id())?;
        }
        assignments.insert(id.clone(), index);
        entitlements.insert(id.clone(), constrained);
    }
    // Validate every retained Mach-O before ANY rewrite/removal/signing.
    for file in files.iter().filter(|p| p.is_file() && !nested::removed(app, p, opts)) {
        nested::check_macho_file(file).map_err(|e| nested::file_error(app, file, e))?;
    }
    let signer = RustCryptoCmsSigner::from_der(&key, &cert, profiles[0].parsed.certificate_chain_der())
        .map_err(|_| "استخدم شهادة Apple RSA مع مفتاحها الخاص المطابق.")?;
    // The final resource set omits profiles BEFORE signing, never by deleting
    // sealed files afterwards. The device still needs every assigned profile.
    if opts.omit_embedded_profile {
        let mut used: Vec<usize> = assignments.values().copied().collect();
        used.sort_unstable();
        used.dedup();
        let selected: Vec<&[u8]> = used.iter().map(|i| profiles[*i].data.as_slice()).collect();
        record_omitted_profile_install(opts, &mut status, || {
            if tokio::runtime::Handle::try_current().is_ok() { return Err("active runtime".into()); }
            let pairing = read_pairing(&opts.pairing_path)?;
            let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().map_err(err)?;
            rt.block_on(async {
                tokio::time::timeout(std::time::Duration::from_secs(20),
                    crate::sideload::install_personal_profiles(&pairing, &selected))
                    .await.map_err(|_| "profile install timed out".to_owned())?
            })
        });
    }
    nested::apply_removals(app, opts)?;
    for node in &mut nodes { nested::rewrite(node, &mapping)?; }
    // Explicit deepest-first pass: the inventory walks the whole tree, so it
    // also finds bundles the vendored signer never discovers (it only looks
    // in Frameworks/PlugIns/Watch/AppClips). Each bundle signs exactly once:
    // the sealed maps of already-signed descendants are handed to the signer,
    // which merges them instead of signing the descendants again (audit s-1).
    // Anything the inventory missed still signs recursively as a fallback.
    nodes.sort_by_key(|n| std::cmp::Reverse(n.path.components().count()));
    crate::signing_progress::report(0, nodes.len())?;
    let mut sealed: HashMap<PathBuf, CodeResourcesMaps> = HashMap::new();
    for (completed, node) in nodes.iter().enumerate() {
        let id = mapping.get(&node.id).unwrap_or(&node.id);
        let empty = plist::Dictionary::new();
        let mut settings = BundleSigningSettings::new(team, entitlements.get(id).unwrap_or(&empty).clone(), Some(&signer));
        settings.omit_embedded_mobileprovision = opts.omit_embedded_profile;
        settings.entitlements_by_bundle_id = entitlements.clone();
        for (bundle, index) in &assignments {
            settings.embedded_mobileprovisions_by_bundle_id.insert(bundle.clone(), &profiles[*index].data);
        }
        // Framework/dylib code receives neither app entitlements nor profile.
        if !node.framework { settings.embedded_mobileprovision = assignments.get(id).map(|i| profiles[*i].data.as_slice()); }
        settings.pre_signed_sub_bundles = Some(&sealed);
        let maps = apple_codesign_quick::sign_bundle_maps(&node.path, &settings).map_err(|e| {
            use apple_codesign_quick::error::CodeSignError;
            let path = match &e {
                CodeSignError::MachO {path, ..} | CodeSignError::Io {path, ..}
                | CodeSignError::NeedsCodeSignatureAllocation {path, ..} => path.as_path(),
                _ => node.path.as_path(),
            };
            nested::file_error(app, path, &e)
        })?;
        sealed.insert(node.path.clone(), maps);
        crate::signing_progress::report(completed + 1, nodes.len())?;
    }
    status.device_authorization = if target_udid.is_empty() {
        status.warnings.push(serde_json::json!({"code":"device_inclusion_unknown","message":"شمول هالجهاز بالبروفايل مو متحقق منه. iOS بيقرر قبول التثبيت."}));
        "not_checked"
    } else { "checked" }.into();
    Ok(status)
}
// Offline export remains possible if the profile is already on the destination.
// Never claim device installation succeeded when the tunnel is unavailable.
fn record_omitted_profile_install(
    opts: &Options, status: &mut Verification, install: impl FnOnce() -> Result<(), String>,
) {
    if !opts.omit_embedded_profile { return; }
    if opts.pairing_path.is_empty() || install().is_err() {
        status.warnings.push(serde_json::json!({
            "code": "omitted_profile_not_installed",
            "message": "Install the provisioning profile on the device before installing this profile-free app."
        }));
    }
}

#[cfg(test)]
mod omission_install_tests {
    use super::*;
    #[test] fn default_signing_never_connects() {
        let mut status = Verification::default();
        record_omitted_profile_install(&Options::default(), &mut status, || panic!("unexpected device connection"));
        assert!(status.warnings.is_empty());
    }
    #[test] fn offline_omission_warns_without_connecting() {
        let mut status = Verification::default();
        let opts = Options { omit_embedded_profile: true, ..Default::default() };
        record_omitted_profile_install(&opts, &mut status, || panic!("missing pairing must not connect"));
        assert_eq!(status.warnings[0]["code"], "omitted_profile_not_installed");
    }
    #[test] fn connected_omission_reports_only_real_install_failure() {
        let opts = Options { omit_embedded_profile: true, pairing_path: "pairing.plist".into(), ..Default::default() };
        let mut status = Verification::default();
        record_omitted_profile_install(&opts, &mut status, || Ok(()));
        assert!(status.warnings.is_empty());
        record_omitted_profile_install(&opts, &mut status, || Err("no connection".into()));
        assert_eq!(status.warnings.len(), 1);
        assert_eq!(status.warnings[0]["code"], "omitted_profile_not_installed");
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    // Run in a subprocess so an unexpected native abort cannot kill the suite.
    // Previously this fixture panicked in Tokio block_on (exit 101).
    #[test]
    fn nested_runtime_udid_is_recoverable() {
        const CHILD: &str = "MIRSA_TEST_NESTED_UDID_CHILD";
        if std::env::var_os(CHILD).is_some() {
            let path = std::env::temp_dir().join(format!("mirsa-pairing-invalid-{}", std::process::id()));
            std::fs::write(&path, b"invalid pairing fixture").unwrap();
            let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
            let result = runtime.block_on(async { actual_udid(path.to_str().unwrap()) });
            std::fs::remove_file(path).unwrap();
            assert!(result.is_err());
            return;
        }
        let output = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "personal_sign::tests::nested_runtime_udid_is_recoverable", "--nocapture"])
            .env(CHILD, "1").output().unwrap();
        assert!(output.status.success(), "child {:?}: {}", output.status, String::from_utf8_lossy(&output.stderr));
    }
    #[test]
    fn pairing_limits_cover_xml_binary_depth_and_size() {
        assert!(pairing_structure(b"").is_err());
        assert!(pairing_structure(b"garbage").is_err());
        assert!(pairing_structure(&vec![b'x'; PAIRING_LIMIT as usize + 1]).is_err());
        let shallow = plist::Value::Dictionary(plist::Dictionary::new());
        for binary in [false, true] {
            let mut bytes = Vec::new();
            if binary { shallow.to_writer_binary(&mut bytes).unwrap(); }
            else { shallow.to_writer_xml(&mut bytes).unwrap(); }
            assert!(pairing_structure(&bytes).is_ok());
            let mut deep = plist::Value::String("test".into());
            for _ in 0..33 { deep = plist::Value::Array(vec![deep]); }
            bytes.clear();
            if binary { deep.to_writer_binary(&mut bytes).unwrap(); }
            else { deep.to_writer_xml(&mut bytes).unwrap(); }
            assert!(pairing_structure(&bytes).unwrap_err().contains("متداخل"));
        }
        let mut bytes = Vec::new();
        plist::Value::Array(vec![plist::Value::Boolean(false); 65_536]).to_writer_binary(&mut bytes).unwrap();
        assert!(pairing_structure(&bytes).unwrap_err().contains("معقّد"));
    }
    #[test]
    fn shared_tunnel_rejects_pairing_limits_before_crypto_or_network() {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let logger = crate::exploit::Logger { cb: None, ctx: std::ptr::null_mut() };
        let bytes = vec![0; PAIRING_LIMIT as usize + 1];
        let result = rt.block_on(crate::exploit::connect_tunnel(&bytes, &logger));
        assert!(matches!(result, Err(e) if e.starts_with("MIRSA_CONNECTION|pairing|pairing_rejected|")));
    }
    #[test] fn custom_entitlements_bounded_and_strips_identity() {
        let dir = std::env::temp_dir().join(format!("mirsa-ent-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("e.plist");
        std::fs::write(&p, br#"<?xml version="1.0"?><plist version="1.0"><dict><key>application-identifier</key><string>X.evil</string><key>com.apple.security.application-groups</key><array><string>group.a</string></array></dict></plist>"#).unwrap();
        let d = custom_entitlements(p.to_str().unwrap()).unwrap();
        assert!(d.get("application-identifier").is_none() && d.get("com.apple.security.application-groups").is_some());
        std::fs::write(&p, b"nope").unwrap();
        assert!(custom_entitlements(p.to_str().unwrap()).is_err());
        std::fs::write(&p, vec![b'x'; 70_000]).unwrap();
        assert!(custom_entitlements(p.to_str().unwrap()).is_err());
        std::fs::remove_dir_all(dir).unwrap();
    }
    #[test] fn explicit_profile_requires_matching_identity() {
        assert!(resolved_bundle_id("OLDPREFIX.com.profile.app", "com.original.app").is_err());
        assert_eq!(resolved_bundle_id("TEAM.com.same", "com.same").unwrap(), "com.same");
    }
    #[test] fn wildcard_profile_preserves_original_and_scope() {
        assert_eq!(resolved_bundle_id("TEAM.*", "com.original.app").unwrap(), "com.original.app");
        assert_eq!(resolved_bundle_id("TEAM.com.example.*", "com.example.app").unwrap(), "com.example.app");
        assert!(resolved_bundle_id("TEAM.com.example.*", "com.other.app").is_err());
    }
    #[test] fn malformed_profiles_fail_closed() {
        for pattern in ["", "TEAM", ".com.app", "TEAM.", "TEAM.com..app", "TEAM.com.*.bad", "TEAM.com.bad*", "TE*AM.*", "TEAM.com/evil"] {
            assert!(resolved_bundle_id(pattern, "com.original.app").is_err(), "{pattern}");
        }
        assert!(resolved_bundle_id("TEAM.com.app", "").is_err());
    }
    #[test] fn invalid_profile_fails_closed() {
        let temp = std::env::temp_dir().join(format!("mirsa-invalid-profile-{}", std::process::id()));
        std::fs::write(&temp, b"not a signed provisioning profile").unwrap();
        let result = sign(Path::new("/nonexistent-app"), &temp, "private", "certificate");
        std::fs::remove_file(temp).unwrap();
        assert!(result.is_err());
    }
    #[test] fn profile_id_scope() {
        assert!(matches_id("ABC.com.example.*", "ABC.com.example.demo"));
        assert!(!matches_id("ABC.com.example.*", "ABC.com.examples.demo"));
        assert!(matches_id("ABC.*", "ABC.com.demo"));
        assert!(!matches_id("ABC.com.demo", "ABC.com.other"));
        assert!(!matches_id("A*B.*", "ABC.com.demo"));
    }
}
#[cfg(test)]
mod authorization_tests {
    use super::*;
    fn profile() -> ProvisioningProfile { profile_with_verification(include_bytes!("../tests/cms-fixtures/valid-test.der"),0).unwrap().0 }
    #[test] fn unsupported_cms_proceeds_with_explicit_warning() {
        let (_,v)=profile_with_verification(include_bytes!("../tests/cms-fixtures/unsupported-test.der"),2).unwrap();
        assert_eq!(v.profile_verification,"unverified"); assert_eq!(v.warnings.len(),1); assert_eq!(v.warnings[0]["profile_index"],2);
    }
    #[test] fn unknown_device_does_not_skip_certificate_or_expiry() {
        let p=profile(); let cert=include_bytes!("../tests/p12-fixtures/leaf.der");
        let now=UNIX_EPOCH+std::time::Duration::from_secs(1800000000);
        assert!(validate_profile_device(&p,cert,None,now).is_ok());
        assert!(validate_profile_device(&p,b"wrong",None,now).is_err());
        assert!(validate_profile_device(&p,cert,None,UNIX_EPOCH+std::time::Duration::from_secs(2200000000)).is_err());
        assert!(validate_profile_device(&p,cert,Some("WRONG"),now).is_err());
    }
    #[test] fn device_cert_and_expiry_remain_hard() {
        let p=profile(); let cert=include_bytes!("../tests/p12-fixtures/leaf.der");
        let now=UNIX_EPOCH+std::time::Duration::from_secs(1800000000);
        assert!(validate_profile(&p,cert,"REAL-TEST-DEVICE",now).is_ok());
        assert!(validate_profile(&p,cert,"WRONG",now).is_err());
        assert!(validate_profile(&p,cert,"",now).is_err());
        assert!(validate_profile(&p,b"wrong","REAL-TEST-DEVICE",now).is_err());
        assert!(validate_profile(&p,cert,"REAL-TEST-DEVICE",UNIX_EPOCH+std::time::Duration::from_secs(2200000000)).is_err());
    }
}

#[cfg(test)]
mod key_binding_tests {
    use super::*;
    #[test] fn selected_certificate_must_match_actual_private_key() {
        use isideload_p12_keystore::{KeyStore,KeyStoreEntry,Pkcs12ImportPolicy};
        let store=KeyStore::from_pkcs12(include_bytes!("../tests/p12-fixtures/modern.p12"),"mirsa-test",Pkcs12ImportPolicy::Raw).unwrap();
        let key=store.entries().find_map(|(_,e)| if let KeyStoreEntry::PrivateKeyChain(c)=e {Some(c.key().as_der().to_vec())} else {None}).unwrap();
        let cert=x509_cert::Certificate::from_der(include_bytes!("../tests/p12-fixtures/leaf.der")).unwrap();
        assert!(validate_key_certificate(&key,&cert).is_ok());
        use rsa::pkcs8::EncodePrivateKey;
        let n=rsa::BigUint::from(3233u32); let e=rsa::BigUint::from(17u32); let d=rsa::BigUint::from(2753u32);
        let wrong=rsa::RsaPrivateKey::from_components(n,e,d,vec![rsa::BigUint::from(61u32),rsa::BigUint::from(53u32)]).unwrap();
        let wrong=wrong.to_pkcs8_der().unwrap();
        assert!(validate_key_certificate(wrong.as_bytes(),&cert).is_err());
        let root=std::env::temp_dir().join(format!("mirsa-direct-key-mismatch-{}",std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        std::fs::write(root.join("sentinel"),b"unchanged").unwrap();
        let b64=base64::engine::general_purpose::STANDARD;
        let result=sign_with_options(&root,Path::new("/nonexistent-profile"),&b64.encode(wrong.as_bytes()),&b64.encode(include_bytes!("../tests/p12-fixtures/leaf.der")),&Options::default());
        assert!(result.err().unwrap().contains("ما بيطابق"));
        assert_eq!(std::fs::read(root.join("sentinel")).unwrap(),b"unchanged");
        assert_eq!(std::fs::read_dir(&root).unwrap().count(),1);
        std::fs::remove_dir_all(root).unwrap();
    }
}


#[cfg(test)]
mod compat_tests {
    use super::*;
    const PROFILE: &str = "U4Q689E4A3.app.cranberry7680.uva1336";
    #[test]
    fn compat_keeps_each_original_id_with_one_exact_profile() {
        for id in ["jokersport.app", "jokersport.app5"] {
            let (i, target, compat) = compat_main_identity(&[PROFILE], id, "", false).unwrap();
            assert_eq!((i, target.as_str(), compat), (0, id, true));
            assert_eq!(compat_app_identifier(PROFILE, "U4Q689E4A3", id), PROFILE);
        }
        assert_eq!(compat_main_identity(&[PROFILE], "app.cranberry7680.uva1336", "", false).unwrap().2, false);
    }
    #[test]
    fn strict_keeps_old_rejection() {
        assert!(compat_main_identity(&[PROFILE], "jokersport.app", "", true).is_err());
        assert!(compat_main_identity(&["TEAM.com.x.*"], "com.y.app", "", true).is_err());
        let strict: Options = serde_json::from_str("{}").unwrap();
        assert!(!strict.strict_profile);
    }
    #[test]
    fn wildcards_still_match_normally_and_scoped_mismatch_uses_compat() {
        assert_eq!(compat_main_identity(&["TEAM.*"], "any.app", "", false).unwrap(), (0, "any.app".into(), false));
        assert_eq!(compat_main_identity(&["A.*", "TEAM.*"], "any.app", "", false).unwrap().0, 0);
        let c = compat_main_identity(&["TEAM.com.x.*"], "com.y.app", "", false).unwrap();
        assert!(c.2 && c.1 == "com.y.app");
        assert_eq!(compat_app_identifier("TEAM.com.x.*", "TEAM", "com.y.app"), "TEAM.com.y.app");
    }
    #[test]
    fn compat_rejects_invalid_ids_and_does_not_widen_entitlements() {
        assert!(compat_main_identity(&[PROFILE], "../bad", "", false).is_err());
        let mut r = plist::Dictionary::new(); r.insert("com.apple.developer.healthkit".into(), true.into());
        assert!(nested::constrain(&r, &plist::Dictionary::new(), "T", "jokersport.app", "T", &BTreeMap::new(), true).is_err());
    }
}
#[cfg(test)]
mod coexistence_tests {
    use super::*;
    fn node(root: &Path, id: &str, companion: Option<&str>) -> nested::Node {
        std::fs::create_dir_all(root).unwrap();
        let mut info = plist::Dictionary::new();
        info.insert("CFBundleIdentifier".into(), id.into());
        info.insert("CFBundleExecutable".into(), "Fixture".into());
        if let Some(parent) = companion {
            info.insert("WKCompanionAppBundleIdentifier".into(), parent.into());
        }
        nested::Node { path: root.to_owned(), id: id.into(), framework: false, info: info.into() }
    }
    #[test]
    fn two_apps_same_wildcard_keep_distinct_install_identities() {
        // These are the same selection/mapping/rewrite/constrain functions used
        // by sign_with_options after device/certificate authorization.
        let root = std::env::temp_dir().join(format!("mirsa-coexist-{}", std::process::id()));
        for id in ["com.fixture.joker", "com.fixture.zeus"] {
            let (_, target) = main_identity(&["LEGACYPREFIX.*"], id, "").unwrap();
            assert_eq!(target, id);
            let mut n = node(&root.join(id), id, None);
            let map = nested::id_map(std::slice::from_ref(&n), id, &target).unwrap();
            nested::rewrite(&mut n, &map).unwrap();
            let info = plist::Value::from_file(n.path.join("Info.plist")).unwrap();
            assert_eq!(info.as_dictionary().unwrap()["CFBundleIdentifier"].as_string(), Some(id));
            let allowed = plist::Dictionary::new();
            let e = nested::constrain(&plist::Dictionary::new(), &allowed, "LEGACYPREFIX", id, "DIFFERENTTEAM", &map, true).unwrap().0;
            assert_eq!(e["application-identifier"].as_string(), Some(format!("LEGACYPREFIX.{id}").as_str()));
            assert_eq!(e["com.apple.developer.team-identifier"].as_string(), Some("DIFFERENTTEAM"));
        }
        std::fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn signing_request_keeps_explicit_custom_identity_separate_from_profile() {
        let request: serde_json::Value = serde_json::json!({
            "bundle_id": "com.fixture.custom", "profiles": [], "pairing_path": ""
        });
        let opts: Options = serde_json::from_value(request).unwrap();
        assert_eq!(main_identity(&["PREFIX.*"], "com.fixture.original", &opts.bundle_id).unwrap().1,
            "com.fixture.custom");
        let default: Options = serde_json::from_str("{}").unwrap();
        assert_eq!(main_identity(&["PREFIX.*"], "com.fixture.original", &default.bundle_id).unwrap().1,
            "com.fixture.original");
    }
    #[test]
    fn exact_profile_never_silently_replaces_another_app() {
        assert!(main_identity(&["PREFIX.com.only.app"], "com.fixture.joker", "").is_err());
        assert!(main_identity(&["PREFIX.com.only.app"], "com.fixture.zeus", "").is_err());
        assert_eq!(main_identity(&["PREFIX.com.only.app"], "com.only.app", "").unwrap().1, "com.only.app");
        assert_eq!(main_identity(&["PREFIX.com.only.app"], "com.fixture.joker", "com.only.app").unwrap().1, "com.only.app");
        assert!(main_identity(&["PREFIX.com.only.app"], "com.fixture.joker", "com.other.app").is_err());
    }
    #[test]
    fn explicit_custom_id_rewrites_nested_references_and_entitlements_together() {
        let root = std::env::temp_dir().join(format!("mirsa-custom-{}", std::process::id()));
        let old = "com.fixture.old"; let new = "com.fixture.new";
        let (_, target) = main_identity(&["PREFIX.com.fixture.*"], old, new).unwrap();
        let mut nodes = vec![node(&root.join("Main.app"), old, None),
            node(&root.join("Main.app/PlugIns/Widget.appex"), "com.fixture.old.widget", Some(old))];
        let map = nested::id_map(&nodes, old, &target).unwrap();
        for n in &mut nodes {
            nested::rewrite(n, &map).unwrap();
            let id = &map[&n.id];
            assert!(nested::select_profile(&["PREFIX.com.fixture.*"], id).is_some());
            let mut requested = plist::Dictionary::new();
            requested.insert("keychain-access-groups".into(), vec![plist::Value::String(format!("OLDPREFIX.{}", n.id))].into());
            let mut allowed = plist::Dictionary::new();
            allowed.insert("keychain-access-groups".into(), vec![plist::Value::String("PREFIX.*".into())].into());
            let e = nested::constrain(&requested, &allowed, "PREFIX", id, "TEAM", &map, true).unwrap().0;
            assert_eq!(e["application-identifier"].as_string(), Some(format!("PREFIX.{id}").as_str()));
            assert_eq!(e["keychain-access-groups"].as_array().unwrap()[0].as_string(), Some(format!("PREFIX.{id}").as_str()));
        }
        assert_eq!(nodes[1].info.as_dictionary().unwrap()["WKCompanionAppBundleIdentifier"].as_string(), Some(new));
        assert!(main_identity(&["PREFIX.com.fixture.*"], old, "com.outside.app").is_err());
        assert!(main_identity(&["PREFIX.*"], old, "../bad").is_err());
        std::fs::remove_dir_all(root).unwrap();
    }
}

fn signing_udid(opts: &Options, read: impl FnOnce(&str)->Result<String,String>) -> Result<String,String> {
    if opts.cached_only {
        let id = opts.cached_udid.trim();
        if !((id.len()==40 && id.bytes().all(|c|c.is_ascii_hexdigit())) ||
             (id.len()==25 && id.as_bytes()[8]==b'-' && id.bytes().enumerate().all(|(i,c)| i==8 || c.is_ascii_hexdigit()))) {
            return Ok(String::new());
        }
        return Ok(id.into());
    }
    read(&opts.pairing_path)
}
#[cfg(test)] mod cached_device_tests {
    use super::*;
    #[test] fn cache_never_calls_network() {
        let o=Options {cached_only:true,cached_udid:"00008110-0012345678901234".into(),..Default::default()};
        assert!(signing_udid(&o, |_|panic!("VPN called")).is_ok());
    }
    #[test] fn missing_invalid_unknown_without_network() {
        for id in ["","invented"] {
            let o=Options {cached_only:true,cached_udid:id.into(),..Default::default()};
            assert_eq!(signing_udid(&o, |_|panic!("VPN called")).unwrap(), "");
        }
    }
}
