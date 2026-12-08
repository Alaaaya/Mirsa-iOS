//! Extract only our bounded vendor envelope for a standalone FFI diagnostic.
//! Wrappers and arbitrary OS/userInfo text never bypass the Swift privacy guard.
const PREFIX: &str = "MIRSA_INSTALL_ERROR43|";
pub(crate) fn envelope(error: &str) -> Option<String> {
    let at = error.find(PREFIX)?;
    let tail: String = error[at + PREFIX.len()..].chars().take(2048).collect();
    let mut stream = serde_json::Deserializer::from_str(&tail).into_iter::<serde_json::Value>();
    let value = stream.next()?.ok()?;
    let d = value.as_object()?;
    if d.len() != 4 || !["Error", "ErrorDomain", "ErrorCode", "ErrorDescription"].iter().all(|k| d.contains_key(*k)) {
        return None;
    }
    for key in ["Error", "ErrorDomain"] {
        let s = d[key].as_str()?;
        if s.is_empty() || s.len() > 200 || !s.bytes().all(|b|
            b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-')) { return None; }
    }
    let code = d["ErrorCode"].as_str()?;
    let source_code = plist::Value::String(code.into());
    if code != "unknown" && idevice::services::installation_proxy::privacy_safe_error_code(Some(&source_code)) != code {
        return None;
    }
    let description = d["ErrorDescription"].as_str()?;
    if description.chars().count() > 512 || description.chars().any(char::is_control) { return None; }
    // Reapply the same denylist to extracted descriptions. Harmless OS words,
    // punctuation and case are retained. The Swift field boundary filters again.
    let mut source = plist::Dictionary::new();
    source.insert("ErrorDescription".into(), description.into());
    let clean = idevice::services::installation_proxy::privacy_safe_description(source.get("ErrorDescription"));
    let mut result = d.clone();
    result.insert("ErrorDescription".into(), clean.into());
    Some(format!("{PREFIX}{}", serde_json::Value::Object(result)))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wrapped_envelope_is_standalone_and_wrapper_is_discarded() {
        let e = r#"Install failed SECRET MIRSA_INSTALL_ERROR43|{"Error":"MismatchedApplicationIdentifierEntitlement","ErrorDomain":"MIInstallerErrorDomain","ErrorCode":"-402620395","ErrorDescription":"the application identifier does not match [redacted]"} wrapperSECRET"#;
        let out = envelope(e).unwrap();
        assert!(out.starts_with(PREFIX));
        assert!(!out.contains("SECRET"));
        assert!(out.contains("MismatchedApplicationIdentifierEntitlement"));
    }
    #[test]
    fn arbitrary_keys_multiline_and_nondiagnostic_text_are_rejected() {
        assert!(envelope("not a diagnostic").is_none());
        for json in [
            r#"{"Error":"X","ErrorDomain":"Y","ErrorCode":"unknown","ErrorDescription":"a","secret":"bad"}"#,
            r#"{"Error":"X\nsecret","ErrorDomain":"Y","ErrorCode":"unknown","ErrorDescription":"a"}"#,
            r#"{"Error":"X","ErrorDomain":"Y","ErrorCode":"secret","ErrorDescription":"a"}"#,
        ] { assert!(envelope(&format!("{PREFIX}{json}")).is_none()); }
    }
    #[test]
    fn forged_description_is_resanitized_and_code_is_bounded() {
        let json = r#"{"Error":"X","ErrorDomain":"Y","ErrorCode":"18446744073709551615","ErrorDescription":"secret password"}"#;
        let out = envelope(&format!("{PREFIX}{json}")).unwrap();
        assert!(out.contains("secret password"));
        assert!(out.contains("18446744073709551615"));
    }    #[test]
    fn extractor_code_shape_matches_producer_and_swift() {
        for code in ["unknown", "0", "-0", "18446744073709551615", "-12345678901234567890", "0x0", "0xAbCdEf0123456789"] {
            let value = serde_json::json!({"Error":"X", "ErrorDomain":"Y", "ErrorCode":code, "ErrorDescription":"The executable contains invalid entitlements"});
            let output = envelope(&format!("{PREFIX}{value}")).unwrap();
            let json: serde_json::Value = serde_json::from_str(output.strip_prefix(PREFIX).unwrap()).unwrap();
            assert_eq!(json["ErrorCode"], code);
        }
        for code in ["", "-", "+1", " 1", "1 ", "1\n", "1.0", "-0x1", "0X1", "0x", "0xG", "123456789012345678901", "-123456789012345678901", "0x12345678901234567", "secret"] {
            let value = serde_json::json!({"Error":"X", "ErrorDomain":"Y", "ErrorCode":code, "ErrorDescription":"safe"});
            assert!(envelope(&format!("{PREFIX}{value}")).is_none(), "{code:?}");
        }
    }

}
