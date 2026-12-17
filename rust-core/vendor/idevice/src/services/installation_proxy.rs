//! iOS Installation Proxy Service Client
//!
//! Provides functionality for interacting with the installation_proxy service on iOS devices,
//! which allows querying and managing installed applications.

use std::collections::HashMap;

use plist::Dictionary;
use tracing::warn;

use crate::{Idevice, IdeviceError, IdeviceService, obf};

/// Errors specific to installation proxy operations
#[derive(thiserror::Error, Debug)]
#[non_exhaustive]
pub enum InstallationProxyError {
    #[error("installation proxy operation failed: {0}")]
    OperationFailed(String),
    #[error("malformed package archive: {0}")]
    MalformedPackageArchive(#[from] async_zip::error::ZipError),
}

impl InstallationProxyError {
    pub fn sub_code(&self) -> i32 {
        match self {
            Self::OperationFailed(_) => 1,
            Self::MalformedPackageArchive(_) => 2,
        }
    }
}

// Deliberately small diagnostic boundary. Never serialize the response plist,
// nested arbitrary userInfo, paths or credentials. Only bounded OS identifiers,
// numeric code and a denylist-redacted original OS description survive.
fn safe_error_identifier(v: Option<&plist::Value>) -> String {
    v.and_then(plist::Value::as_string).filter(|s| !s.is_empty() && s.len() <= 200
        && s.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-')))
        .unwrap_or("unknown").to_owned()
}
/// Bounded denylist-redacted OS description. Arbitrary response userInfo is never
/// serialized. Swift applies its existing normalization/privacy rules again.
pub fn privacy_safe_description(v: Option<&plist::Value>) -> String {
    let Some(s) = v.and_then(plist::Value::as_string) else { return "unknown".into() };
    // Redact BEFORE bounding. Never retain a cut-off credential or partial PEM.
    if s.len() > 64 * 1024 { return "[oversized description omitted]".into(); }
    if s.contains("-----BEGIN ") || s.contains("-----END ") {
        return "[private material]".into();
    }
    // Encoded input is not partially decoded here. The final Swift boundary also
    // normalizes encoded descriptions, but this producer fails closed first.
    if s.contains('%') || s.contains(r"\u") { return "[encoded description omitted]".into(); }
    // Strip complete ANSI CSI/OSC sequences before control normalization. Merely
    // deleting ESC would leave split credential labels (pass[31mword) intact.
    static ANSI: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let ansi = ANSI.get_or_init(|| regex::Regex::new(
        r"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))"
    ).expect("fixed ANSI diagnostic pattern"));
    let stripped = ansi.replace_all(s, "");
    // Newline/tab delimit tokens. Other format controls are removed so they
    // cannot split a sensitive label into words that evade the denylist.
    let mut text: String = stripped.chars().filter_map(|c| match c {
        '\r' | '\n' | '\t' => Some(' '),
        '\u{200B}' | '\u{200C}' | '\u{200D}' | '\u{FEFF}' => None,
        c if c.is_control() => None,
        c => Some(c),
    }).collect();
    static RULES: std::sync::OnceLock<Vec<(regex::Regex, &'static str)>> = std::sync::OnceLock::new();
    let rules = RULES.get_or_init(|| [
        (r#"(?i)\b(?:authorization|proxy-authorization|cookie|set-cookie)\s*[:=].*"#, "[credential header]"),
        (r#"(?i)\b(?:Bearer|Basic)\s+[^\s,;]+"#, "[credential]"),
        (r#"(?i)\b(?:password|passwd|passphrase|secret|client[_ -]?secret|api[_ -]?key|access[_ -]?token|refresh[_ -]?token|device[_ -]?token|token|pairing(?:data|record)?|private[_ -]?key|apple[_ -]?id|account(?:[_ -]?(?:id|name))?|user[_ -]?(?:id|name)|email|udid|ecid|serial(?:number)?|dsid|adsid|device[_ -]?(?:id|name)|session|uuid|path|relative|container)\b["']?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^,;]*)"#, "[private field]"),
        (r#"(?i)\b[a-z][a-z0-9+.-]*://[^\s<>"']+"#, "[url]"),
        (r#"["']/(?:[^"'\r\n]*)["']"#, "[path]"),
        (r#"(?i)(?:[a-z]:\\|/(?:private/)?(?:var|Users|home|tmp|run|mnt|data|storage|Applications|Library|System|usr|opt|root|files|containers)(?:/|\b))[^\s<>"']*"#, "[path]"),
        (r#"(?i)\b(?:Library|Documents|AppData|Containers|AirCardApps)/[^\s<>"']+"#, "[path]"),
        (r"(?i)\b[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}\b", "[email]"),
        (r"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", "[id]"),
        (r"\b(?:eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+|(?:sk|pk|ghp|github_pat|AIza|sb_secret)[_-]?[A-Za-z0-9_-]{8,})\b", "[credential]"),
        (r"\b[A-Za-z0-9_+/=\-]{24,}\b", "[opaque]"),
        (r"(?i)\b[0-9a-f]{8,}\b", "[id]"),
        (r"\b[0-9]{7,}\b", "[id]"),
    ].into_iter().map(|(p,r)| (regex::Regex::new(p).expect("fixed diagnostic privacy pattern"), r)).collect());
    for (pattern, replacement) in rules {
        text = pattern.replace_all(&text, *replacement).into_owned();
    }
    if text.is_empty() { "unknown".into() } else { text.chars().take(512).collect() }
}
/// Retain only an actual plist integer or a strictly shaped actual string.
/// Decimal/hex strings are not parsed, trimmed, case-normalized or invented.
/// Keep this shape in sync with MirsaDiagnosticPrivacy's ErrorCode boundary.
pub fn privacy_safe_error_code(v: Option<&plist::Value>) -> String {
    let Some(v) = v else { return "unknown".into() };
    if let Some(n) = v.as_signed_integer() { return n.to_string(); }
    if let Some(n) = v.as_unsigned_integer() { return n.to_string(); }
    let Some(s) = v.as_string() else { return "unknown".into() };
    let valid = if let Some(hex) = s.strip_prefix("0x") {
        !hex.is_empty() && hex.len() <= 16 && hex.bytes().all(|b| b.is_ascii_hexdigit())
    } else {
        let digits = s.strip_prefix('-').unwrap_or(s);
        !digits.is_empty() && digits.len() <= 20 && digits.bytes().all(|b| b.is_ascii_digit())
    };
    if valid { s.into() } else { "unknown".into() }
}
fn operation_error(res: &Dictionary) -> Option<String> {
    if !res.contains_key("Error") && !res.contains_key("ErrorDescription") && !res.contains_key("ErrorDetail") {
        return None;
    }
    let detail = res.get("ErrorDetail").and_then(plist::Value::as_dictionary);
    let get = |key: &str| res.get(key).or_else(|| detail.and_then(|d| d.get(key)));
    let number = get("ErrorCode").or_else(|| res.get("ErrorDetail"));
    let code = privacy_safe_error_code(number);
    Some(format!("MIRSA_INSTALL_ERROR43|{}", serde_json::json!({
        "Error": safe_error_identifier(get("Error")),
        "ErrorDomain": safe_error_identifier(get("ErrorDomain").or_else(|| get("Domain"))),
        "ErrorCode": code, "ErrorDescription": privacy_safe_description(get("ErrorDescription")),
    })))
}

/// A dictionary is not proof of a successful Lookup when the OS also reports
/// an error. No caller may interpret a failed lookup as an absent installation.
fn lookup_result(mut res: Dictionary) -> Result<HashMap<String, plist::Value>, IdeviceError> {
    if ["Error", "ErrorDomain", "ErrorCode", "ErrorDescription", "ErrorDetail"].iter().any(|key| res.contains_key(*key)) {
        let error = operation_error(&res).unwrap_or_else(|| "Lookup failed with malformed OS error metadata".into());
        return Err(InstallationProxyError::OperationFailed(error).into());
    }
    if let Some(status) = res.get("Status") {
        if status.as_string() != Some("Complete") {
            return Err(IdeviceError::UnexpectedResponse("Lookup did not complete".into()));
        }
    }
    match res.remove("LookupResult") {
        Some(plist::Value::Dictionary(values)) => Ok(values.into_iter().collect()),
        _ => Err(IdeviceError::UnexpectedResponse("missing LookupResult dictionary in response".into())),
    }
}

/// Client for interacting with the iOS installation proxy service
///
/// This service provides access to information about installed applications
/// and can perform application management operations.
#[derive(Debug)]
pub struct InstallationProxyClient {
    /// The underlying device connection with established installation_proxy service
    pub idevice: Idevice,
}

impl IdeviceService for InstallationProxyClient {
    /// Returns the installation proxy service name as registered with lockdownd
    fn service_name() -> std::borrow::Cow<'static, str> {
        obf!("com.apple.mobile.installation_proxy")
    }

    async fn from_stream(idevice: Idevice) -> Result<Self, crate::IdeviceError> {
        Ok(Self::new(idevice))
    }
}

impl InstallationProxyClient {
    /// Creates a new installation proxy client from an existing device connection
    ///
    /// # Arguments
    /// * `idevice` - Pre-established device connection
    pub fn new(idevice: Idevice) -> Self {
        Self { idevice }
    }

    /// Retrieves information about installed applications
    ///
    /// # Arguments
    /// * `application_type` - Optional filter for application type:
    ///   - "System" for system applications
    ///   - "User" for user-installed applications
    ///   - "Any" for all applications (default)
    /// * `bundle_identifiers` - Optional list of specific bundle IDs to query
    ///
    /// # Returns
    /// A HashMap mapping bundle identifiers to application information plist values
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The response is malformed
    /// - The service returns an error
    ///
    /// # Example
    /// ```rust
    /// let apps = client.get_apps(Some("User".to_string()), None).await?;
    /// for (bundle_id, info) in apps {
    ///     println!("{}: {:?}", bundle_id, info);
    /// }
    /// ```
    pub async fn get_apps(
        &mut self,
        application_type: Option<&str>,
        bundle_identifiers: Option<Vec<String>>,
    ) -> Result<HashMap<String, plist::Value>, IdeviceError> {
        let application_type = application_type.unwrap_or("Any");

        let req = crate::plist!({
            "Command": "Lookup",
            "ClientOptions": {
                "ApplicationType": application_type,
                "BundleIDs":? bundle_identifiers,
            }
        });
        self.idevice.send_plist(req).await?;

        let res = self.idevice.read_plist().await?;
        lookup_result(res)
    }

    /// Installs an application package on the device
    ///
    /// # Arguments
    /// * `package_path` - Path to the .ipa package in the AFC jail (device's installation directory)
    /// * `options` - Optional installation options as a plist dictionary
    ///
    /// # Returns
    /// `Ok(())` on successful installation
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The installation fails
    /// - The service returns an error
    ///
    /// # Note
    /// The package_path should be relative to the AFC jail root
    pub async fn install(
        &mut self,
        package_path: impl Into<String>,
        options: Option<plist::Value>,
    ) -> Result<(), IdeviceError> {
        self.install_with_callback(package_path, options, |_| async {}, ())
            .await
    }

    /// Installs an application package on the device
    ///
    /// # Arguments
    /// * `package_path` - Path to the .ipa package in the AFC jail (device's installation directory)
    /// * `options` - Optional installation options as a plist dictionary
    /// * `callback` - Progress callback that receives (percent_complete, state)
    /// * `state` - State to pass to the callback
    ///
    /// # Returns
    /// `Ok(())` on successful installation
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The installation fails
    /// - The service returns an error
    ///
    /// # Note
    /// The package_path should be relative to the AFC jail root
    pub async fn install_with_callback<Fut, S>(
        &mut self,
        package_path: impl Into<String>,
        options: Option<plist::Value>,
        callback: impl Fn((u64, S)) -> Fut,
        state: S,
    ) -> Result<(), IdeviceError>
    where
        Fut: std::future::Future<Output = ()>,
        S: Clone,
    {
        let package_path = package_path.into();
        let options = options.unwrap_or(plist::Value::Dictionary(Dictionary::new()));

        let command = crate::plist!({
            "Command": "Install",
            "ClientOptions": options,
            "PackagePath": package_path,
        });

        self.idevice.send_plist(command).await?;

        self.watch_completion(callback, state).await
    }

    /// Submit a fully staged self replacement, then await the first daemon
    /// progress response, NOT install completion. Sending bytes alone is not
    /// acceptance. The caller must retain a pending next-launch receipt.
    pub async fn install_until_accepted(
        &mut self,
        package_path: impl Into<String>,
        options: Option<plist::Value>,
    ) -> Result<(), IdeviceError> {
        let command = crate::plist!({
            "Command": "Install",
            "ClientOptions": options.unwrap_or(plist::Value::Dictionary(Dictionary::new())),
            "PackagePath": package_path.into(),
        });
        self.idevice.send_plist(command).await?;
        let response = self.idevice.read_plist().await?;
        validate_install_acceptance(&response)
    }

    /// Upgrades an existing application on the device
    ///
    /// # Arguments
    /// * `package_path` - Path to the .ipa package in the AFC jail (device's installation directory)
    /// * `options` - Optional upgrade options as a plist dictionary
    ///
    /// # Returns
    /// `Ok(())` on successful upgrade
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The upgrade fails
    /// - The service returns an error
    pub async fn upgrade(
        &mut self,
        package_path: impl Into<String>,
        options: Option<plist::Value>,
    ) -> Result<(), IdeviceError> {
        self.upgrade_with_callback(package_path, options, |_| async {}, ())
            .await
    }

    /// Upgrades an existing application on the device
    ///
    /// # Arguments
    /// * `package_path` - Path to the .ipa package in the AFC jail (device's installation directory)
    /// * `options` - Optional upgrade options as a plist dictionary
    /// * `callback` - Progress callback that receives (percent_complete, state)
    /// * `state` - State to pass to the callback
    ///
    /// # Returns
    /// `Ok(())` on successful upgrade
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The upgrade fails
    /// - The service returns an error
    pub async fn upgrade_with_callback<Fut, S>(
        &mut self,
        package_path: impl Into<String>,
        options: Option<plist::Value>,
        callback: impl Fn((u64, S)) -> Fut,
        state: S,
    ) -> Result<(), IdeviceError>
    where
        Fut: std::future::Future<Output = ()>,
        S: Clone,
    {
        let package_path = package_path.into();
        let options = options.unwrap_or(plist::Value::Dictionary(Dictionary::new()));

        let command = crate::plist!({
            "Command": "Upgrade",
            "ClientOptions": options,
            "PackagePath": package_path,
        });

        self.idevice.send_plist(command).await?;

        self.watch_completion(callback, state).await
    }

    /// Uninstalls an application from the device
    ///
    /// # Arguments
    /// * `bundle_id` - Bundle identifier of the application to uninstall
    /// * `options` - Optional uninstall options as a plist dictionary
    ///
    /// # Returns
    /// `Ok(())` on successful uninstallation
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The uninstallation fails
    /// - The service returns an error
    pub async fn uninstall(
        &mut self,
        bundle_id: impl Into<String>,
        options: Option<plist::Value>,
    ) -> Result<(), IdeviceError> {
        self.uninstall_with_callback(bundle_id, options, |_| async {}, ())
            .await
    }

    /// Uninstalls an application from the device
    ///
    /// # Arguments
    /// * `bundle_id` - Bundle identifier of the application to uninstall
    /// * `options` - Optional uninstall options as a plist dictionary
    /// * `callback` - Progress callback that receives (percent_complete, state)
    /// * `state` - State to pass to the callback
    ///
    /// # Returns
    /// `Ok(())` on successful uninstallation
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The uninstallation fails
    /// - The service returns an error
    pub async fn uninstall_with_callback<Fut, S>(
        &mut self,
        bundle_id: impl Into<String>,
        options: Option<plist::Value>,
        callback: impl Fn((u64, S)) -> Fut,
        state: S,
    ) -> Result<(), IdeviceError>
    where
        Fut: std::future::Future<Output = ()>,
        S: Clone,
    {
        let bundle_id = bundle_id.into();
        let options = options.unwrap_or(plist::Value::Dictionary(Dictionary::new()));

        let command = crate::plist!({
            "Command": "Uninstall",
            "ApplicationIdentifier": bundle_id,
            "ClientOptions": options,
        });

        self.idevice.send_plist(command).await?;

        self.watch_completion(callback, state).await
    }

    /// Checks if the device capabilities match the required capabilities
    ///
    /// # Arguments
    /// * `capabilities` - List of required capabilities as plist values
    /// * `options` - Optional check options as a plist dictionary
    ///
    /// # Returns
    /// `true` if all capabilities are supported, `false` otherwise
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The service returns an error
    pub async fn check_capabilities_match(
        &mut self,
        capabilities: Vec<plist::Value>,
        options: Option<plist::Value>,
    ) -> Result<bool, IdeviceError> {
        let options = options.unwrap_or(plist::Value::Dictionary(Dictionary::new()));

        let command = crate::plist!({
            "Command": "CheckCapabilitiesMatch",
            "ClientOptions": options,
            "Capabilities": capabilities
        });

        self.idevice.send_plist(command).await?;
        let mut res = self.idevice.read_plist().await?;

        if let Some(caps) = res.remove("LookupResult").and_then(|x| x.as_boolean()) {
            Ok(caps)
        } else {
            Err(IdeviceError::UnexpectedResponse(
                "missing LookupResult boolean in CheckCapabilitiesMatch response".into(),
            ))
        }
    }

    /// Browses installed applications on the device
    ///
    /// # Arguments
    /// * `options` - Optional browse options as a plist dictionary
    ///
    /// # Returns
    /// A vector of plist values representing application information
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The service returns an error
    ///
    /// # Note
    /// This method streams application information in chunks and collects them into a single vector
    pub async fn browse(
        &mut self,
        options: Option<plist::Value>,
    ) -> Result<Vec<plist::Value>, IdeviceError> {
        let options = options.unwrap_or(plist::Value::Dictionary(Dictionary::new()));

        let command = crate::plist!({
            "Command": "Browse",
            "ClientOptions": options,
        });

        self.idevice.send_plist(command).await?;

        let mut values = Vec::new();
        loop {
            let mut res = self.idevice.read_plist().await?;

            if let Some(list) = res.remove("CurrentList").and_then(|x| x.into_array()) {
                for v in list.into_iter() {
                    values.push(v);
                }
            } else {
                warn!("browse didn't contain current list");
                break;
            }

            if let Some(status) = res.get("Status").and_then(|x| x.as_string())
                && status == "Complete"
            {
                break;
            }
        }
        Ok(values)
    }

    /// Watches for operation completion and handles progress callbacks
    ///
    /// # Arguments
    /// * `callback` - Optional progress callback that receives (percent_complete, state)
    /// * `state` - Optional state to pass to the callback
    ///
    /// # Returns
    /// `Ok(())` when the operation completes successfully
    ///
    /// # Errors
    /// Returns `IdeviceError` if:
    /// - Communication fails
    /// - The operation fails
    /// - The service returns an error
    async fn watch_completion<Fut, S>(
        &mut self,
        callback: impl Fn((u64, S)) -> Fut,
        state: S,
    ) -> Result<(), IdeviceError>
    where
        Fut: std::future::Future<Output = ()>,
        S: Clone,
    {
        loop {
            let mut res = self.idevice.read_plist().await?;

            if let Some(error) = operation_error(&res) {
                return Err(InstallationProxyError::OperationFailed(error).into());
            }

            if let Some(c) = res
                .remove("PercentComplete")
                .and_then(|x| x.as_unsigned_integer())
            {
                callback((c, state.clone())).await;
            }

            if let Some(c) = res.remove("Status").and_then(|x| x.into_string())
                && c == "Complete"
            {
                break;
            }
        }
        Ok(())
    }
}

/// Fail closed on daemon errors, missing status or malformed acknowledgments.
fn validate_install_acceptance(response: &Dictionary) -> Result<(), IdeviceError> {
    if let Some(error) = operation_error(response) {
        return Err(InstallationProxyError::OperationFailed(error).into());
    }
    match response.get("Status").and_then(plist::Value::as_string) {
        Some(status) if !status.is_empty() && status != "Error" => Ok(()),
        _ => Err(IdeviceError::UnexpectedResponse("install acceptance missing daemon status".into())),
    }
}

#[cfg(test)]
mod self_renew60_acceptance_tests {
    use super::*;
    #[test]
    fn daemon_progress_is_acceptance_not_completion() {
        let d = crate::plist!({"Status": "CreatingStagingDirectory", "PercentComplete": 5u64});
        assert!(validate_install_acceptance(d.as_dictionary().unwrap()).is_ok());
    }
    #[test]
    fn error_is_not_acceptance_even_with_status() {
        let d = crate::plist!({"Status": "Complete", "Error": "ApplicationVerificationFailed"});
        assert!(validate_install_acceptance(d.as_dictionary().unwrap()).is_err());
    }
    #[test]
    fn empty_or_percentage_only_is_not_acceptance() {
        for d in [crate::plist!({}), crate::plist!({"PercentComplete": 2u64}),
                  crate::plist!({"Status": ""}), crate::plist!({"Status": "Error"})] {
            assert!(validate_install_acceptance(d.as_dictionary().unwrap()).is_err());
        }
    }
}

#[cfg(feature = "rsd")]
impl crate::RsdService for InstallationProxyClient {
    fn rsd_service_name() -> std::borrow::Cow<'static, str> {
        crate::obf!("com.apple.mobile.installation_proxy.shim.remote")
    }
    async fn from_stream(stream: Box<dyn crate::ReadWrite>) -> Result<Self, crate::IdeviceError> {
        let mut idevice = crate::Idevice::new(stream, "");
        idevice.rsd_checkin().await?;
        Ok(Self::new(idevice))
    }
}

#[cfg(test)]
mod identity43_error_tests {
    use super::*;
    #[test]
    fn preserves_name_without_description_and_numeric_detail() {
        let d = crate::plist!({"Error":"MismatchedApplicationIdentifierEntitlement", "ErrorDetail":-402620395i64});
        let error = operation_error(d.as_dictionary().unwrap()).unwrap();
        assert!(error.contains("MismatchedApplicationIdentifierEntitlement"));
        assert!(error.contains("-402620395"));
        assert!(error.contains(r#""ErrorDescription":"unknown""#));
    }
    #[test]
    fn structured_domain_and_code_survive_without_arbitrary_data() {
        let d = crate::plist!({"Error":"ApplicationVerificationFailed", "ErrorDetail": {
            "ErrorDomain":"MIInstallerErrorDomain", "ErrorCode":64,
            "ErrorDescription":"The application identifier does not match token=SECRET-token; /private/var/a user@example.com password=foo",
            "UserInfo":"private secret"}});
        let error = operation_error(d.as_dictionary().unwrap()).unwrap();
        assert!(error.contains("MIInstallerErrorDomain"));
        assert!(error.contains(r#""ErrorCode":"64""#));
        assert!(error.contains("The application identifier does not match"));
        for secret in ["SECRET", "/private", "example.com", "password", "UserInfo", "private secret"] {
            assert!(!error.contains(secret));
        }
    }
    #[test]
    fn bounded_and_json_safe() {
        let d = crate::plist!({"Error": "bad\nname\"", "ErrorDomain":"x".repeat(201), "ErrorDescription":"password=SECRET ".repeat(2000)});
        let error = operation_error(d.as_dictionary().unwrap()).unwrap();
        assert!(error.len() < 1024);
        assert!(!error.contains('\n'));
        assert!(!error.contains("secret"));
        assert_eq!(error.matches("unknown").count(), 3);
    }
    #[test]
    fn harmless_reason_and_json_punctuation_survive_verbatim() {
        for reason in [
            "The executable contains invalid entitlements",
            "The maximum number of apps for free development profiles has been reached.",
            "The executable \"App\" couldn't be verified (code 13).",
        ] {
            let error = operation_error(&crate::plist!({"Error":"ApplicationVerificationFailed", "ErrorDescription":reason}).as_dictionary().unwrap()).unwrap();
            let payload: serde_json::Value = serde_json::from_str(error.strip_prefix("MIRSA_INSTALL_ERROR43|").unwrap()).unwrap();
            assert_eq!(payload["ErrorDescription"], reason);
            assert!(!error.contains('\n'));
        }
    }
    #[test]
    fn mixed_reason_preserved_and_private_fields_removed() {
        let reason = "The executable contains invalid entitlements";
        let input = format!("{reason}; password=short; token=abc; \"/private/var/mobile/My Folder/app\" https://example.com/private user@example.com");
        let output = privacy_safe_description(Some(&plist::Value::String(input)));
        assert!(output.starts_with(reason));
        for secret in ["short", "abc", "private/var", "My Folder", "https://", "example.com"] {
            assert!(!output.contains(secret), "{secret} survived in {output}");
        }
    }
    #[test]
    fn multiline_and_ansi_cannot_obfuscate_private_fields() {
        for input in [
            "error\npassword=short", "error\r\npassword=short", "error\tpassword=short",
            "error pass\x1b[31mword=short", "error pass\x1b]0;title\x07word=short",
            "error pass\x1b]0;title\x1b\\word=short", "error pass\u{200B}word=short",
        ] {
            let output = privacy_safe_description(Some(&plist::Value::String(input.into())));
            assert!(!output.contains("short"), "secret survived in {output:?}");
            assert!(!output.chars().any(char::is_control));
            assert!(output.starts_with("error "));
        }
    }
    #[test]
    fn actual_integer_or_shaped_string_codes_preserve_exact_value() {
        for code in ["0", "-0", "0001", "-402620395", "18446744073709551615",
            "-12345678901234567890", "0x0", "0xAbCdEf0123456789"] {
            let input = plist::Value::String(code.into());
            assert_eq!(privacy_safe_error_code(Some(&input)), code);
            let error = operation_error(crate::plist!({"Error":"X", "ErrorCode":code}).as_dictionary().unwrap()).unwrap();
            let json: serde_json::Value = serde_json::from_str(error.strip_prefix("MIRSA_INSTALL_ERROR43|").unwrap()).unwrap();
            assert_eq!(json["ErrorCode"], code);
        }
        assert_eq!(privacy_safe_error_code(Some(&plist::Value::Integer(i64::MIN.into()))), i64::MIN.to_string());
        assert_eq!(privacy_safe_error_code(Some(&plist::Value::Integer(u64::MAX.into()))), u64::MAX.to_string());
    }
    #[test]
    fn absent_unshaped_or_oversized_codes_are_unknown() {
        assert_eq!(privacy_safe_error_code(None), "unknown");
        assert_eq!(privacy_safe_error_code(Some(&plist::Value::Boolean(true))), "unknown");
        for code in ["", "-", "+1", " 1", "1 ", "1\n", "1.0", "-0x1", "0X1", "0x",
            "0xG", "123456789012345678901", "-123456789012345678901", "0x12345678901234567", "secret"] {
            assert_eq!(privacy_safe_error_code(Some(&plist::Value::String(code.into()))), "unknown", "{code:?}");
        }
    }
    #[test]
    fn normal_completion_is_not_an_error() {
        assert!(operation_error(&crate::plist!({"Status":"Complete", "PercentComplete":100}).as_dictionary().unwrap()).is_none());
    }
}

#[cfg(test)]
mod identity43_lookup_tests {
    use super::*;
    #[test] fn explicit_error_is_never_absence_even_with_empty_or_populated_dictionary() {
        for populated in [false, true] {
            for error in [plist::Value::String("LookupFailed".into()), plist::Value::Boolean(false), plist::Value::Integer(0.into())] {
                let mut result = Dictionary::new();
                if populated { result.insert("com.example.app".into(), Dictionary::new().into()); }
                let mut response = Dictionary::new(); response.insert("LookupResult".into(), result.into());
                response.insert("Status".into(), "Complete".into()); response.insert("Error".into(), error);
                assert!(lookup_result(response).is_err());
            }
        }
    }
    #[test] fn only_successful_lookup_can_report_absence_or_population() {
        let mut response = Dictionary::new(); response.insert("LookupResult".into(), Dictionary::new().into());
        assert!(lookup_result(response.clone()).unwrap().is_empty());
        for status in [plist::Value::Boolean(false), plist::Value::Integer(0.into()), Dictionary::new().into(),
            plist::Value::Array(vec![]), "".into(), "complete".into(), "Error".into()] {
            response.insert("Status".into(), status); assert!(lookup_result(response.clone()).is_err());
        }
        response.insert("Status".into(), "Complete".into()); assert!(lookup_result(response).unwrap().is_empty());
        let mut values = Dictionary::new(); values.insert("com.example.app".into(), Dictionary::new().into());
        let mut response = Dictionary::new(); response.insert("LookupResult".into(), values.into());
        assert_eq!(lookup_result(response).unwrap().len(), 1);
    }
}
