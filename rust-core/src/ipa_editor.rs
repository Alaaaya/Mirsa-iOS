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
#[path = "plugin_replacement.rs"]
mod plugin_replacement;
#[path = "archive_reuse.rs"]
mod archive_reuse;
use serde::Deserialize;
use std::{
    collections::{BTreeMap, HashSet},
    ffi::{c_char, CStr, CString},
    fs::{self, File},
    io::{self, Cursor, Read, Seek, SeekFrom},
    path::{Component, Path, PathBuf},
};
use zip::{write::SimpleFileOptions, ZipArchive, ZipWriter};

type Result<T> = std::result::Result<T, String>;
// Only opt-in read-only target requests install this worker-local scope.
// A Swift Task cancellation cannot interrupt synchronous Rust by itself.
thread_local! {
    static TARGET_CANCELLATION: std::cell::RefCell<Option<(PathBuf, std::time::Instant)>> = const { std::cell::RefCell::new(None) };
}
struct TargetCancellationScope;
impl TargetCancellationScope {
    fn begin(path: &str) -> Self {
        TARGET_CANCELLATION.with(|v| *v.borrow_mut() = if path.is_empty() { None } else {
            Some((PathBuf::from(path), std::time::Instant::now() + std::time::Duration::from_secs(180)))
        });
        Self
    }
}
impl Drop for TargetCancellationScope {
    fn drop(&mut self) { TARGET_CANCELLATION.with(|v| *v.borrow_mut() = None); }
}
fn target_checkpoint() -> Result<()> {
    TARGET_CANCELLATION.with(|v| {
        if let Some((path, deadline)) = v.borrow().as_ref() {
            if path.exists() || std::time::Instant::now() >= *deadline {
                return Err("Target inspection cancelled".into());
            }
        }
        Ok(())
    })
}
fn target_copy<R: Read, W: io::Write>(reader: &mut R, writer: &mut W) -> io::Result<u64> {
    if !TARGET_CANCELLATION.with(|v| v.borrow().is_some()) { return io::copy(reader, writer); }
    let mut buffer = vec![0u8; 256 * 1024];
    let mut bytes = 0;
    loop {
        target_checkpoint().map_err(io::Error::other)?;
        let n = reader.read(&mut buffer)?;
        if n == 0 { return Ok(bytes); }
        writer.write_all(&buffer[..n])?;
        bytes += n as u64;
    }
}
fn target_copy_file(from: &Path, to: &Path) -> io::Result<u64> {
    if !TARGET_CANCELLATION.with(|v| v.borrow().is_some()) { return fs::copy(from, to); }
    let mut input = File::open(from)?;
    let mut output = File::create(to)?;
    let bytes = target_copy(&mut input, &mut output)?;
    fs::set_permissions(to, input.metadata()?.permissions())?;
    Ok(bytes)
}
// Diagnostics only. Keep .40 IO/buffering/compression/proof behavior unchanged.
// Aggregate by phase, never print filenames or emit a log line per syscall.
#[derive(Clone, Default)]
struct ArchiveDiagnostics { seconds: [f64; 16], calls: [u64; 16], bytes: [u64; 16] }
thread_local! {
    static ARCHIVE_DIAGNOSTICS: std::cell::RefCell<Option<ArchiveDiagnostics>> = const { std::cell::RefCell::new(None) };
}
thread_local! {
    static DIAGNOSTIC_LINES: std::cell::RefCell<Option<Vec<String>>> = const { std::cell::RefCell::new(None) };
}
fn diagnostic_line(line: String) {
    eprintln!("{}", line);
    DIAGNOSTIC_LINES.with(|lines| {
        if let Some(lines) = lines.borrow_mut().as_mut() {
            if lines.len() < 256 { lines.push(line); }
        }
    });
}
fn diagnostic_record(index: usize, started: std::time::Instant, bytes: u64) {
    ARCHIVE_DIAGNOSTICS.with(|s| {
        if let Some(s) = s.borrow_mut().as_mut() {
            s.seconds[index] += started.elapsed().as_secs_f64();
            s.calls[index] += 1; s.bytes[index] += bytes;
        }
    });
}
struct ArchiveDiagnosticScope { operation: &'static str, started: std::time::Instant, previous: Option<ArchiveDiagnostics> }
impl ArchiveDiagnosticScope {
    fn begin(operation: &'static str) -> Self {
        let previous = ARCHIVE_DIAGNOSTICS.with(|s| s.replace(Some(ArchiveDiagnostics::default())));
        Self { operation, started: std::time::Instant::now(), previous }
    }
}
impl Drop for ArchiveDiagnosticScope {
    fn drop(&mut self) {
        let stats = ARCHIVE_DIAGNOSTICS.with(|s| s.replace(self.previous.take()));
        if let Some(s) = stats {
            let names = ["source-read", "source-seek", "source-open", "source-close",
                "output-write", "output-seek", "output-flush", "output-close",
                "directory-create", "entry-open", "permissions", "enumeration",
                "validation", "stream-crc-or-compress", "finalize", "output-open"];
            for (i, name) in names.iter().enumerate() {
                diagnostic_line(format!("[mirsa-time] io41 op={} phase={} seconds={:.6} calls={} bytes={}",
                    self.operation, name, s.seconds[i], s.calls[i], s.bytes[i]));
            }
            diagnostic_line(format!("[mirsa-time] io41 op={} total={:.6}s counters=nested-not-additive", self.operation, self.started.elapsed().as_secs_f64()));
        }
    }
}
// Transparent File adapter. No extra reads, writes, flushes, fsync or buffering.
struct DiagnosticFile { file: Option<File>, output: bool }
impl DiagnosticFile {
    fn new(file: File, output: bool) -> Self { Self { file: Some(file), output } }
}
impl Read for DiagnosticFile {
    fn read(&mut self, b: &mut [u8]) -> io::Result<usize> {
        let t = std::time::Instant::now();
        let file = self.file.as_mut().ok_or_else(|| io::Error::new(io::ErrorKind::BrokenPipe, "diagnostic file closed"))?;
        let result = file.read(b);
        diagnostic_record(0, t, result.as_ref().copied().unwrap_or(0) as u64); result
    }
}
impl Seek for DiagnosticFile {
    fn seek(&mut self, p: SeekFrom) -> io::Result<u64> {
        let t = std::time::Instant::now();
        let file = self.file.as_mut().ok_or_else(|| io::Error::new(io::ErrorKind::BrokenPipe, "diagnostic file closed"))?;
        let result = file.seek(p);
        diagnostic_record(if self.output { 5 } else { 1 }, t, 0); result
    }
}
impl io::Write for DiagnosticFile {
    fn write(&mut self, b: &[u8]) -> io::Result<usize> {
        let t = std::time::Instant::now();
        let file = self.file.as_mut().ok_or_else(|| io::Error::new(io::ErrorKind::BrokenPipe, "diagnostic file closed"))?;
        let result = file.write(b);
        diagnostic_record(4, t, result.as_ref().copied().unwrap_or(0) as u64); result
    }
    fn flush(&mut self) -> io::Result<()> {
        let t = std::time::Instant::now();
        let file = self.file.as_mut().ok_or_else(|| io::Error::new(io::ErrorKind::BrokenPipe, "diagnostic file closed"))?;
        let result = io::Write::flush(file);
        diagnostic_record(6, t, 0); result
    }
}
impl Drop for DiagnosticFile {
    fn drop(&mut self) {
        let t = std::time::Instant::now(); drop(self.file.take());
        diagnostic_record(if self.output { 7 } else { 3 }, t, 0);
    }
}
fn diagnostic_phase<T>(index: usize, body: impl FnOnce() -> T) -> T {
    let t = std::time::Instant::now(); let result = body(); diagnostic_record(index, t, 0); result
}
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
    if size > limit {
        return Err(format!("Limit exceeded: archive entry is {} (limit {})", human_bytes(size), human_bytes(limit)));
    }
    if let Some(p) = path.parent() {
        diagnostic_phase(8, || fs::create_dir_all(p)).map_err(err)?;
    }
    let entry_open_started = std::time::Instant::now();
    let out = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(err)?;
    diagnostic_record(9, entry_open_started, 0);
    let out = DiagnosticFile::new(out, true);
    // Bounded output buffering avoids one filesystem write per inflater chunk.
    // Read through EOF as before, so the ZIP reader still verifies its CRC.
    use std::io::Write;
    let mut out = io::BufWriter::with_capacity(1 << 20, out);
    let copied = diagnostic_phase(13, || target_copy(&mut reader.by_ref().take(size + 1), &mut out)).map_err(err)?;
    out.flush().map_err(err)?;
    if copied != size {
        return Err("Truncated or oversized archive entry".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        diagnostic_phase(10, || fs::set_permissions(
            path,
            fs::Permissions::from_mode(if mode & 0o111 != 0 { 0o755 } else { 0o644 }),
        ))
        .map_err(err)?;
    }
    Ok(())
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
            target_checkpoint()?;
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
pub(crate) fn extract_zip(input: &Path, dest: &Path) -> Result<()> {
    extract_zip_mode(input, dest, false)
}
/// For the AI tweak target picker only: identity plist and main executable.
/// The source IPA remains intact for the later full injection/repack operation.
fn extract_inspection(input: &Path, dest: &Path) -> Result<()> {
    extract_zip_mode(input, dest, true)
}
fn extract_zip_mode(input: &Path, dest: &Path, inspection: bool) -> Result<()> {
    extract_zip_options(input, dest, inspection, false)
}
fn extract_zip_options(input: &Path, dest: &Path, inspection: bool, reuse: bool) -> Result<()> {
    let _diagnostics = ArchiveDiagnosticScope::begin(if inspection { "extract-inspection" } else { "extract" });
    let source = diagnostic_phase(2, || File::open(input)).map_err(err)?;
    // A private, unlinked snapshot prevents source-path replacement or mutation
    // after CRC validation from changing the compressed bytes later reused.
    let snapshot_started = std::time::Instant::now();
    let source = if reuse && !inspection { archive_reuse::snapshot(source)? } else { source };
    if reuse && !inspection {
        diagnostic_line(format!("[mirsa-time] reuse-snapshot seconds={:.6} compressed-bytes={}", snapshot_started.elapsed().as_secs_f64(), source.metadata().map_err(err)?.len()));
    }
    let retained = if reuse && !inspection { Some(source.try_clone().map_err(err)?) } else { None };
    let mut headers = source.try_clone().map_err(err)?;
    let mut provenance = BTreeMap::new();
    let mut source_totals = archive_reuse::SourceTotals::default();
    let mut zip = diagnostic_phase(11, || ZipArchive::new(DiagnosticFile::new(source, false))).map_err(err)?;
    diagnostic_line(format!("[mirsa-time] io41 extract entries={} input-bytes={}", zip.len(), fs::metadata(input).map(|m| m.len()).unwrap_or(0)));
    let validation_started = std::time::Instant::now();
    validate_zip(&mut zip)?;
    archive_reuse::validate_headers(&mut zip, &mut headers)?;
    diagnostic_record(12, validation_started, 0);
    let mut selected = HashSet::new();
    if inspection {
        let mut app = None;
        for i in 0..zip.len() {
            target_checkpoint()?;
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
    diagnostic_phase(8, || fresh_dir(dest))?;
    let result = (|| {
        for i in 0..zip.len() {
            target_checkpoint()?;
            let mut f = zip.by_index(i).map_err(err)?;
            let rel = relative(f.name())?;
            if inspection && !selected.contains(&rel) { continue; }
            let out = dest.join(&rel);
            if f.is_dir() { diagnostic_phase(8, || fs::create_dir_all(out)).map_err(err)?; }
            else {
                let size = f.size();
                source_totals.add(f.compression(), f.compressed_size(), size);
                let mode = f.unix_mode().unwrap_or(0o644);
                if retained.is_some() {
                    let mut hashing = archive_reuse::HashingReader::new(&mut f);
                    checked_write_limit(&mut hashing, &out, size, mode, IPA_FILE_LIMIT)?;
                    let digest = hashing.digest();
                    drop(hashing);
                    provenance.insert(rel, archive_reuse::Entry {
                        index: i, digest, size, method: f.compression(), compressed_size: f.compressed_size(),
                    });
                } else {
                    checked_write_limit(&mut f, &out, size, mode, IPA_FILE_LIMIT)?;
                }
            }
        }
        Ok(())
    })();
    if result.is_err() { let _ = fs::remove_dir_all(dest); }
    else if let Some(source) = retained {
        archive_reuse::remember(dest, source, provenance, source_totals)?;
    }
    result
}
/// Deliberately partial proof stage. Never used as a full signing/translation tree.
fn extract_proof(input: &Path, dest: &Path, paths: &[String]) -> Result<()> {
    let source = File::open(input).map_err(err)?;
    let mut headers = source.try_clone().map_err(err)?;
    let mut zip = ZipArchive::new(source).map_err(err)?;
    validate_zip(&mut zip)?;
    archive_reuse::validate_headers(&mut zip, &mut headers)?;
    let mut apps = HashSet::new();
    for i in 0..zip.len() {
            target_checkpoint()?;
        let f = zip.by_index(i).map_err(err)?;
        let p = relative(f.name())?;
        let mut parts = p.components();
        if parts.next().is_some_and(|c| c.as_os_str() == "Payload") {
            if let Some(app) = parts.next() {
                if Path::new(app.as_os_str()).extension().and_then(|s| s.to_str()) == Some("app") {
                    apps.insert(Path::new("Payload").join(app.as_os_str()));
                }
            }
        }
    }
    if apps.len() != 1 { return Err("IPA must contain exactly one Payload app".into()); }
    let app = apps.into_iter().next().ok_or("IPA must contain exactly one Payload app")?;
    if paths.len() > ENTRY_LIMIT { return Err("Too many proof paths".into()); }
    let mut selected = HashSet::new();
    selected.insert(app.join("Info.plist"));
    for path in paths {
        selected.insert(app.join(relative(path)?));
    }
    let mut indices = Vec::new();
    let mut bytes = 0u64;
    for i in 0..zip.len() {
            target_checkpoint()?;
        let f = zip.by_index(i).map_err(err)?;
        if selected.remove(&relative(f.name())?) {
            if f.is_dir() { return Err("Proof paths must be regular files".into()); }
            let limit = if relative(f.name())? == app.join("Info.plist") { IPA_PLIST_LIMIT } else { IPA_FILE_LIMIT };
            if f.size() > limit { return Err("Proof entry exceeds size limit".into()); }
            bytes = bytes.checked_add(f.size()).ok_or("Proof size overflow")?;
            if bytes > IPA_TOTAL_LIMIT { return Err("Proof total exceeds size limit".into()); }
            indices.push(i);
        }
    }
    if !selected.is_empty() { return Err("Selected proof file is missing".into()); }
    fresh_dir(dest)?;
    let result = (|| {
        for i in indices {
            let mut f = zip.by_index(i).map_err(err)?;
            let out = dest.join(relative(f.name())?);
            let size = f.size(); let mode = f.unix_mode().unwrap_or(0o644);
            checked_write_limit(&mut f, &out, size, mode, IPA_FILE_LIMIT)?;
        }
        Ok(())
    })();
    if result.is_err() { let _ = fs::remove_dir_all(dest); }
    result
}
pub(crate) fn walk(root: &Path, out: &mut Vec<PathBuf>) -> Result<()> {
    walk_depth(root, out, 0)
}
fn walk_depth(root: &Path, out: &mut Vec<PathBuf>, depth: usize) -> Result<()> {
    target_checkpoint()?;
    if depth > 64 {
        return Err("Directory tree is too deep".into());
    }
    for entry in fs::read_dir(root).map_err(err)? {
        target_checkpoint()?;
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
    pack_options(root, output, level, false, Path::new(""))
}
fn pack_options(root: &Path, output: &Path, level: i64, reuse: bool, cancellation: &Path) -> Result<()> {
    if !(0..=9).contains(&level) { return Err("Invalid archive compression level".into()); }
    let _diagnostics = ArchiveDiagnosticScope::begin("pack");
    let pack_started = std::time::Instant::now();
    let mut files = Vec::new();
    diagnostic_phase(11, || { walk(root, &mut files)?; files.sort(); Ok::<_, String>(()) })?;
    if !root.join("Payload").is_dir() {
        return Err("Payload is missing".into());
    }
    let mut original = if reuse { archive_reuse::take(root)? } else { None };
    if output.exists() { return Err("Output already exists".into()); }
    let open_started = std::time::Instant::now();
    let staged = tempfile::NamedTempFile::new_in(output.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new("."))).map_err(err)?;
    let file = staged.reopen().map_err(err)?;
    diagnostic_record(15, open_started, 0);
    let mut zip = ZipWriter::new(DiagnosticFile::new(file, true));
    let total = files.len();
    let mut raw_copied = 0u64;
    let mut reuse_counts = [0u64; 6];
    let mut reuse_bytes = [0u64; 6];
    let mut largest_rewrite = 0u64;
    let mut rewrite_original_counts = [0u64; 3];
    let mut rewrite_original_compressed = [0u64; 3];
    let mut rewrite_original_expanded = [0u64; 3];
    let mut fast_deflated = 0u64;
    let mut largest_rewrites = Vec::with_capacity(9);
    if let Some(original) = original.as_mut() {
        let archive_reuse::SourceTotals { counts, compressed, expanded } = &original.source_totals;
        diagnostic_line(format!("[mirsa-time] reuse-source methods=stored,deflated,other entries={:?} compressed-bytes={:?} expanded-bytes={:?}", counts, compressed, expanded));
    }
    let mut signed_crcs = Vec::new();
    let mut rewritten = 0u64;
    let mut stored_entries = 0u64;
    let mut source_bytes = 0u64;
    // #43: memory log every 200 files — the 2456MB jetsam needs a footprint
    // timeline, not just the final number in the crash record. The start
    // reading is the baseline: if pack starts already high, the memory is
    // left over from the signing step, not from packing.
    eprintln!("[mirsa-pack] start files={} mem={:?}MB", total, resident_mb());
    let result = (|| {
        for (i, p) in files.into_iter().enumerate() {
            archive_reuse::check_cancel(cancellation)?;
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
            let m = fs::symlink_metadata(&p).map_err(err)?;
            if m.file_type().is_symlink() || !(m.is_file() || m.is_dir()) {
                return Err("Links and special files are unsupported".into());
            }
            relative(&name)?;
            #[cfg(unix)]
            let mode = {
                use std::os::unix::fs::PermissionsExt;
                m.permissions().mode()
            };
            #[cfg(not(unix))]
            let mode = 0o755;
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
                let signed_crc = apple_codesign_quick::macho::take_signed_write_crc(&p);
                // A signer-written entry must be rewritten. Do not spend a
                // full SHA pass discovering that its signature changed.
                // Hints never authorize raw-copy of unsigned or stale data.
                let outcome = if signed_crc.is_some() {
                    Some(archive_reuse::CopyOutcome::ContentChanged)
                } else if let Some(original) = original.as_mut() {
                    Some(original.copy_unchanged(root, &p, &name, mode, &mut zip, cancellation)?)
                } else { None };
                let bin = outcome.map(|o| o.index()).unwrap_or(5);
                reuse_counts[bin] += 1;
                reuse_bytes[bin] += m.len();
                if outcome == Some(archive_reuse::CopyOutcome::Copied) {
                    raw_copied += 1;
                    continue;
                }
                largest_rewrite = largest_rewrite.max(m.len());
                let source_entry = original.as_ref().and_then(|o| o.original_entry(root, &p));
                // Bounded anonymous size tuples, never bundle/file names.
                let source_sizes = source_entry.map(|e| (e.method.to_u16(), e.compressed_size, e.size));
                largest_rewrites.push((m.len(), source_sizes));
                largest_rewrites.sort_unstable_by(|a, b| b.0.cmp(&a.0));
                largest_rewrites.truncate(8);
                let mut opt = opt;
                let mut stored = stored;
                if let Some(entry) = source_entry {
                    let bin = match entry.method { zip::CompressionMethod::Stored => 0, zip::CompressionMethod::Deflated => 1, _ => 2 };
                    rewrite_original_counts[bin] += 1;
                    rewrite_original_compressed[bin] += entry.compressed_size;
                    rewrite_original_expanded[bin] += entry.size;
                    // Fast signing must not expand a large, previously compressed
                    // executable to STORE just because its signature changed.
                    // Use cheap level 1 only when the original proves worthwhile
                    // compression. Unchanged streams were already copied verbatim.
                    // Legacy/no-provenance and explicit levels 1..9 stay unchanged.
                    if level == 0 && entry.method == zip::CompressionMethod::Deflated
                        && m.len() >= 1 << 20 && entry.compressed_size.saturating_mul(100) < entry.size.saturating_mul(95) {
                        opt = opt.compression_method(zip::CompressionMethod::Deflated).compression_level(Some(1));
                        stored = false;
                        fast_deflated += 1;
                    }
                }
                if let Some(expected) = signed_crc {
                    signed_crcs.push((name.clone(), expected));
                }
                zip.start_file(name, opt).map_err(err)?;
                rewritten += 1;
                stored_entries += u64::from(stored);
                source_bytes += m.len();
                // 1 MiB chunks (#38): io::copy's 8 KiB default makes
                // thousands of tiny deflater calls on a 4-6 GB tree.
                // Content still streams — nothing here holds a whole file.
                let file = diagnostic_phase(2, || File::open(&p)).map_err(err)?;
                let mut reader = io::BufReader::with_capacity(1 << 20, DiagnosticFile::new(file, false));
                diagnostic_phase(13, || io::copy(&mut reader, &mut zip)).map_err(err)?;
            }
        }
        diagnostic_phase(14, || zip.finish()).map_err(err)?;
        // ZIP computes CRC while streaming actual rewritten bytes. Compare
        // that result with the CRC captured during signing, without reading
        // the executable again. Source extraction still checks its ZIP CRC.
        if !signed_crcs.is_empty() {
            let mut packed = ZipArchive::new(staged.reopen().map_err(err)?).map_err(err)?;
            for (name, (size, crc)) in &signed_crcs {
                let entry = packed.by_name(name).map_err(err)?;
                if entry.size() != *size || entry.crc32() != *crc {
                    return Err("Signed archive entry changed after signing".into());
                }
            }
        }
        archive_reuse::check_cancel(cancellation)?;
        staged.persist_noclobber(output).map_err(err)?;
        Ok(())
    })();
    diagnostic_line(format!("[mirsa-time] rewrite-largest tuple=new-bytes,original-method-compressed-expanded entries={:?}", largest_rewrites));
    diagnostic_line(format!("[mirsa-time] rewrite-source methods=stored,deflated,other entries={:?} compressed-bytes={:?} expanded-bytes={:?} fast-deflated={}", rewrite_original_counts, rewrite_original_compressed, rewrite_original_expanded, fast_deflated));
    diagnostic_line(format!("[mirsa-time] reuse-result bins=copied,missing,size-changed,content-changed,name-changed,no-provenance entries={:?} expanded-bytes={:?} largest-rewrite-bytes={}", reuse_counts, reuse_bytes, largest_rewrite));
    eprintln!("[mirsa-pack] done ok={} mem={:?}MB", result.is_ok(), resident_mb());
    diagnostic_line(format!("[mirsa-time] pack entries={} raw-copy={} rewrite={} stored={} deflated={} source-bytes={} output-bytes={}",
        total, raw_copied, rewritten, stored_entries, rewritten - stored_entries, source_bytes, fs::metadata(output).map(|m| m.len()).unwrap_or(0)));
    diagnostic_line(format!("[mirsa-time] pack {:.3}s level={} bytes={}", pack_started.elapsed().as_secs_f64(), level, fs::metadata(output).map(|m| m.len()).unwrap_or(0)));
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
    target_checkpoint()?;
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
    let copied=target_copy(&mut input.by_ref().take(size+1),&mut snapshot)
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
    target_checkpoint()?;
    // #51: name the file — a bare "os error 2" hid which binary was missing.
    let mut input = File::open(p).map_err(|e| format!("Cannot open Mach-O {}: {e}", p.display()))?;
    let size=input.metadata().map_err(err)?.len();
    if size > IPA_EXECUTABLE_LIMIT { return Err(format!("Limit exceeded: Mach-O file is {} (limit {})", human_bytes(size), human_bytes(IPA_EXECUTABLE_LIMIT))); }
    if size <= 64 * 1024 {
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
/// Bounded seek+read of Mach-O headers and `LC_CODE_SIGNATURE` slices only, avoiding mapping huge executables.
pub(crate) fn read_signature_slices_ro(p: &Path) -> Result<Vec<Vec<u8>>> {
    const MAX_SIG_BLOB: usize = 16 * 1024 * 1024;
    let mut file = File::open(p).map_err(|e| format!("Cannot open Mach-O {}: {e}", p.display()))?;
    let file_len = file.metadata().map_err(err)?.len();
    if file_len < 28 || file_len > IPA_EXECUTABLE_LIMIT {
        return Err("Mach-O executable size invalid".into());
    }
    let read_exact_at = |f: &mut File, offset: u64, len: usize| -> Result<Vec<u8>> {
        let mut buf = vec![0u8; len];
        f.seek(SeekFrom::Start(offset)).map_err(err)?;
        f.read_exact(&mut buf).map_err(err)?;
        Ok(buf)
    };
    let word = |d: &[u8], at: usize, big: bool| -> Result<u32> {
        let b: [u8; 4] = d.get(at..at + 4).ok_or("Truncated Mach-O")?.try_into().map_err(err)?;
        Ok(if big { u32::from_be_bytes(b) } else { u32::from_le_bytes(b) })
    };
    let word64 = |d: &[u8], at: usize, big: bool| -> Result<u64> {
        let b: [u8; 8] = d.get(at..at + 8).ok_or("Truncated FAT")?.try_into().map_err(err)?;
        Ok(if big { u64::from_be_bytes(b) } else { u64::from_le_bytes(b) })
    };
    let slice_sigs = |file: &mut File, off: u64, len: u64| -> Result<Vec<u8>> {
        if len < 28 || off.checked_add(len).is_none_or(|e| e > file_len) {
            return Err("Invalid Mach-O slice bounds".into());
        }
        let hdr = read_exact_at(file, off, 32.min(len as usize))?;
        let magic = word(&hdr, 0, true)?;
        let (big, wide) = match magic {
            0xfeedface => (true, false), 0xcefaedfe => (false, false),
            0xfeedfacf => (true, true), 0xcffaedfe => (false, true),
            _ => return Err("Unsupported Mach-O format".into()),
        };
        let h_size = if wide { 32u64 } else { 28u64 };
        if len < h_size { return Err("Truncated Mach-O header".into()); }
        let ncmds = word(&hdr, 16, big)? as usize;
        let sizeofcmds = word(&hdr, 20, big)? as u64;
        if ncmds > 65536 || h_size + sizeofcmds > len || sizeofcmds > 16 * 1024 * 1024 {
            return Err("Invalid load table".into());
        }
        let cmds = read_exact_at(file, off + h_size, sizeofcmds as usize)?;
        let mut at = 0usize;
        let mut sig_range: Option<(u64, usize)> = None;
        for _ in 0..ncmds {
            if at + 8 > cmds.len() { return Err("Truncated load command".into()); }
            let kind = word(&cmds, at, big)?;
            let size = word(&cmds, at + 4, big)? as usize;
            if size < 8 || size % (if wide { 8 } else { 4 }) != 0 || size > cmds.len() - at {
                return Err("Malformed load command".into());
            }
            if kind == 0x21 || kind == 0x2c {
                if size < (if kind == 0x2c { 24 } else { 20 }) { return Err("Short encryption command".into()); }
                let eoff = word(&cmds, at + 8, big)? as u64;
                let elen = word(&cmds, at + 12, big)? as u64;
                if eoff.checked_add(elen).is_none_or(|e| e > len) { return Err("Invalid encryption range".into()); }
            } else if kind == 0x1d {
                if size < 16 || sig_range.is_some() { return Err("Invalid LC_CODE_SIGNATURE".into()); }
                let soff = word(&cmds, at + 8, big)? as u64;
                let slen = word(&cmds, at + 12, big)? as usize;
                if soff < h_size + sizeofcmds || slen < 12 || slen > MAX_SIG_BLOB
                    || soff.checked_add(slen as u64).is_none_or(|e| e > len) {
                    return Err("Invalid LC_CODE_SIGNATURE range".into());
                }
                sig_range = Some((off + soff, slen));
            }
            at += size;
        }
        if at != cmds.len() { return Err("Invalid command count".into()); }
        match sig_range {
            Some((soff, slen)) => read_exact_at(file, soff, slen),
            None => Ok(Vec::new()),
        }
    };
    let head4 = read_exact_at(&mut file, 0, 8)?;
    let top_magic = word(&head4, 0, true)?;
    if matches!(top_magic, 0xcafebabe | 0xcafebabf | 0xbebafeca | 0xbfbafeca) {
        let big = matches!(top_magic, 0xcafebabe | 0xcafebabf);
        let wide = matches!(top_magic, 0xcafebabf | 0xbfbafeca);
        let count = word(&head4, 4, big)? as usize;
        let stride = if wide { 32usize } else { 20usize };
        let table_end = 8u64 + (count as u64).saturating_mul(stride as u64);
        if count == 0 || count > 128 || table_end > file_len {
            return Err("Invalid FAT table".into());
        }
        let table = read_exact_at(&mut file, 8, count * stride)?;
        let mut out = Vec::with_capacity(count);
        let mut ranges: Vec<(u64, u64)> = Vec::new();
        for i in 0..count {
            let at = i * stride + 8;
            let (soff, slen) = if wide {
                (word64(&table, at, big)?, word64(&table, at + 8, big)?)
            } else {
                (word(&table, at, big)? as u64, word(&table, at + 4, big)? as u64)
            };
            let send = soff.checked_add(slen).ok_or("FAT overflow")?;
            if soff < table_end || send > file_len || ranges.iter().any(|&(a, b)| soff < b && send > a) {
                return Err("Invalid FAT slice bounds".into());
            }
            ranges.push((soff, send));
            out.push(slice_sigs(&mut file, soff, slen)?);
        }
        Ok(out)
    } else {
        Ok(vec![slice_sigs(&mut file, 0, file_len)?])
    }
}
/// Stable reason code for an arm64e binary that editing/injection refuses.
/// The app itself can be inspected; Swift localizes this code for the user.
const ARM64E_INJECTION_UNSUPPORTED: &str = "arm64e_injection_unsupported";

/// Editing parser: generic arm64 only. Every write path uses this.
fn macho(d: impl Into<MachBytes>, dylib: bool) -> Result<Mach> {
    macho_with(d.into(), dylib, false)
}
/// Read-only inspection parser: like `macho`, but an arm64e slice is accepted
/// so target discovery and capability scans can describe an arm64e app.
fn macho_inspect(d: impl Into<MachBytes>, dylib: bool) -> Result<Mach> {
    macho_with(d.into(), dylib, true)
}
fn macho_with(mut d: MachBytes, dylib: bool, inspect: bool) -> Result<Mach> {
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
        if subtype == 2 {
            // arm64e is inspected read-only; injection/editing stays arm64 only.
            if !inspect { return Err(ARM64E_INJECTION_UNSUPPORTED.into()); }
        } else {
            return Err("arm64e and specialized CPU subtypes are not supported".into());
        }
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
/// Process-private encryption proofs are bound to the complete thin header and
/// load table plus slice length, never to a path, timestamp, or consent decision.
/// FAT structure is always validated separately, including every slice.
#[derive(Default)]
struct EncryptionHeaderCache62(std::collections::VecDeque<([u8;32], bool)>);
impl EncryptionHeaderCache62 {
    fn get(&self, pin: &[u8;32]) -> Option<bool> {
        self.0.iter().find(|(key,_)| key == pin).map(|(_,value)| *value)
    }
    fn insert(&mut self, pin: [u8;32], value: bool) {
        if self.get(&pin).is_some() { return; }
        while self.0.len() >= 256 { self.0.pop_front(); }
        self.0.push_back((pin,value));
    }
}
fn encryption_header_pin62(d: &[u8], end: usize) -> Option<[u8;32]> {
    // A large valid table remains supported, but is not worth hashing on every
    // inspection. Cache memory and fingerprint work are independently bounded.
    if end > 1024 * 1024 { return None; }
    use sha2::{Digest, Sha256};
    let mut hash = Sha256::new();
    hash.update(b"mirsa-encryption62-v1");
    hash.update((d.len() as u64).to_le_bytes());
    hash.update(d.get(..end)?);
    Some(hash.finalize().into())
}
fn encryption_header_cache62() -> &'static std::sync::Mutex<EncryptionHeaderCache62> {
    static CACHE: std::sync::OnceLock<std::sync::Mutex<EncryptionHeaderCache62>> = std::sync::OnceLock::new();
    CACHE.get_or_init(|| std::sync::Mutex::new(EncryptionHeaderCache62::default()))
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
        let pin = encryption_header_pin62(d, end);
        if let Some(pin) = pin {
            if let Ok(cache) = encryption_header_cache62().lock() {
                if let Some(value) = cache.get(&pin) { return Ok(value); }
            }
        }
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
        // Errors never enter the cache. Exact table bytes bind cryptid, command
        // kinds/sizes/counts and crypt ranges; slice length binds range bounds.
        if let Some(pin) = pin {
            if let Ok(mut cache) = encryption_header_cache62().lock() { cache.insert(pin, encrypted); }
        }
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
    let a: Vec<_> = from.parent().map(|p| p.components().collect()).unwrap_or_default();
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
        let p = current.parent().ok_or("Invalid dependency source path")?.join(rest);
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
    target_checkpoint()?;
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
        target_copy_file(from, to).map_err(|e| format!("Cannot copy {} to {}: {e}", from.display(), to.display()))?;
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
    // A dependency proof depends only on this exact validated load table,
    // not file mtime, path, or the executable's unrelated payload pages.
    // Bind slice length too, and validate FAT selection/bounds before lookup.
    use sha2::{Digest, Sha256};
    type Cache = std::collections::VecDeque<([u8;32], Vec<String>)>;
    static CACHE: std::sync::OnceLock<std::sync::Mutex<Cache>> = std::sync::OnceLock::new();
    let cache = CACHE.get_or_init(|| std::sync::Mutex::new(Cache::new()));
    let mut hasher = Sha256::new();
    hasher.update(b"mirsa-dependencies62-v1");
    hasher.update((d.len() as u64).to_le_bytes());
    hasher.update(&d[..end]);
    let pin: [u8;32] = hasher.finalize().into();
    if let Ok(entries) = cache.lock() {
        if let Some((_, value)) = entries.iter().find(|(key,_)| *key == pin) {
            return Ok(value.clone());
        }
    }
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
    if let Ok(mut entries) = cache.lock() {
        while entries.len() >= 256 { entries.pop_front(); }
        entries.push_back((pin, out.clone()));
    }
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
    inject_scoped(app, executable, libraries, first, false, false)
}
pub(crate) fn inject_with_options(app: &Path, executable: &str, libraries: &[String], first: bool, replace_collisions: bool) -> Result<()> {
    inject_scoped(app, executable, libraries, first, false, replace_collisions)
}
fn alias_load_commands_for_root(_main: &Path, frameworks: &Path, root: &Path, canonical_load: &str, commands: &[Command]) -> Vec<String> {
    let Ok(rel) = root.strip_prefix(frameworks) else { return Vec::new() };
    let rel_str = rel.to_string_lossy();
    let is_root_dylib = root.parent() == Some(frameworks);
    let exec_alias = format!("@executable_path/Frameworks/{rel_str}");
    let rpath_alias = format!("@rpath/{rel_str}");
    let loader_alias = format!("@loader_path/Frameworks/{rel_str}");
    let mut out = Vec::new();
    for c in commands {
        if !matches!(c.kind, 0xc | 0x80000018 | 0x1f | 0x8000001f) { continue; }
        let Some(name) = c.name.as_deref() else { continue };
        if name == canonical_load { continue; }
        let matches = name.eq_ignore_ascii_case(canonical_load)
            || name.eq_ignore_ascii_case(&exec_alias)
            || name.eq_ignore_ascii_case(&rpath_alias)
            || name.eq_ignore_ascii_case(&loader_alias)
            || (is_root_dylib
                && name.rsplit('/').next().is_some_and(|b| b.eq_ignore_ascii_case(&rel_str))
                && name.to_ascii_lowercase().contains("frameworks/"));
        if matches && !out.iter().any(|x| x == name) {
            out.push(name.to_owned());
        }
    }
    out
}
fn inject_scoped(app: &Path, executable: &str, libraries: &[String], first: bool, explicit_targets: bool, replace_collisions: bool) -> Result<()> {
    use std::sync::atomic::{AtomicU64, Ordering};
    static BACKUP_SEQ: AtomicU64 = AtomicU64::new(0);
    let app = fs::canonicalize(app).map_err(|e| io_err(app, "canonicalize", e))?;
    let ex = relative(executable)?;
    if ex.components().count() != 1 {
        return Err("Invalid executable name".into());
    }
    let main = app.join(ex);
    let frameworks = app.join("Frameworks");
    fs::create_dir_all(&frameworks).map_err(err)?;
    if fs::symlink_metadata(&frameworks).map_err(|e| io_err(&frameworks, "stat", e))?.file_type().is_symlink() {
        return Err("Frameworks directory cannot be a symlink".into());
    }
    let mut existing_entries: BTreeMap<String, (PathBuf, fs::Metadata)> = BTreeMap::new();
    for entry in fs::read_dir(&frameworks).map_err(|e| io_err(&frameworks, "read dir", e))? {
        let entry = entry.map_err(|e| io_err(&frameworks, "read entry", e))?;
        let path = entry.path();
        let meta = fs::symlink_metadata(&path).map_err(|e| io_err(&path, "stat", e))?;
        existing_entries.insert(entry.file_name().to_string_lossy().to_ascii_lowercase(), (path, meta));
    }
    struct PlannedInjection<'a> {
        source: &'a Path,
        name_str: String,
        target: PathBuf,
        is_framework: bool,
        existing: Option<(PathBuf, fs::Metadata)>,
    }
    let mut planned = Vec::new();
    let mut batch_names = HashSet::new();
    let mut collided = Vec::new();
    for path in libraries {
        let source = Path::new(path);
        let name = source.file_name().ok_or("Invalid tweak filename")?;
        let name_str = name.to_string_lossy().into_owned();
        let name_lower = name_str.to_ascii_lowercase();
        if name_lower == "cydiasubstrate.framework" {
            return Err("CydiaSubstrate.framework is reserved for Mirsa hook engine".into());
        }
        if !batch_names.insert(name_lower.clone()) {
            return Err(format!("Duplicate tweak filename in batch: {name_str}"));
        }
        let ext = source.extension().and_then(|s| s.to_str());
        let is_framework = match ext {
            Some("dylib") => false,
            Some("framework") => true,
            _ => return Err("Select a dylib or framework executable package".into()),
        };
        let target = frameworks.join(name);
        if target.parent() != Some(frameworks.as_path()) {
            return Err("Invalid tweak filename".into());
        }
        let existing = existing_entries.get(&name_lower).cloned();
        if let Some((existing_path, meta)) = &existing {
            if meta.file_type().is_symlink() {
                return Err("Links or special files not supported".into());
            }
            if is_framework && !meta.file_type().is_dir() {
                return Err(format!("Cannot replace non-framework file with framework: {name_str}"));
            }
            if !is_framework && !meta.file_type().is_file() {
                return Err(format!("Cannot replace directory with dylib: {name_str}"));
            }
            if existing_path.parent() != Some(frameworks.as_path()) {
                return Err("Colliding entry escapes Frameworks".into());
            }
            if !collided.iter().any(|x: &String| x.eq_ignore_ascii_case(&name_str)) {
                collided.push(name_str.clone());
            }
        }
        planned.push(PlannedInjection { source, name_str, target, is_framework, existing });
    }
    if !collided.is_empty() && !replace_collisions {
        return Err(format!("MIRSA_COLLISION:{}", collided.join(",")));
    }
    let backup_parent = app.parent().ok_or("Invalid app path")?;
    let backup_dir = if planned.iter().any(|p| p.existing.is_some()) {
        let dir = backup_parent.join(format!(".mirsa-replace-backup-{}-{}", std::process::id(), BACKUP_SEQ.fetch_add(1, Ordering::Relaxed)));
        fs::create_dir(&dir).map_err(|e| io_err(&dir, "create backup dir", e))?;
        Some(dir)
    } else {
        None
    };
    let mut backups: Vec<(PathBuf, PathBuf)> = Vec::new();
    let mut created_targets: Vec<PathBuf> = Vec::new();
    let original_main = if backup_dir.is_some() { Some(fs::read(&main).map_err(|e| io_err(&main, "read", e))?) } else { None };
    let work = (|| -> Result<()> {
        let mut roots = Vec::new();
        for (idx, item) in planned.iter().enumerate() {
            if let (Some(dir), Some((existing_path, _))) = (&backup_dir, &item.existing) {
                let backup_path = dir.join(format!("{idx}-{}", item.name_str));
                fs::rename(existing_path, &backup_path).map_err(|e| io_err(existing_path, "backup existing entry", e))?;
                backups.push((existing_path.clone(), backup_path));
            }
            created_targets.push(item.target.clone());
            if item.is_framework {
                let exe = framework_executable(item.source)?;
                copy_tree(item.source, &item.target)?;
                roots.push(item.target.join(exe));
            } else {
                copy_tree(item.source, &item.target)?;
                roots.push(item.target.clone());
            }
        }
    let mut files = Vec::new();
    walk(&frameworks, &mut files)?;
    let mut names = BTreeMap::new();
    let mut ambiguous_names = HashSet::new();
    for p in files.iter().filter(|p| p.is_file()) {
        let Some(base_os) = p.file_name() else { continue };
        let base = base_os.to_string_lossy().to_string();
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
    let mut main_raw = read_macho(&main)?;
    if replace_collisions {
        let m_check = macho(read_macho(&main)?, false)?;
        let mut aliases = Vec::new();
        for root in &roots {
            let load = relative_loader(&main, root);
            for alias in alias_load_commands_for_root(&main, &frameworks, root, &load, &m_check.commands) {
                if !aliases.contains(&alias) { aliases.push(alias); }
            }
        }
        if !aliases.is_empty() {
            existing_libraries::drop_alias_loads(&mut main_raw, &aliases)?;
        }
    }
    let m = macho(main_raw, false)?;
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
    patches.insert(main.clone(), write_commands(m, commands)?);
    for (path, data) in patches {
        fs::write(&path, data).map_err(|e| io_err(&path, "write", e))?;
    }
    Ok(())
    })();
    if work.is_err() {
        for target in &created_targets {
            if let Ok(meta) = fs::symlink_metadata(target) {
                if meta.file_type().is_dir() { let _ = fs::remove_dir_all(target); }
                else { let _ = fs::remove_file(target); }
            }
        }
        for (existing_path, backup_path) in backups.into_iter().rev() {
            let _ = fs::rename(backup_path, existing_path);
        }
        if let Some(orig) = original_main {
            let _ = fs::write(&main, orig);
        }
    }
    if let Some(dir) = backup_dir {
        let _ = fs::remove_dir_all(dir);
    }
    work
}

#[derive(Deserialize)]
struct Request {
    #[serde(default)]
    cancellation_path: String,
    #[serde(default)]
    existing_library_edits: Vec<existing_libraries::Edit>,
    operation: String,
    #[serde(default)]
    source_pin: String,
    #[serde(default)]
    snapshot_root: String,
    /// Opt in on BOTH full extract and pack; absent keeps legacy behavior.
    #[serde(default)]
    reuse_compressed_entries: bool,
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
    replace_collisions: bool,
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
    let _target_cancellation = TargetCancellationScope::begin(
        if matches!(r.operation.as_str(), "extract" | "targets" | "injection_capabilities") {
            &r.cancellation_path
        } else { "" });
    target_checkpoint()?;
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
        "extract" if r.reuse_compressed_entries && !r.snapshot_root.is_empty() =>
            archive_reuse::extract_cached(Path::new(&r.input), Path::new(&r.output), Path::new(&r.snapshot_root), &r.source_pin),
        "extract" => extract_zip_options(Path::new(&r.input), Path::new(&r.output), false, r.reuse_compressed_entries),
        "release_archive_reuse" => archive_reuse::release(Path::new(&r.input)),
        "extract_proof" => extract_proof(Path::new(&r.input), Path::new(&r.output), &r.order),
        "extract_inspection" => extract_inspection(Path::new(&r.input), Path::new(&r.output)),
        "pack" => pack_options(Path::new(&r.input), Path::new(&r.output), if r.store_entries { 0 } else if r.compression_level == 0 { 6 } else { r.compression_level }, r.reuse_compressed_entries, Path::new(&r.cancellation_path)),
        "deb" => extract_deb(Path::new(&r.input), Path::new(&r.output)),
        "tweak_import" => tweak_import::prepare(Path::new(&r.input), Path::new(&r.output), Path::new(&r.cancellation_path)),
        "deb_tweak" => extract_deb_bounded(Path::new(&r.input), Path::new(&r.output), 128 * 1024 * 1024, 128 * 1024 * 1024, 20_000),
        "incoming_profile" => crate::personal_sign::incoming_ipa::inspect_profile(Path::new(&r.input),Path::new(&r.output)),
        "incoming_preview" => crate::personal_sign::incoming_ipa::inspect(Path::new(&r.input),Path::new(&r.output)),
        "replacement_candidates" => plugin_replacement::candidates(Path::new(&r.input),Path::new(r.libraries.first().ok_or("Replacement source missing")?),Path::new(&r.output)),
        "existing_libraries" => existing_libraries::inspect(Path::new(&r.input),Path::new(&r.output)),
        "injected_dylibs" => existing_libraries::inspect_injected_dylibs(Path::new(&r.input),Path::new(&r.output)),
        "edit_existing_libraries" => existing_libraries::apply(Path::new(&r.input), &r.existing_library_edits),
        "remove_existing_library_binaries" => existing_libraries::remove_selected_binaries(Path::new(&r.input), &r.existing_library_edits),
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
        "inject_plan" => tweak_targets::inject_plan_with_options(Path::new(&r.input),&r.injections,&r.order,r.use_loader,r.new_first,r.replace_collisions),
        // Patch #76 (S-6): in-place injection for the signing flow's disposable
        // extracted stage — no plan copy, no backup. The stage is thrown away
        // on failure, and the IPA (the true original) is never touched.
        "inject_plan_in_place" => tweak_targets::inject_plan_in_place_with_options(Path::new(&r.input),&r.injections,&r.order,r.use_loader,r.new_first,r.replace_collisions),
        "inject_loader" => load_control::inject_loader_with_options(Path::new(&r.input), &r.executable, &r.libraries, r.new_first, r.replace_collisions),
        "inject" => inject_with_options(Path::new(&r.input), &r.executable, &r.libraries, r.new_first, r.replace_collisions),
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
        editor_worker(move || {
            DIAGNOSTIC_LINES.with(|lines| { lines.replace(Some(Vec::new())); });
            let result = crate::signing_progress::scope(sink, || run(serde_json::from_str(&owned).map_err(err)?));
            let lines = DIAGNOSTIC_LINES.with(|lines| lines.take().unwrap_or_default());
            Ok((result, lines))
        })
    }).unwrap_or_else(|_| Err("تعذّر قراءة طلب التوقيع.".into()));
    let (result, diagnostics) = match result {
        Ok(pair) => pair,
        Err(error) => (Err(error), Vec::new()),
    };
    let mut json = match result {
        Ok(status) => serde_json::json!({"ok":true,"profile_verification":status.profile_verification,"warnings":status.warnings,"device_authorization":status.device_authorization}),
        Err(e) => serde_json::json!({"ok":false,"error":e}),
    };
    json["diagnostics"] = serde_json::json!(diagnostics);
    CString::new(json.to_string()).unwrap().into_raw()
}
#[cfg(test)]
mod tests {
#[test] fn diagnostics42_real_ffi_pack_extract_and_failure_lines() {
    let t = tempfile::tempdir().unwrap();
    let root = t.path().join("root");
    fs::create_dir_all(root.join("Payload/Test.app")).unwrap();
    fs::write(root.join("Payload/Test.app/file"), b"diagnostic fixture").unwrap();
    let output = t.path().join("test.ipa");
    let packed = ffi_json(serde_json::json!({"operation":"pack","input":root,"output":output,"store_entries":true}));
    assert_eq!(packed["ok"], true);
    let lines = packed["diagnostics"].as_array().unwrap();
    for phase in ["output-open", "output-write", "output-flush", "output-close", "enumeration", "finalize", "raw-copy=0 rewrite=1", "source-bytes=18"] {
        assert!(lines.iter().any(|line|line.as_str().unwrap().contains(phase)), "missing {}", phase);
    }
    let extracted = ffi_json(serde_json::json!({"operation":"extract","input":output,"output":t.path().join("extracted")}));
    assert_eq!(extracted["ok"], true);
    assert!(extracted["diagnostics"].as_array().unwrap().iter().any(|line|line.as_str().unwrap().contains("phase=source-read")));
    let failed = ffi_json(serde_json::json!({"operation":"extract","input":t.path().join("missing"),"output":t.path().join("fail")}));
    assert_eq!(failed["ok"], false);
    assert!(!failed["diagnostics"].as_array().unwrap().is_empty());
    let unrelated = ffi_json(serde_json::json!({"operation":"unknown","input":""}));
    assert!(unrelated["diagnostics"].as_array().unwrap().is_empty());
}
#[test] fn diagnostics42_capture_bounded_and_thread_local() {
    DIAGNOSTIC_LINES.with(|lines|{lines.replace(Some(Vec::new()));});
    for i in 0..300 { diagnostic_line(format!("bounded {}", i)); }
    assert_eq!(DIAGNOSTIC_LINES.with(|lines|lines.borrow().as_ref().unwrap().len()),256);
    std::thread::spawn(||assert!(DIAGNOSTIC_LINES.with(|lines|lines.borrow().is_none()))).join().unwrap();
    DIAGNOSTIC_LINES.with(|lines|{lines.take();});
}

#[test] fn diagnostics_io_roundtrip_and_unchanged_pack_modes() {
 let t=tempfile::tempdir().unwrap();let root=t.path().join("root");let app=root.join("Payload/Test.app");
 fs::create_dir_all(&app).unwrap();let mut seed=123456789u32;let content:Vec<u8>=(0..2*1024*1024).map(|_|{seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;seed as u8}).collect();fs::write(app.join("payload.bin"),&content).unwrap();
 for level in [0,6,9] {
 let out=t.path().join(format!("level{level}.ipa"));pack(&root,&out,level).unwrap();
 let mut zip=ZipArchive::new(File::open(&out).unwrap()).unwrap();let mut f=zip.by_name("Payload/Test.app/payload.bin").unwrap();
 assert_eq!(f.compression(),if level==0 {zip::CompressionMethod::Stored}else{zip::CompressionMethod::Deflated});
 let mut bytes=Vec::new();f.read_to_end(&mut bytes).unwrap();assert_eq!(bytes,content);drop(f);drop(zip);
 let dest=t.path().join(format!("extract{level}"));extract_zip(&out,&dest).unwrap();assert_eq!(fs::read(dest.join("Payload/Test.app/payload.bin")).unwrap(),content);
 }
}
#[test] fn diagnostics_close_flush_seek_and_thread_isolation() {
 let scope=ArchiveDiagnosticScope::begin("fixture");let t=tempfile::tempdir().unwrap();let p=t.path().join("file");
 { use std::io::Write;let mut f=DiagnosticFile::new(File::create(&p).unwrap(),true);f.write_all(b"abc").unwrap();f.flush().unwrap();f.seek(SeekFrom::Start(0)).unwrap(); }
 ARCHIVE_DIAGNOSTICS.with(|s|{let s=s.borrow();let s=s.as_ref().unwrap();assert_eq!(s.bytes[4],3);assert!(s.calls[4]>0);assert_eq!(s.calls[5],1);assert_eq!(s.calls[6],1);assert_eq!(s.calls[7],1);});
 std::thread::spawn(||{ARCHIVE_DIAGNOSTICS.with(|s|assert!(s.borrow().is_none()));}).join().unwrap();drop(scope);
 ARCHIVE_DIAGNOSTICS.with(|s|assert!(s.borrow().is_none()));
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
        // Same table is a cache hit. Editing payload bytes keeps the proof;
        // changing one load-command byte must invalidate even at same length.
        assert_eq!(dependencies(&p).unwrap(), vec!["@rpath/Foo.framework/Foo", "/usr/lib/libz.1.dylib"]);
        d[4000] = 42;
        fs::write(&p, &d).unwrap();
        assert_eq!(dependencies(&p).unwrap()[0], "@rpath/Foo.framework/Foo");
        let name_at = 32 + 24 + "@rpath/".len();
        d[name_at] = b'B';
        fs::write(&p, &d).unwrap();
        assert_eq!(dependencies(&p).unwrap()[0], "@rpath/Boo.framework/Foo");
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
    fn arm64e_is_inspectable_but_never_editable() {
        // Thin arm64e (subtype 2, including the PAC ABI high bits): read-only
        // inspection accepts the header; every editing path refuses it with
        // the stable reason code that Swift localizes.
        for subtype in [2u32, 0x8000_0002] {
            let mut d = fixture();
            put32(&mut d, 8, subtype);
            assert_eq!(macho_inspect(d.clone(), false).unwrap().subtype, 2);
            assert_eq!(macho(d, false).unwrap_err_string(), ARM64E_INJECTION_UNSUPPORTED);
        }
        // Generic arm64 still parses on both paths.
        assert_eq!(macho(fixture(), false).unwrap().subtype, 0);
        assert_eq!(macho_inspect(fixture(), false).unwrap().subtype, 0);
        // Other specialized subtypes stay rejected on both paths.
        let mut d = fixture();
        put32(&mut d, 8, 1);
        assert!(macho_inspect(d.clone(), false).is_err());
        assert!(macho(d, false).is_err());
        // FAT with arm64 + arm64e picks generic arm64 for both paths.
        let generic = fixture();
        let mut e = fixture();
        put32(&mut e, 8, 2);
        let both = fat_macho::tests::fat(&[e.clone(), generic], true, true);
        assert_eq!(macho(both.clone(), false).unwrap().subtype, 0);
        assert_eq!(macho_inspect(both, false).unwrap().subtype, 0);
        // FAT with only arm64e is inspectable and still not editable.
        let only_e = fat_macho::tests::fat(&[e], true, true);
        assert_eq!(macho_inspect(only_e.clone(), false).unwrap().subtype, 2);
        assert_eq!(macho(only_e, false).unwrap_err_string(), ARM64E_INJECTION_UNSUPPORTED);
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
    #[test] fn signing_repack_reduces_level_zero_size_without_mutating_input_or_addons() {
        let t = temp();
        let source = t.join("source.ipa");
        // Synthetic mechanism coverage, not the user's 174/510 MB archives.
        // Mix random and repetitive bytes to remain below the import ratio cap.
        let mut state = 0x12345678u32;
        let mut main = vec![0u8; 4 * 1024 * 1024];
        for (i, byte) in main.iter_mut().enumerate() {
            state ^= state << 13;
            state ^= state >> 17;
            state ^= state << 5;
            *byte = if i % 4096 < 2048 { state as u8 } else { 0x41 };
        }
        let resource = b"unchanged resource bytes";
        let addon = b"expected injected library bytes";
        let mut writer = ZipWriter::new(File::create(&source).unwrap());
        for (name, bytes) in [("Payload/Test.app/Main", main.as_slice()),
                              ("Payload/Test.app/resource.dat", resource.as_slice())] {
            writer.start_file(name, SimpleFileOptions::default()
                .compression_method(zip::CompressionMethod::Deflated)
                .compression_level(Some(6))).unwrap();
            writer.write_all(bytes).unwrap();
        }
        writer.finish().unwrap();
        let original = fs::read(&source).unwrap();
        main[0] ^= 0xff; // Model the signing mutation of a previously compressed binary.
        for with_addon in [false, true] {
            let root = t.join(format!("stage-{with_addon}"));
            extract_zip_options(&source, &root, false, true).unwrap();
            fs::write(root.join("Payload/Test.app/Main"), &main).unwrap();
            if with_addon {
                fs::create_dir(root.join("Payload/Test.app/Frameworks")).unwrap();
                fs::write(root.join("Payload/Test.app/Frameworks/Added.dylib"), addon).unwrap();
            }
            let baseline = t.join(format!("baseline-{with_addon}.ipa"));
            let corrected = t.join(format!("corrected-{with_addon}.ipa"));
            pack_options(&root, &baseline, 0, false, Path::new("")).unwrap();
            pack_options(&root, &corrected, 0, true, Path::new("")).unwrap();
            let baseline_size = fs::metadata(&baseline).unwrap().len();
            let corrected_size = fs::metadata(&corrected).unwrap().len();
            // Relative margin tolerates ZIP/backend changes but rejects STORE inflation.
            assert!(corrected_size * 10 < baseline_size * 9,
                "addon={with_addon}: corrected={corrected_size}, level0={baseline_size}");
            for output in [&baseline, &corrected] {
                let mut zip = ZipArchive::new(File::open(output).unwrap()).unwrap();
                for (name, expected) in [("Payload/Test.app/Main", main.as_slice()),
                                         ("Payload/Test.app/resource.dat", resource.as_slice())]
                    .into_iter().chain(with_addon.then_some(
                        ("Payload/Test.app/Frameworks/Added.dylib", addon.as_slice()))) {
                    let mut actual = Vec::new();
                    zip.by_name(name).unwrap().read_to_end(&mut actual).unwrap();
                    assert_eq!(actual, expected, "{name}, addon={with_addon}");
                }
                if !with_addon {
                    assert!(zip.by_name("Payload/Test.app/Frameworks/Added.dylib").is_err());
                }
            }
            assert_eq!(fs::read(&source).unwrap(), original,
                "whole input archive changed, addon={with_addon}");
        }
        fs::remove_dir_all(t).unwrap();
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
        fixture(&ipa,&[],"Main");
        // Write a real 600 MiB Deflate stream in bounded chunks, with truthful
        // sizes and CRC. Selective inspection must never decompress this entry.
        let file = fs::OpenOptions::new().read(true).write(true).open(&ipa).unwrap();
        let mut writer = ZipWriter::new_append(file).unwrap();
        writer.start_file("Payload/Test.app/Assets.car", SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated)
            .compression_level(Some(6))).unwrap();
        // A deterministic incompressible prefix keeps this valid resource
        // below the unchanged input compression-ratio limit.
        let mut chunk = [0u8; 64 * 1024];
        let mut state = 0x1234_5678_9abc_def0u64;
        for byte in &mut chunk {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            *byte = state as u8;
        }
        for _ in 0..(1024 * 1024 / chunk.len()) {
            writer.write_all(&chunk).unwrap();
        }
        chunk.fill(0);
        for _ in 0..(599 * 1024 * 1024 / chunk.len()) {
            writer.write_all(&chunk).unwrap();
        }
        drop(writer.finish().unwrap());

