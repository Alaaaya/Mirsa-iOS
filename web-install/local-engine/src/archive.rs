use crate::{err, Result};
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::fs::{File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Component, Path};

const MAX_IPA: u64 = 512 * 1024 * 1024;
const MAX_EXPANDED: u64 = 2 * 1024 * 1024 * 1024;
const MAX_ENTRIES: usize = 100_000;
const MAX_PLIST: u64 = 4 * 1024 * 1024;

pub struct VerifiedIpa {
    _dir: tempfile::TempDir,
    pub digest: String,
    pub bundle_id: String,
    pub has_signature_files: bool,
}
impl VerifiedIpa {
    #[cfg(test)]
    pub fn path(&self) -> std::path::PathBuf { self._dir.path().join("Mirsa.ipa") }
    pub fn open(path: &Path, expected: &str) -> Result<Self> {
        if expected.len() != 64 || !expected.bytes().all(|c| c.is_ascii_hexdigit()) {
            return Err(err("DIGEST_FORMAT", "Expected exactly 64 hexadecimal SHA256 characters."));
        }
        let mut source = OpenOptions::new().read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK).open(path)
            .map_err(|_| err("IPA_READ", "Cannot open IPA as a regular non-symlink file."))?;
        let meta = source.metadata().map_err(|_| err("IPA_READ", "Cannot inspect IPA."))?;
        if !meta.is_file() || meta.len() > MAX_IPA {
            return Err(err("IPA_SIZE", "IPA must be a regular file no larger than 512 MiB."));
        }
        let dir = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().map_err(|_| err("TEMP_STORAGE", "Cannot create private local snapshot."))?;
        let output = dir.path().join("Mirsa.ipa");
        let mut snapshot = OpenOptions::new().read(true).write(true).create_new(true).mode(0o600)
            .open(&output).map_err(|_| err("TEMP_STORAGE", "Cannot create private IPA snapshot."))?;
        let mut hasher = Sha256::new();
        let mut total = 0_u64;
        let mut buffer = [0_u8; 64 * 1024];
        loop {
            let n = source.read(&mut buffer).map_err(|_| err("IPA_READ", "Cannot read IPA."))?;
            if n == 0 { break; }
            total += n as u64;
            if total > MAX_IPA {
                return Err(err("IPA_SIZE", "IPA exceeds the 512 MiB limit."));
            }
            hasher.update(&buffer[..n]);
            snapshot.write_all(&buffer[..n]).map_err(|_| err("TEMP_STORAGE", "Cannot snapshot IPA."))?;
        }
        let digest = format!("{:x}", hasher.finalize());
        if digest != expected.to_ascii_lowercase() {
            return Err(err("DIGEST_MISMATCH", "IPA SHA256 does not match. No network connection was made."));
        }
        snapshot.flush().and_then(|_| snapshot.seek(SeekFrom::Start(0)).map(|_| ()))
            .map_err(|_| err("TEMP_STORAGE", "Cannot read private snapshot."))?;
        let (bundle_id, has_signature_files) = inspect(snapshot)?;
        // The path passed to upstream is a private snapshot, not the original caller path.
        std::fs::set_permissions(&output, std::fs::Permissions::from_mode(0o400))
            .map_err(|_| err("TEMP_STORAGE", "Cannot protect private IPA snapshot."))?;
        Ok(Self { _dir: dir, digest, bundle_id, has_signature_files })
    }
}
fn safe_name(name: &str) -> bool {
    !name.is_empty() && !name.contains(['\\', ':', '\0']) && !name.starts_with('/')
        && name.trim_end_matches('/').split('/').all(|part| !part.is_empty() && part != ".." && part != ".")
        && Path::new(name).components().all(|p| matches!(p, Component::Normal(_)))
}
fn inspect(file: File) -> Result<(String, bool)> {
    let mut zip = zip::ZipArchive::new(file).map_err(|_| err("IPA_ZIP", "IPA is not a supported ZIP archive."))?;
    if zip.len() == 0 || zip.len() > MAX_ENTRIES {
        return Err(err("IPA_ENTRIES", "IPA has an invalid number of ZIP entries."));
    }
    let mut apps = HashSet::new();
    let mut names = HashSet::new();
    let mut total = 0_u64;
    for i in 0..zip.len() {
        let file = zip.by_index(i).map_err(|_| err("IPA_ZIP", "Cannot inspect ZIP entry."))?;
        let name = file.name();
        if !safe_name(name) {
            return Err(err("IPA_PATH", "IPA contains unsafe or ambiguous paths."));
        }
        // ZIP symlinks, sockets, devices and FIFOs are not accepted.
        if let Some(mode) = file.unix_mode() {
            let kind = mode & 0o170000;
            if kind != 0 && kind != 0o100000 && kind != 0o040000 {
                return Err(err("IPA_FILE_TYPE", "IPA contains symbolic links or special files. This minimal engine refuses them."));
            }
        }
        if !names.insert(name.trim_end_matches('/').to_ascii_lowercase()) {
            return Err(err("IPA_DUPLICATE_PATH", "IPA contains duplicate or case-ambiguous paths."));
        }
        total = total.checked_add(file.size()).ok_or_else(|| err("IPA_SIZE", "Expanded IPA size overflow."))?;
        if total > MAX_EXPANDED || file.size() > MAX_IPA {
            return Err(err("IPA_SIZE", "Expanded IPA exceeds conservative safety limits."));
        }
        let parts: Vec<_> = name.split('/').collect();
        if parts.len() >= 2 && parts[0] == "Payload" && parts[1].ends_with(".app") {
            apps.insert(parts[1].to_string());
        }
    }
    if apps.len() != 1 {
        return Err(err("IPA_APP", "IPA must contain exactly one Payload app bundle."));
    }
    let app = apps.into_iter().next().unwrap();
    let root = format!("Payload/{app}");
    let mut info = zip.by_name(&format!("{root}/Info.plist"))
        .map_err(|_| err("IPA_INFO", "Main app Info.plist is missing."))?;
    if info.size() > MAX_PLIST {
        return Err(err("IPA_INFO", "Main app Info.plist is too large."));
    }
    let mut data = Vec::new();
    (&mut info).take(MAX_PLIST + 1).read_to_end(&mut data)
        .map_err(|_| err("IPA_INFO", "Cannot read app Info.plist."))?;
    if data.len() as u64 > MAX_PLIST { return Err(err("IPA_INFO", "App Info.plist exceeds safety limit.")); }
    drop(info);
    let value = plist::Value::from_reader(std::io::Cursor::new(data))
        .map_err(|_| err("IPA_INFO", "App Info.plist is not valid plist data."))?;
    let dict = value.as_dictionary().ok_or_else(|| err("IPA_INFO", "App Info.plist is not a dictionary."))?;
    let bundle = dict.get("CFBundleIdentifier").and_then(|v| v.as_string())
        .ok_or_else(|| err("IPA_INFO", "App bundle identifier is missing."))?;
    if bundle.is_empty() || bundle.len() > 255 || !bundle.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-') {
        return Err(err("IPA_INFO", "App bundle identifier is invalid."));
    }
    let executable = dict.get("CFBundleExecutable").and_then(|v| v.as_string())
        .ok_or_else(|| err("IPA_INFO", "App executable name is missing."))?;
    if !safe_name(executable) || executable.contains('/') ||
        zip.by_name(&format!("{root}/{executable}")).is_err() {
        return Err(err("IPA_EXECUTABLE", "App executable is missing or its name is unsafe."));
    }
    let has_signature_files = names.contains(&format!("{root}/embedded.mobileprovision").to_ascii_lowercase())
        && names.contains(&format!("{root}/_CodeSignature/CodeResources").to_ascii_lowercase());
    Ok((bundle.to_string(), has_signature_files))
}
#[cfg(test)]
mod tests {
    use super::*;
    use zip::write::SimpleFileOptions;
    fn fixture(path: &Path, extra: Option<&str>) {
        let f = File::create(path).unwrap();
        let mut z = zip::ZipWriter::new(f);
        let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
        z.start_file("Payload/Mirsa.app/Info.plist", opts).unwrap();
        z.write_all(br#"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.mirsa</string><key>CFBundleExecutable</key><string>Mirsa</string></dict></plist>"#).unwrap();
        z.start_file("Payload/Mirsa.app/Mirsa", opts).unwrap();
        z.write_all(b"not a real executable").unwrap();
        if let Some(name) = extra {
            z.start_file(name, opts).unwrap();
            z.write_all(b"x").unwrap();
        }
        z.finish().unwrap();
    }
    fn digest(path: &Path) -> String { format!("{:x}", Sha256::digest(std::fs::read(path).unwrap())) }
    #[test]
    fn digest_and_offline_structure() {
        let d = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let p = d.path().join("example.ipa");
        fixture(&p, None);
        let v = VerifiedIpa::open(&p, &digest(&p)).ok().unwrap();
        assert_eq!(v.bundle_id, "com.example.mirsa");
        assert!(!v.has_signature_files);
        // Original may change after verification; snapshot remains independent.
        std::fs::write(&p, b"changed").unwrap();
        assert!(std::fs::metadata(v.path()).unwrap().len() > 7);
    }
    #[test]
    fn rejects_wrong_digest() {
        let d = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let p = d.path().join("example.ipa");
        fixture(&p, None);
        assert_eq!(VerifiedIpa::open(&p, &"0".repeat(64)).err().unwrap().code, "DIGEST_MISMATCH");
    }
    #[test]
    fn rejects_traversal() {
        let d = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let p = d.path().join("example.ipa");
        fixture(&p, Some("../escape"));
        assert_eq!(VerifiedIpa::open(&p, &digest(&p)).err().unwrap().code, "IPA_PATH");
    }
    #[test]
    fn rejects_ambiguous_case() {
        let d = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let p = d.path().join("example.ipa");
        fixture(&p, Some("Payload/Mirsa.app/mirsa"));
        assert_eq!(VerifiedIpa::open(&p, &digest(&p)).err().unwrap().code, "IPA_DUPLICATE_PATH");
    }
    #[test]
    fn unsafe_names() {
        for n in ["", "/root", "../a", "a/../b", "C:/a", "a\\b", "./a", "a/./b"] { assert!(!safe_name(n)); }
        for n in ["Payload/", "Payload/Mirsa.app/Mirsa", "Payload/Mirsa.app/_CodeSignature/CodeResources"] { assert!(safe_name(n)); }
    }
}
