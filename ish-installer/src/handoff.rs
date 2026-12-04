//! Optional one-file session handoff into the just-installed Mirsa's Documents
//! (house_arrest VendDocuments). Fixed vocabulary only; contents are never printed.
use crate::install_protocol::{afc_step, failure, step, InstallFailure};
use idevice::{provider::RsdProvider, services::rsd::RsdHandshake};

pub const MAX_SESSION: u64 = 256 * 1024;

/// Validates the private session handoff written by the iSH installer. Never a password.
fn wire_payload(bytes: &[u8], bundle: &str) -> Result<Vec<u8>, InstallFailure> {
    let bad = || failure("handoff-validate", "LocalValidationError");
    let mut d: plist::Dictionary = plist::from_bytes(bytes).map_err(|_| bad())?;
    let allowed = ["schema", "email", "spd", "team", "bundle", "created_at", "certificate"];
    if d.keys().any(|k| !allowed.contains(&k.as_str())) { return Err(bad()); }
    if d.get("schema").and_then(|v| v.as_unsigned_integer()) != Some(1) { return Err(bad()); }
    let team = d.get("team").and_then(|v| v.as_string()).ok_or_else(bad)?;
    if team.len() != 10 || !team.bytes().all(|c| c.is_ascii_alphanumeric()) { return Err(bad()); }
    if d.get("bundle").and_then(|v| v.as_string()) != Some(bundle) { return Err(bad()); }
    if d.get("created_at").and_then(|v| v.as_date()).is_none() { return Err(bad()); }
    let email = d.get("email").and_then(|v| v.as_string()).ok_or_else(bad)?;
    if email.len() > 254 || !email.contains('@') || email.chars().any(char::is_control) { return Err(bad()); }
    if d.get("spd").and_then(|v| v.as_dictionary()).is_none() { return Err(bad()); }
    // The current consumer only prefills the email. Never copy tokens or certs
    // into a Documents directory exposed by file sharing.
    d.insert("spd".into(), plist::Dictionary::new().into());
    d.remove("certificate");
    let mut wire = Vec::new();
    plist::to_writer_binary(&mut wire, &d).map_err(|_| bad())?;
    Ok(wire)
}

pub fn handoff_names() -> (String, String) {
    let id = format!("{:016x}", rand::random::<u64>());
    (format!(".mirsa-handoff-{id}.partial"), format!(".mirsa-handoff-{id}.plist"))
}

#[cfg(feature = "readonly")]
pub async fn write(_: &RsdHandshake, _: &mut impl RsdProvider, _: &str, _: &str) -> Result<(), InstallFailure> {
    Err(failure("handoff-connect", "UnsupportedService"))
}

#[cfg(not(feature = "readonly"))]
pub async fn write(rsd: &RsdHandshake, provider: &mut impl RsdProvider, bundle: &str, session: &str) -> Result<(), InstallFailure> {
    use idevice::{afc::opcode::AfcFopenMode, house_arrest::HouseArrestClient, RsdService};
    let m = std::fs::symlink_metadata(session).map_err(|_| failure("handoff-validate", "LocalValidationError"))?;
    if !m.is_file() || m.len() == 0 || m.len() > MAX_SESSION { return Err(failure("handoff-validate", "LocalValidationError")); }
    let bytes = std::fs::read(session).map_err(|_| failure("handoff-validate", "LocalValidationError"))?;
    let wire = wire_payload(&bytes, bundle)?;
    let s = rsd.services.get("com.apple.mobile.house_arrest.shim.remote").ok_or_else(|| failure("handoff-connect", "MissingService"))?;
    if s.port == 0 || s.uses_remote_xpc { return Err(failure("handoff-connect", "UnsupportedService")); }
    let stream = step("handoff-connect", provider.connect_to_service_port(s.port)).await?;
    let client = step("handoff-connect", <HouseArrestClient as RsdService>::from_stream(stream)).await?;
    // Mirsa declares UIFileSharingEnabled, so VendDocuments exposes only /Documents.
    let mut afc = step("handoff-vend", client.vend_documents(bundle.to_string())).await?;
    let (partial, final_name) = handoff_names();
    let partial_path = format!("Documents/{partial}");
    let final_path = format!("Documents/{final_name}");
    let written: Result<(), InstallFailure> = async {
        let mut f = afc_step("handoff-write", &partial, afc.open(partial_path.clone(), AfcFopenMode::WrOnly)).await?;
        afc_step("handoff-write", &partial, f.write_entire(&wire)).await?;
        afc_step("handoff-write", &partial, f.close()).await?;
        // Mirsa only reads *.plist, so it never sees a partially written file.
        afc_step("handoff-rename", &final_name, afc.rename(partial_path.clone(), final_path.clone())).await
    }.await;
    if written.is_err() {
        let _ = tokio::time::timeout(std::time::Duration::from_secs(10), afc.remove(partial_path)).await;
    }
    written
}

#[cfg(test)]
mod tests {
    use super::*;
    fn session(bundle: &str) -> Vec<u8> {
        let mut d = plist::Dictionary::new();
        d.insert("schema".into(), 1u64.into());
        d.insert("email".into(), "a@example.invalid".into());
        let mut spd = plist::Dictionary::new(); spd.insert("adsid".into(), "x".into());
        d.insert("spd".into(), spd.into());
        d.insert("team".into(), "A1B2C3D4E5".into());
        d.insert("bundle".into(), bundle.into());
        d.insert("created_at".into(), plist::Value::Date(std::time::SystemTime::now().into()));
        let mut b = vec![]; plist::to_writer_xml(&mut b, &d).unwrap(); b
    }
    #[test] fn valid_session_and_rejections() {
        let wire = wire_payload(&session("com.alaa.mirsa.A1B2C3D4E5"), "com.alaa.mirsa.A1B2C3D4E5").unwrap();
        let d: plist::Dictionary = plist::from_bytes(&wire).unwrap();
        assert!(d["spd"].as_dictionary().unwrap().is_empty());
        assert!(!d.contains_key("certificate"));
        assert!(wire_payload(&session("com.alaa.mirsa.A1B2C3D4E5"), "com.alaa.mirsa.OTHER00000").is_err());
        let mut d: plist::Dictionary = plist::from_bytes(&session("b.c")).unwrap();
        d.insert("password".into(), "never".into());
        let mut b = vec![]; plist::to_writer_xml(&mut b, &d).unwrap();
        assert_eq!(wire_payload(&b, "b.c").unwrap_err().substage, "handoff-validate");
        assert!(wire_payload(b"not a plist", "b.c").is_err());
    }
    #[test] fn names_are_random_and_safe() {
        let (p, f) = handoff_names();
        assert_eq!(crate::install_protocol::safe_afc_path(&p), p);
        assert_eq!(crate::install_protocol::safe_afc_path(&f), f);
        assert_eq!(crate::install_protocol::safe_afc_path("Documents/secret"), "redacted");
        assert_ne!(handoff_names().1, f);
    }
}
