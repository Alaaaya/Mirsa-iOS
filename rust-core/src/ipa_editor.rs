//! Bounded pre-install archive tooling and conservative Mach-O injection.
//! Never executes package scripts or loads user code into Mirsa.
//! Mach-O rewriting only consumes verified zero header padding; no relocation.
#[path="tweak_import.rs"]
mod tweak_import;
#[path = "fat_macho.rs"]
mod fat_macho;
#[path = "existing_libraries.rs"]
mod existing_libraries;
#[path = "load_control.rs"]
mod load_control;
#[path = "hook_engine.rs"]
mod hook_engine;
#[path = "injection_methods.rs"]
mod injection_methods;
#[path = "tweak_targets.rs"]
mod tweak_targets;
use serde::Deserialize;
use std::{
    collections::{BTreeMap, HashSet, VecDeque},
    ffi::{c_char, CStr, CString},
    fs::{self, File},
    io::{self, Cursor, Read, Seek, SeekFrom},
    path::{Component, Path, PathBuf},
};
use zip::{write::SimpleFileOptions, ZipArchive, ZipWriter};
use sha2::{Digest, Sha256};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

type Result<T> = std::result::Result<T, String>;
// Package-code limits (Debian packages, injected libraries, package roots).
// Deliberately tight: a tweak package or a dylib is never this big. Do not
// raise these to fit apps; app trees use the IPA limits below instead.
const FILE_LIMIT: u64 = 512 * 1024 * 1024;
const TOTAL_LIMIT: u64 = 4 * 1024 * 1024 * 1024;
const ENTRY_LIMIT: usize = 100_000;
// Match IPALimits.standard for IPA resources. Apple caps App Store downloads
// at 4 GiB compressed, so a max-size app extracts to roughly 12-16 GiB;
// the 16 GiB total covers any real App Store app plus injected libraries
// (TikTok 47.9.0 already extracts to 4-6 GiB). Debian/code editing keep
// their smaller independent limits; archive IO always streams through a
// bounded copy.
pub(crate) const IPA_FILE_LIMIT: u64 = 4 * 1024 * 1024 * 1024;
pub(crate) const IPA_TOTAL_LIMIT: u64 = 16 * 1024 * 1024 * 1024;
const IPA_EXECUTABLE_LIMIT: u64 = 1_500_000_000;
const IPA_PLIST_LIMIT: u64 = 2 * 1024 * 1024;
/// Human-readable byte size for limit errors ("4.6 GiB"), so the user sees
/// which limit broke and by how much instead of a bare "limit exceeded".
pub(crate) fn human_bytes(n: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KiB", "MiB", "GiB", "TiB"];
    let mut value = n as f64;
    let mut unit = 0;
    while value >= 1024.0 && unit < 4 {
        value /= 1024.0;
        unit += 1;
    }
    if unit == 0 {
        format!("{n} B")
    } else {
        format!("{value:.1} {}", UNITS[unit])
    }
}
fn err(e: impl std::fmt::Display) -> String {
    e.to_string()
}
/// Name the file and the operation on IO errors, so a bare `os error 2`
/// never hides which file was missing. Paths are shown as given; the Swift
/// side keeps only the relative tail for display. (#52, audit d-3)
fn io_err(path: impl AsRef<Path>, op: &str, e: impl std::fmt::Display) -> String {
    format!("{} {}: {}", op, path.as_ref().display(), e)
}

fn relative(name: &str) -> Result<PathBuf> {
    if name.is_empty() || name.contains(['\\', '\0', ':']) || name.len() > 4096 {
        return Err("Unsafe archive path".into());
    }
    let p = Path::new(name);
    if p.components().count() > 64
        || p.components()
            .any(|c| !matches!(c, Component::Normal(_) | Component::CurDir))
    {
        return Err(format!("Unsafe archive path: {name}"));
    }
    let p: PathBuf = p
        .components()
        .filter_map(|c| match c {
            Component::Normal(s) => Some(s),
            _ => None,
        })
        .collect();
    if p.as_os_str().is_empty() {
        return Err("Empty archive path".into());
    }
    Ok(p)
}

fn fresh_dir(path: &Path) -> Result<()> {
    if path.exists() {
        return Err("Extraction destination must not exist".into());
    }
    fs::create_dir_all(path).map_err(err)
}
fn checked_write<R: Read>(reader: R, path: &Path, size: u64, mode: u32) -> Result<()> {
    checked_write_limit(reader, path, size, mode, FILE_LIMIT)
}
fn checked_write_limit<R: Read>(mut reader: R, path: &Path, size: u64, mode: u32, limit: u64) -> Result<()> {
    checked_write_internal(&mut reader, path, size, mode, limit, false).map(|_| ())
}
fn checked_write_hashed<R: Read>(reader: R, path: &Path, size: u64, mode: u32, limit: u64) -> Result<[u8; 32]> {
    checked_write_internal(reader, path, size, mode, limit, true)
}
// Inflate/hash/write in bounded 1 MiB blocks rather than generic io::copy's
// 8 KiB fallback through HashReader. Read to EOF, including the extra byte
// limit sentinel, so neither CRC completion nor overrun checks are skipped.
fn copy_archive_blocks<R: Read, W: io::Write>(reader: &mut R, writer: &mut W) -> io::Result<u64> {
    let mut buffer = vec![0u8; 1 << 20];
    let mut total = 0u64;
    loop {
        let count = match reader.read(&mut buffer) {
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            result => result?,
        };
        if count == 0 { return Ok(total); }
        writer.write_all(&buffer[..count])?;
        total = total.checked_add(count as u64).ok_or_else(|| io::Error::other("Archive copy overflow"))?;
    }
}
fn checked_write_internal<R: Read>(mut reader: R, path: &Path, size: u64, mode: u32, limit: u64, hash_bytes: bool) -> Result<[u8; 32]> {
    if size > limit {
        return Err(format!("Limit exceeded: archive entry is {} (limit {})", human_bytes(size), human_bytes(limit)));
    }
    if let Some(p) = path.parent() {
        fs::create_dir_all(p).map_err(err)?;
    }
    let out = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(err)?;
    // Bounded output buffering avoids one filesystem write per inflater chunk.
    // Read through EOF as before, so the ZIP reader still verifies its CRC.
    use std::io::Write;
    let mut out = io::BufWriter::with_capacity(1 << 20, out);
    let mut hashing = HashReader { inner: reader.by_ref().take(size + 1), digest: Sha256::new(), enabled: hash_bytes };
    let copied = copy_archive_blocks(&mut hashing, &mut out).map_err(err)?;
    out.flush().map_err(err)?;
    if copied != size {
        return Err("Truncated or oversized archive entry".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(
            path,
            fs::Permissions::from_mode(if mode & 0o111 != 0 { 0o755 } else { 0o644 }),
        )
        .map_err(err)?;
    }
    Ok(hashing.digest.finalize().into())
}
/// Validate the whole central directory even for selective reads. No skipped
/// resource can hide traversal, links, case aliases or an expansion bomb.
fn validate_zip<R: Read + Seek>(zip: &mut ZipArchive<R>) -> Result<()> {
    if zip.len() > ENTRY_LIMIT { return Err("Too many archive entries".into()); }
    let mut seen = HashSet::new();
    let mut spellings = BTreeMap::new();
    let mut files = HashSet::new();
    let mut total = 0u64;
    for i in 0..zip.len() {
        let f = zip.by_index(i).map_err(err)?;
        let p = relative(f.name())?;
        let key = p.to_string_lossy().to_lowercase();
        if !seen.insert(key.clone()) { return Err("Duplicate archive path".into()); }
        for prefix in p.ancestors().filter(|p| !p.as_os_str().is_empty()) {
            let spelling = prefix.to_string_lossy().to_string();
            if let Some(old) = spellings.insert(spelling.to_lowercase(), spelling.clone()) {
                if old != spelling { return Err("Case-colliding archive path component".into()); }
            }
        }
        if f.is_dir() && f.size() != 0 { return Err("Directory entry has data".into()); }
        let mode = f.unix_mode().unwrap_or(0o100644);
        if !matches!(mode & 0o170000, 0 | 0o040000 | 0o100000) {
            return Err("Archive links and special files are not supported".into());
        }
        if !f.is_dir() { files.insert(key); }
        total = total.checked_add(f.size()).ok_or("Archive too large")?;
        if f.size() > IPA_FILE_LIMIT {
            let name = Path::new(f.name()).file_name().and_then(|s| s.to_str()).unwrap_or("?");
            return Err(format!("Limit exceeded: archive entry '{name}' is {} (limit {})", human_bytes(f.size()), human_bytes(IPA_FILE_LIMIT)));
        }
        if total > IPA_TOTAL_LIMIT {
            return Err(format!("Limit exceeded: archive total {} is over the {} limit", human_bytes(total), human_bytes(IPA_TOTAL_LIMIT)));
        }
        // Same per-entry ratio ceiling as IPA import, checked without overflow.
        if f.size() > f.compressed_size().saturating_mul(1000) {
            return Err("Archive compression ratio limit exceeded".into());
        }
    }
    for spelling in spellings.values() {
        if Path::new(spelling).ancestors().skip(1)
            .any(|p| files.contains(&p.to_string_lossy().to_lowercase())) {
            return Err("Archive file and directory collision".into());
        }
    }
    Ok(())
}
// Receipts are process-private capabilities, never deserialized from Swift or disk.
// The snapshot is unlinked at creation; no caller-visible pathname can rewrite it.
// At most four receipts / 4 GiB compressed bytes survive; a 30-minute expiry
// is enforced lazily on receipt operations (no idle timer).
// Eviction, restart, abandonment or a missing receipt safely falls back to full packing.
const REPACK_BUDGET: u64 = 4 * 1024 * 1024 * 1024;
struct HashReader<R> { inner: R, digest: Sha256, enabled: bool }
impl<R: Read> Read for HashReader<R> {
    fn read(&mut self, bytes: &mut [u8]) -> io::Result<usize> {
        let count = self.inner.read(bytes)?;
        if self.enabled { self.digest.update(&bytes[..count]); }
        Ok(count)
    }
}
struct RepackEntry { index: usize, size: u64, hash: [u8; 32] }
struct RepackReceipt {
    root: PathBuf, snapshot: File, bytes: u64, created: Instant,
    entries: BTreeMap<String, RepackEntry>,
}
static REPACK_RECEIPTS: OnceLock<Mutex<VecDeque<RepackReceipt>>> = OnceLock::new();
fn receipts() -> &'static Mutex<VecDeque<RepackReceipt>> {
    REPACK_RECEIPTS.get_or_init(|| Mutex::new(VecDeque::new()))
}
fn prune_receipts(q: &mut VecDeque<RepackReceipt>) {
    q.retain(|r| r.created.elapsed() < Duration::from_secs(1800) && r.root.is_dir());
}
fn release_repack(root: &Path) -> Result<()> {
    let root = fs::canonicalize(root).map_err(err)?;
    let mut q = receipts().lock().map_err(err)?;
    prune_receipts(&mut q);
    q.retain(|r| r.root != root);
    Ok(())
}
fn take_repack(root: &Path) -> Result<Option<RepackReceipt>> {
    let root = fs::canonicalize(root).map_err(err)?;
    let mut q = receipts().lock().map_err(err)?;
    prune_receipts(&mut q);
    Ok(q.iter().position(|r| r.root == root).and_then(|i| q.remove(i)))
}
struct OriginalCapture { snapshot: File, bytes: u64, digest: String, created: Instant }
static ORIGINAL_CAPTURES: OnceLock<Mutex<VecDeque<(String, OriginalCapture)>>> = OnceLock::new();
fn captures() -> &'static Mutex<VecDeque<(String, OriginalCapture)>> {
    ORIGINAL_CAPTURES.get_or_init(|| Mutex::new(VecDeque::new()))
}
fn open_original(input: &Path) -> Result<File> {
    use std::os::unix::fs::OpenOptionsExt;
    let file = fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC).open(input).map_err(err)?;
    let meta = file.metadata().map_err(err)?;
    if !meta.is_file() || meta.len() > IPA_TOTAL_LIMIT { return Err("Invalid original IPA file or size".into()); }
    Ok(file)
}
// Descriptor source, private destination. A hard link is NEVER a snapshot.
#[cfg(target_vendor = "apple")]
fn clone_original(source: &File) -> Result<Option<File>> {
    use std::os::fd::AsRawFd;
    use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
    unsafe extern "C" { fn fclonefileat(src: libc::c_int, dir: libc::c_int, name: *const c_char, flags: u32) -> libc::c_int; }
    let dir = tempfile::tempdir().map_err(err)?;
    fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o700)).map_err(err)?;
    let dirfd = fs::OpenOptions::new().read(true).custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC).open(dir.path()).map_err(err)?;
    let name = CString::new("snapshot").unwrap();
    if unsafe { fclonefileat(source.as_raw_fd(), dirfd.as_raw_fd(), name.as_ptr(), 0) } != 0 {
        // Unsupported filesystem, quota or other clone failure: same safe stream path.
        return Ok(None);
    }
    let path = dir.path().join("snapshot");
    let file = open_original(&path)?;
    fs::remove_file(path).map_err(err)?;
    Ok(Some(file))
}
#[cfg(not(target_vendor = "apple"))]
fn clone_original(_source: &File) -> Result<Option<File>> { Ok(None) }
fn capture_original(input: &Path) -> Result<OriginalCapture> {
    capture_original_mode(input, true)
}
fn capture_original_mode(input: &Path, allow_clone: bool) -> Result<OriginalCapture> {
    let started = Instant::now();
    let source = open_original(input)?;
    let (mut snapshot, bytes, digest, cloned) = if let Some(mut snapshot) = if allow_clone { clone_original(&source)? } else { None } {
        let mut reader = HashReader { inner: (&mut snapshot).take(IPA_TOTAL_LIMIT + 1), digest: Sha256::new(), enabled: true };
        let bytes = copy_archive_blocks(&mut reader, &mut io::sink()).map_err(err)?;
        let digest = hex::encode(reader.digest.finalize());
        (snapshot, bytes, digest, true)
    } else {
        let mut snapshot = tempfile::tempfile().map_err(err)?;
        let mut reader = HashReader { inner: source.take(IPA_TOTAL_LIMIT + 1), digest: Sha256::new(), enabled: true };
        let mut writer = io::BufWriter::with_capacity(1024 * 1024, &mut snapshot);
        let bytes = copy_archive_blocks(&mut reader, &mut writer).map_err(err)?;
        io::Write::flush(&mut writer).map_err(err)?; drop(writer);
        (snapshot, bytes, hex::encode(reader.digest.finalize()), false)
    };
    if bytes > IPA_TOTAL_LIMIT { return Err("Original IPA exceeds snapshot limit".into()); }
    snapshot.seek(SeekFrom::Start(0)).map_err(err)?;
    eprintln!("[mirsa-time] source-capture-pin {:.3}s bytes={} clone={}", started.elapsed().as_secs_f64(), bytes, cloned);
    Ok(OriginalCapture { snapshot, bytes, digest, created: Instant::now() })
}
fn register_capture(capture: OriginalCapture) -> Result<String> {
    // Random private capability, not a caller-selected path or digest.
    let nonce = tempfile::Builder::new().prefix("capture-").rand_bytes(24).tempdir().map_err(err)?;
    let id = nonce.path().file_name().ok_or("Missing capability")?.to_string_lossy().into_owned();
    let mut q = captures().lock().map_err(err)?;
    q.retain(|(_, c)| c.created.elapsed() < Duration::from_secs(120));
    while q.len() >= 4 || q.iter().map(|(_, c)| c.bytes).sum::<u64>() + capture.bytes > IPA_TOTAL_LIMIT { q.pop_front(); }
    q.push_back((id.clone(), capture));
    Ok(id)
}
fn consume_capture(id: &str) -> Result<OriginalCapture> {
    let mut q = captures().lock().map_err(err)?;
    q.retain(|(_, c)| c.created.elapsed() < Duration::from_secs(120));
    q.iter().position(|(key, _)| key == id).and_then(|i| q.remove(i)).map(|(_, c)| c).ok_or("Missing or expired original capture".into())
}
fn extract_for_repack(input: &Path, dest: &Path, expected_sha256: &str) -> Result<()> {
    extract_captured(capture_original(input)?, dest, expected_sha256)
}
fn extract_captured(capture: OriginalCapture, dest: &Path, expected_sha256: &str) -> Result<()> {
    if expected_sha256.len() != 64 || !expected_sha256.bytes().all(|b| b.is_ascii_hexdigit()) || !capture.digest.eq_ignore_ascii_case(expected_sha256) {
        return Err("Original IPA changed before extraction (SHA256 mismatch)".into());
    }
    let OriginalCapture { snapshot, bytes, .. } = capture;
    let mut central_reader = snapshot.try_clone().map_err(err)?;
    let mut zip = ZipArchive::new(snapshot).map_err(err)?;
    validate_central_records(&mut central_reader, &mut zip)?;
    // try_clone descriptors share an offset. Introduce buffering only AFTER
    // the independent central-record reader has finished its seeks.
    let mut zip = ZipArchive::new(io::BufReader::with_capacity(1 << 20, zip.into_inner())).map_err(err)?;
    let entries = extract_archive(&mut zip, dest, false, true)?;
    let receipt = RepackReceipt { root: fs::canonicalize(dest).map_err(err)?, snapshot: zip.into_inner().into_inner(), bytes,
        created: Instant::now(), entries };
    if bytes <= REPACK_BUDGET {
        let mut q = receipts().lock().map_err(err)?;
        prune_receipts(&mut q);
        q.retain(|r| r.root != receipt.root);
        while q.len() >= 4 || q.iter().map(|r| r.bytes).sum::<u64>() + bytes > REPACK_BUDGET { q.pop_front(); }
        q.push_back(receipt);
    }
    Ok(())
}
// zip 2.4.2 indexes central records by name and silently collapses exact
// duplicates. Require the retained header offsets to cover every consecutive
// central record, so no unchecked duplicate can disappear before validate_zip.
fn validate_central_records<R: Read + Seek>(file: &mut File, zip: &mut ZipArchive<R>) -> Result<()> {
    if zip.len() > ENTRY_LIMIT { return Err("Too many archive entries".into()); }
    let mut offsets = Vec::with_capacity(zip.len());
    for i in 0..zip.len() { offsets.push(zip.by_index(i).map_err(err)?.central_header_start()); }
    offsets.sort_unstable();
    let mut next = zip.central_directory_start();
    for offset in offsets {
        if offset != next { return Err("Duplicate or unindexed archive central record".into()); }
        file.seek(SeekFrom::Start(offset)).map_err(err)?;
        let mut header = [0u8; 46]; file.read_exact(&mut header).map_err(err)?;
        if &header[..4] != b"PK\x01\x02" { return Err("Invalid archive central record".into()); }
        let variable: u64 = [28, 30, 32].iter().map(|&i| u16::from_le_bytes([header[i], header[i+1]]) as u64).sum();
        next = offset.checked_add(46 + variable).ok_or("Archive offset overflow")?;
    }
    file.seek(SeekFrom::Start(next)).map_err(err)?;
    let mut signature = [0u8; 4];
    if file.read_exact(&mut signature).is_ok() && &signature == b"PK\x01\x02" {
        return Err("Duplicate or unindexed archive central record".into());
    }
    Ok(())
}
pub(crate) fn extract_zip(input: &Path, dest: &Path) -> Result<()> {
    extract_zip_mode(input, dest, false)
}
/// For the AI tweak target picker only: identity plist and main executable.
/// The source IPA remains intact for the later full injection/repack operation.
fn extract_inspection(input: &Path, dest: &Path) -> Result<()> {
    extract_zip_mode(input, dest, true)
}
fn extract_zip_mode(input: &Path, dest: &Path, inspection: bool) -> Result<()> {
    let mut file = File::open(input).map_err(err)?;
    let mut zip = ZipArchive::new(file.try_clone().map_err(err)?).map_err(err)?;
    validate_central_records(&mut file, &mut zip)?;
    // Central validation's shared FD seeks are complete before buffering.
    let mut zip = ZipArchive::new(io::BufReader::with_capacity(1 << 20, zip.into_inner())).map_err(err)?;
    extract_archive(&mut zip, dest, inspection, false).map(|_| ())
}
fn extract_archive<R: Read + Seek>(zip: &mut ZipArchive<R>, dest: &Path, inspection: bool, capture: bool) -> Result<BTreeMap<String, RepackEntry>> {
    let validation_started = Instant::now();
    validate_zip(zip)?;
    eprintln!("[mirsa-time] extract-validation {:.3}s", validation_started.elapsed().as_secs_f64());
    let mut selected = HashSet::new();
    if inspection {
        let mut app = None;
        for i in 0..zip.len() {
            let f = zip.by_index(i).map_err(err)?;
            let p = relative(f.name())?;
            let c: Vec<_> = p.iter().collect();
            if c.len() >= 2 && c[0] == "Payload"
                && Path::new(c[1]).extension().and_then(|s| s.to_str()) == Some("app") {
                let candidate = Path::new("Payload").join(c[1]);
                if app.as_ref().is_some_and(|old| old != &candidate) {
                    return Err("IPA must contain exactly one Payload app".into());
                }
                app = Some(candidate);
            }
        }
        let app = app.ok_or("IPA must contain exactly one Payload app")?;
        let plist_path = app.join("Info.plist");
        let plist_index = (0..zip.len()).find(|&i| zip.by_index(i).ok()
            .and_then(|f| relative(f.name()).ok()).as_ref() == Some(&plist_path))
            .ok_or("App Info.plist is missing")?;
        let mut f = zip.by_index(plist_index).map_err(err)?;
        if f.size() > IPA_PLIST_LIMIT { return Err(format!("Limit exceeded: app Info.plist is {} (limit {})", human_bytes(f.size()), human_bytes(IPA_PLIST_LIMIT))); }
        let mut bytes = Vec::new();
        (&mut f).take(IPA_PLIST_LIMIT + 1).read_to_end(&mut bytes).map_err(err)?;
        if bytes.len() as u64 != f.size() { return Err("Truncated or oversized archive entry".into()); }
        let info = plist::Value::from_reader(Cursor::new(bytes)).map_err(err)?;
        let exe = info.as_dictionary().and_then(|d| d.get("CFBundleExecutable"))
            .and_then(plist::Value::as_string).ok_or("Invalid app executable path")?;
        let relative_exe = relative(exe)?;
        if relative_exe.components().count() != 1 { return Err("Invalid app executable path".into()); }
        selected.insert(plist_path);
        selected.insert(app.join(relative_exe));
        drop(f);
        let executable = selected.iter().find(|p| p.file_name().and_then(|s|s.to_str()) != Some("Info.plist")).ok_or("Invalid app executable path")?;
        let executable_index = (0..zip.len()).find(|&i| zip.by_index(i).ok()
            .and_then(|f| relative(f.name()).ok()).as_ref() == Some(executable))
            .ok_or("App executable is missing")?;
        let f = zip.by_index(executable_index).map_err(err)?;
        if f.is_dir() || f.size() > IPA_EXECUTABLE_LIMIT { return Err(format!("Limit exceeded: app executable is {} (limit {})", human_bytes(f.size()), human_bytes(IPA_EXECUTABLE_LIMIT))); }
    }
    fresh_dir(dest)?;
    let extraction_started = Instant::now();
    let mut entries = BTreeMap::new();
    let result = (|| {
        for i in 0..zip.len() {
            let mut f = zip.by_index(i).map_err(err)?;
            let rel = relative(f.name())?;
            if inspection && !selected.contains(&rel) { continue; }
            let name = rel.to_str().ok_or("Invalid filename")?.replace('\\', "/");
            let out = dest.join(rel);
            if f.is_dir() {
                let count = io::copy(&mut f.by_ref().take(1), &mut io::sink()).map_err(err)?;
                if count != 0 { return Err("Directory entry has data".into()); }
                fs::create_dir_all(out).map_err(err)?;
            }
            else {
                let size = f.size();
                let mode = f.unix_mode().unwrap_or(0o644);
                if capture {
                    let hash = checked_write_hashed(&mut f, &out, size, mode, IPA_FILE_LIMIT)?;
                    if f.name() == name { entries.insert(name, RepackEntry { index: i, size, hash }); }
                } else { checked_write_limit(&mut f, &out, size, mode, IPA_FILE_LIMIT)?; }
            }
        }
        Ok(entries)
    })();
    eprintln!("[mirsa-time] extract-crc-hash-write {:.3}s", extraction_started.elapsed().as_secs_f64());
    if result.is_err() { let _ = fs::remove_dir_all(dest); }
    result
}
pub(crate) fn walk(root: &Path, out: &mut Vec<PathBuf>) -> Result<()> {
    walk_depth(root, out, 0)
}
fn walk_depth(root: &Path, out: &mut Vec<PathBuf>, depth: usize) -> Result<()> {
    if depth > 64 {
        return Err("Directory tree is too deep".into());
    }
    for entry in fs::read_dir(root).map_err(err)? {
        let p = entry.map_err(err)?.path();
        let m = fs::symlink_metadata(&p).map_err(err)?;
        if m.file_type().is_symlink() || !(m.is_dir() || m.is_file()) {
            return Err("Links and special files are unsupported".into());
        }
        if out.len() >= ENTRY_LIMIT {
            return Err("Too many files".into());
        }
        out.push(p.clone());
        if m.is_dir() {
            walk_depth(&p, out, depth + 1)?;
        }
    }
    Ok(())
}
/// Already-compressed media (#38): deflating these buys nothing and burns
/// CPU (and compressor state) across a 4-6 GB tree, so large ones are
/// stored. Small files still go through deflate, which is cheap and can
/// only help. Keep in sync with BundleZipWriter.storedExtensions (Swift).
fn is_stored_media(path: &Path, size: u64) -> bool {
    if size < 1 << 20 {
        return false;
    }
    matches!(
        path.extension()
            .and_then(|e| e.to_str())
            .map(|e| e.to_ascii_lowercase())
            .as_deref(),
        Some(
            "mp4" | "mov" | "m4v" | "3gp" | "mkv" | "webm" | "avi" | "jpg" | "jpeg" | "png"
                | "webp" | "heic" | "heif" | "gif" | "mp3" | "m4a" | "aac" | "ogg" | "opus"
                | "flac" | "gz" | "bz2" | "xz" | "zst" | "zip" | "7z" | "car"
        )
    )
}
/// Resident footprint (phys_footprint) in MiB, or None when unreadable
/// (#43). Local extern declarations of the stable libSystem ABI — no new
/// dependency. The prefix struct follows XNU osfmk/mach/task_info.h field
/// order; the kernel accepts any count <= the current struct revision and
/// fills exactly that prefix.
#[cfg(target_os = "ios")]
fn resident_mb() -> Option<u64> {
    #[repr(C)]
    #[derive(Default)]
    struct TaskVmInfoPrefix {
        virtual_size: u64,
        region_count: i32,
        page_size: i32,
        resident_size: u64,
        resident_size_peak: u64,
        device: u64,
        device_peak: u64,
        internal: u64,
        internal_peak: u64,
        external: u64,
        external_peak: u64,
        reusable: u64,
        reusable_peak: u64,
        purgeable_volatile_pmap: u64,
        purgeable_volatile_resident: u64,
        purgeable_volatile_virtual: u64,
        compressed: u64,
        compressed_peak: u64,
        compressed_lifetime: u64,
        phys_footprint: u64,
    }
    extern "C" {
        fn mach_task_self() -> u32;
        fn task_info(
            target_task: u32,
            flavor: u32,
            task_info_out: *mut i32,
            task_info_out_cnt: *mut u32,
        ) -> i32;
    }
    const TASK_VM_INFO: u32 = 23;
    const KERN_SUCCESS: i32 = 0;
    unsafe {
        let mut info = TaskVmInfoPrefix::default();
        let mut count =
            (std::mem::size_of::<TaskVmInfoPrefix>() / std::mem::size_of::<i32>()) as u32;
        let ret = task_info(
            mach_task_self(),
            TASK_VM_INFO,
            &mut info as *mut TaskVmInfoPrefix as *mut i32,
            &mut count,
        );
        if ret != KERN_SUCCESS {
            return None;
        }
        Some(info.phys_footprint / 1_048_576)
    }
}
#[cfg(not(target_os = "ios"))]
fn resident_mb() -> Option<u64> {
    None
}

