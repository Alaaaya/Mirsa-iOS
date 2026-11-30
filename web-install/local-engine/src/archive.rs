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
    pub fn path(&self) -> std::path::PathBuf { self._dir.path().join("Mirsa.ipa") }
    #[cfg(feature = "experimental-signing")]
    pub fn extract_private(&self) -> Result<std::path::PathBuf> {
        let target = self._dir.path().join("extracted");
        std::fs::create_dir(&target).map_err(|_| err("IPA_EXTRACT", "Cannot create private extraction directory."))?;
        let file = File::open(self.path()).map_err(|_| err("IPA_READ", "Cannot reopen verified snapshot."))?;
        let mut archive = zip::ZipArchive::new(file).map_err(|_| err("IPA_ZIP", "Cannot reopen verified archive."))?;
        archive.extract(&target).map_err(|_| err("IPA_EXTRACT", "Cannot extract verified IPA."))?;
        let payload = target.join("Payload");
        let entries = std::fs::read_dir(&payload).map_err(|_| err("IPA_EXTRACT", "Missing private Payload."))?;
        for entry in entries {
            let path = entry.map_err(|_| err("IPA_EXTRACT", "Cannot read private Payload."))?.path();
            if path.extension().is_some_and(|s| s == "app") { return Ok(path); }
        }
        Err(err("IPA_EXTRACT", "Missing extracted app bundle."))
    }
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
        && name.split('/').count() <= 32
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
    inspect_nested_bundles(&mut zip, bundle)?;
    let has_signature_files = names.contains(&format!("{root}/embedded.mobileprovision").to_ascii_lowercase())
        && names.contains(&format!("{root}/_CodeSignature/CodeResources").to_ascii_lowercase());
    Ok((bundle.to_string(), has_signature_files))
}
// Bound every executable path used by the upstream recursive bundle signer, not only root.
fn inspect_nested_bundles(zip: &mut zip::ZipArchive<File>, root_bundle: &str) -> Result<()> {
    let infos: Vec<String> = zip.file_names().filter(|name| {
        name.ends_with(".app/Info.plist") || name.ends_with(".appex/Info.plist") || name.ends_with(".framework/Info.plist")
    }).map(str::to_owned).collect();
    for name in infos {
        let parent = name.strip_suffix("/Info.plist").unwrap();
        let mut file = zip.by_name(&name).map_err(|_| err("IPA_INFO", "Cannot read nested bundle metadata."))?;
        if file.size() > MAX_PLIST { return Err(err("IPA_INFO", "Nested bundle metadata exceeds safety limit.")); }
        let mut data = Vec::new();
        (&mut file).take(MAX_PLIST + 1).read_to_end(&mut data).map_err(|_| err("IPA_INFO", "Cannot read nested metadata."))?;
        if data.len() as u64 > MAX_PLIST { return Err(err("IPA_INFO", "Nested bundle metadata exceeds safety limit.")); }
        drop(file);
        let info = plist::Value::from_reader(std::io::Cursor::new(data)).map_err(|_| err("IPA_INFO", "Nested bundle metadata is invalid."))?;
        let dict = info.as_dictionary().ok_or_else(|| err("IPA_INFO", "Nested bundle metadata is invalid."))?;
        let exe = dict.get("CFBundleExecutable").and_then(plist::Value::as_string)
            .filter(|s| safe_name(s) && !s.contains('/')).ok_or_else(|| err("IPA_EXECUTABLE", "Nested executable name is unsafe or missing."))?;
        let executable = zip.by_name(&format!("{parent}/{exe}")).map_err(|_| err("IPA_EXECUTABLE", "Nested executable is missing."))?;
        if executable.is_dir() { return Err(err("IPA_EXECUTABLE", "Nested executable must be a file.")); }
        if !parent.ends_with(".framework") {
            let id = dict.get("CFBundleIdentifier").and_then(plist::Value::as_string).ok_or_else(|| err("IPA_INFO", "Nested bundle identifier is missing."))?;
            if id.len() > 255 || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-')
                || (id != root_bundle && !id.starts_with(&format!("{root_bundle}."))) {
                return Err(err("IPA_EXTENSION_IDENTITY", "Nested app identity is outside the root bundle namespace."));
            }
        }
    }
    Ok(())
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
    fn nested_fixture(path: &Path, executable: &str, bundle: &str) {
        fixture(path, None);
        let file = OpenOptions::new().read(true).write(true).open(path).unwrap();
        let mut zip = zip::ZipWriter::new_append(file).unwrap();
        let opts = zip::write::SimpleFileOptions::default();
        zip.start_file("Payload/Mirsa.app/PlugIns/Test.appex/Info.plist", opts).unwrap();
        let mut info = plist::Dictionary::new();
        info.insert("CFBundleIdentifier".into(), bundle.into());
        info.insert("CFBundleExecutable".into(), executable.into());
        plist::to_writer_xml(&mut zip, &info).unwrap();
        zip.start_file("Payload/Mirsa.app/PlugIns/Test.appex/Extension", opts).unwrap();
        zip.write_all(b"not executed").unwrap();
        zip.finish().unwrap();
    }
    #[test]
    fn nested_executable_paths_cannot_escape() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("test.ipa");
        nested_fixture(&path, "../Mirsa", "com.example.mirsa.extension");
        assert_eq!(VerifiedIpa::open(&path, &digest(&path)).err().unwrap().code, "IPA_EXECUTABLE");
    }
    #[test]
    fn nested_app_ids_cannot_register_unrelated_apps() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("test.ipa");
        nested_fixture(&path, "Extension", "com.other.app");
        assert_eq!(VerifiedIpa::open(&path, &digest(&path)).err().unwrap().code, "IPA_EXTENSION_IDENTITY");
        nested_fixture(&path, "Extension", "com.example.mirsa.extension");
        assert!(VerifiedIpa::open(&path, &digest(&path)).is_ok());
    }
    #[test]
    fn unsafe_names() {
        for n in ["", "/root", "../a", "a/../b", "C:/a", "a\\b", "./a", "a/./b"] { assert!(!safe_name(n)); }
        assert!(!safe_name(&format!("{}file", "dir/".repeat(33))));
        for n in ["Payload/", "Payload/Mirsa.app/Mirsa", "Payload/Mirsa.app/_CodeSignature/CodeResources"] { assert!(safe_name(n)); }
    }
}
