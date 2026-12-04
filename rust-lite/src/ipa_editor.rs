//! Bounded ZIP extraction only.
use std::{collections::{BTreeMap,HashSet},fs::{self,File},io::{self,Read},path::{Component,Path,PathBuf}};
use zip::ZipArchive;
type Result<T> = std::result::Result<T,String>;
const FILE_LIMIT:u64=512*1024*1024;
const ENTRY_LIMIT:usize=100_000;
pub(crate) const IPA_FILE_LIMIT:u64=512*1024*1024;
pub(crate) const IPA_TOTAL_LIMIT:u64=2*1024*1024*1024;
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
        fs::create_dir_all(p).map_err(err)?;
    }
    let mut out = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(err)?;
    let copied = io::copy(&mut reader.by_ref().take(size + 1), &mut out).map_err(err)?;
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
    Ok(())
}
/// Validate the whole central directory even for selective reads. No skipped
/// resource can hide traversal, links, case aliases or an expansion bomb.
fn validate_zip(zip: &mut ZipArchive<File>) -> Result<()> {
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
pub(crate) fn extract_zip(input:&Path,dest:&Path)->Result<()> {
 let mut zip=ZipArchive::new(File::open(input).map_err(err)?).map_err(err)?;
 validate_zip(&mut zip)?; fresh_dir(dest)?;
 let result=(|| { for i in 0..zip.len() { let mut f=zip.by_index(i).map_err(err)?; let out=dest.join(relative(f.name())?);
 if f.is_dir(){fs::create_dir_all(out).map_err(err)?;}else{let size=f.size();let mode=f.unix_mode().unwrap_or(0o644);checked_write_limit(&mut f,&out,size,mode,IPA_FILE_LIMIT)?;} } Ok(()) })();
 if result.is_err(){let _=fs::remove_dir_all(dest);} result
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