        // Reserve a sparse 2 MiB data region before the central directory.
        // Keep the genuine compressed size; the gap is not compressed input.
        let bytes = fs::read(&ipa).unwrap();
        let eocd = bytes.len() - 22; // This fixture has no ZIP comment.
        assert_eq!(&bytes[eocd..eocd + 4], b"PK\x05\x06");
        let central = u32::from_le_bytes(bytes[eocd + 16..eocd + 20].try_into().unwrap()) as usize;
        let mut tail = bytes[central..].to_vec();
        let new_central = 2 * 1024 * 1024;
        assert!(central < new_central);
        let relative_eocd = eocd - central;
        tail[relative_eocd + 16..relative_eocd + 20]
            .copy_from_slice(&(new_central as u32).to_le_bytes());
        let mut file = fs::OpenOptions::new().write(true).open(&ipa).unwrap();
        file.set_len(new_central as u64).unwrap();
        file.seek(SeekFrom::Start(new_central as u64)).unwrap();
        file.write_all(&tail).unwrap();
        drop(file);
        let mut archive = ZipArchive::new(File::open(&ipa).unwrap()).unwrap();
        let resource = archive.by_name("Payload/Test.app/Assets.car").unwrap();
        assert_eq!(resource.size(), 600 * 1024 * 1024);
        assert!(resource.size() <= resource.compressed_size() * 1000,
            "Fixture must satisfy the unchanged input compression-ratio guard");
        assert!(resource.data_start() + resource.compressed_size() <= new_central as u64,
            "The genuine compressed stream must fit the sparse 2 MiB data region");
        drop(resource);
        drop(archive);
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
    #[test] fn encryption_cache62_exact_table_length_and_payload_identity() {
        let mut d = thin(0);
        let pin = encryption_header_pin62(&d,56).unwrap();
        assert_eq!(encryption_status(&d),Ok(false));
        assert_eq!(encryption_header_cache62().lock().unwrap().get(&pin),Some(false));
        d[63] = 99; // Payload is not an encryption-command input.
        assert_eq!(encryption_header_pin62(&d,56),Some(pin));
        assert_eq!(encryption_status(&d),Ok(false));
        d[48..52].copy_from_slice(&1u32.to_le_bytes());
        assert_ne!(encryption_header_pin62(&d,56),Some(pin));
        assert_eq!(encryption_status(&d),Ok(true));
        d[40..44].copy_from_slice(&60u32.to_le_bytes());
        d[44..48].copy_from_slice(&4u32.to_le_bytes());
        assert_eq!(encryption_status(&d),Ok(true));
        let pin64 = encryption_header_pin62(&d,56).unwrap();
        d.pop(); // Identical header with now-invalid crypt range.
        assert_ne!(encryption_header_pin62(&d,56),Some(pin64));
        assert!(encryption_status(&d).is_err());
    }
    #[test] fn encryption_cache62_never_remembers_errors_or_skips_fat_validation() {
        let mut d = thin(37);
        d[36..40].copy_from_slice(&16u32.to_le_bytes());
        let pin = encryption_header_pin62(&d,56).unwrap();
        assert!(encryption_status(&d).is_err());
        assert_eq!(encryption_header_cache62().lock().unwrap().get(&pin),None);
        d[36..40].copy_from_slice(&24u32.to_le_bytes());
        assert_eq!(encryption_status(&d),Ok(true));
        d[16..20].copy_from_slice(&0u32.to_le_bytes());
        assert!(encryption_status(&d).is_err());
        for wide in [false,true] {
            let good = fat(thin(0),thin(1),wide);
            assert_eq!(encryption_status(&good),Ok(true));
            let mut bad=good.clone();
            let second_offset = 8 + (if wide {32} else {20}) + 8;
            if wide {bad[second_offset..second_offset+8].copy_from_slice(&0u64.to_be_bytes())}
            else {bad[second_offset..second_offset+4].copy_from_slice(&0u32.to_be_bytes())}
            assert!(encryption_status(&bad).is_err());
            let mut bad=good;bad.pop();
            assert!(encryption_status(&bad).is_err());
        }
    }
    #[test] fn encryption_cache62_supports_both_thin32_endians_and_is_bounded() {
        for cryptid in [0u32,1] {
            let mut d = vec![0u8;48];
            for (at,value) in [(0,0xfeedfaceu32),(16,1),(20,20),(28,0x21),(32,20),(44,cryptid)] {
                d[at..at+4].copy_from_slice(&value.to_le_bytes());
            }
            assert_eq!(encryption_status(&d),Ok(cryptid!=0));
            for off in (0..48).step_by(4) {d[off..off+4].reverse()}
            assert_eq!(encryption_status(&d),Ok(cryptid!=0));
        }
        let mut cache=EncryptionHeaderCache62::default();
        for i in 0..300u32 {
            let mut pin=[0u8;32];pin[..4].copy_from_slice(&i.to_le_bytes());cache.insert(pin,i%2==0);
        }
        assert_eq!(cache.0.len(),256);
        assert_eq!(cache.get(&[0u8;32]),None);
        let (pin,value)=*cache.0.back().unwrap();cache.insert(pin,!value);
        assert_eq!(cache.0.len(),256);assert_eq!(cache.get(&pin),Some(value));
        let mut large=vec![0u8;32+1024*1024+8];
        let size=(large.len()-32) as u32;
        for (at,value) in [(0,0xfeedfacfu32),(16,1),(20,size),(36,size)] {
            large[at..at+4].copy_from_slice(&value.to_le_bytes());
        }
        assert_eq!(encryption_header_pin62(&large,large.len()),None);
        assert_eq!(encryption_status(&large),Ok(false));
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
    #[test]
    fn collision_prompt_required_and_staged_replacement_dedupes_aliases() {
        let root = integration_tests::temporary();
        let app = root.join("SmallCollision.app");
        let frameworks = app.join("Frameworks");
        fs::create_dir_all(frameworks.join("VendorSDK.framework")).unwrap();
        let mut dylib_fixture = include_bytes!("../../loader/MirsaLoader.dylib").to_vec();
        put32(&mut dylib_fixture, 12, 6);
        let mut main_bytes = dylib_fixture.clone();
        put32(&mut main_bytes, 12, 2);
        let main = app.join("Main");
        fs::write(&main, &main_bytes).unwrap();
        let vendor = frameworks.join("VendorSDK.framework/VendorSDK");
        fs::write(&vendor, &dylib_fixture).unwrap();
        let vendor_orig = fs::read(&vendor).unwrap();
        let existing = frameworks.join("MirsaLiveEdit.dylib");
        let mut old_dylib = dylib_fixture.clone();
        old_dylib.extend_from_slice(b"OLD_LIVEEDIT");
        fs::write(&existing, &old_dylib).unwrap();

        let mut m = macho(read_macho(&main).unwrap(), false).unwrap();
        let mut cmds: Vec<_> = m.commands.iter().map(|c| c.data.clone()).collect();
        cmds.push(dylib_command(0xc, "@executable_path/Frameworks/MirsaLiveEdit.dylib", None).unwrap());
        m = macho(write_commands(m, cmds).unwrap(), false).unwrap();
        fs::write(&main, &m.data).unwrap();
        let orig_main = fs::read(&main).unwrap();

        let new_src = root.join("MirsaLiveEdit.dylib");
        let mut new_dylib = dylib_fixture.clone();
        new_dylib.extend_from_slice(b"NEW_LIVEEDIT_V2");
        fs::write(&new_src, &new_dylib).unwrap();

        let err = inject(&app, "Main", &[new_src.to_string_lossy().into_owned()], false).unwrap_err();
        assert_eq!(err, "MIRSA_COLLISION:MirsaLiveEdit.dylib");
        assert_eq!(fs::read(&existing).unwrap(), old_dylib);
        assert_eq!(fs::read(&main).unwrap(), orig_main);

        // Replacement preserves unrelated VendorSDK and restores on invalid replacement failure.
        let invalid_src_dir = root.join("bad_framework");
        fs::create_dir_all(&invalid_src_dir).unwrap();
        let invalid_src = invalid_src_dir.join("MirsaLiveEdit.dylib");
        fs::write(&invalid_src, b"not-macho").unwrap();
        assert!(inject_with_options(&app, "Main", &[invalid_src.to_string_lossy().into_owned()], false, true).is_err());
        assert_eq!(fs::read(&existing).unwrap(), old_dylib);
        assert_eq!(fs::read(&main).unwrap(), orig_main);

        // Confirmed replacement succeeds with new bytes and deduped canonical load command.
        inject_with_options(&app, "Main", &[new_src.to_string_lossy().into_owned()], false, true).unwrap();
        assert_eq!(fs::read(&existing).unwrap(), new_dylib);
        assert_eq!(fs::read(&vendor).unwrap(), vendor_orig);
        let deps = dependencies(&main).unwrap();
        let live_deps: Vec<_> = deps.iter().filter(|d| d.to_ascii_lowercase().contains("mirsaliveedit.dylib")).collect();
        assert_eq!(live_deps, vec!["@loader_path/Frameworks/MirsaLiveEdit.dylib"]);
        fs::remove_dir_all(root).unwrap();
    }
}