/// Level 0 stores bytes without deflate; levels 1 through 9 compress.
/// Large already-compressed media is always Stored.
/// The [mirsa-time] line reports the pack duration for the signing log.
fn pack(root: &Path, output: &Path, level: i64) -> Result<()> {
    if !(0..=9).contains(&level) { return Err("Invalid archive compression level".into()); }
    let pack_started = std::time::Instant::now();
    // Always consume the capability, including explicit recompression requests.
    let receipt = take_repack(root)?;
    let mut source = if level == 0 { receipt.map(|r| ZipArchive::new(io::BufReader::with_capacity(1 << 20, r.snapshot)).map(|z| (z, r.entries))).transpose().map_err(err)? } else { None };
    let walk_started = Instant::now();
    let mut files = Vec::new();
    walk(root, &mut files)?;
    files.sort();
    eprintln!("[mirsa-time] archive-walk {:.3}s", walk_started.elapsed().as_secs_f64());
    if !root.join("Payload").is_dir() {
        return Err("Payload is missing".into());
    }
    let file = fs::OpenOptions::new()
        .create_new(true)
        .write(true)
        .open(output)
        .map_err(err)?;
    let mut zip = ZipWriter::new(io::BufWriter::with_capacity(1 << 20, file));
    let mut hash_time = Duration::ZERO;
    let mut raw_time = Duration::ZERO;
    let mut changed_time = Duration::ZERO;
    let mut reused = 0usize;
    let mut changed = 0usize;
    let total = files.len();
    // #43: memory log every 200 files — the 2456MB jetsam needs a footprint
    // timeline, not just the final number in the crash record. The start
    // reading is the baseline: if pack starts already high, the memory is
    // left over from the signing step, not from packing.
    eprintln!("[mirsa-pack] start files={} mem={:?}MB", total, resident_mb());
    let result = (|| {
        for (i, p) in files.into_iter().enumerate() {
            if i % 200 == 0 {
                eprintln!(
                    "[mirsa-pack] file {}/{} mem={:?}MB",
                    i,
                    total,
                    resident_mb()
                );
            }
            let name = p
                .strip_prefix(root)
                .map_err(err)?
                .to_str()
                .ok_or("Invalid filename")?
                .replace('\\', "/");
            let m = fs::metadata(&p).map_err(err)?;
            #[cfg(unix)]
            let mode = {
                use std::os::unix::fs::PermissionsExt;
                m.permissions().mode()
            };
            #[cfg(not(unix))]
            let mode = 0o755;
            // Hash the actual current bytes, not names, sizes or mtimes. Same-size
            // changes must never reuse stale data. Only this matching canonical
            // root's successful CRC extraction can authorize raw compressed bytes.
            if !m.is_dir() {
                if let Some((archive, entries)) = source.as_mut() {
                    if let Some(entry) = entries.get(&name).filter(|e| e.size == m.len()) {
                        let started = Instant::now();
                        let mut reader = HashReader { inner: io::BufReader::with_capacity(1 << 20, File::open(&p).map_err(err)?), digest: Sha256::new(), enabled: true };
                        let count = copy_archive_blocks(&mut reader, &mut io::sink()).map_err(err)?;
                        let hash: [u8; 32] = reader.digest.finalize().into();
                        hash_time += started.elapsed();
                        if count == entry.size && hash == entry.hash {
                            let started = Instant::now();
                            let original = archive.by_index(entry.index).map_err(err)?;
                            let modified = original.last_modified().unwrap_or_default();
                            zip.raw_copy_file_touch(original, modified, Some(mode & 0o777)).map_err(err)?;
                            raw_time += started.elapsed();
                            reused += 1;
                            continue;
                        }
                    }
                }
            }
            let copy_started = Instant::now();
            let stored = level == 0 || is_stored_media(&p, m.len());
            let opt = SimpleFileOptions::default()
                .compression_method(if stored {
                    zip::CompressionMethod::Stored
                } else {
                    zip::CompressionMethod::Deflated
                })
                .compression_level(if stored { None } else { Some(level) })
                .unix_permissions(mode & 0o777);
            if m.is_dir() {
                zip.add_directory(format!("{name}/"), opt).map_err(err)?;
            } else {
                zip.start_file(name, opt).map_err(err)?;
                // 1 MiB chunks (#38): io::copy's 8 KiB default makes
                // thousands of tiny deflater calls on a 4-6 GB tree.
                // Content still streams — nothing here holds a whole file.
                let mut reader =
                    io::BufReader::with_capacity(1 << 20, File::open(&p).map_err(err)?);
                io::copy(&mut reader, &mut zip).map_err(err)?;
            }
            changed_time += copy_started.elapsed();
            if !m.is_dir() { changed += 1; }
        }
        let finalize_started = Instant::now();
        let mut writer = zip.finish().map_err(err)?;
        std::io::Write::flush(&mut writer).map_err(err)?;
        eprintln!("[mirsa-time] archive-finalize {:.3}s", finalize_started.elapsed().as_secs_f64());
        Ok(())
    })();
    eprintln!("[mirsa-time] archive-hash-compare {:.3}s", hash_time.as_secs_f64());
    eprintln!("[mirsa-time] archive-raw-copy {:.3}s files={}", raw_time.as_secs_f64(), reused);
    eprintln!("[mirsa-time] archive-changed-copy {:.3}s files={}", changed_time.as_secs_f64(), changed);
    eprintln!("[mirsa-pack] done ok={} mem={:?}MB", result.is_ok(), resident_mb());
    eprintln!("[mirsa-time] pack {:.3}s level={} bytes={}", pack_started.elapsed().as_secs_f64(), level, fs::metadata(output).map(|m| m.len()).unwrap_or(0));
    if result.is_err() {
        let _ = fs::remove_file(output);
    }
    result
}