#[cfg(test)]
mod target_cancellation63_tests {
    use super::*;
    fn ffi_json(request: serde_json::Value) -> serde_json::Value {
        let request = CString::new(request.to_string()).unwrap();
        let ptr = unsafe { al_ipa_editor_run(request.as_ptr()) };
        assert!(!ptr.is_null());
        let owned = unsafe { CString::from_raw(ptr) };
        serde_json::from_slice(owned.as_bytes()).unwrap()
    }
    #[test]
    fn cancel_interrupts_stream_and_deadline_without_leaking_scope() {
        let temp = tempfile::tempdir().unwrap();
        let marker = temp.path().join("cancel");
        let scope = TargetCancellationScope::begin(marker.to_str().unwrap());
        struct CancelOnRead { marker: PathBuf, reads: usize }
        impl Read for CancelOnRead {
            fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
                self.reads += 1;
                fs::write(&self.marker, [])?;
                buffer.fill(7);
                Ok(buffer.len())
            }
        }
        let mut source = CancelOnRead { marker: marker.clone(), reads: 0 };
        assert!(target_copy(&mut source, &mut io::sink()).is_err());
        assert_eq!(source.reads, 1, "cancel must stop at the next bounded chunk");
        // Enumeration, extraction and scratch rollback all share the checkpoint.
        assert!(walk(temp.path(), &mut Vec::new()).is_err());
        fs::remove_file(&marker).unwrap();
        TARGET_CANCELLATION.with(|v| v.borrow_mut().as_mut().unwrap().1 = std::time::Instant::now());
        assert!(target_checkpoint().is_err(), "native hard deadline must work without Swift");
        drop(scope);
        assert!(target_checkpoint().is_ok(), "cancellation leaked into an unrelated operation");
    }
    #[test]
    fn ffi_cancelled_extract_does_not_create_stage_and_fresh_retry_succeeds() {
        let temp = tempfile::tempdir().unwrap();
        let marker = temp.path().join("cancel");
        let input = temp.path().join("app.ipa");
        let stage = temp.path().join("stage");
        {
            use std::io::Write;
            let mut zip = ZipWriter::new(File::create(&input).unwrap());
            zip.start_file("Payload/Test.app/test", SimpleFileOptions::default()).unwrap();
            zip.write_all(b"scan fixture").unwrap();
            zip.finish().unwrap();
        }
        fs::write(&marker, []).unwrap();
        let request = serde_json::json!({"operation":"extract","input":input,"output":stage,"cancellation_path":marker});
        let failed = ffi_json(request.clone());
        assert_eq!(failed["ok"], false);
        assert!(!stage.exists());
        fs::remove_file(&marker).unwrap();
        let retried = ffi_json(request);
        assert_eq!(retried["ok"], true, "{retried}");
        assert_eq!(fs::read(stage.join("Payload/Test.app/test")).unwrap(), b"scan fixture");
    }
}