/// Debian ar envelope only. tar/gzip/xz decoding uses maintained libraries.
fn deb_data(input: &Path) -> Result<(String, Vec<u8>)> {
    let input_len = fs::metadata(input).map_err(err)?.len();
    if input_len > FILE_LIMIT {
        return Err(format!("Limit exceeded: Debian package file is {} (limit {})", human_bytes(input_len), human_bytes(FILE_LIMIT)));
    }
    let mut f = File::open(input).map_err(err)?;
    let length = f.metadata().map_err(err)?.len();
    let mut magic = [0u8; 8];
    f.read_exact(&mut magic).map_err(err)?;
    if &magic != b"!<arch>\n" {
        return Err("Not a Debian ar package".into());
    }
    let mut offset = 8u64;
    let mut found = None;
    while offset < length {
        if length - offset < 60 {
            return Err("Truncated ar header".into());
        }
        f.seek(SeekFrom::Start(offset)).map_err(err)?;
        let mut h = [0u8; 60];
        f.read_exact(&mut h).map_err(err)?;
        if &h[58..60] != b"`\n" {
            return Err("Invalid ar header".into());
        }
        let name = std::str::from_utf8(&h[..16])
            .map_err(err)?
            .trim()
            .trim_end_matches('/')
            .to_string();
        let size: u64 = std::str::from_utf8(&h[48..58])
            .map_err(err)?
            .trim()
            .parse()
            .map_err(err)?;
        let end = offset
            .checked_add(60)
            .and_then(|n| n.checked_add(size))
            .ok_or("ar size overflow")?;
        if end > length {
            return Err("Truncated ar member".into());
        }
        if name.starts_with("data.tar") {
            if found.is_some() {
                return Err("Duplicate data archive".into());
            }
            if size > 128 * 1024 * 1024 {
                return Err(format!("Limit exceeded: compressed Debian payload is {} (limit 128 MiB)", human_bytes(size)));
            }
            let mut data = vec![0; size as usize];
            f.read_exact(&mut data).map_err(err)?;
            found = Some((name, data));
        }
        offset = end.checked_add(size & 1).ok_or("ar size overflow")?;
        if offset > length {
            return Err("Truncated ar padding".into());
        }
    }
    found.ok_or("Debian package has no data archive".into())
}
fn extract_deb(input: &Path, dest: &Path) -> Result<()> {
    extract_deb_bounded(input, dest, FILE_LIMIT, TOTAL_LIMIT, ENTRY_LIMIT)
}
/// Inert user-imported tweak packages get a tighter, independent budget.
fn extract_deb_bounded(input: &Path, dest: &Path, file_limit: u64, total_limit: u64, entry_limit: usize) -> Result<()> {
    let (name, data) = deb_data(input)?;
    let reader: Box<dyn Read> = match name.as_str() {
        "data.tar" => Box::new(Cursor::new(data)),
        "data.tar.gz" => Box::new(flate2::read::GzDecoder::new(Cursor::new(data))),
        "data.tar.xz" => Box::new(lzma_rust2::XzReader::new_mem_limit(
            Cursor::new(data),
            false,
            64 * 1024,
        )),
        // #51: legacy LZMA-Alone payloads (iGameGod 0.8.9.5 ships data.tar.lzma).
        "data.tar.lzma" => Box::new(
            lzma_rust2::LzmaReader::new_mem_limit(Cursor::new(data), 64 * 1024, None)
                .map_err(|e| format!("Unsupported Debian compression: {e}"))?,
        ),
        _ => {
            return Err(format!(
                "Unsupported Debian compression: {name}. Use data.tar, .gz, .xz or .lzma."
            ))
        }
    };
    fresh_dir(dest)?;
    let result = (|| {
        let mut archive = tar::Archive::new(reader.take(total_limit + 1));
        let mut total = 0u64;
        let mut count = 0;
        let mut seen = HashSet::new();
        let mut path_spellings = BTreeMap::new();
        let mut links: Vec<(PathBuf, String)> = Vec::new();
        for entry in archive.entries().map_err(err)? {
            count += 1;
            if count > entry_limit {
                return Err("Too many tar entries".into());
            }
            let mut entry = entry.map_err(err)?;
            let raw = entry.path().map_err(err)?.to_string_lossy().to_string();
            // tar root './' is a common harmless directory entry.
            if (raw == "." || raw == "./") && entry.header().entry_type().is_dir() {
                continue;
            }
            let rel = relative(&raw)?;
            if !seen.insert(rel.to_string_lossy().to_lowercase()) {
                return Err("Duplicate tar path".into());
            }
            // Reject differently cased implicit parent directories too. iOS
            // extraction must not merge A/x and a/y on case-insensitive volumes.
            for prefix in rel.ancestors().filter(|p| !p.as_os_str().is_empty()) {
                let spelling=prefix.to_str().ok_or("Non UTF8 Debian path")?.to_owned();
                let folded=spelling.to_lowercase();
                if let Some(old)=path_spellings.insert(folded,spelling.clone()) {
                    if old!=spelling {return Err("Case-colliding tar path component".into())}
                }
            }
            let kind = entry.header().entry_type();
            // #51: links become real copies of in-tree targets (resolved
            // below), or are skipped when the target is outside/missing.
            if kind.is_symlink() || kind.is_hard_link() {
                let target = entry
                    .link_name()
                    .map_err(err)?
                    .ok_or("Debian link without target")?;
                let target = target
                    .to_str()
                    .ok_or("Non UTF8 Debian link target")?
                    .to_owned();
                links.push((rel.clone(), target));
                continue;
            }
            if !kind.is_dir() && !kind.is_file() {
                return Err("Debian special files are not supported".into());
            }
            let size = entry.size();
            total = total.checked_add(size).ok_or("Package too large")?;
            if size > file_limit {
                let name = rel.file_name().and_then(|s| s.to_str()).unwrap_or("?");
                return Err(format!("Limit exceeded: package entry '{name}' is {} (limit {})", human_bytes(size), human_bytes(file_limit)));
            }
            if total > total_limit {
                return Err(format!("Limit exceeded: package total {} is over the {} limit", human_bytes(total), human_bytes(total_limit)));
            }
            let out = dest.join(rel);
            if kind.is_dir() {
                fs::create_dir_all(out).map_err(err)?;
            } else {
                let mode = entry.header().mode().map_err(err)?;
                checked_write_limit(&mut entry, &out, size, mode, file_limit)?;
            }
        }
        resolve_deb_links(dest, &links, file_limit, &mut total, total_limit, &mut seen, &path_spellings)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(dest);
    }
    result
}
/// Resolve recorded tar links to real copies inside `dest`. A link whose
/// target lives inside the tree becomes a copy; outside/missing targets
/// are skipped. Keeps extracted trees link-free. (#51)
fn resolve_deb_links(dest: &Path, links: &[(PathBuf, String)], file_limit: u64, total: &mut u64, total_limit: u64, seen: &mut HashSet<String>, spellings: &BTreeMap<String, String>) -> Result<()> {
    for (rel, target) in links {
        resolve_deb_link(dest, rel, rel, target, links, file_limit, total, total_limit, seen, spellings, 0)?;
    }
    Ok(())
}
/// `out_rel` is the path that gets the copy; `cur_rel` is the link whose
/// target is being resolved right now (they differ when following a chain
/// of links across directories — a chain target is always relative to the
/// link that names it). (#51)
fn resolve_deb_link(dest: &Path, out_rel: &Path, cur_rel: &Path, target: &str, links: &[(PathBuf, String)], file_limit: u64, total: &mut u64, total_limit: u64, seen: &mut HashSet<String>, spellings: &BTreeMap<String, String>, depth: usize) -> Result<()> {
    if depth > 8 {
        return Ok(());
    }
    let rel_key = out_rel.to_string_lossy().to_lowercase();
    if seen.contains(&rel_key) {
        return Ok(());
    }
    // Must not sit under a real file, and must not shadow a real subtree.
    if seen.iter().any(|f| rel_key.starts_with(&format!("{f}/")) || f.starts_with(&format!("{rel_key}/")))
        || spellings.keys().any(|s| s.starts_with(&format!("{rel_key}/")))
        || spellings.get(&rel_key).map_or(false, |old| *old != out_rel.to_string_lossy())
    {
        return Ok(());
    }
    // Case-colliding parent spelling (mirrors the entry loop's rule).
    let mut parent = out_rel.parent();
    while let Some(p) = parent {
        if p.as_os_str().is_empty() {
            break;
        }
        let spelling = match p.to_str() {
            Some(s) => s,
            None => return Ok(()),
        };
        if let Some(old) = spellings.get(&spelling.to_lowercase()) {
            if old != spelling {
                return Ok(());
            }
        }
        parent = p.parent();
    }
    let out = dest.join(out_rel);
    if out.exists() {
        return Ok(());
    }
    let resolved = match resolve_inside(dest, cur_rel, target) {
        Some(p) => p,
        None => return Ok(()),
    };
    let inner_rel = resolved.strip_prefix(dest).map_err(err)?;
    if let Some((_, inner_target)) = links.iter().find(|(p, _)| p == inner_rel) {
        return resolve_deb_link(dest, out_rel, inner_rel, inner_target, links, file_limit, total, total_limit, seen, spellings, depth + 1);
    }
    let m = match fs::symlink_metadata(&resolved) {
        Ok(m) => m,
        Err(_) => return Ok(()),
    };
    if m.file_type().is_symlink() {
        return Ok(());
    }
    if m.is_file() {
        let size = m.len();
        if size > file_limit {
            return Err(format!("Limit exceeded: package entry '{}' is {} (limit {})", out_rel.display(), human_bytes(size), human_bytes(file_limit)));
        }
        *total = total.checked_add(size).ok_or("Package too large")?;
        if *total > total_limit {
            return Err(format!("Limit exceeded: package total {} is over the {} limit", human_bytes(*total), human_bytes(total_limit)));
        }
        if let Some(parent) = out.parent() {
            fs::create_dir_all(parent).map_err(err)?;
        }
        fs::copy(&resolved, &out).map_err(err)?;
        seen.insert(rel_key);
    } else if m.is_dir() {
        fs::create_dir_all(&out).map_err(err)?;
        let mut copy_file = |sp: &Path, dp: &Path, size: u64| -> Result<()> {
            if size > file_limit {
                return Err(format!("Limit exceeded: package entry '{}' is {} (limit {})", dp.display(), human_bytes(size), human_bytes(file_limit)));
            }
            *total = total.checked_add(size).ok_or("Package too large")?;
            if *total > total_limit {
                return Err(format!("Limit exceeded: package total {} is over the {} limit", human_bytes(*total), human_bytes(total_limit)));
            }
            fs::copy(sp, dp).map_err(err)?;
            Ok(())
        };
        copy_dir_resolved(&resolved, &out, &mut copy_file, depth)?;
        seen.insert(rel_key);
    }
    Ok(())
}

fn u32at(d: &[u8], o: usize) -> Result<u32> {
    Ok(u32::from_le_bytes(
        d.get(o..o + 4)
            .ok_or("Truncated Mach-O")?
            .try_into()
            .map_err(err)?,
    ))
}
fn u64at(d: &[u8], o: usize) -> Result<u64> {
    Ok(u64::from_le_bytes(
        d.get(o..o + 8)
            .ok_or("Truncated Mach-O")?
            .try_into()
            .map_err(err)?,
    ))
}
fn put32(d: &mut [u8], o: usize, n: u32) {
    d[o..o + 4].copy_from_slice(&n.to_le_bytes());
}
#[derive(Clone)]
struct Command {
    kind: u32,
    data: Vec<u8>,
    name: Option<String>,
}
struct Mach {
    data: MachBytes,
    commands: Vec<Command>,
    first_data: usize,
    subtype: u32,
}
// Large executables stay disk-backed. The mapping owns an unlinked private
// snapshot, never the caller's file: writing the patched target cannot truncate
// or mutate its backing store. Only changed header pages become resident COW.
// MappedRo is the read-only twin (Patch #72, audit S-3): it maps the caller's
// file directly, with no snapshot copy, for callers that only inspect the
// header/signature (encryption check, entitlements). It must never be
// mutated — DerefMut panics on it by design.
enum MachStorage { Owned(Vec<u8>), Mapped(memmap2::MmapMut), MappedRo(memmap2::Mmap) }
pub(crate) struct MachBytes { storage: MachStorage, start: usize, end: usize }
impl From<Vec<u8>> for MachBytes {
    fn from(v: Vec<u8>) -> Self { let end=v.len(); Self {storage:MachStorage::Owned(v),start:0,end} }
}
impl std::ops::Deref for MachBytes {
    type Target=[u8];
    fn deref(&self)->&[u8] { let all: &[u8]=match &self.storage {MachStorage::Owned(v)=>v, MachStorage::Mapped(m)=>m, MachStorage::MappedRo(m)=>m}; &all[self.start..self.end] }
}
impl std::ops::DerefMut for MachBytes {
    fn deref_mut(&mut self)->&mut[u8] { let all: &mut[u8]=match &mut self.storage {MachStorage::Owned(v)=>v, MachStorage::Mapped(m)=>m, MachStorage::MappedRo(_)=>panic!("MachBytes is read-only (MappedRo): use read_macho for a mutable copy")}; &mut all[self.start..self.end] }
}
impl AsRef<[u8]> for MachBytes { fn as_ref(&self)->&[u8] { self } }
/// Disk-backed Mach-O reader shared with the signer: files over 16 MiB are
/// mapped from an unlinked snapshot instead of being loaded into a Vec, so
/// reading a hundreds-of-MB executable (TikTok) never spikes RAM. Only the
/// pages the caller actually touches (header, signature) become resident.
pub(crate) fn read_macho(p: &Path) -> Result<MachBytes> {
    // #51: name the file — a bare "os error 2" hid which binary was missing.
    let mut input = File::open(p).map_err(|e| format!("Cannot open Mach-O {}: {e}", p.display()))?;
    let size=input.metadata().map_err(err)?.len();
    if size > IPA_EXECUTABLE_LIMIT { return Err(format!("Limit exceeded: Mach-O file is {} (limit {})", human_bytes(size), human_bytes(IPA_EXECUTABLE_LIMIT))); }
    if size <= 16 * 1024 * 1024 {
        let mut data=Vec::new();
        input.take(size+1).read_to_end(&mut data).map_err(err)?;
        if data.len() as u64 != size {return Err("Mach-O changed while reading".into())}
        return Ok(data.into());
    }
    let mut snapshot=tempfile::tempfile_in(p.parent().ok_or("Missing Mach-O parent")?)
        .map_err(|_| "Mach-O editing storage unavailable")?;
    let copied=io::copy(&mut input.by_ref().take(size+1),&mut snapshot)
        .map_err(|_| "Mach-O editing storage unavailable")?;
    if copied!=size {return Err("Mach-O changed while reading".into())}
    // SAFETY: tempfile is unlinked and exclusively owned here. Its descriptor
    // is never exposed, written or truncated after mapping. mmap retains the
    // backing object after this descriptor closes; COW edits do not mutate it.
    let map=unsafe {memmap2::MmapOptions::new().map_copy(&snapshot)}
        .map_err(|_| "Mach-O editing mapping unavailable")?;
    Ok(MachBytes { storage:MachStorage::Mapped(map),start:0,end:size as usize })
}
/// Read-only Mach-O reader (Patch #72, audit S-3): for files over 16 MiB it
/// mmaps the caller's file directly (read-only), with NO snapshot copy to a
/// tempfile. The old read_macho copies the whole file to an unlinked tempfile
/// before mapping, so a hundreds-of-MB executable (TikTok) was copied to disk
/// 4-5 times before signing even started (encryption check x2 + entitlements
/// + check_macho_file) = ~1-1.5GB of extra disk writes. Read-only callers only
/// parse the header and signature, so the copy is pure waste; the original
/// file is never written through this mapping. Use read_macho when the bytes
/// will be mutated (injection / signing rewrite).
pub(crate) fn read_macho_ro(p: &Path) -> Result<MachBytes> {
    // #51: name the file — a bare "os error 2" hid which binary was missing.
    let mut input = File::open(p).map_err(|e| format!("Cannot open Mach-O {}: {e}", p.display()))?;
    let size=input.metadata().map_err(err)?.len();
    if size > IPA_EXECUTABLE_LIMIT { return Err(format!("Limit exceeded: Mach-O file is {} (limit {})", human_bytes(size), human_bytes(IPA_EXECUTABLE_LIMIT))); }
    if size <= 16 * 1024 * 1024 {
        let mut data=Vec::new();
        input.take(size+1).read_to_end(&mut data).map_err(err)?;
        if data.len() as u64 != size {return Err("Mach-O changed while reading".into())}
        return Ok(data.into());
    }
    // SAFETY: the mapping is read-only; the file is never written through it.
    // If the file were truncated while mapped, touching a page past the new
    // end would fault — but the signing flow reads the header/signature
    // immediately and drops the mapping before any rewrite, and no other
    // writer touches the staged app during the check.
    let map=unsafe {memmap2::MmapOptions::new().map(&input)}
        .map_err(|_| "Mach-O read-only mapping unavailable")?;
    Ok(MachBytes { storage:MachStorage::MappedRo(map),start:0,end:size as usize })
}
fn macho(d: impl Into<MachBytes>, dylib: bool) -> Result<Mach> {
    let mut d=d.into();
    // Select the arm64 FAT slice as a view, not another executable-sized copy.
    let selected=fat_macho::arm64(&d)?;
    let offset=selected.as_ptr() as usize-d.as_ptr() as usize;
    let len=selected.len();
    d.start+=offset;
    d.end=d.start+len;
    if d.len() < 32 || u32at(&d, 0)? != 0xfeedfacf || u32at(&d, 4)? != 0x0100000c {
        return Err(
            "Only generic 64-bit little-endian arm64 Mach-O is supported".into(),
        );
    }
    let subtype = u32at(&d, 8)? & 0x00ffffff;
    if subtype != 0 {
        return Err("arm64e and specialized CPU subtypes are not supported".into());
    }
    let ft = u32at(&d, 12)?;
    if (dylib && ft != 6) || (!dylib && ft != 2 && ft != 6) {
        return Err("Wrong Mach-O file type".into());
    }
    let n = u32at(&d, 16)? as usize;
    let end = 32usize
        .checked_add(u32at(&d, 20)? as usize)
        .ok_or("Mach-O size overflow")?;
    if end > d.len() || end > 16 * 1024 * 1024 || n > 65536 {
        return Err("Invalid Mach-O load table".into());
    }
    let mut o = 32;
    let mut commands = Vec::new();
    let mut first_data = d.len();
    let mut has_data_section = false;
    for _ in 0..n {
        if o + 8 > end {
            return Err("Truncated load command".into());
        }
        let kind = u32at(&d, o)?;
        let size = u32at(&d, o + 4)? as usize;
        if size < 8 || size % 8 != 0 || size > end - o {
            return Err("Malformed Mach-O command".into());
        }
        let c = d[o..o + size].to_vec();
        if kind == 0x21 || kind == 0x2c {
            if size < 20 || u32at(&c, 16)? != 0 {
                return Err("Encrypted App Store binary is unsupported".into());
            }
        }
        if kind == 0x19 {
            if size < 72 {
                return Err("Short segment command".into());
            }
            let fileoff = usize::try_from(u64at(&c, 40)?).map_err(err)?;
            let filesize = usize::try_from(u64at(&c, 48)?).map_err(err)?;
            if fileoff.checked_add(filesize).ok_or("Segment overflow")? > d.len() {
                return Err("Segment extends outside file".into());
            }
            if fileoff > 0 && filesize > 0 {
                first_data = first_data.min(fileoff);
            }
            let sections = u32at(&c, 64)? as usize;
            if sections > (size - 72) / 80 {
                return Err("Truncated section table".into());
            }
            for i in 0..sections {
                let s = 72 + i * 80;
                let off = u32at(&c, s + 48)? as usize;
                let flags = u32at(&c, s + 64)? & 0xff;
                let len = usize::try_from(u64at(&c, s + 40)?).map_err(err)?;
                // Zero-fill sections do not occupy bytes on disk.
                if !matches!(flags, 1 | 0xc | 0x12) && len > 0 {
                    if off < end || off.checked_add(len).ok_or("Section overflow")? > d.len() {
                        return Err("Invalid section range".into());
                    }
                    first_data = first_data.min(off);
                    has_data_section = true;
                }
            }
        }
        // Every supported command carrying on-disk offsets constrains padding.
        let mut region = |off: usize, len: usize| -> Result<()> {
            if len > 0 {
                if off < end || off.checked_add(len).ok_or("Data range overflow")? > d.len() {
                    return Err("Load command data overlaps header or exceeds file".into());
                }
                first_data = first_data.min(off);
            }
            Ok(())
        };
        match kind {
            0x2 => {
                if size < 24 {
                    return Err("Short symbol table command".into());
                }
                region(
                    u32at(&c, 8)? as usize,
                    (u32at(&c, 12)? as usize)
                        .checked_mul(16)
                        .ok_or("Symbols overflow")?,
                )?;
                region(u32at(&c, 16)? as usize, u32at(&c, 20)? as usize)?;
            }
            0xb => {
                if size < 80 {
                    return Err("Short dynamic symbol table".into());
                }
                for (offset, width) in [(32, 8usize), (40, 56), (48, 4), (56, 4), (64, 8), (72, 8)]
                {
                    region(
                        u32at(&c, offset)? as usize,
                        (u32at(&c, offset + 4)? as usize)
                            .checked_mul(width)
                            .ok_or("Symbol range overflow")?,
                    )?;
                }
            }
            0x22 | 0x80000022 => {
                if size < 48 {
                    return Err("Short dyld info command".into());
                }
                for offset in [8, 16, 24, 32, 40] {
                    region(u32at(&c, offset)? as usize, u32at(&c, offset + 4)? as usize)?;
                }
            }
            0x1d | 0x1e | 0x26 | 0x29 | 0x2b | 0x2e | 0x80000033 | 0x80000034 | 0x36 => {
                if size < 16 {
                    return Err("Short linkedit command".into());
                }
                region(u32at(&c, 8)? as usize, u32at(&c, 12)? as usize)?;
            }
            0x2c => {
                if size < 24 {
                    return Err("Short encryption command".into());
                }
                region(u32at(&c, 8)? as usize, u32at(&c, 12)? as usize)?;
            }
            // No on-disk data references, or segments already checked above.
            0x19 | 0xc | 0xd | 0x80000018 | 0x8000001f | 0x80000023 | 0x20 | 0xe | 0xf | 0x10
            | 0x11 | 0x12 | 0x13 | 0x14 | 0x15 | 0x1b | 0x8000001c | 0x24 | 0x25 | 0x27
            | 0x80000028 | 0x2a | 0x2f | 0x30 | 0x32 => {}
            _ => {
                return Err(format!(
                    "Unsupported Mach-O load command 0x{kind:x}; refusing unsafe header edits"
                ))
            }
        }
        let name = if matches!(
            kind,
            0xc | 0xd | 0x80000018 | 0x8000001f | 0x80000023 | 0x20
        ) {
            if size < 24 {
                return Err("Short dylib command".into());
            }
            let at = u32at(&c, 8)? as usize;
            if at < 24 || at >= size {
                return Err("Invalid dylib name offset".into());
            }
            let tail = &c[at..];
            let len = tail
                .iter()
                .position(|&b| b == 0)
                .ok_or("Unterminated dylib name")?;
            Some(std::str::from_utf8(&tail[..len]).map_err(err)?.to_string())
        } else {
            None
        };
        commands.push(Command {
            kind,
            data: c,
            name,
        });
        o += size;
    }
    if !has_data_section {
        return Err("Mach-O has no verifiable file-backed section".into());
    }
    if o != end || first_data < end {
        return Err("Invalid load table size".into());
    }
    Ok(Mach {
        data: d,
        commands,
        first_data,
        subtype,
    })
}
/// Read-only encryption inspection. Encryption is a warning for re-signing,
/// not structural corruption. Editing/injection retains its separate refusal.
pub(crate) fn encryption_status(d: &[u8]) -> Result<bool> {
    fn word(d: &[u8], at: usize, big: bool) -> Result<u32> {
        let bytes: [u8;4] = d.get(at..at.checked_add(4).ok_or("Mach-O overflow")?)
            .ok_or("Truncated Mach-O")?.try_into().map_err(err)?;
        Ok(if big {u32::from_be_bytes(bytes)} else {u32::from_le_bytes(bytes)})
    }
    fn inspect(d: &[u8], nested: bool) -> Result<bool> {
        let magic = word(d, 0, true)?;
        let fat = matches!(magic, 0xcafebabe | 0xcafebabf | 0xbebafeca | 0xbfbafeca);
        if fat {
            if nested {return Err("Nested FAT container".into())}
            let big = matches!(magic, 0xcafebabe | 0xcafebabf);
            let wide = matches!(magic, 0xcafebabf | 0xbfbafeca);
            let count = word(d,4,big)? as usize;
            let stride = if wide {32} else {20};
            let table = 8 + count.checked_mul(stride).ok_or("FAT overflow")?;
            if count == 0 || count > 128 || table > d.len() {return Err("Invalid FAT table".into())}
            let mut ranges = Vec::new();
            let mut encrypted = false;
            for i in 0..count {
                let at = 8+i*stride+8;
                let read64 = |at| -> Result<u64> {
                    let bytes = d.get(at..at+8).ok_or("Truncated FAT table")?.try_into().map_err(err)?;
                    Ok(if big {u64::from_be_bytes(bytes)} else {u64::from_le_bytes(bytes)})
                };
                let (off,len) = if wide {(read64(at)?,read64(at+8)?)} else {(word(d,at,big)? as u64,word(d,at+4,big)? as u64)};
                let off = usize::try_from(off).map_err(err)?;
                let len = usize::try_from(len).map_err(err)?;
                let end = off.checked_add(len).ok_or("FAT overflow")?;
                if off < table || len < 28 || end > d.len() || ranges.iter().any(|&(a,b)| off < b && end > a) {
                    return Err("Invalid FAT slice bounds".into())
                }
                ranges.push((off,end));
                // Do not short-circuit. An encrypted first slice must not hide a corrupt later slice.
                encrypted |= inspect(&d[off..end],true)?;
            }
            return Ok(encrypted)
        }
        let (big,wide) = match magic {
            0xfeedface => (true,false), 0xcefaedfe => (false,false),
            0xfeedfacf => (true,true), 0xcffaedfe => (false,true),
            _ => return Err("Unsupported Mach-O format".into()),
        };
        let header: usize = if wide {32} else {28};
        let count = word(d,16,big)? as usize;
        let end = header.checked_add(word(d,20,big)? as usize).ok_or("Mach-O table overflow")?;
        if d.len() < header || count > 65536 || end > d.len() {return Err("Invalid load table".into())}
        let mut at = header;
        let mut encrypted = false;
        for _ in 0..count {
            if at+8 > end {return Err("Truncated load command".into())}
            let kind = word(d,at,big)?;
            let size = word(d,at+4,big)? as usize;
            if size < 8 || size % (if wide {8} else {4}) != 0 || size > end-at {return Err("Malformed load command".into())}
            if kind == 0x21 || kind == 0x2c {
                if size < (if kind == 0x2c {24} else {20}) {return Err("Short encryption command".into())}
                encrypted |= word(d,at+16,big)? != 0;
                let off = word(d,at+8,big)? as u64;
                let len = word(d,at+12,big)? as u64;
                if off + len > d.len() as u64 {return Err("Invalid encryption range".into())}
            }
            at += size;
        }
        if at != end {return Err("Invalid command count".into())}
        Ok(encrypted)
    }
    inspect(d,false)
}
pub(crate) fn unencrypted(d: &[u8]) -> Result<()> {
    if encryption_status(d)? {return Err("Encrypted App Store binaries cannot be edited. Import a decrypted IPA.".into())}
    Ok(())
}
#[derive(serde::Serialize)]
pub(crate) struct SigningEncryption {
    pub main_encrypted: bool,
    pub embedded_encrypted: usize,
}
pub(crate) fn signing_encryption(app: &Path, opts: &crate::personal_sign::Options) -> Result<SigningEncryption> {
    let info = plist::Value::from_file(app.join("Info.plist")).map_err(err)?;
    let name = info.as_dictionary().and_then(|d| d.get("CFBundleExecutable")).and_then(plist::Value::as_string)
        .ok_or("Missing main executable")?;
    if name.is_empty() || name.contains(['/', '\\', ':']) || name == "." || name == ".." {return Err("Unsafe main executable".into())}
    let main = app.join(name);
    // Patch #72 (S-3): the encryption check only inspects the header, so it
    // reads through the read-only mapping — no tempfile copy per binary.
    let read = read_macho_ro;
    let mut report = SigningEncryption {main_encrypted: encryption_status(&read(&main)?)?, embedded_encrypted:0};
    let mut files = Vec::new(); walk(app,&mut files)?;
    for file in files {
        let relative = file.strip_prefix(app).map_err(err)?;
        if file == main || !file.is_file() || relative.components().any(|c| {
            let s = c.as_os_str().to_str().unwrap_or("");
            (opts.remove_extensions && s == "PlugIns") || (opts.remove_watch && s == "Watch") || (opts.remove_app_clips && s == "AppClips")
        }) {continue}
        let mut magic = [0;4];
        if File::open(&file).map_err(err)?.read_exact(&mut magic).is_err() {continue}
        if matches!(u32::from_be_bytes(magic),0xfeedface|0xcefaedfe|0xfeedfacf|0xcffaedfe|0xcafebabe|0xcafebabf|0xbebafeca|0xbfbafeca) {
            if encryption_status(&read(&file)?)? {report.embedded_encrypted += 1}
        }
    }
    Ok(report)
}
fn dylib_command(kind: u32, name: &str, original: Option<&[u8]>) -> Result<Vec<u8>> {
    if name.contains('\0') || name.len() > 4096 {
        return Err("Invalid dylib load path".into());
    }
    let size = (24 + name.len() + 1 + 7) & !7;
    let mut d = vec![0; size];
    if let Some(old) = original {
        d[..24].copy_from_slice(&old[..24]);
    }
    put32(&mut d, 0, kind);
    put32(&mut d, 4, size as u32);
    put32(&mut d, 8, 24);
    d[24..24 + name.len()].copy_from_slice(name.as_bytes());
    Ok(d)
}
fn write_commands(mut m: Mach, commands: Vec<Vec<u8>>) -> Result<MachBytes> {
    let old_end = 32 + u32at(&m.data, 20)? as usize;
    let new_size: usize = commands.iter().map(Vec::len).sum();
    let new_end = 32 + new_size;
    // Reserve space for the signer's signature command and container LC_ID_DYLIB.
    if new_end
        .max(old_end)
        .checked_add(96)
        .ok_or("Header overflow")?
        > m.first_data
        || m.data[old_end..new_end.max(old_end) + 96]
            .iter()
            .any(|&b| b != 0)
    {
        return Err(
            "Not enough zero Mach-O header padding. Binary relocation is not supported.".into(),
        );
    }
    m.data[32..old_end.max(new_end)].fill(0);
    let mut o = 32;
    for c in &commands {
        m.data[o..o + c.len()].copy_from_slice(c);
        o += c.len();
    }
    put32(&mut m.data, 16, commands.len() as u32);
    put32(&mut m.data, 20, new_size as u32);
    Ok(m.data)
}

fn system_dependency(s: &str) -> bool {
    let lower = s.to_lowercase();
    if ["substrate", "ellekit", "substitute", "libhooker"]
        .iter()
        .any(|n| lower.contains(n))
    {
        return false;
    }
    s.starts_with("/System/Library/") || s.starts_with("/usr/lib/") || swift_runtime_dependency(s)
}
/// `@rpath/libswift*.dylib` is the Swift runtime. iOS ships it in /usr/lib/swift
/// and dyld resolves it through the loading binary's own LC_RPATH order (for
/// example `/usr/lib/swift` before `@loader_path/Frameworks`). Frameworks may
/// carry a back-deployment copy for old iOS, e.g. iGameGod.framework ships
/// libswift_Concurrency.dylib, which itself loads `@rpath/libswiftCore.dylib`.
/// Following that copy demanded libswiftCore inside the app and aborted the
/// injection; rewriting the load to the copy would also force the back-deploy
/// runtime on current iOS. Keep these loads exactly as built. The bundled copy
/// stays in its framework and is signed with it.
fn swift_runtime_dependency(s: &str) -> bool {
    s.strip_prefix("@rpath/libswift")
        .and_then(|rest| rest.strip_suffix(".dylib"))
        .is_some_and(|name| {
            !name.is_empty() && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
        })
}
fn relative_loader(from: &Path, to: &Path) -> String {
    let a: Vec<_> = from.parent().unwrap().components().collect();
    let b: Vec<_> = to.components().collect();
    let same = a.iter().zip(&b).take_while(|(x, y)| x == y).count();
    let mut parts = vec!["@loader_path".to_string()];
    parts.extend((same..a.len()).map(|_| "..".to_string()));
    parts.extend(
        b[same..]
            .iter()
            .map(|c| c.as_os_str().to_string_lossy().to_string()),
    );
    parts.join("/")
}
fn dependency_target(
    dep: &str,
    current: &Path,
    app: &Path,
    names: &BTreeMap<String, PathBuf>,
) -> Result<PathBuf> {
    if let Some(rest) = dep.strip_prefix("@loader_path/") {
        let p = current.parent().unwrap().join(rest);
        if let Ok(p) = fs::canonicalize(p) {
            if p.starts_with(app) && p.is_file() {
                return Ok(p);
            }
        }
    }
    if let Some(rest) = dep.strip_prefix("@executable_path/") {
        let p = app.join(rest);
        if let Ok(p) = fs::canonicalize(p) {
            if p.starts_with(app) && p.is_file() {
                return Ok(p);
            }
        }
    }
    let suffix = dep.strip_prefix("@rpath/").unwrap_or(dep);
    let candidate = app.join("Frameworks").join(suffix);
    if let Ok(p) = fs::canonicalize(candidate) {
        if p.starts_with(app) && p.is_file() {
            return Ok(p);
        }
    }
    let base = Path::new(dep)
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or("Invalid dependency path")?;
    names.get(base).cloned().ok_or_else(|| format!("Missing dependency: {dep}. Import its compatible dylib/framework yourself."))
}
fn copy_tree(from: &Path, to: &Path) -> Result<()> {
    let m = fs::symlink_metadata(from).map_err(|e| io_err(from, "stat", e))?;
    if m.file_type().is_symlink() {
        return Err("Framework symlinks are unsupported".into());
    }
    if m.is_dir() {
        fs::create_dir(to).map_err(|e| io_err(to, "create dir", e))?;
        for e in fs::read_dir(from).map_err(|e| io_err(from, "read dir", e))? {
            let e = e.map_err(err)?;
            copy_tree(&e.path(), &to.join(e.file_name()))?;
        }
    } else if m.is_file() {
        fs::copy(from, to).map_err(|e| format!("Cannot copy {} to {}: {e}", from.display(), to.display()))?;
    } else {
        return Err("Special files are unsupported".into());
    }
    Ok(())
}
/// Lexically resolve a package link target against the link's parent dir.
/// Returns None when the target is absolute or escapes `dest`. (#51)
fn resolve_inside(dest: &Path, link: &Path, target: &str) -> Option<PathBuf> {
    if target.is_empty() || target.contains('\0') {
        return None;
    }
    let target_path = Path::new(target);
    if target_path.is_absolute() {
        return None;
    }
    let mut parts: Vec<std::ffi::OsString> = Vec::new();
    let base = link.parent().unwrap_or(Path::new(""));
    for c in base.components().chain(target_path.components()) {
        match c {
            std::path::Component::Normal(s) => parts.push(s.to_os_string()),
            std::path::Component::ParentDir => {
                parts.pop()?;
            }
            std::path::Component::CurDir => {}
            _ => return None,
        }
    }
    let mut out = dest.to_path_buf();
    for p in parts {
        out.push(p);
    }
    Some(out)
}
/// Copy a directory tree, skipping nested links (their own records resolve
/// them) and existing files. `copy_file` copies one file with the caller's
/// budget accounting. (#51)
fn copy_dir_resolved(src: &Path, dst: &Path, copy_file: &mut dyn FnMut(&Path, &Path, u64) -> Result<()>, depth: usize) -> Result<()> {
    if depth > 8 {
        return Ok(());
    }
    for e in fs::read_dir(src).map_err(err)? {
        let e = e.map_err(err)?;
        let sp = e.path();
        let dp = dst.join(e.file_name());
        let m = fs::symlink_metadata(&sp).map_err(err)?;
        if m.file_type().is_symlink() {
            continue;
        }
        if m.is_dir() {
            fs::create_dir_all(&dp).map_err(err)?;
            copy_dir_resolved(&sp, &dp, copy_file, depth + 1)?;
        } else if m.is_file() {
            if dp.exists() {
                continue;
            }
            copy_file(&sp, &dp, m.len())?;
        }
    }
    Ok(())
}
fn framework_executable(framework: &Path) -> Result<String> {
    let info = framework.join("Info.plist");
    // #51: name the missing file — a bare "os error 2" hid which framework
    // copy lost its Info.plist.
    let info_len = fs::metadata(&info)
        .map_err(|e| format!("Framework Info.plist is missing at {}: {e}", info.display()))?
        .len();
    if info_len > 4 * 1024 * 1024 {
        return Err(format!("Limit exceeded: framework Info.plist is {} (limit 4 MiB)", human_bytes(info_len)));
    }
    let p = plist::Value::from_file(&info).map_err(|e| io_err(&info, "read plist", e))?;
    let name = p
        .as_dictionary()
        .and_then(|d| d.get("CFBundleExecutable"))
        .and_then(plist::Value::as_string)
        .ok_or("Framework has no executable")?;
    let path = relative(name)?;
    if path.components().count() != 1 {
        return Err("Invalid framework executable".into());
    }
    Ok(name.to_string())
}

/// Operates exclusively on a disposable app copy. Swift swaps it in only after repacking succeeds.

/// Lists dylib load commands of a thin or FAT (first slice) 64-bit Mach-O. Read-only, bounded.
fn dependencies(path: &Path) -> Result<Vec<String>> {
    // Patch #73 (S-4): dependencies() only inspects the load commands, so it
    // reads through the read-only mapping (#72) — no tempfile copy per binary.
    let all = read_macho_ro(path)?;
    let d = fat_macho::arm64(&all)?;
    if d.len() < 32 || u32at(d, 0)? != 0xfeedfacf { return Err("Only 64-bit little-endian Mach-O is supported".into()); }
    let count = u32at(d, 16)? as usize;
    let end = 32usize.checked_add(u32at(d, 20)? as usize).ok_or("Mach-O table overflow")?;
    if count > 65536 || end > d.len() || end > 16 * 1024 * 1024 { return Err("Invalid load table".into()); }
    let (mut at, mut out) = (32usize, Vec::new());
    for _ in 0..count {
        if at + 8 > end { return Err("Truncated load command".into()); }
        let kind = u32at(d, at)?;
        let size = u32at(d, at + 4)? as usize;
        if size < 8 || size % 8 != 0 || size > end - at { return Err("Malformed load command".into()); }
        if matches!(kind, 0xc | 0x18 | 0x1f | 0x80000018 | 0x8000001f) {
            if size < 24 { return Err("Short dylib command".into()); }
            let name_off = u32at(d, at + 8)? as usize;
            if name_off < 24 || name_off >= size { return Err("Invalid dylib name".into()); }
            let raw = &d[at + name_off..at + size];
            let len = raw.iter().position(|&b| b == 0).ok_or("Unterminated dylib name")?;
            if len > 4096 { return Err("Dylib name too long".into()); }
            out.push(String::from_utf8_lossy(&raw[..len]).into_owned());
        }
        at += size;
    }
    if at != end { return Err("Invalid command count".into()); }
    if out.len() > 4096 { out.truncate(4096); }
    Ok(out)
}
/// Batch dependency listing (Patch #73, audit S-4): one walk + one read-only
/// Mach-O read per binary, all loads in a single JSON map
/// {relative_path: [loads]}. PersonalInjectionProof.capture() used to call the
/// "dependencies" operation once per Mach-O (hundreds of FFI calls for TikTok,
/// each a thread spawn in editor_worker + a JSON round-trip + a read_macho).
/// One call replaces them all; verify() uses the same batch. A malformed
/// Mach-O fails the whole call, exactly like the per-file call did.
fn dependencies_all(app: &Path) -> Result<BTreeMap<String, Vec<String>>> {
    use std::io::Read;
    let mut files = Vec::new();
    walk(app, &mut files)?;
    let mut out = BTreeMap::new();
    for file in files {
        if !file.is_file() { continue; }
        // Same 4-byte magic pre-check as check_macho_file / signing_encryption:
        // only Mach-O files reach dependencies().
        let mut magic = [0u8; 4];
        if File::open(&file).map_err(err)?.read_exact(&mut magic).is_err() { continue; }
        if matches!(u32::from_be_bytes(magic), 0xfeedface|0xcefaedfe|0xfeedfacf|0xcffaedfe|0xcafebabe|0xcafebabf|0xbebafeca|0xbfbafeca) {
            let relative = file.strip_prefix(app).map_err(err)?.to_string_lossy().into_owned();
            out.insert(relative, dependencies(&file)?);
        }
    }
    Ok(out)
}
fn inject(app: &Path, executable: &str, libraries: &[String], first: bool) -> Result<()> {
    inject_scoped(app,executable,libraries,first,false)
}
fn inject_scoped(app: &Path, executable: &str, libraries: &[String], first: bool, explicit_targets: bool) -> Result<()> {
    let app = fs::canonicalize(app).map_err(|e| io_err(app, "canonicalize", e))?;
    let ex = relative(executable)?;
    if ex.components().count() != 1 {
        return Err("Invalid executable name".into());
    }
    let main = app.join(ex);
    let frameworks = app.join("Frameworks");
    fs::create_dir_all(&frameworks).map_err(err)?;
    let mut roots = Vec::new();
    for path in libraries {
        let source = Path::new(path);
        let name = source.file_name().ok_or("Invalid tweak filename")?;
        if name.to_string_lossy().eq_ignore_ascii_case("CydiaSubstrate.framework") {
            return Err("CydiaSubstrate.framework is reserved for Mirsa hook engine".into());
        }
        let target = frameworks.join(name);
        if target.exists() {
            return Err(format!(
                "Frameworks filename collision: {}",
                target.display()
            ));
        }
        match source.extension().and_then(|s| s.to_str()) {
            Some("dylib") => {
                copy_tree(source, &target)?;
                roots.push(target);
            }
            Some("framework") => {
                let exe = framework_executable(source)?;
                copy_tree(source, &target)?;
                roots.push(target.join(exe));
            }
            _ => return Err("Select a dylib or framework executable package".into()),
        }
    }
    let mut files = Vec::new();
    walk(&frameworks, &mut files)?;
    let mut names = BTreeMap::new();
    let mut ambiguous_names = HashSet::new();
    for p in files.iter().filter(|p| p.is_file()) {
        let base = p.file_name().unwrap().to_string_lossy().to_string();
        // Only Mach-O dependencies are candidates. Non-code resources stay untouched.
        let mut f = File::open(p).map_err(|e| io_err(p, "open", e))?;
        let mut head = [0u8; 4];
        if f.read_exact(&mut head).is_ok()
            && (head == [0xcf, 0xfa, 0xed, 0xfe]
                || head == [0xca, 0xfe, 0xba, 0xbe]
                || head == [0xca, 0xfe, 0xba, 0xbf]
                || head == [0xbe, 0xba, 0xfe, 0xca]
                || head == [0xbf, 0xba, 0xfe, 0xca])
        {
            if ambiguous_names.contains(&base) {continue}
            if names.insert(base.clone(), p.clone()).is_some() {
                if !explicit_targets {return Err("Ambiguous dependency executable name".into())}
                // Explicit target plans allow separate bundles to contain equal
                // filenames; never use those names as fallback resolution.
                names.remove(&base);ambiguous_names.insert(base);
            }
        }
    }
    let mut patches = BTreeMap::new();
    let mut total_code = 0usize;
    // #52: roots are newly copied-in code — their full size counts. A
    // transitive dep below contributes only its added load-command bytes,
    // never its whole file size (a 300 MB app framework used to trip the
    // 256 MiB "injected code" cap by itself).
    for root in &roots {
        total_code = total_code
            .checked_add(fs::metadata(root).map_err(|e| io_err(root, "stat", e))?.len() as usize)
            .ok_or("Code size overflow")?;
    }
    if total_code > 256 * 1024 * 1024 {
        return Err(format!("Limit exceeded: injected code is {} (limit 256 MiB)", human_bytes(total_code as u64)));
    }
    let mut queue = roots.clone();
    let mut seen = HashSet::new();
    while let Some(p) = queue.pop() {
        let p = fs::canonicalize(&p).map_err(|e| io_err(&p, "canonicalize", e))?;
        if !p.starts_with(&app) {
            return Err("Dependency escapes app".into());
        }
        if !seen.insert(p.clone()) {
            continue;
        }
        let m = macho(read_macho(&p)?, true)?;
        let mut commands = Vec::new();
        hook_engine::validate_imports(&m).map_err(|e| format!("Hook engine validation: {e}"))?;
        let mut uses_hook_engine = false;
        for c in &m.commands {
            if c.kind != 0xd {
                if let Some(dep) = &c.name {
                    if hook_engine::alias(dep) {
                        hook_engine::stage(&app).map_err(|e| format!("Hook engine preparation: {e}"))?;
                        uses_hook_engine = true;
                        let mut command = dylib_command(c.kind, hook_engine::DEPENDENCY, Some(&c.data))?;
                        // Our shim ABI is 1.0.0, not the source engine's version.
                        put32(&mut command, 16, 0x10000);
                        put32(&mut command, 20, 0x10000);
                        commands.push(command);
                        continue;
                    }
                    if !system_dependency(dep) {
                        let target = dependency_target(dep, &p, &app, &names)?;
                        queue.push(target.clone());
                        commands.push(dylib_command(
                            c.kind,
                            &relative_loader(&p, &target),
                            Some(&c.data),
                        )?);
                        continue;
                    }
                }
            }
            commands.push(c.data.clone());
        }
        if uses_hook_engine {
            let runpath = hook_engine::runpath(&p, &app)?;
            if !commands.iter().any(|c| c == &runpath) { commands.insert(0, runpath); }
        }
        // #52: only the load-command bytes ADDED by the rewrite count —
        // write_commands rewrites in place, so data.len() is the whole file.
        let old_size = u32at(&m.data, 20)? as usize;
        let new_size: usize = commands.iter().map(Vec::len).sum();
        let data = write_commands(m, commands)?;
        total_code = total_code
            .checked_add(new_size.saturating_sub(old_size))
            .ok_or("Code size overflow")?;
        if total_code > 256 * 1024 * 1024 {
            return Err(format!("Limit exceeded: injected code is {} (limit 256 MiB)", human_bytes(total_code as u64)));
        }
        patches.insert(p, data);
    }
    let m = macho(read_macho(&main)?, false)?;
    let _ = m.subtype; // already checked, keep type data explicit
    let mut commands: Vec<_> = m.commands.iter().map(|c| c.data.clone()).collect();
    let mut added: Vec<Vec<u8>> = Vec::new();
    for root in roots {
        let load = relative_loader(&main, &root);
        if !m
            .commands
            .iter()
            .any(|c| c.name.as_deref() == Some(load.as_str()))
        {
            added.push(dylib_command(0xc, &load, None)?);
        }
    }
    // #52: the main binary's added load commands count too (it used to be
    // exempt while every transitive dep counted its whole file size).
    total_code = total_code
        .checked_add(added.iter().map(Vec::len).sum::<usize>())
        .ok_or("Code size overflow")?;
    if total_code > 256 * 1024 * 1024 {
        return Err(format!("Limit exceeded: injected code is {} (limit 256 MiB)", human_bytes(total_code as u64)));
    }
    // Optional: injected tweaks load before the app's own libraries (list order kept).
    if first { added.extend(commands); commands = added; } else { commands.extend(added); }
    patches.insert(main, write_commands(m, commands)?);
    for (path, data) in patches {
        fs::write(&path, data).map_err(|e| io_err(&path, "write", e))?;
    }
    Ok(())
}

#[derive(Deserialize)]
struct Request {
    #[serde(default)]
    cancellation_path: String,
    #[serde(default)]
    existing_library_edits: Vec<existing_libraries::Edit>,
    operation: String,
    #[serde(default)]
    expected_sha256: String,
    #[serde(default)]
    capture_id: String,
    #[serde(default)]
    injections: Vec<tweak_targets::Injection>,
    #[serde(default)]
    order: Vec<String>,
    #[serde(default)]
    use_loader: bool,
    #[serde(default)]
    input: String,
    #[serde(default)]
    output: String,
    /// Patch #66 — deflate level for the pack operation (1 = fast,
    /// 6 = standard, 9 = maximum). 0/absent means the standard level.
    #[serde(default)]
    compression_level: i64,
    /// Explicit opt-in preserves legacy zero/absent requests as level 6.
    #[serde(default)]
    store_entries: bool,
    #[serde(default)]
    executable: String,
    #[serde(default)]
    libraries: Vec<String>,
    #[serde(default)]
    new_first: bool,
    #[serde(default)]
    private_key: String,
    #[serde(default)]
    certificate: String,
    #[serde(default)]
    profile: String,
    #[serde(flatten)]
    signing_options: crate::personal_sign::Options,
}
fn run(r: Request) -> Result<crate::personal_sign::Verification> {
    match r.operation.as_str() {
        #[cfg(test)]
        "__test_worker_panic" => panic!("synthetic worker panic"),
        "personal_sign" => return crate::personal_sign::sign_with_options(Path::new(&r.input), Path::new(&r.profile), &r.private_key, &r.certificate, &r.signing_options),
        "read_device_once" => crate::personal_sign::actual_udid(&r.input).and_then(|id| std::fs::write(&r.output,id).map_err(err)),
        "signing_encryption" => {
            let report = signing_encryption(Path::new(&r.input), &r.signing_options)?;
            fs::write(&r.output, serde_json::to_vec(&report).map_err(err)?).map_err(err)
        },
        // Patch #72 (S-3): validate only inspects — read-only mapping, no copy.
        "validate" => unencrypted(&read_macho_ro(Path::new(&r.input))?),
        "extract_for_repack" => extract_for_repack(Path::new(&r.input), Path::new(&r.output), &r.expected_sha256),
        "extract_captured" => extract_captured(consume_capture(&r.capture_id)?, Path::new(&r.output), &r.expected_sha256),
        "release_capture" => consume_capture(&r.capture_id).map(|_| ()),
        "release_repack" => release_repack(Path::new(&r.input)),
        "extract" => extract_zip(Path::new(&r.input), Path::new(&r.output)),
        "extract_inspection" => extract_inspection(Path::new(&r.input), Path::new(&r.output)),
        "pack" => pack(Path::new(&r.input), Path::new(&r.output), if r.store_entries { 0 } else if r.compression_level == 0 { 6 } else { r.compression_level }),
        "deb" => extract_deb(Path::new(&r.input), Path::new(&r.output)),
        "tweak_import" => tweak_import::prepare(Path::new(&r.input), Path::new(&r.output), Path::new(&r.cancellation_path)),
        "deb_tweak" => extract_deb_bounded(Path::new(&r.input), Path::new(&r.output), 128 * 1024 * 1024, 128 * 1024 * 1024, 20_000),
        "incoming_profile" => crate::personal_sign::incoming_ipa::inspect_profile(Path::new(&r.input),Path::new(&r.output)),
        "incoming_preview" => crate::personal_sign::incoming_ipa::inspect(Path::new(&r.input),Path::new(&r.output)),
        "existing_libraries" => existing_libraries::inspect(Path::new(&r.input),Path::new(&r.output)),
        "edit_existing_libraries" => existing_libraries::apply(Path::new(&r.input), &r.existing_library_edits),
        "dependencies" => {
            let list = dependencies(Path::new(&r.input))?;
            let json = serde_json::to_vec(&list).map_err(err)?;
            let out = Path::new(&r.output);
            if out.parent().is_none() { return Err("Invalid output".into()); }
            fs::write(out, json).map_err(err)
        }
        // Patch #73 (S-4): one FFI call for every Mach-O's loads in the app.
        "dependencies_all" => {
            let map = dependencies_all(Path::new(&r.input))?;
            let json = serde_json::to_vec(&map).map_err(err)?;
            let out = Path::new(&r.output);
            if out.parent().is_none() { return Err("Invalid output".into()); }
            fs::write(out, json).map_err(err)
        }
        "injection_capabilities" => injection_methods::capabilities_for(Path::new(&r.input),&r.injections,Path::new(&r.output)),
        "targets" => tweak_targets::list_targets(Path::new(&r.input),Path::new(&r.output)),
        "package_roots" => tweak_targets::package_roots(Path::new(&r.input),Path::new(&r.output)),
        "inject_plan" => tweak_targets::inject_plan(Path::new(&r.input),&r.injections,&r.order,r.use_loader,r.new_first),
        // Patch #76 (S-6): in-place injection for the signing flow's disposable
        // extracted stage — no plan copy, no backup. The stage is thrown away
        // on failure, and the IPA (the true original) is never touched.
        "inject_plan_in_place" => tweak_targets::inject_plan_in_place(Path::new(&r.input),&r.injections,&r.order,r.use_loader,r.new_first),
        "inject_loader" => load_control::inject_loader(Path::new(&r.input), &r.executable, &r.libraries, r.new_first),
        "inject" => inject(Path::new(&r.input), &r.executable, &r.libraries, r.new_first),
        _ => Err("Unknown editor operation".into()),
    }.map(|_| crate::personal_sign::Verification::default())
}
// The entire synchronous editor/signing path must leave Swift's ~544 KiB
// cooperative stack. Runtime::block_on polls its root future on THIS thread;
// configuring only Tokio worker stacks cannot fix the observed stack guard hit.
const EDITOR_STACK_BYTES: usize = 16 * 1024 * 1024;
fn editor_worker<T: Send + 'static>(work: impl FnOnce() -> Result<T> + Send + 'static) -> Result<T> {
    let worker = std::thread::Builder::new().name("mirsa-editor".into())
        .stack_size(EDITOR_STACK_BYTES).spawn(work)
        .map_err(|_| "تعذّر بدء عامل التوقيع. جرّب مرة تانية.".to_owned())?;
    worker.join().unwrap_or_else(|_| Err("توقّف عامل التوقيع بسبب بيانات غير صالحة.".into()))
}
/// Returns an owned UTF-8 JSON result; release via existing al_string_free.
/// Capture and hash an immutable FD once. No stage is created until Swift accepts its pin.
/// # Safety
/// input must be a valid NUL-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn al_ipa_capture(input: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| -> Result<(String, String)> {
        if input.is_null() { return Err("Missing original".into()); }
        let path = CStr::from_ptr(input).to_str().map_err(err)?.to_owned();
        if path.len() > 16384 { return Err("Original path too long".into()); }
        editor_worker(move || {
            let capture = capture_original(Path::new(&path))?;
            let digest = capture.digest.clone();
            Ok((register_capture(capture)?, digest))
        })
    }).unwrap_or_else(|_| Err("Original capture failed".into()));
    let json = match result {
        Ok((id, digest)) => serde_json::json!({"ok":true,"capture_id":id,"sha256":digest}),
        Err(error) => serde_json::json!({"ok":false,"error":error}),
    };
    CString::new(json.to_string()).unwrap().into_raw()
}
/// # Safety
/// request must point to a valid NUL-terminated UTF-8 JSON string.
#[no_mangle]
pub unsafe extern "C" fn al_ipa_editor_run(request: *const c_char) -> *mut c_char {
    editor_run_with_progress(request, None)
}
/// Callback and context remain valid until this synchronous call returns.
/// A zero callback return cancels safely at the next signed-bundle boundary.
#[no_mangle]
pub unsafe extern "C" fn al_ipa_editor_run_progress(
    request: *const c_char,
    callback: crate::signing_progress::Callback,
    context: *mut std::ffi::c_void,
) -> *mut c_char {
    editor_run_with_progress(request, Some(crate::signing_progress::Sink { callback, context: context as usize }))
}
unsafe fn editor_run_with_progress(request: *const c_char, sink: Option<crate::signing_progress::Sink>) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if request.is_null() { return Err("Missing request".into()); }
        let text = CStr::from_ptr(request).to_str().map_err(err)?;
        if text.len() > 1024 * 1024 { return Err("Request too large".into()); }
        // Own all input before crossing threads. No borrowed C pointer escapes.
        let owned = text.to_owned();
        editor_worker(move || crate::signing_progress::scope(sink, || run(serde_json::from_str(&owned).map_err(err)?)))
    }).unwrap_or_else(|_| Err("تعذّر قراءة طلب التوقيع.".into()));
    let json = match result {
        Ok(status) => serde_json::json!({"ok":true,"profile_verification":status.profile_verification,"warnings":status.warnings,"device_authorization":status.device_authorization}),
        Err(e) => serde_json::json!({"ok":false,"error":e}),
    };
    CString::new(json.to_string()).unwrap().into_raw()
}
#[cfg(test)]
mod tests {
    #[test]
    fn capture_source_nofollow_regular_and_bound() {
        use std::os::unix::fs::symlink;
        let t = tempfile::tempdir().unwrap();
        let src = t.path().join("src"); fs::write(&src, b"abc").unwrap();
        assert_eq!(capture_original(&src).unwrap().digest, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        let link = t.path().join("link"); symlink(&src, &link).unwrap();
        assert!(capture_original(&link).is_err()); assert!(capture_original(t.path()).is_err());
        let huge = t.path().join("huge"); File::create(&huge).unwrap().set_len(IPA_TOTAL_LIMIT + 1).unwrap();
        assert!(capture_original(&huge).is_err());
        let fifo = CString::new(t.path().join("fifo").to_str().unwrap()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
        assert!(capture_original(Path::new(fifo.to_str().unwrap())).is_err());
    }
    #[cfg(target_vendor = "apple")]
    #[test]
    fn capture_apple_descriptor_clone_same_inode_write_isolation() {
        let t = tempfile::tempdir().unwrap(); let src = t.path().join("src");
        fs::write(&src, b"original clone bytes").unwrap();
        let source = open_original(&src).unwrap();
        let mut clone = clone_original(&source).unwrap().expect("Apple CI requires descriptor clone proof");
        fs::write(&src, b"same inode mutation!").unwrap();
        let mut bytes = Vec::new(); clone.read_to_end(&mut bytes).unwrap();
        assert_eq!(bytes, b"original clone bytes");
        assert_eq!(fs::read_dir(t.path()).unwrap().count(), 1, "no named snapshot leaked");
    }
    #[test]
    fn capture_same_inode_write_and_path_swap_are_isolated() {
        let t = tempfile::tempdir().unwrap(); let src = t.path().join("src");
        fs::write(&src, b"immutable original").unwrap();
        let mut cap = capture_original(&src).unwrap();
        // Retain same inode, not just replacement. Apple must exercise the COW FD clone.
        fs::write(&src, b"modified original!").unwrap();
        fs::rename(&src, t.path().join("renamed")).unwrap(); fs::write(&src, b"replacement").unwrap();
        let mut bytes = Vec::new(); cap.snapshot.read_to_end(&mut bytes).unwrap();
        assert_eq!(bytes, b"immutable original");
        assert_eq!(cap.digest, hex::encode(Sha256::digest(&bytes)));
    }
    #[test]
    fn capture_forced_stream_fallback_isolation_and_crc_extraction() {
        let t = tempfile::tempdir().unwrap();
        let src = t.path().join("src");
        fs::write(&src, include_bytes!("../tests/fixtures/incoming/SignedFixture.ipa")).unwrap();
        let cap = capture_original_mode(&src, false).unwrap();
        let digest = cap.digest.clone();
        fs::write(&src, b"same inode replacement").unwrap();
        fs::remove_file(&src).unwrap();
        let dest = t.path().join("stage");
        extract_captured(cap, &dest, &digest).unwrap();
        assert!(dest.join("Payload/Fixture.app/Info.plist").is_file());
        release_repack(&dest).unwrap();
    }
    #[test]
    fn buffered_capture_rejects_crc_corruption() {
        let t = tempfile::tempdir().unwrap(); let src = t.path().join("src");
        let mut bytes = include_bytes!("../tests/fixtures/incoming/SignedFixture.ipa").to_vec();
        // Alter stored CRC in both local and central records. Parsing remains
        // possible, but EOF extraction must detect the wrong payload CRC.
        let local = bytes.windows(4).position(|v| v == b"PK\x03\x04").unwrap();
        let central = bytes.windows(4).position(|v| v == b"PK\x01\x02").unwrap();
        bytes[local + 14] ^= 1; bytes[central + 16] ^= 1;
        fs::write(&src, bytes).unwrap();
        let cap = capture_original(&src).unwrap(); let digest = cap.digest.clone();
        let dest = t.path().join("stage");
        assert!(extract_captured(cap, &dest, &digest).is_err());
        assert!(!dest.exists());
    }
    #[test]
    fn capture_one_use_capability_and_expiry() {
        let t = tempfile::tempdir().unwrap(); let src = t.path().join("src"); fs::write(&src, b"abc").unwrap();
        let id = register_capture(capture_original(&src).unwrap()).unwrap();
        assert!(consume_capture("caller invented capability").is_err());
        assert_eq!(consume_capture(&id).unwrap().digest, hex::encode(Sha256::digest(b"abc")));
        assert!(consume_capture(&id).is_err());
        let mut cap = capture_original(&src).unwrap(); cap.created = Instant::now() - Duration::from_secs(121);
        let expired = register_capture(cap).unwrap(); assert!(consume_capture(&expired).is_err());
    }
    #[test]
    fn capture_mismatch_has_no_stage_and_consumes_handle() {
        let t = tempfile::tempdir().unwrap(); let src = t.path().join("src");
        fs::write(&src, include_bytes!("../tests/fixtures/incoming/SignedFixture.ipa")).unwrap();
        let cap = capture_original(&src).unwrap(); let id = register_capture(cap).unwrap();
        let dest = t.path().join("stage");
        assert!(extract_captured(consume_capture(&id).unwrap(), &dest, &"0".repeat(64)).is_err());
        assert!(!dest.exists()); assert!(consume_capture(&id).is_err());
    }
    #[test]
    fn capture_extract_uses_held_fd_not_source_path() {
        let t = tempfile::tempdir().unwrap(); let src = t.path().join("src");
        fs::write(&src, include_bytes!("../tests/fixtures/incoming/SignedFixture.ipa")).unwrap();
        let cap = capture_original(&src).unwrap(); let digest = cap.digest.clone();
        fs::write(&src, b"untrusted replacement").unwrap();
        let dest = t.path().join("stage"); extract_captured(cap, &dest, &digest).unwrap();
        assert!(dest.join("Payload/Fixture.app/Info.plist").is_file()); release_repack(&dest).unwrap();
    }
    #[test]
    fn extract_concurrent_independent_children_and_cleanup_after_use() {
        let root = std::env::temp_dir().join(format!("extract-conc-{}",std::process::id()));
        let _=fs::remove_dir_all(&root);fs::create_dir_all(&root).unwrap();
        let ipa=root.join("F.ipa");
        fs::write(&ipa,include_bytes!("../tests/fixtures/incoming/SignedFixture.ipa")).unwrap();
        let hs:Vec<_>=(0..4).map(|i|{let ipa=ipa.clone();let d=root.join(format!("op-{i}")).join("payload");
            std::thread::spawn(move||{fs::create_dir_all(d.parent().unwrap()).unwrap();extract_zip(&ipa,&d).unwrap();
                // consumer reads the app AFTER extraction, before cleanup
                assert!(d.join("Payload/Fixture.app").is_dir());
                fs::remove_dir_all(d.parent().unwrap()).unwrap();d.exists()})}).collect();
        for h in hs{assert!(!h.join().unwrap());}
        let _=fs::remove_dir_all(&root);
    }
    #[test]
    fn extract_requires_nonexistent_child_of_owned_parent() {
        let root = std::env::temp_dir().join(format!("extract-owned-{}",std::process::id()));
        let _=fs::remove_dir_all(&root);fs::create_dir_all(&root).unwrap();
        let ipa=root.join("F.ipa");
        fs::write(&ipa,include_bytes!("../tests/fixtures/incoming/SignedFixture.ipa")).unwrap();
        // Pre-created destination (the 1.3.111 bug) is rejected.
        assert_eq!(extract_zip(&ipa,&root).unwrap_err(), "Extraction destination must not exist");
        // Two independent nonexistent children of the same owned parent succeed.
        let a=root.join("payload-a");let b=root.join("payload-b");
        extract_zip(&ipa,&a).unwrap();extract_zip(&ipa,&b).unwrap();
        assert!(a.join("Payload/Fixture.app").is_dir()&&b.join("Payload/Fixture.app").is_dir());
        let _=fs::remove_dir_all(&root);
    }
    use super::*;

    #[test]
    fn incoming_real_ipa_fixture_preview_is_read_only() {
        let root = std::env::temp_dir().join(format!("incoming-ipa-test-{}",std::process::id()));
        let _=fs::remove_dir_all(&root);fs::create_dir_all(&root).unwrap();
        let ipa=root.join("Fixture.ipa");
        let fixture=include_bytes!("../tests/fixtures/incoming/SignedFixture.ipa");
        fs::write(&ipa,fixture).unwrap();
        let out=root.join("extracted");extract_zip(&ipa,&out).unwrap();
        let json=root.join("preview.json");
        crate::personal_sign::incoming_ipa::inspect(&out.join("Payload/Fixture.app"),&json).unwrap();
        let data:serde_json::Value=serde_json::from_slice(&fs::read(json).unwrap()).unwrap();
        assert_eq!(data["signaturePresent"],true);
        assert!(data["embeddedProfile"]["entitlements"].is_array());
        assert_eq!(fs::read(ipa).unwrap(),fixture);
        fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn dependencies_lists_dylib_loads_and_rejects_malformed() {
        let c1 = dylib_command(0xc, "@rpath/Foo.framework/Foo", None).unwrap();
        let c2 = dylib_command(0x80000018, "/usr/lib/libz.1.dylib", None).unwrap();
        let mut d = vec![0u8; 4096];
        d[0..4].copy_from_slice(&0xfeedfacfu32.to_le_bytes());
        d[4..8].copy_from_slice(&0x0100000cu32.to_le_bytes());
        d[12..16].copy_from_slice(&2u32.to_le_bytes());
        d[16..20].copy_from_slice(&2u32.to_le_bytes());
        d[20..24].copy_from_slice(&((c1.len() + c2.len()) as u32).to_le_bytes());
        d[32..32 + c1.len()].copy_from_slice(&c1);
        d[32 + c1.len()..32 + c1.len() + c2.len()].copy_from_slice(&c2);
        let dir = std::env::temp_dir().join(format!("mirsa-deps-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let p = dir.join("main");
        fs::write(&p, &d).unwrap();
        assert_eq!(dependencies(&p).unwrap(), vec!["@rpath/Foo.framework/Foo", "/usr/lib/libz.1.dylib"]);
        // truncated table and garbage fail closed
        d[20..24].copy_from_slice(&0xffffffu32.to_le_bytes());
        fs::write(&p, &d).unwrap();
        assert!(dependencies(&p).is_err());
        fs::write(&p, b"garbage-garbage-garbage-garbage-garbage").unwrap();
        assert!(dependencies(&p).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn dependencies_all_lists_every_macho_once() {
        // Patch #73 (S-4): one walk, one read per Mach-O, one JSON map.
        let c1 = dylib_command(0xc, "@rpath/Foo.framework/Foo", None).unwrap();
        let mut d = vec![0u8; 4096];
        d[0..4].copy_from_slice(&0xfeedfacfu32.to_le_bytes());
        d[4..8].copy_from_slice(&0x0100000cu32.to_le_bytes());
        d[12..16].copy_from_slice(&2u32.to_le_bytes());
        d[16..20].copy_from_slice(&1u32.to_le_bytes());
        d[20..24].copy_from_slice(&(c1.len() as u32).to_le_bytes());
        d[32..32 + c1.len()].copy_from_slice(&c1);
        let dir = std::env::temp_dir().join(format!("mirsa-deps-all-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("Frameworks/Foo.framework")).unwrap();
        fs::write(dir.join("Main"), &d).unwrap();
        fs::write(dir.join("Frameworks/Foo.framework/Foo"), &d).unwrap();
        fs::write(dir.join("Info.plist"), b"not a mach-o").unwrap();
        let map = dependencies_all(&dir).unwrap();
        assert_eq!(map.len(), 2);
        assert_eq!(map["Main"], vec!["@rpath/Foo.framework/Foo"]);
        assert_eq!(map["Frameworks/Foo.framework/Foo"], vec!["@rpath/Foo.framework/Foo"]);
        // A malformed Mach-O fails the whole call, like the per-file call did.
        fs::write(dir.join("Main"), b"garbage-garbage-garbage-garbage-garbage").unwrap();
        // 4-byte magic no longer matches, so the file is skipped, not failed.
        assert_eq!(dependencies_all(&dir).unwrap().len(), 1);
        let mut bad = d.clone();
        bad[20..24].copy_from_slice(&0xffffffu32.to_le_bytes());
        fs::write(dir.join("Frameworks/Foo.framework/Foo"), &bad).unwrap();
        assert!(dependencies_all(&dir).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
    fn ffi_json(request: serde_json::Value) -> serde_json::Value {
        let request = CString::new(request.to_string()).unwrap();
        let ptr = unsafe { al_ipa_editor_run(request.as_ptr()) };
        assert!(!ptr.is_null());
        let owned = unsafe { CString::from_raw(ptr) };
        serde_json::from_slice(owned.as_bytes()).unwrap()
    }
    #[test]
    fn ffi_worker_panic_becomes_arabic_json() {
        let result = ffi_json(serde_json::json!({"operation":"__test_worker_panic","input":""}));
        assert_eq!(result["ok"], false);
        assert!(result["error"].as_str().unwrap().contains("عامل التوقيع"));
    }
    #[test]
    fn ffi_signing_from_small_stack_reaches_real_pairing_parser() {
        use base64::Engine;
        use isideload_p12_keystore::{KeyStore,KeyStoreEntry,Pkcs12ImportPolicy};
        let store = KeyStore::from_pkcs12(include_bytes!("../tests/p12-fixtures/modern.p12"), "mirsa-test", Pkcs12ImportPolicy::Raw).unwrap();
        let key = store.entries().find_map(|(_, e)| if let KeyStoreEntry::PrivateKeyChain(c) = e { Some(c.key().as_der().to_vec()) } else { None }).unwrap();
        let dir = std::env::temp_dir().join(format!("mirsa-small-stack-{}",std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let pairing = dir.join("pairing.plist");
        // Structurally valid plist, deliberately missing required pairing keys.
        // Reaches both production PairingFile parsers and fails before networking.
        fs::write(&pairing, b"<?xml version=\"1.0\"?><plist version=\"1.0\"><dict/></plist>").unwrap();
        let b64 = base64::engine::general_purpose::STANDARD;
        let request = serde_json::json!({"operation":"personal_sign","input":dir.to_str().unwrap(),"private_key":b64.encode(key),"certificate":b64.encode(include_bytes!("../tests/p12-fixtures/leaf.der")),"pairing_path":pairing.to_str().unwrap()});
        let result = std::thread::Builder::new().stack_size(544 * 1024).spawn(move || {
            // Also proves the FFI worker leaves an already entered runtime.
            let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
            rt.block_on(async { ffi_json(request) })
        }).unwrap().join().unwrap();
        assert_eq!(result["ok"], false);
        assert!(result["error"].as_str().unwrap().contains("MIRSA_CONNECTION|pairing|pairing_rejected|"), "{result}");
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn production_worker_has_separate_large_stack() {
        let caller = std::thread::current().id();
        let id = editor_worker(move || {
            assert_eq!(std::thread::current().name(), Some("mirsa-editor"));
            // Touch a frame larger than the observed cooperative stack.
            #[inline(never)]
            fn touch() -> usize {
                let mut frame = [0u8; 1024 * 1024];
                for (i, byte) in frame.iter_mut().enumerate() { *byte = (i % 251) as u8; }
                std::hint::black_box(&frame)[700_000] as usize
            }
            assert!(touch() > 0);
            Ok(std::thread::current().id())
        }).unwrap();
        assert_ne!(caller, id);
    }
    #[test]
    fn ffi_invalid_requests_return_error_json() {
        unsafe fn response(request: *const c_char) -> serde_json::Value {
            let ptr = al_ipa_editor_run(request);
            assert!(!ptr.is_null());
            let owned = CString::from_raw(ptr);
            serde_json::from_slice(owned.as_bytes()).unwrap()
        }
        assert_eq!(unsafe { response(std::ptr::null()) }["ok"], false);
        for text in ["{", "null", "{}", r#"{"operation":"personal_sign","input":"/nonexistent/mirsa-test-app"}"#] {
            let request = CString::new(text).unwrap();
            let result = unsafe { response(request.as_ptr()) };
            assert_eq!(result["ok"], false);
            assert!(result["error"].as_str().is_some());
        }
    }
    fn fixture() -> Vec<u8> {
        let mut d = vec![0u8; 4096];
        put32(&mut d, 0, 0xfeedfacf);
        put32(&mut d, 4, 0x0100000c);
        put32(&mut d, 12, 2);
        put32(&mut d, 16, 1);
        put32(&mut d, 20, 152);
        put32(&mut d, 32, 0x19);
        put32(&mut d, 36, 152);
        d[40..46].copy_from_slice(b"__TEXT");
        d[80..88].copy_from_slice(&4096u64.to_le_bytes());
        put32(&mut d, 96, 1);
        d[144..152].copy_from_slice(&16u64.to_le_bytes());
        put32(&mut d, 152, 1024);
        d
    }
    #[test]
    fn inject_copies_and_connects_real_dylib() {
        let root = super::integration_tests::temporary();
        let app = root.join("App.app");
        fs::create_dir(&app).unwrap();
        fs::write(app.join("Main"), fixture()).unwrap();
        let mut dylib = fixture();
        put32(&mut dylib, 12, 6);
        fs::write(root.join("Tweak.dylib"), dylib).unwrap();
        inject(
            &app,
            "Main",
            &[root.join("Tweak.dylib").to_string_lossy().to_string()],
            false,
        )
        .unwrap();
        let out = macho(fs::read(app.join("Main")).unwrap(), false).unwrap();
        assert!(out
            .commands
            .iter()
            .any(|c| c.kind == 0xc
                && c.name.as_deref() == Some("@loader_path/Frameworks/Tweak.dylib")));
        assert!(app.join("Frameworks/Tweak.dylib").is_file());
        fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn encrypted_validation_and_fat_bounds() {
        assert!(unencrypted(&fixture()).is_ok());
        let mut d = fixture();
        put32(&mut d, 16, 2);
        put32(&mut d, 20, 176);
        put32(&mut d, 184, 0x2c);
        put32(&mut d, 188, 24);
        put32(&mut d, 200, 1);
        assert!(unencrypted(&d).is_err());
        let mut fat = vec![0; 4096];
        fat[..4].copy_from_slice(&0xcafebabeu32.to_be_bytes());
        fat[4..8].copy_from_slice(&1u32.to_be_bytes());
        fat[16..20].copy_from_slice(&4000u32.to_be_bytes());
        fat[20..24].copy_from_slice(&4096u32.to_be_bytes());
        assert!(unencrypted(&fat).is_err());
    }
    #[test]
    fn linkedit_overlap_rejected() {
        let mut d = fixture();
        put32(&mut d, 16, 2);
        put32(&mut d, 20, 168);
        put32(&mut d, 184, 0x26);
        put32(&mut d, 188, 16);
        put32(&mut d, 192, 50);
        put32(&mut d, 196, 10);
        assert!(macho(d, false).is_err());
    }
    #[test]
    fn rejects_paths() {
        for p in ["../bad", "/absolute", "a/../../b", "C:/bad", "a\\b", "x\0z"] {
            assert!(relative(p).is_err(), "{p}");
        }
        assert_eq!(relative("./a/b").unwrap(), PathBuf::from("a/b"));
    }
    #[test]
    fn genuine_load_command() {
        let m = macho(fixture(), false).unwrap();
        let mut cs = m
            .commands
            .iter()
            .map(|c| c.data.clone())
            .collect::<Vec<_>>();
        cs.push(dylib_command(0xc, "@loader_path/Frameworks/Test.dylib", None).unwrap());
        let out = write_commands(m, cs).unwrap();
        let parsed = macho(out, false).unwrap();
        assert_eq!(parsed.commands.len(), 2);
        assert_eq!(parsed.commands[1].kind, 0xc);
        assert_eq!(
            parsed.commands[1].name.as_deref(),
            Some("@loader_path/Frameworks/Test.dylib")
        );
    }
    #[test]
    fn rejects_bad_macho() {
        for len in 0..190 {
            assert!(macho(fixture()[..len].to_vec(), false).is_err());
        }
        let mut d = fixture();
        put32(&mut d, 36, 8);
        assert!(macho(d, false).is_err());
        let mut d = fixture();
        put32(&mut d, 16, u32::MAX);
        assert!(macho(d, false).is_err());
        let mut d = fixture();
        put32(&mut d, 152, 100);
        assert!(macho(d, false).is_err());
        let mut d = fixture();
        put32(&mut d, 8, 2);
        assert!(macho(d, false).is_err());
    }
    #[test]
    fn refuses_encrypted() {
        let mut d = fixture();
        put32(&mut d, 16, 2);
        put32(&mut d, 20, 176);
        put32(&mut d, 184, 0x2c);
        put32(&mut d, 188, 24);
        put32(&mut d, 200, 1);
        assert!(macho(d, false).unwrap_err_string().contains("Encrypted"));
    }
    trait ErrorString {
        fn unwrap_err_string(self) -> String;
    }
    impl ErrorString for Result<Mach> {
        fn unwrap_err_string(self) -> String {
            match self {
                Err(e) => e,
                Ok(_) => panic!("expected error"),
            }
        }
    }
    #[test]
    fn refuses_nonzero_padding() {
        let mut d = fixture();
        d[190] = 1;
        let m = macho(d, false).unwrap();
        let mut c = m
            .commands
            .iter()
            .map(|c| c.data.clone())
            .collect::<Vec<_>>();
        c.push(dylib_command(0xc, "@loader_path/Test.dylib", None).unwrap());
        assert!(write_commands(m, c).is_err());
    }
}

#[cfg(test)]
mod integration_tests {
    use super::*;
    use std::io::Write;
    pub(super) fn temporary() -> PathBuf {
        let p = std::env::temp_dir().join(format!(
            "mirsa-editor-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir(&p).unwrap();
        p
    }
    fn zip_file(path: &Path, names: &[(&str, &[u8])]) {
        let mut z = ZipWriter::new(File::create(path).unwrap());
        for (name, data) in names {
            z.start_file(*name, SimpleFileOptions::default()).unwrap();
            z.write_all(data).unwrap();
        }
        z.finish().unwrap();
    }
    fn tar_data(name: &str) -> Vec<u8> {
        let mut t = tar::Builder::new(Vec::new());
        let mut h = tar::Header::new_gnu();
        h.set_size(4);
        h.set_mode(0o755);
        h.set_cksum();
        t.append_data(&mut h, name, Cursor::new(b"test")).unwrap();
        t.into_inner().unwrap()
    }
    fn ar_data(name: &str, data: &[u8]) -> Vec<u8> {
        let mut ar = b"!<arch>\n".to_vec();
        let h = format!(
            "{:<16}{:<12}{:<6}{:<6}{:<8}{:<10}`\n",
            name,
            0,
            0,
            0,
            "100644",
            data.len()
        );
        assert_eq!(h.len(), 60);
        ar.extend(h.as_bytes());
        ar.extend(data);
        if data.len() % 2 != 0 {
            ar.push(b'\n');
        }
        ar
    }

    static RAW_TEST_LOCK: Mutex<()> = Mutex::new(());
    fn source_sha(path: &Path) -> String { hex::encode(Sha256::digest(fs::read(path).unwrap())) }
    fn raw_fixture(t: &Path) -> PathBuf {
        let ipa = t.join("source.ipa");
        let data: Vec<u8> = (0..65536).map(|i| ((i * 31 + i / 251) % 251) as u8).collect();
        zip_file(&ipa, &[("Payload/Test.app/keep", &data), ("Payload/Test.app/edit", b"before"),
            ("Payload/Test.app/delete", b"remove"), ("Payload/Test.app/rename", b"rename"), ("Payload/Test.app/empty", b"")]);
        ipa
    }
    fn compressed_payload(path: &Path, name: &str) -> (Vec<u8>, u32, u64, zip::CompressionMethod, u32) {
        let mut zip = ZipArchive::new(File::open(path).unwrap()).unwrap();
        let entry = zip.by_name(name).unwrap();
        let (offset, size, crc, length, method, mode) = (entry.data_start(), entry.compressed_size(),
            entry.crc32(), entry.size(), entry.compression(), entry.unix_mode().unwrap_or(0) & 0o777);
        let mut source = File::open(path).unwrap();
        source.seek(SeekFrom::Start(offset)).unwrap();
        let mut payload = vec![0; size as usize];
        source.read_exact(&mut payload).unwrap();
        (payload, crc, length, method, mode)
    }
    #[test]
    fn rawcopy_unchanged_payload_crc_sizes_and_current_mode_exact() {
        let _lock = RAW_TEST_LOCK.lock().unwrap();
        let t = temporary(); let ipa = raw_fixture(&t); let root = t.join("x");
        extract_for_repack(&ipa, &root, &source_sha(&ipa)).unwrap();
        #[cfg(unix)] { use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(root.join("Payload/Test.app/keep"), fs::Permissions::from_mode(0o755)).unwrap(); }
        let out = t.join("out.ipa"); pack(&root, &out, 0).unwrap();
        let before = compressed_payload(&ipa, "Payload/Test.app/keep");
        let after = compressed_payload(&out, "Payload/Test.app/keep");
        assert_eq!((&before.0, before.1, before.2, before.3), (&after.0, after.1, after.2, after.3));
        assert_eq!(after.3, zip::CompressionMethod::Deflated);
        #[cfg(unix)] assert_eq!(after.4, 0o755);
        assert_eq!(compressed_payload(&out, "Payload/Test.app/empty").2, 0);
        extract_zip(&out, &t.join("verify")).unwrap();
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rawcopy_same_size_edits_new_deleted_renamed_and_localized_resources() {
        let _lock = RAW_TEST_LOCK.lock().unwrap();
        let t = temporary(); let ipa = raw_fixture(&t); let root = t.join("x");
        extract_for_repack(&ipa, &root, &source_sha(&ipa)).unwrap();
        let app = root.join("Payload/Test.app");
        fs::write(app.join("edit"), b"AFTER!").unwrap();
        fs::remove_file(app.join("delete")).unwrap();
        fs::rename(app.join("rename"), app.join("renamed")).unwrap();
        fs::create_dir(app.join("ar.lproj")).unwrap();
        fs::write(app.join("ar.lproj/Localizable.strings"), b"localized").unwrap();
        fs::create_dir(app.join("Frameworks")).unwrap();
        fs::write(app.join("Frameworks/Injected.dylib"), b"injected").unwrap();
        let out = t.join("out.ipa"); pack(&root, &out, 0).unwrap();
        let mut zip = ZipArchive::new(File::open(&out).unwrap()).unwrap();
        assert!(zip.by_name("Payload/Test.app/delete").is_err());
        assert!(zip.by_name("Payload/Test.app/rename").is_err());
        for (name, expected) in [("edit", &b"AFTER!"[..]), ("renamed", &b"rename"[..]),
            ("ar.lproj/Localizable.strings", &b"localized"[..]), ("Frameworks/Injected.dylib", &b"injected"[..])] {
            let mut entry = zip.by_name(&format!("Payload/Test.app/{name}")).unwrap();
            assert_eq!(entry.compression(), zip::CompressionMethod::Stored);
            let mut bytes = Vec::new(); entry.read_to_end(&mut bytes).unwrap(); assert_eq!(bytes, expected);
        }
        drop(zip); extract_zip(&out, &t.join("verify")).unwrap();
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rawcopy_source_path_mutation_cannot_change_private_snapshot() {
        let _lock = RAW_TEST_LOCK.lock().unwrap();
        let t = temporary(); let ipa = raw_fixture(&t); let original = compressed_payload(&ipa, "Payload/Test.app/keep");
        let root = t.join("x"); extract_for_repack(&ipa, &root, &source_sha(&ipa)).unwrap();
        fs::write(&ipa, b"replaced original path").unwrap();
        let out = t.join("out.ipa"); pack(&root, &out, 0).unwrap();
        let after = compressed_payload(&out, "Payload/Test.app/keep");
        assert_eq!((original.0, original.1, original.2, original.3), (after.0, after.1, after.2, after.3));
        extract_zip(&out, &t.join("verify")).unwrap(); fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rawcopy_source_sha_mismatch_never_creates_tree_or_receipt() {
        let _lock = RAW_TEST_LOCK.lock().unwrap();
        let t = temporary(); let ipa = raw_fixture(&t); let root = t.join("x");
        for sha in ["0".repeat(64), "".into(), "z".repeat(64)] {
            assert!(extract_for_repack(&ipa, &root, &sha).is_err()); assert!(!root.exists());
        }
        fs::create_dir_all(root.join("Payload/Test.app")).unwrap();
        fs::write(root.join("Payload/Test.app/keep"), b"safe fallback").unwrap();
        assert!(take_repack(&root).unwrap().is_none());
        pack(&root, &t.join("fallback.ipa"), 0).unwrap();
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rawcopy_corrupt_crc_and_zero_byte_crc_cleanup_without_receipt() {
        let _lock = RAW_TEST_LOCK.lock().unwrap();
        let t = temporary();
        for empty in [false, true] {
            let ipa = t.join("bad.ipa");
            let mut zip = ZipWriter::new(File::create(&ipa).unwrap());
            zip.start_file("Payload/Test.app/Test", SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored)).unwrap();
            if !empty { zip.write_all(b"data").unwrap(); } zip.finish().unwrap();
            let mut bytes = fs::read(&ipa).unwrap();
            // Corrupt the central-directory CRC even for a zero-length entry.
            let central = bytes.windows(4).position(|s| s == b"PK\x01\x02").unwrap();
            bytes[central + 16] ^= 1; fs::write(&ipa, bytes).unwrap();
            let root = t.join("x");
            assert!(extract_for_repack(&ipa, &root, &source_sha(&ipa)).is_err());
            assert!(!root.exists());
        }
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rawcopy_explicit_standard_maximum_disable_reuse_and_consume_receipt() {
        let _lock = RAW_TEST_LOCK.lock().unwrap();
        let t = temporary(); let original = raw_fixture(&t);
        let source_root = t.join("source-tree"); extract_zip(&original, &source_root).unwrap();
        let ipa = t.join("stored-source.ipa"); pack(&source_root, &ipa, 0).unwrap();
        assert_eq!(compressed_payload(&ipa, "Payload/Test.app/keep").3, zip::CompressionMethod::Stored);
        for level in [6, 9] {
            let root = t.join(format!("x{level}")); extract_for_repack(&ipa, &root, &source_sha(&ipa)).unwrap();
            let out = t.join(format!("out{level}.ipa")); pack(&root, &out, level).unwrap();
            assert!(take_repack(&root).unwrap().is_none());
            for name in ["keep", "empty", "edit"] {
                assert_eq!(compressed_payload(&out, &format!("Payload/Test.app/{name}")).3, zip::CompressionMethod::Deflated);
            }
            extract_zip(&out, &t.join(format!("verify{level}"))).unwrap();
        }
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rawcopy_receipt_single_use_canonical_root_isolation_release_and_eviction() {
        let _lock = RAW_TEST_LOCK.lock().unwrap();
        let t = temporary(); let ipa = raw_fixture(&t);
        for i in 0..5 { extract_for_repack(&ipa, &t.join(format!("x{i}")), &source_sha(&ipa)).unwrap(); }
        assert!(take_repack(&t.join("x0")).unwrap().is_none());
        let root = t.join("x4");
        release_repack(&root).unwrap(); assert!(take_repack(&root).unwrap().is_none());
        let root = t.join("x3"); let out = t.join("out.ipa"); pack(&root, &out, 0).unwrap();
        assert!(take_repack(&root).unwrap().is_none());
        let out = t.join("second.ipa"); pack(&root, &out, 0).unwrap();
        assert_eq!(compressed_payload(&out, "Payload/Test.app/keep").3, zip::CompressionMethod::Stored);
        fs::create_dir_all(t.join("other/Payload/Test.app")).unwrap();
        fs::write(t.join("other/Payload/Test.app/keep"), b"other tree").unwrap();
        pack(&t.join("other"), &t.join("other.ipa"), 0).unwrap();
        assert_eq!(compressed_payload(&t.join("other.ipa"), "Payload/Test.app/keep").3, zip::CompressionMethod::Stored);
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rawcopy_validated_extraction_rejects_traversal_case_duplicates_symlink_bomb() {
        let _lock = RAW_TEST_LOCK.lock().unwrap();
        let t = temporary();
        for kind in 0..6 {
            let ipa = t.join(format!("bad{kind}.ipa"));
            match kind {
                0 => zip_file(&ipa, &[("../escape", b"bad")]),
                1 => zip_file(&ipa, &[("Payload/Test.app/A/file", b"a"), ("Payload/Test.app/a/other", b"b")]),
                2 => {
                    zip_file(&ipa, &[("Payload/Test.app/first", b"a"), ("Payload/Test.app/other", b"b")]);
                    let bytes = fs::read(&ipa).unwrap();
                    let bytes = bytes.windows(5).enumerate().filter(|(_, s)| *s == b"other").map(|(i,_)| i).collect::<Vec<_>>()
                        .into_iter().fold(bytes, |mut bytes, i| { bytes[i..i+5].copy_from_slice(b"first"); bytes });
                    fs::write(&ipa, bytes).unwrap();
                },
                3 => {
                    let mut zip = ZipWriter::new(File::create(&ipa).unwrap());
                    zip.add_symlink("Payload/Test.app/link", "/etc/passwd", SimpleFileOptions::default()).unwrap();
                    zip.finish().unwrap();
                },
                4 => {
                    let mut zip = ZipWriter::new(File::create(&ipa).unwrap());
                    zip.start_file("Payload/Test.app/bomb", SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated).compression_level(Some(9))).unwrap();
                    zip.write_all(&vec![0; 2 << 20]).unwrap(); zip.finish().unwrap();
                },
                _ => zip_file(&ipa, &[("Payload/Test.app/block", b"a"), ("Payload/Test.app/block/child", b"b")]),
            }
            let root = t.join(format!("x{kind}"));
            assert!(extract_for_repack(&ipa, &root, &source_sha(&ipa)).is_err(), "kind={kind}");
            assert!(!root.exists());
        }
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn archive_roundtrip_preserves_edits() {
        let t = temporary();
        let original = t.join("original.ipa");
        zip_file(
            &original,
            &[
                ("Payload/Test.app/Info.plist", b"original"),
                ("Payload/Test.app/Test", b"binary"),
            ],
        );
        let x = t.join("x");
        extract_zip(&original, &x).unwrap();
        fs::write(x.join("Payload/Test.app/Info.plist"), b"edited").unwrap();
        let output = t.join("edited.ipa");
        pack(&x, &output, 6).unwrap();
        let y = t.join("y");
        extract_zip(&output, &y).unwrap();
        assert_eq!(
            fs::read(y.join("Payload/Test.app/Info.plist")).unwrap(),
            b"edited"
        );
        assert_eq!(
            fs::read(y.join("Payload/Test.app/Test")).unwrap(),
            b"binary"
        );
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn pack_store_opt_in_keeps_legacy_zero_deflated() {
        let t = temporary();
        let root = t.join("root");
        fs::create_dir_all(root.join("Payload/Test.app")).unwrap();
        fs::write(root.join("Payload/Test.app/Test"), b"signed binary and sealed resources").unwrap();
        for (store, name, method) in [(true, "store.ipa", zip::CompressionMethod::Stored),
                                     (false, "legacy.ipa", zip::CompressionMethod::Deflated)] {
            let out = t.join(name);
            let request: Request = serde_json::from_value(serde_json::json!({
                "operation": "pack", "input": root, "output": out,
                "compression_level": 0, "store_entries": store
            })).unwrap();
            run(request).unwrap();
            let mut archive = ZipArchive::new(File::open(&out).unwrap()).unwrap();
            let mut entry = archive.by_name("Payload/Test.app/Test").unwrap();
            assert_eq!(entry.compression(), method);
            let mut bytes = Vec::new();
            entry.read_to_end(&mut bytes).unwrap();
            assert_eq!(bytes, b"signed binary and sealed resources");
            drop(entry); drop(archive);
            extract_zip(&out, &t.join(name.to_owned()+".unpacked")).unwrap();
        }
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn stored_archive_crc_corruption_still_rejected_and_cleaned() {
        let t = temporary();
        let root = t.join("root");
        fs::create_dir_all(root.join("Payload/Test.app")).unwrap();
        fs::write(root.join("Payload/Test.app/Test"), b"signed binary and sealed resources").unwrap();
        let output = t.join("signed.ipa");
        pack(&root, &output, 0).unwrap();
        let mut archive = ZipArchive::new(File::open(&output).unwrap()).unwrap();
        let offset = archive.by_name("Payload/Test.app/Test").unwrap().data_start() as usize;
        drop(archive);
        let mut bytes = fs::read(&output).unwrap(); bytes[offset] ^= 1;
        fs::write(&output, bytes).unwrap();
        let dest = t.join("unpacked");
        assert!(extract_zip(&output, &dest).is_err());
        assert!(!dest.exists());
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn pack_invalid_compression_level_creates_no_output() {
        let t = temporary();
        for level in [-1, 10] {
            let out = t.join(format!("invalid{level}.ipa"));
            assert!(pack(&t, &out, level).is_err());
            assert!(!out.exists());
        }
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn pack_stores_large_media_and_deflates_text() {
        // #38: a 2 MiB incompressible .mp4 must be Stored (deflating it
        // buys nothing on a 4-6 GB tree), small text stays Deflated, and
        // the stored entry round-trips byte-for-byte.
        let t = temporary();
        let root = t.join("root");
        let app = root.join("Payload/Test.app");
        fs::create_dir_all(&app).unwrap();
        let mut state: u64 = 0x9E3779B97F4A7C15;
        let mut media = Vec::with_capacity(2 << 20);
        for _ in 0..(2 << 20) {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            media.push((state >> 32) as u8);
        }
        fs::write(app.join("clip.mp4"), &media).unwrap();
        fs::write(app.join("notes.txt"), b"hello world, hello world, hello world").unwrap();
        fs::write(app.join("small.png"), vec![0u8; 1024]).unwrap();
        let out = t.join("out.ipa");
        pack(&root, &out, 6).unwrap();
        let mut zip = ZipArchive::new(File::open(&out).unwrap()).unwrap();
        let mp4 = zip.by_name("Payload/Test.app/clip.mp4").unwrap();
        assert_eq!(mp4.compression(), zip::CompressionMethod::Stored);
        assert_eq!(mp4.size(), media.len() as u64);
        drop(mp4);
        let txt = zip.by_name("Payload/Test.app/notes.txt").unwrap();
        assert_eq!(txt.compression(), zip::CompressionMethod::Deflated);
        drop(txt);
        let png = zip.by_name("Payload/Test.app/small.png").unwrap();
        assert_eq!(png.compression(), zip::CompressionMethod::Deflated);
        drop(png);
        drop(zip);
        extract_zip(&out, &t.join("x")).unwrap();
        assert_eq!(
            fs::read(t.join("x/Payload/Test.app/clip.mp4")).unwrap(),
            media
        );
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rejects_zip_traversal_before_writes() {
        let t = temporary();
        let ipa = t.join("bad.ipa");
        zip_file(
            &ipa,
            &[("Payload/App.app/ok", b"hello"), ("../escaped", b"bad")],
        );
        let out = t.join("x");
        assert!(extract_zip(&ipa, &out).is_err());
        assert!(!out.exists());
        assert!(!t.join("escaped").exists());
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rejects_zip_case_collisions() {
        let t = temporary();
        let ipa = t.join("bad.ipa");
        zip_file(
            &ipa,
            &[
                ("Payload/App.app/Test", b"a"),
                ("Payload/App.app/test", b"b"),
            ],
        );
        assert!(extract_zip(&ipa, &t.join("x")).is_err());
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rejects_zip_symlink() {
        let t = temporary();
        let ipa = t.join("bad.ipa");
        let mut z = ZipWriter::new(File::create(&ipa).unwrap());
        z.add_symlink(
            "Payload/App.app/link",
            "../../../outside",
            SimpleFileOptions::default(),
        )
        .unwrap();
        z.finish().unwrap();
        assert!(extract_zip(&ipa, &t.join("x")).is_err());
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn rejects_extract_over_existing_destination() {
        let t = temporary();
        let ipa = t.join("ok.ipa");
        zip_file(&ipa, &[("a", b"a")]);
        let out = t.join("x");
        fs::create_dir(&out).unwrap();
        fs::write(out.join("keep"), b"keep").unwrap();
        assert!(extract_zip(&ipa, &out).is_err());
        assert_eq!(fs::read(out.join("keep")).unwrap(), b"keep");
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn deb_plain_and_gzip() {
        let t = temporary();
        let tar = tar_data("./Library/MobileSubstrate/DynamicLibraries/Test.dylib");
        let deb = t.join("test.deb");
        fs::write(&deb, ar_data("data.tar/", &tar)).unwrap();
        extract_deb(&deb, &t.join("plain")).unwrap();
        assert_eq!(
            fs::read(t.join("plain/Library/MobileSubstrate/DynamicLibraries/Test.dylib")).unwrap(),
            b"test"
        );
        let mut gzip = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
        gzip.write_all(&tar).unwrap();
        let gzip = gzip.finish().unwrap();
        fs::write(&deb, ar_data("data.tar.gz/", &gzip)).unwrap();
        extract_deb(&deb, &t.join("gzip")).unwrap();
        assert!(t
            .join("gzip/Library/MobileSubstrate/DynamicLibraries/Test.dylib")
            .is_file());
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn deb_special_and_truncated_rejected() {
        let t = temporary();
        let mut tar = tar::Builder::new(Vec::new());
        let mut h = tar::Header::new_gnu();
        h.set_mode(0o777);
        h.set_entry_type(tar::EntryType::Symlink);
        h.set_size(0);
        h.set_cksum();
        tar.append_link(&mut h, "a", "../../escaped").unwrap();
        let deb = t.join("bad.deb");
        fs::write(&deb, ar_data("data.tar/", &tar.into_inner().unwrap())).unwrap();
        // #51: escaping links are skipped, not errors (Feather drops them
        // too) — the package extracts, but nothing escapes the tree.
        assert!(extract_deb(&deb, &t.join("x")).is_ok());
        assert!(t.join("x").read_dir().unwrap().next().is_none());
        assert!(!t.join("x").join("a").exists());
        assert!(!t.parent().unwrap().join("escaped").exists());
        // Special files (fifo/device) are still rejected, and the
        // destination is removed on failure.
        let mut tar = tar::Builder::new(Vec::new());
        let mut h = tar::Header::new_gnu();
        h.set_mode(0o644);
        h.set_entry_type(tar::EntryType::Fifo);
        h.set_size(0);
        h.set_cksum();
        tar.append_data(&mut h, "pipe", std::io::empty()).unwrap();
        fs::write(&deb, ar_data("data.tar/", &tar.into_inner().unwrap())).unwrap();
        assert!(extract_deb(&deb, &t.join("y")).is_err());
        assert!(!t.join("y").exists());
        fs::write(&deb, b"!<arch>\ntruncated").unwrap();
        assert!(deb_data(&deb).is_err());
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn deb_duplicate_paths_and_scripts_are_data_only() {
        let t=temporary();let deb=t.join("test.deb");
        for names in [vec!["a/T.dylib","a/T.dylib"],vec!["a/T.dylib","A/t.dylib"],vec!["parent","parent/child"],vec!["A/x","a/y"]] {
            let mut archive=tar::Builder::new(Vec::new());
            for n in names {let mut h=tar::Header::new_gnu();h.set_size(4);h.set_mode(0o755);h.set_cksum();archive.append_data(&mut h,n,Cursor::new(b"test")).unwrap();}
            fs::write(&deb,ar_data("data.tar/",&archive.into_inner().unwrap())).unwrap();
            assert!(extract_deb(&deb,&t.join("out")).is_err());assert!(!t.join("out").exists());
        }
        let marker=t.join("NEVER_EXECUTED");let script=format!("#!/bin/sh\ntouch {}\n",marker.display());
        let mut archive=tar::Builder::new(Vec::new());let mut h=tar::Header::new_gnu();h.set_size(script.len() as u64);h.set_mode(0o755);h.set_cksum();archive.append_data(&mut h,"DEBIAN/postinst",Cursor::new(script.as_bytes())).unwrap();
        fs::write(&deb,ar_data("data.tar/",&archive.into_inner().unwrap())).unwrap();extract_deb(&deb,&t.join("out")).unwrap();assert!(!marker.exists());assert_eq!(fs::read_to_string(t.join("out/DEBIAN/postinst")).unwrap(),script);
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn deb_unsafe_names_and_oversized_entry_reject() {
        let t=temporary();let deb=t.join("test.deb");
        for name in ["../escape", "/absolute", "safe/../../escape"] {
            let mut archive=tar_data("safe");let bytes=name.as_bytes();archive[..100].fill(0);archive[..bytes.len()].copy_from_slice(bytes);archive[148..156].fill(b' ');let sum:u32=archive[..512].iter().map(|b|*b as u32).sum();archive[148..156].copy_from_slice(format!("{:06o}\0 ",sum).as_bytes());
            fs::write(&deb,ar_data("data.tar/",&archive)).unwrap();assert!(extract_deb(&deb,&t.join("out")).is_err());assert!(!t.join("out").exists());
        }
        let mut h=tar::Header::new_gnu();h.set_path("huge").unwrap();h.set_size(FILE_LIMIT+1);h.set_mode(0o644);h.set_cksum();let mut tar=h.as_bytes().to_vec();tar.extend([0u8;1024]);fs::write(&deb,ar_data("data.tar/",&tar)).unwrap();assert!(extract_deb(&deb,&t.join("out")).is_err());assert!(!t.join("out").exists());fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn missing_hook_runtime_is_explicit() {
        let t = temporary();
        let app = t.join("Test.app");
        fs::create_dir(&app).unwrap();
        let app = fs::canonicalize(app).unwrap();
        let binary = app.join("Frameworks/Tweak.dylib");
        let e = dependency_target(
            "/usr/lib/libsubstrate.dylib",
            &binary,
            &app,
            &BTreeMap::new(),
        )
        .unwrap_err();
        assert!(e.contains("Missing dependency"));
        assert!(!system_dependency("/usr/lib/libsubstrate.dylib"));
        assert!(!system_dependency(
            "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
        ));
        assert!(system_dependency("/usr/lib/libobjc.A.dylib"));
        // Swift runtime loads are OS-resolved; arbitrary @rpath code is not.
        assert!(system_dependency("@rpath/libswiftCore.dylib"));
        assert!(system_dependency("@rpath/libswift_Concurrency.dylib"));
        assert!(!system_dependency("@rpath/libswift.dylib"));
        assert!(!system_dependency("@rpath/libswiftCore.dylib/../Evil.dylib"));
        assert!(!system_dependency("@rpath/libswiftX/Evil.dylib"));
        assert!(!system_dependency("@rpath/Swift.framework/Swift"));
        assert!(!system_dependency("@rpath/libsubstrate.dylib"));
        assert!(!system_dependency("@loader_path/libswiftCore.dylib"));
        fs::remove_dir_all(t).unwrap();
    }
    #[test]
    fn dependency_paths_are_loader_relative() {
        assert_eq!(
            relative_loader(
                Path::new("/App/Frameworks/A.framework/A"),
                Path::new("/App/Frameworks/B.dylib")
            ),
            "@loader_path/../B.dylib"
        );
        assert_eq!(
            relative_loader(
                Path::new("/App/App"),
                Path::new("/App/Frameworks/A.framework/A")
            ),
            "@loader_path/Frameworks/A.framework/A"
        );
    }
    #[test]
    fn malformed_input_never_panics() {
        for len in 0..1024usize {
            let d: Vec<u8> = (0..len)
                .map(|i| ((i.wrapping_mul(137) + len) % 256) as u8)
                .collect();
            assert!(std::panic::catch_unwind(|| unencrypted(&d)).is_ok());
            assert!(std::panic::catch_unwind(|| macho(d, false)).is_ok());
        }
    }
}

#[cfg(test)]
mod fat_injection_tests {
    use super::*;
    #[test]
    fn oracle_fixture_direct_and_loadcontrol_universal_target() {
        let original=include_bytes!("../tests/fixtures/fat/OracleBuilder.dylib");
        assert!(dependencies_fixture(original).iter().any(|p|p.contains("CydiaSubstrate")));
        for loader in [false,true] {
            let root=integration_tests::temporary();
            let app=root.join("Fat.app");fs::create_dir(&app).unwrap();
            // Real compiled loader Mach-O as a safe file-backed MH_EXECUTE fixture.
            let mut main=include_bytes!("../../loader/MirsaLoader.dylib").to_vec();
            put32(&mut main,12,2);
            let mut e=main.clone();put32(&mut e,8,2);
            fs::write(app.join("Main"),fat_macho::tests::fat(&[e,main],true,true)).unwrap();
            let info=plist::Value::Dictionary([(String::from("CFBundleExecutable"),plist::Value::String("Main".into()))].into_iter().collect());
            info.to_file_xml(app.join("Info.plist")).unwrap();
            let source=root.join("Oracle.dylib");fs::write(&source,original).unwrap();
            let items:Vec<tweak_targets::Injection>=serde_json::from_value(serde_json::json!([{"id":"oracle","library":source,"target":"Main"}])).unwrap();
            tweak_targets::inject_plan(&app,&items,&[],loader,false).unwrap();
            assert!(app.join("Frameworks/CydiaSubstrate.framework/CydiaSubstrate").is_file());
            assert!(dependencies(&app.join("Frameworks/Oracle.dylib")).unwrap().iter().any(|s|s==hook_engine::DEPENDENCY));
            assert_eq!(fs::read(&source).unwrap(),original);
            // Restore a clean target before checking the standalone path.
            fs::remove_dir_all(app.join("Frameworks")).unwrap();
            let mut main=include_bytes!("../../loader/MirsaLoader.dylib").to_vec();put32(&mut main,12,2);
            fs::write(app.join("Main"),main).unwrap();
            // A universal, real compiled, standalone library proves the complete path.
            let generic=include_bytes!("../../loader/MirsaLoader.dylib").to_vec();
            let mut e=generic.clone();put32(&mut e,8,2);
            let standalone=fat_macho::tests::fat(&[e,generic],false,false);
            fs::write(&source,&standalone).unwrap();
            let items:Vec<tweak_targets::Injection>=serde_json::from_value(serde_json::json!([{"id":"oracle","library":source,"target":"Main"}])).unwrap();
            tweak_targets::inject_plan(&app,&items,&[],loader,false).unwrap();
            assert_eq!(fs::read(&source).unwrap(),standalone);
            let main=read_macho(&app.join("Main")).unwrap();
            assert_eq!(u32at(&main,0).unwrap(),0xfeedfacf);
            let deps=dependencies(&app.join("Main")).unwrap();
            assert!(deps.iter().any(|s|s.ends_with(if loader{"MirsaLoader.dylib"}else{"Oracle.dylib"})));
            let patched=app.join("Frameworks/Oracle.dylib");
            assert!(macho(read_macho(&patched).unwrap(),true).is_ok());
            assert_eq!(u32at(&read_macho(&patched).unwrap(),0).unwrap(),0xfeedfacf);
            fs::remove_dir_all(root).unwrap();
        }
    }
    #[test]
    fn inject_plan_in_place_injects_without_plan_or_backup_copies() {
        // Patch #76 (S-6): same injection as the transactional plan, but no
        // .mirsa-plan-* copy and no .mirsa-backup-* rename — the app is
        // injected in place, for the signing flow's disposable stage.
        let original=include_bytes!("../tests/fixtures/fat/OracleBuilder.dylib");
        let root=integration_tests::temporary();
        let app=root.join("Fat.app");fs::create_dir(&app).unwrap();
        let mut main=include_bytes!("../../loader/MirsaLoader.dylib").to_vec();
        put32(&mut main,12,2);
        let mut e=main.clone();put32(&mut e,8,2);
        fs::write(app.join("Main"),fat_macho::tests::fat(&[e,main],true,true)).unwrap();
        let info=plist::Value::Dictionary([(String::from("CFBundleExecutable"),plist::Value::String("Main".into()))].into_iter().collect());
        info.to_file_xml(app.join("Info.plist")).unwrap();
        let source=root.join("Oracle.dylib");fs::write(&source,original).unwrap();
        let items:Vec<tweak_targets::Injection>=serde_json::from_value(serde_json::json!([{"id":"oracle","library":source,"target":"Main"}])).unwrap();
        tweak_targets::inject_plan_in_place(&app,&items,&[],false,false).unwrap();
        assert!(app.join("Frameworks/CydiaSubstrate.framework/CydiaSubstrate").is_file());
        assert!(dependencies(&app.join("Frameworks/Oracle.dylib")).unwrap().iter().any(|s|s==hook_engine::DEPENDENCY));
        assert_eq!(fs::read(&source).unwrap(),original);
        // No plan copy and no backup sibling left behind.
        for entry in fs::read_dir(&root).unwrap() {
            let name=entry.unwrap().file_name().to_string_lossy().into_owned();
            assert!(!name.starts_with(".mirsa-plan-") && !name.starts_with(".mirsa-backup-"), "leftover sibling: {name}");
        }
        fs::remove_dir_all(root).unwrap();
    }
    fn dependencies_fixture(d:&[u8])->Vec<String> {
        macho(d.to_vec(),true).unwrap().commands.into_iter().filter(|c|c.kind!=0xd).filter_map(|c|c.name).collect()
    }
}

#[cfg(test)]
mod archive_inspection_tests {
    use super::*;
    use std::io::Write;
    fn temp() -> PathBuf {
        let p = std::env::temp_dir().join(format!("archive199-{}-{}", std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        fs::create_dir(&p).unwrap(); p
    }
    fn fixture(p: &Path, extra: &[(&str, &[u8])], executable: &str) {
        let mut d = plist::Dictionary::new();
        d.insert("CFBundleExecutable".into(), plist::Value::String(executable.into()));
        let mut info = Vec::new();
        plist::Value::Dictionary(d).to_writer_xml(&mut info).unwrap();
        let mut z = ZipWriter::new(File::create(p).unwrap());
        for (name, bytes) in [("Payload/Test.app/Info.plist", info.as_slice()),
                              ("Payload/Test.app/Main", b"executable".as_slice())].into_iter()
            .chain(extra.iter().copied()) {
            z.start_file(name, SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored)).unwrap();
            z.write_all(bytes).unwrap();
        }
        z.finish().unwrap();
    }
    #[test] fn rave_like_repack_can_exceed_input_ratio_without_changing_resource_bytes() {
        let t = temp();
        let source = t.join("Rave.ipa");
        // Accepted import with a normal stored, highly compressible app resource.
        // Our own signer repacks resources using Deflate, unlike the original ZIP.
        let resource = vec![0u8; 8 * 1024 * 1024];
        fixture(&source, &[("Payload/Test.app/padding.dat", &resource)], "Main");
        let root = t.join("signed-stage");
        extract_zip(&source, &root).unwrap();
        let output = t.join("Rave-signed.ipa");
        pack(&root, &output, 6).unwrap();
        let mut archive = ZipArchive::new(File::open(&output).unwrap()).unwrap();
        let mut entry = archive.by_name("Payload/Test.app/padding.dat").unwrap();
        assert!(entry.size() > entry.compressed_size() * 1000,
                "Fixture must reproduce the signed-output compression-ratio regression");
        let mut bytes = Vec::new();
        entry.read_to_end(&mut bytes).unwrap();
        assert_eq!(bytes, resource);
        drop(entry);
        // Input protection is intentionally NOT relaxed. OTA instead uses the
        // post-signing metadata snapshot and serves these bytes without extraction.
        assert!(extract_zip(&output, &t.join("should-not-extract")).unwrap_err().contains("ratio"));
        assert!(!t.join("should-not-extract").exists());
        fs::remove_dir_all(t).unwrap();
    }
    #[test] fn inspection_only_copies_identity_and_executable() {
        let t = temp(); let ipa = t.join("a.ipa");
        fixture(&ipa, &[("Payload/Test.app/Assets.car", b"untouched resource"),
            ("Payload/Test.app/Frameworks/F.framework/F", b"framework")], "Main");
        let original = fs::read(&ipa).unwrap();
        extract_inspection(&ipa, &t.join("x")).unwrap();
        assert_eq!(fs::read(t.join("x/Payload/Test.app/Main")).unwrap(), b"executable");
        assert!(!t.join("x/Payload/Test.app/Assets.car").exists());
        assert!(!t.join("x/Payload/Test.app/Frameworks").exists());
        assert_eq!(fs::read(&ipa).unwrap(), original);
        extract_zip(&ipa, &t.join("full")).unwrap();
        assert_eq!(fs::read(t.join("full/Payload/Test.app/Assets.car")).unwrap(), b"untouched resource");
        fs::remove_dir_all(t).unwrap();
    }
    #[test] fn inspection_checks_even_skipped_paths_and_case_parent_aliases() {
        for bad in ["../escape", "/absolute", "Payload/test.app/asset", "Payload/Test.app/Main/child"] {
            let t = temp(); let ipa = t.join("a.ipa"); fixture(&ipa, &[(bad, b"bad")], "Main");
            assert!(extract_inspection(&ipa, &t.join("x")).is_err(), "{bad}");
            assert!(!t.join("x").exists()); fs::remove_dir_all(t).unwrap();
        }
    }
    #[test] fn inspection_rejects_unsafe_or_missing_executable_and_multiple_apps() {
        for exe in ["../Main", "/Main", "nope", "Info.plist"] {
            let t = temp(); let ipa=t.join("a.ipa"); fixture(&ipa, &[], exe);
            assert!(extract_inspection(&ipa,&t.join("x")).is_err(), "{exe}");
            assert!(!t.join("x").exists()); fs::remove_dir_all(t).unwrap();
        }
        let t=temp();let ipa=t.join("a.ipa");
        fixture(&ipa,&[("Payload/Other.app/asset",b"other")],"Main");
        assert!(extract_inspection(&ipa,&t.join("x")).is_err());
        fs::remove_dir_all(t).unwrap();
    }
    #[test] fn inspection_rejects_skipped_symlink() {
        let t=temp();let ipa=t.join("a.ipa");
        let mut z=ZipWriter::new(File::create(&ipa).unwrap());
        z.add_symlink("Payload/A.app/link","../../../outside",SimpleFileOptions::default()).unwrap();
        z.finish().unwrap();
        assert!(extract_inspection(&ipa,&t.join("x")).is_err());assert!(!t.join("x").exists());
        fs::remove_dir_all(t).unwrap();
    }
    fn patched_size(p:&Path, size:u32, compressed:u32) {
        let mut d=fs::read(p).unwrap();
        let central=d.windows(4).rposition(|b| b==b"PK\x01\x02").unwrap();
        d[central+20..central+24].copy_from_slice(&compressed.to_le_bytes());
        d[central+24..central+28].copy_from_slice(&size.to_le_bytes());
        fs::write(p,d).unwrap();
    }
    #[test] fn selective_inspection_accepts_resource_over_old_512mib_cap_without_reading_it() {
        let t=temp();let ipa=t.join("a.ipa");
        fixture(&ipa,&[("Payload/Test.app/Assets.car",b"not decompressed")],"Main");
        // Metadata-only sparse resource fixture: a 600 MiB resource with a
        // plausible 2 MiB compressed size, never opened by selective inspection.
        patched_size(&ipa,600*1024*1024,2*1024*1024);
        extract_inspection(&ipa,&t.join("x")).unwrap();
        assert!(!t.join("x/Payload/Test.app/Assets.car").exists());
        fs::remove_dir_all(t).unwrap();
    }
    #[test] fn expansion_bomb_and_total_limit_remain_enforced() {
        for (size, compressed) in [(100_000u32,1u32),(u32::MAX,1_000_000)] {
            let t=temp();let ipa=t.join("a.ipa");
            fixture(&ipa,&[("Payload/Test.app/Assets.car",b"bad")],"Main");
            patched_size(&ipa,size,compressed);
            assert!(extract_inspection(&ipa,&t.join("x")).is_err());assert!(!t.join("x").exists());
            fs::remove_dir_all(t).unwrap();
        }
        // Total IPA limit (16 GiB after #24): five 4 GiB entries stay under
        // the per-entry cap but total 20 GiB, so the total-limit error fires.
        // A single entry can no longer trip the per-entry cap in a plain zip:
        // the 32-bit size field tops out at u32::MAX = IPA_FILE_LIMIT - 1, so
        // the per-entry guard is what stands for Zip64 archives and for
        // checked_write_limit callers; it is covered directly afterwards.
        let t=temp();let ipa=t.join("a.ipa");
        fixture(&ipa,&[("Payload/Test.app/A",b"x"),("Payload/Test.app/B",b"x"),("Payload/Test.app/C",b"x"),("Payload/Test.app/D",b"x"),("Payload/Test.app/E",b"x")],"Main");
        let mut d=fs::read(&ipa).unwrap();
        let offsets:Vec<_>=d.windows(4).enumerate().filter(|(_,b)|*b==b"PK\x01\x02").map(|(i,_)|i).collect();
        for o in offsets.into_iter().rev().take(5) {
            d[o+20..o+24].copy_from_slice(&(4_000_000u32).to_le_bytes());
            d[o+24..o+28].copy_from_slice(&(4_000_000_000u32).to_le_bytes());
        }
        fs::write(&ipa,d).unwrap();
        let err=extract_inspection(&ipa,&t.join("x")).unwrap_err();
        assert!(err.contains("Limit exceeded")&&err.contains("archive total"),"unexpected error: {err}");
        assert!(!t.join("x").exists());
        fs::remove_dir_all(t).unwrap();
        // Per-entry IPA file limit (4 GiB after #24), exercised directly:
        // checked_write_limit must still refuse an entry over the cap.
        let t=temp();
        let err=checked_write_limit(Cursor::new(b""),&t.join("bad"),IPA_FILE_LIMIT+1,0o644,IPA_FILE_LIMIT).unwrap_err();
        assert!(err.contains("Limit exceeded")&&err.contains("archive entry"),"unexpected error: {err}");
        assert!(!t.join("bad").exists());
        fs::remove_dir_all(t).unwrap();
    }
    #[test] fn streamed_copy_checks_actual_size_and_preserves_existing_destination() {
        let t=temp();
        assert!(checked_write_limit(Cursor::new(b"too long"),&t.join("bad"),2,0o644,IPA_FILE_LIMIT).is_err());
        let ipa=t.join("a.ipa");fixture(&ipa,&[],"Main");
        fs::create_dir(t.join("x")).unwrap();fs::write(t.join("x/keep"),b"keep").unwrap();
        assert!(extract_inspection(&ipa,&t.join("x")).is_err());
        assert_eq!(fs::read(t.join("x/keep")).unwrap(),b"keep");fs::remove_dir_all(t).unwrap();
    }
    #[test] fn real_streamed_resource_over_512mib_extracts_without_large_buffer() {
        let t=temp(); let ipa=t.join("large.ipa");
        let mut z=ZipWriter::new(File::create(&ipa).unwrap());
        z.start_file("Payload/Test.app/LargeResource",SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored)).unwrap();
        let size=513*1024*1024u64;
        io::copy(&mut io::repeat(0x5a).take(size),&mut z).unwrap(); z.finish().unwrap();
        extract_zip(&ipa,&t.join("x")).unwrap();
        assert_eq!(fs::metadata(t.join("x/Payload/Test.app/LargeResource")).unwrap().len(),size);
        fs::remove_dir_all(t).unwrap();
    }
    #[test] fn bad_selected_entry_crc_removes_disposable_extraction() {
        let t=temp();let ipa=t.join("a.ipa");fixture(&ipa,&[],"Main");
        let mut d=fs::read(&ipa).unwrap();
        let offset=d.windows(10).position(|b|b==b"executable").unwrap();
        d[offset]=b'X';fs::write(&ipa,d).unwrap();
        assert!(extract_inspection(&ipa,&t.join("x")).is_err());
        assert!(!t.join("x").exists());fs::remove_dir_all(t).unwrap();
    }
    #[test] fn ipa_limits_match_import_without_relaxing_package_code_limits() {
        assert_eq!(IPA_FILE_LIMIT,4*1024*1024*1024);
        assert_eq!(IPA_TOTAL_LIMIT,16*1024*1024*1024);
        assert_eq!(IPA_EXECUTABLE_LIMIT,1_500_000_000);
        assert_eq!(FILE_LIMIT,512*1024*1024);
    }
}


#[cfg(test)]
mod signing_encryption_tests {
    use super::*;
    fn thin(cryptid: u32) -> Vec<u8> {
        let mut d = vec![0u8;64];
        for (at,value) in [(0,0xfeedfacfu32),(4,0x0100000c),(12,2),(16,1),(20,24),(32,0x2c),(36,24),(48,cryptid)] {
            d[at..at+4].copy_from_slice(&value.to_le_bytes());
        }
        d
    }
    #[test] fn only_encryption_command_cryptid_counts() {
        let mut d = thin(0);
        d[60..64].copy_from_slice(&1u32.to_le_bytes());
        assert_eq!(encryption_status(&d),Ok(false));
        assert_eq!(encryption_status(&thin(1)),Ok(true));
        assert!(unencrypted(&thin(1)).is_err()); // injection still refuses
        d[36..40].copy_from_slice(&16u32.to_le_bytes());
        assert!(encryption_status(&d).is_err());
    }
    fn fat(first: Vec<u8>, second: Vec<u8>, wide: bool) -> Vec<u8> {
        let stride = if wide {32} else {20};
        let table = 8+2*stride;
        let mut d = vec![0;table+first.len()+second.len()];
        d[..4].copy_from_slice(&(if wide {0xcafebabfu32} else {0xcafebabeu32}).to_be_bytes());
        d[4..8].copy_from_slice(&2u32.to_be_bytes());
        for (i,(off,len)) in [(table,first.len()),(table+first.len(),second.len())].into_iter().enumerate() {
            let at=8+i*stride;
            d[at..at+4].copy_from_slice(&0x0100000cu32.to_be_bytes());
            if wide {
                d[at+8..at+16].copy_from_slice(&(off as u64).to_be_bytes());
                d[at+16..at+24].copy_from_slice(&(len as u64).to_be_bytes());
            } else {
                d[at+8..at+12].copy_from_slice(&(off as u32).to_be_bytes());
                d[at+12..at+16].copy_from_slice(&(len as u32).to_be_bytes());
            }
        }
        d[table..table+first.len()].copy_from_slice(&first);
        d[table+first.len()..].copy_from_slice(&second);
        d
    }
    #[test] fn fat32_and_fat64_check_all_slices_and_corruption() {
        for wide in [false,true] {
            assert_eq!(encryption_status(&fat(thin(0),thin(1),wide)),Ok(true));
            assert_eq!(encryption_status(&fat(thin(0),thin(0),wide)),Ok(false));
            let mut bad = thin(0); bad[20..24].copy_from_slice(&1000u32.to_le_bytes());
            assert!(encryption_status(&fat(thin(1),bad,wide)).is_err());
        }
    }
    #[test] fn command21_and_big_endian_are_supported_readonly() {
        let mut d = thin(1);
        d[32..36].copy_from_slice(&0x21u32.to_le_bytes());
        assert_eq!(encryption_status(&d),Ok(true));
        for off in (0..56).step_by(4) {d[off..off+4].reverse()}
        assert_eq!(encryption_status(&d),Ok(true));
    }
    #[test] fn embedded_encryption_never_marks_main_and_removals_are_explicit() {
        let root = std::env::temp_dir().join(format!("mirsa-encryption-{}",std::process::id()));
        let app=root.join("Main.app");
        fs::create_dir_all(app.join("PlugIns/Optional.appex")).unwrap();
        fs::create_dir_all(app.join("Frameworks")).unwrap();
        let mut info = plist::Dictionary::new(); info.insert("CFBundleExecutable".into(),"Main".into());
        plist::Value::Dictionary(info).to_file_xml(app.join("Info.plist")).unwrap();
        fs::write(app.join("Main"),thin(0)).unwrap();
        let extension=app.join("PlugIns/Optional.appex/Extension");
        fs::write(&extension,thin(1)).unwrap();
        fs::write(app.join("Frameworks/Library.dylib"),thin(0)).unwrap();
        let o = crate::personal_sign::Options::default();
        let report = signing_encryption(&app,&o).unwrap();
        assert!(!report.main_encrypted); assert_eq!(report.embedded_encrypted,1);
        let o = crate::personal_sign::Options {remove_extensions:true,..Default::default()};
        assert_eq!(signing_encryption(&app,&o).unwrap().embedded_encrypted,0);
        assert_eq!(fs::read(&extension).unwrap(),thin(1)); // read only, no stripping
        fs::write(app.join("Main"),fat(thin(0),thin(1),false)).unwrap();
        assert!(signing_encryption(&app,&o).unwrap().main_encrypted);
        fs::write(&extension,[0xcf,0xfa,0xed,0xfe]).unwrap();
        assert!(signing_encryption(&app,&crate::personal_sign::Options::default()).is_err());
        fs::remove_dir_all(root).unwrap();
    }
}

#[cfg(test)]
mod large_binary_tests {
    use super::*;
    use std::io::Write;
    fn app() -> (PathBuf, PathBuf) {
        let root = integration_tests::temporary();
        let app = root.join("Large.app");
        fs::create_dir(&app).unwrap();
        let mut header = include_bytes!("../../loader/MirsaLoader.dylib").to_vec();
        put32(&mut header, 12, 2);
        fs::write(app.join("Main"), header).unwrap();
        let mut file = fs::OpenOptions::new().write(true).open(app.join("Main")).unwrap();
        file.set_len(384 * 1024 * 1024).unwrap();
        file.seek(SeekFrom::End(-8)).unwrap();
        file.write_all(b"TAILSAFE").unwrap();
        let info = plist::Value::Dictionary([(String::from("CFBundleExecutable"), plist::Value::String("Main".into()))].into_iter().collect());
        info.to_file_xml(app.join("Info.plist")).unwrap();
        (root, app)
    }
    #[test]
    fn large_executable_injection_is_disk_backed_and_preserves_tail() {
        let (root, app) = app();
        let main = app.join("Main");
        let original = read_macho(&main).unwrap();
        assert!(matches!(original.storage, MachStorage::Mapped(_)));
        let old_count = u32at(&original, 16).unwrap();
        let library = root.join("Example.dylib");
        fs::write(&library, include_bytes!("../../loader/MirsaLoader.dylib")).unwrap();
        inject(&app, "Main", &[library.to_string_lossy().into_owned()], false).unwrap();
        let patched = read_macho(&main).unwrap();
        assert_eq!(patched.len(), 384 * 1024 * 1024);
        assert_eq!(&patched[patched.len()-8..], b"TAILSAFE");
        assert_eq!(u32at(&patched, 16).unwrap(), old_count + 1);
        assert!(dependencies(&main).unwrap().iter().any(|p| p.ends_with("/Example.dylib")));
        // Snapshot remains valid after the source was truncated/replaced by write.
        assert_eq!(u32at(&original, 16).unwrap(), old_count);
        assert_eq!(&original[original.len()-8..], b"TAILSAFE");
        drop((original, patched));
        fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn large_loader_injection_and_size_guard() {
        let (root, app) = app();
        let library = root.join("Example.dylib");
        fs::write(&library, include_bytes!("../../loader/MirsaLoader.dylib")).unwrap();
        load_control::inject_loader(&app, "Main", &[library.to_string_lossy().into_owned()], false).unwrap();
        let patched = read_macho(&app.join("Main")).unwrap();
        assert_eq!(&patched[patched.len()-8..], b"TAILSAFE");
        assert!(dependencies(&app.join("Main")).unwrap().iter().any(|p| p.ends_with("/MirsaLoader.dylib")));
        let oversized = root.join("Oversized");
        File::create(&oversized).unwrap().set_len(IPA_EXECUTABLE_LIMIT+1).unwrap();
        // #24 renamed the limit error to the "Limit exceeded: ..." wording
        // (with the size and the limit); the guard still rejects oversized
        // executables, now naming the 1.5 GB cap.
        let err=read_macho(&oversized).err().unwrap();
        assert!(err.contains("Limit exceeded")&&err.contains(&human_bytes(IPA_EXECUTABLE_LIMIT)),"unexpected error: {err}");
        drop(patched);
        fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn malformed_large_header_still_fails_closed() {
        let (root, app) = app();
        let main = app.join("Main");
        let mut f = fs::OpenOptions::new().write(true).open(&main).unwrap();
        f.seek(SeekFrom::Start(20)).unwrap();
        f.write_all(&(32u32 * 1024 * 1024).to_le_bytes()).unwrap();
        assert!(macho(read_macho(&main).unwrap(), false).is_err());
        fs::remove_dir_all(root).unwrap();
    }
}
