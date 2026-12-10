//! Paired development-app Documents/Library snapshots. Never uninstalls or removes
//! remote files. Restore merges, atomically replacing individual regular files.
//! Close the target app first: AFC has no filesystem snapshot or no-follow open.
use std::{collections::BTreeSet, fs::File, io::{Read, Write}, path::Path};
use idevice::services::{afc::{AfcClient, FileInfo, errors::AfcError, opcode::AfcFopenMode},
    house_arrest::HouseArrestClient, installation_proxy::InstallationProxyClient,
    misagent::MisagentClient};
use idevice::IdeviceError;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use unicode_normalization::UnicodeNormalization;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use zip::{ZipArchive, ZipWriter, write::SimpleFileOptions};
use crate::exploit::AppDeviceTunnel;

const MAX_FILES: usize = 20_000;
const MAX_FILE: u64 = 256 * 1024 * 1024;
const MAX_TOTAL: u64 = 2 * 1024 * 1024 * 1024;
const MAX_MANIFEST: u64 = 8 * 1024 * 1024;
const CHUNK: usize = 64 * 1024;
type Result<T> = std::result::Result<T, String>;
fn err(e: impl std::fmt::Display) -> String { e.to_string() }
fn device_err(e: IdeviceError) -> String { format!("App data unavailable: {e:?}") }

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct Identity { bundle_id: String, team: String, application_id: String, pairing_sha256: String }
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Entry { path: String, directory: bool, size: u64, sha256: String }
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest { version: u32, identity: Identity, entries: Vec<Entry> }
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RestoreRequest { bundle_id: String, archive_path: String }

fn valid_id(s: &str) -> bool {
    !s.is_empty() && s.len() <= 255 && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-')
        && s.split('.').all(|s| !s.is_empty())
}
fn path_key(s: &str) -> String {
    caseless::default_case_fold_str(&s.nfc().collect::<String>()).nfc().collect()
}
fn safe_path(s: &str) -> bool {
    s.len() <= 1024 && !s.contains(['\\', '\0', ':']) && !s.chars().any(char::is_control)
        && s.split('/').count() <= 32
        && s.split('/').all(|p| !p.is_empty() && p != "." && p != "..")
        && matches!(s.split('/').next(), Some("Documents" | "Library"))
}
fn regular(info: &FileInfo) -> bool {
    info.st_ifmt == "S_IFREG" && info.st_link_target.is_none() && info.st_nlink == "1"
}
fn directory(info: &FileInfo) -> bool { info.st_ifmt == "S_IFDIR" && info.st_link_target.is_none() }
fn missing(e: &IdeviceError) -> bool { matches!(e, IdeviceError::Afc(AfcError::ObjectNotFound)) }

fn observed_identity(bundle: &str, value: &plist::Value, pairing: &[u8]) -> Result<Identity> {
    let d = value.as_dictionary().ok_or("Installed app metadata unavailable")?;
    let field = |k: &str| d.get(k).and_then(plist::Value::as_string);
    if field("ApplicationType") != Some("User") || field("CFBundleIdentifier") != Some(bundle) {
        return Err("Backups allow only the exact installed user app".into());
    }
    let e = d.get("Entitlements").and_then(plist::Value::as_dictionary);
    let entitlement = |k: &str| e.and_then(|e| e.get(k)).and_then(plist::Value::as_string);
    let root_team = field("TeamIdentifier").or_else(|| d.get("TeamIdentifier")?.as_array()
        .filter(|a| a.len() == 1)?[0].as_string());
    let team = entitlement("com.apple.developer.team-identifier").or(root_team)
        .filter(|s| valid_id(s)).ok_or("Installed signing team is unknown")?;
    let app_id = entitlement("application-identifier").or(field("ApplicationIdentifier"))
        .filter(|s| valid_id(s)).ok_or("Installed signing identity is unknown")?;
    if root_team.is_some_and(|s| s != team) || field("ApplicationIdentifier").is_some_and(|s| s != app_id)
        || app_id.split_once('.').map(|(_, id)| id) != Some(bundle) {
        return Err("Installed signing identity conflicts".into());
    }
    Ok(Identity { bundle_id: bundle.into(), team: team.into(), application_id: app_id.into(),
        pairing_sha256: hex::encode(Sha256::digest(pairing)) })
}
fn profile_matches(p: &plist::Dictionary, id: &Identity, uuid: &str) -> bool {
    let Some(e) = p.get("Entitlements").and_then(plist::Value::as_dictionary) else { return false };
    p.get("UUID").and_then(plist::Value::as_string) == Some(uuid)
        && e.get("get-task-allow").and_then(plist::Value::as_boolean) == Some(true)
        && e.get("application-identifier").and_then(plist::Value::as_string) == Some(&id.application_id)
        && e.get("com.apple.developer.team-identifier").and_then(plist::Value::as_string) == Some(&id.team)
}
async fn authorize(t: &mut AppDeviceTunnel, pairing: &[u8], bundle: &str) -> Result<Identity> {
    if !valid_id(bundle) { return Err("Invalid installed bundle ID".into()); }
    let mut client: InstallationProxyClient = super::dev_connect(t).await?;
    let apps = client.get_apps(Some("User"), Some(vec![bundle.into()])).await.map_err(device_err)?;
    let app = apps.get(bundle).ok_or("Managed signed app is not installed")?;
    let id = observed_identity(bundle, app, pairing)?;
    let uuid = app.as_dictionary().and_then(|d| d.get("ProfileUUID"))
        .and_then(plist::Value::as_string).ok_or("Installed development profile identity is unknown")?;
    let mut client: MisagentClient = super::dev_connect(t).await?;
    let profiles = client.copy_all().await.map_err(device_err)?;
    if !profiles.iter().filter_map(|p| super::profile_plist(p)).any(|p| profile_matches(&p, &id, uuid)) {
        return Err("Only installed development-signed user apps can be backed up; matching profile unavailable".into());
    }
    Ok(id)
}

// Check every existing ancestor before every remote operation. Refuse all links,
// special files and type conflicts. A missing child is not a permission failure.
async fn checked(c: &mut AfcClient, path: &str, allow_missing: bool) -> Result<Option<FileInfo>> {
    if !safe_path(path) { return Err("Unsafe container path".into()); }
    let components: Vec<_> = path.split('/').collect();
    for n in 1..=components.len() {
        let part = components[..n].join("/");
        match c.get_file_info(part).await {
            Ok(info) => {
                if n < components.len() && !directory(&info) || !(directory(&info) || regular(&info)) {
                    return Err("Container contains a link, special file or unsafe ancestor".into());
                }
                if n == components.len() { return Ok(Some(info)); }
            }
            Err(e) if allow_missing && missing(&e) => return Ok(None),
            Err(e) => return Err(device_err(e)),
        }
    }
    Err("Empty container path".into())
}

// Close device FDs on normal/error paths, before propagating an error.
async fn read_remote(c: &mut AfcClient, path: &str, expected: u64, sink: &mut impl Write) -> Result<String> {
    let mut file = c.open(path, AfcFopenMode::RdOnly).await.map_err(device_err)?;
    let result: Result<String> = async {
        let mut hash = Sha256::new(); let mut count = 0u64; let mut buffer = vec![0; CHUNK];
        loop {
            let n = file.read(&mut buffer).await.map_err(err)?;
            if n == 0 { break; }
            count += n as u64;
            if count > expected { return Err("App data changed or exceeded its declared size".into()); }
            hash.update(&buffer[..n]); sink.write_all(&buffer[..n]).map_err(err)?;
        }
        if count != expected { return Err("App data was truncated during transfer".into()); }
        Ok(hex::encode(hash.finalize()))
    }.await;
    let closed = file.close().await.map_err(device_err);
    let hash = result?; closed?; Ok(hash)
}
async fn write_remote(c: &mut AfcClient, path: &str, source: &Path) -> Result<()> {
    let mut local = File::open(source).map_err(err)?;
    let mut remote = c.open(path, AfcFopenMode::WrOnly).await.map_err(device_err)?;
    let result = async {
        let mut buffer = vec![0; CHUNK];
        loop {
            let n = local.read(&mut buffer).map_err(err)?;
            if n == 0 { break; }
            remote.write_all(&buffer[..n]).await.map_err(err)?;
        }
        remote.flush().await.map_err(err)
    }.await;
    let closed = remote.close().await.map_err(device_err);
    result?; closed
}

async fn snapshot(c: &mut AfcClient, id: &Identity, destination: &Path) -> Result<Manifest> {
    let parent = destination.parent().ok_or("Invalid backup destination")?.canonicalize().map_err(err)?;
    let mut tmp = tempfile::NamedTempFile::new_in(parent).map_err(err)?;
    let mut zip = ZipWriter::new(tmp.as_file_mut());
    let options = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored).unix_permissions(0o600);
    let mut stack = vec!["Library".to_string(), "Documents".to_string()];
    let mut entries = Vec::new();
    let mut seen = BTreeSet::new();
    let mut total = 0u64;
    let mut inventories = Vec::new();
    while let Some(path) = stack.pop() {
        if entries.len() >= MAX_FILES || !safe_path(&path) || !seen.insert(path_key(&path)) {
            return Err("Backup exceeds entry/path limits or contains duplicate paths".into());
        }
        let info = checked(c, &path, false).await?.ok_or("Missing container entry")?;
        if directory(&info) {
            zip.add_directory(format!("{path}/"), options).map_err(err)?;
            let children = c.list_dir(&path).await.map_err(device_err)?;
            if children.len() > MAX_FILES || stack.len() + children.len() + entries.len() > MAX_FILES + 2 {
                return Err("Backup exceeds file count limit".into());
            }
            inventories.push((path.clone(), info.modified, children.clone()));
            for child in children {
                if child == "." || child == ".." { continue; }
                if child.is_empty() || child.contains('/') { return Err("Invalid AFC child name".into()); }
                stack.push(format!("{path}/{child}"));
            }
            entries.push(Entry { path, directory: true, size: 0, sha256: String::new() });
        } else {
            let size = info.size as u64;
            total = total.checked_add(size).ok_or("Backup size overflow")?;
            if size > MAX_FILE || total > MAX_TOTAL { return Err("Backup exceeds 256 MiB/file or 2 GiB total".into()); }
            zip.start_file(&path, options).map_err(err)?;
            let hash = read_remote(c, &path, size, &mut zip).await?;
            let after = checked(c, &path, false).await?.ok_or("App data disappeared")?;
            if after.size != info.size || after.modified != info.modified || !regular(&after) {
                return Err("App changed while backing up; close it and retry".into());
            }
            entries.push(Entry { path, directory: false, size, sha256: hash });
        }
    }
    for (path, modified, mut before) in inventories {
        let info = checked(c, &path, false).await?.ok_or("Container directory disappeared")?;
        let mut after = c.list_dir(&path).await.map_err(device_err)?;
        before.sort(); after.sort();
        if info.modified != modified || before != after { return Err("App changed while backing up; close it and retry".into()); }
    }
    let manifest = Manifest { version: 1, identity: id.clone(), entries };
    let bytes = serde_json::to_vec(&manifest).map_err(err)?;
    if bytes.len() as u64 > MAX_MANIFEST { return Err("Backup manifest too large".into()); }
    zip.start_file("mirsa-backup.json", options).map_err(err)?;
    zip.write_all(&bytes).map_err(err)?;
    zip.finish().map_err(err)?;
    tmp.as_file().sync_all().map_err(err)?;
    tmp.persist_noclobber(destination).map_err(err)?;
    Ok(manifest)
}

fn validate_manifest(m: &Manifest, id: &Identity) -> Result<()> {
    if m.version != 1 || &m.identity != id || m.entries.len() > MAX_FILES {
        return Err("Backup version/device/app/signing identity does not match".into());
    }
    let mut seen = BTreeSet::new();
    let mut dirs = BTreeSet::new();
    let mut total = 0u64;
    for e in &m.entries {
        if !safe_path(&e.path) || !seen.insert(path_key(&e.path)) || e.size > MAX_FILE
            || e.directory && (e.size != 0 || !e.sha256.is_empty())
            || !e.directory && (e.sha256.len() != 64 || !e.sha256.bytes().all(|b| b.is_ascii_hexdigit())) {
            return Err("Unsafe or duplicate backup entry".into());
        }
        if e.directory { dirs.insert(e.path.clone()); }
        total = total.checked_add(e.size).ok_or("Backup size overflow")?;
    }
    if total > MAX_TOTAL || !dirs.contains("Documents") || !dirs.contains("Library") { return Err("Incomplete or oversized backup".into()); }
    for e in &m.entries {
        if let Some((parent, _)) = e.path.rsplit_once('/') {
            if !dirs.contains(parent) { return Err("Missing directory or file/directory conflict in backup".into()); }
        }
    }
    Ok(())
}

// Fully validate sizes, paths, entry types, CRC and SHA before any device writes.
fn stage_archive(path: &Path, id: &Identity) -> Result<(Manifest, tempfile::TempDir)> {
    let metadata = std::fs::symlink_metadata(path).map_err(err)?;
    if !metadata.is_file() || metadata.len() > MAX_TOTAL + MAX_MANIFEST + 32 * 1024 * 1024 { return Err("Invalid backup archive".into()); }
    let mut zip = ZipArchive::new(File::open(path).map_err(err)?).map_err(err)?;
    if zip.len() > MAX_FILES + 1 { return Err("Too many archive entries".into()); }
    let mut bytes = Vec::new();
    zip.by_name("mirsa-backup.json").map_err(err)?.take(MAX_MANIFEST + 1).read_to_end(&mut bytes).map_err(err)?;
    if bytes.len() as u64 > MAX_MANIFEST { return Err("Manifest exceeds limit".into()); }
    let manifest: Manifest = serde_json::from_slice(&bytes).map_err(err)?;
    validate_manifest(&manifest, id)?;
    if zip.len() != manifest.entries.len() + 1 { return Err("Archive/manifest entry count mismatch".into()); }
    let stage = tempfile::tempdir().map_err(err)?;
    let mut names = BTreeSet::new();
    for i in 0..zip.len() {
        let entry = zip.by_index(i).map_err(err)?;
        if !names.insert(entry.name().to_string()) || entry.is_symlink()
            || entry.unix_mode().is_some_and(|m| !matches!(m & 0o170000, 0 | 0o040000 | 0o100000)) {
            return Err("Duplicate, linked or special archive entry".into());
        }
    }
    for e in &manifest.entries {
        let name = if e.directory { format!("{}/", e.path) } else { e.path.clone() };
        let mut entry = zip.by_name(&name).map_err(err)?;
        if entry.is_dir() != e.directory || entry.size() != e.size { return Err("Archive entry type/size mismatch".into()); }
        let dest = stage.path().join(&e.path);
        if e.directory { std::fs::create_dir_all(dest).map_err(err)?; continue; }
        std::fs::create_dir_all(dest.parent().unwrap()).map_err(err)?;
        let mut file = File::create(dest).map_err(err)?;
        let mut hash = Sha256::new();
        let mut read = 0u64;
        let mut buffer = vec![0; CHUNK];
        loop {
            let n = entry.read(&mut buffer).map_err(err)?;
            if n == 0 { break; }
            read += n as u64;
            if read > e.size { return Err("Expanded file exceeds declared bound".into()); }
            hash.update(&buffer[..n]); file.write_all(&buffer[..n]).map_err(err)?;
        }
        if read != e.size || hex::encode(hash.finalize()) != e.sha256 { return Err("Backup content hash mismatch".into()); }
    }
    Ok((manifest, stage))
}

async fn restore(c: &mut AfcClient, manifest: &Manifest, stage: &Path) -> Result<()> {
    // Preflight every destination before the first modification.
    for e in &manifest.entries {
        if let Some(info) = checked(c, &e.path, true).await? {
            if directory(&info) != e.directory { return Err("Restore destination type conflict".into()); }
        }
    }
    let mut sorted: Vec<_> = manifest.entries.iter().collect();
    sorted.sort_by_key(|e| (e.path.split('/').count(), !e.directory, &e.path));
    for e in sorted {
        if e.directory {
            if checked(c, &e.path, true).await?.is_none() { c.mk_dir(&e.path).await.map_err(device_err)?; }
            continue;
        }
        checked(c, &e.path, true).await?;
        let (parent, _) = e.path.rsplit_once('/').ok_or("Invalid restore file")?;
        // Unique, previously nonexistent staging name. No remote remove calls,
        // even on failure. A failed restore may leave a clearly named temp file.
        let nonce = tempfile::NamedTempFile::new().map_err(err)?;
        let tag = nonce.path().file_name().unwrap().to_string_lossy();
        let temp = format!("{parent}/.mirsa-restore-{tag}");
        if checked(c, &temp, true).await?.is_some() { return Err("Restore staging path already exists".into()); }
        write_remote(c, &temp, &stage.join(&e.path)).await?;
        let info = checked(c, &temp, false).await?.ok_or("Restore staging file disappeared")?;
        if !regular(&info) || info.size as u64 != e.size { return Err("Restore staging size mismatch".into()); }
        if read_remote(c, &temp, e.size, &mut std::io::sink()).await? != e.sha256 {
            return Err("Restore staging verification failed".into());
        }
        checked(c, &e.path, true).await?;
        c.rename(temp, &e.path).await.map_err(device_err)?;
    }
    Ok(())
}

pub(super) async fn run(t: &mut AppDeviceTunnel, pairing: &[u8], kind: &str, arg: &str, out: &str) -> Result<serde_json::Value> {
    let request = if kind == "app_data_restore" { Some(serde_json::from_str::<RestoreRequest>(arg).map_err(err)?) } else { None };
    let bundle = request.as_ref().map(|r| r.bundle_id.as_str()).unwrap_or(arg);
    let id = authorize(t, pairing, bundle).await?;
    let staged = request.as_ref().map(|r| stage_archive(Path::new(&r.archive_path), &id)).transpose()?;
    let house: HouseArrestClient = super::dev_connect(t).await?;
    // Do not fall back to VendDocuments: that would silently omit Library.
    let mut afc = house.vend_container(bundle).await.map_err(device_err)?;
    let safety = snapshot(&mut afc, &id, Path::new(out)).await?;
    if let Some((manifest, stage)) = staged {
        restore(&mut afc, &manifest, stage.path()).await.map_err(|e|
            format!("Restore stopped and may be partial. Safety snapshot: {out}. {e}"))?;
        Ok(serde_json::json!({"complete": true, "restored": true, "safety_snapshot": out, "files": manifest.entries.len()}))
    } else {
        Ok(serde_json::json!({"complete": true, "archive": out, "files": safety.entries.len()}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn identity() -> Identity { Identity { bundle_id: "com.test.app".into(), team: "TEAM".into(), application_id: "TEAM.com.test.app".into(), pairing_sha256: "pair".into() } }
    fn manifest() -> Manifest { Manifest { version: 1, identity: identity(), entries: ["Documents", "Library"].iter().map(|p| Entry { path: p.to_string(), directory: true, size: 0, sha256: String::new() }).collect() } }
    #[test] fn paths_are_scoped_and_bounded() {
        for p in ["../Documents", "/Documents/a", "Library/../a", "Documents//a", "Documents/./a", "Documents/a\\b", "tmp/a", "Library/a\0b", "Library/c:d", "Documents/a\nb"] { assert!(!safe_path(p), "{p:?}"); }
        assert!(safe_path("Library/Application Support/data.db"));
        assert!(!safe_path(&format!("Documents/{}", "a/".repeat(40))));
    }
    #[test] fn manifest_requires_complete_scoped_identity() {
        let mut m = manifest(); assert!(validate_manifest(&m, &identity()).is_ok());
        m.identity.team = "OTHER".into(); assert!(validate_manifest(&m, &identity()).is_err());
        m = manifest(); m.entries.pop(); assert!(validate_manifest(&m, &identity()).is_err());
        m = manifest(); m.entries.push(m.entries[0].clone()); assert!(validate_manifest(&m, &identity()).is_err());
        m = manifest(); m.entries.push(Entry { path: "Library/missing/file".into(), directory: false, size: 1, sha256: "a".repeat(64) }); assert!(validate_manifest(&m, &identity()).is_err());
        m.entries[2].path = "Library/file".into(); m.entries[2].size = MAX_FILE + 1; assert!(validate_manifest(&m, &identity()).is_err());
    }
    #[test] fn identity_rejects_system_missing_and_conflicting_signers() {
        let mut d = plist::Dictionary::new();
        d.insert("CFBundleIdentifier".into(), "com.test.app".into()); d.insert("ApplicationType".into(), "System".into());
        assert!(observed_identity("com.test.app", &d.clone().into(), b"pair").is_err());
        d.insert("ApplicationType".into(), "User".into());
        assert!(observed_identity("com.test.app", &d.clone().into(), b"pair").is_err());
        d.insert("TeamIdentifier".into(), "TEAM".into()); d.insert("ApplicationIdentifier".into(), "TEAM.com.test.app".into());
        assert!(observed_identity("com.test.app", &d.clone().into(), b"pair").is_ok());
        d.insert("ApplicationIdentifier".into(), "TEAM.com.other".into());
        assert!(observed_identity("com.test.app", &d.into(), b"pair").is_err());
    }
    #[test] fn profile_requires_exact_development_grant() {
        let mut p = plist::Dictionary::new(); let mut e = plist::Dictionary::new();
        p.insert("UUID".into(), "uuid".into());
        e.insert("get-task-allow".into(), true.into()); e.insert("application-identifier".into(), "TEAM.com.test.app".into());
        e.insert("com.apple.developer.team-identifier".into(), "TEAM".into()); p.insert("Entitlements".into(), e.clone().into());
        assert!(profile_matches(&p, &identity(), "uuid")); assert!(!profile_matches(&p, &identity(), "wrong"));
        e.insert("get-task-allow".into(), false.into()); p.insert("Entitlements".into(), e.into()); assert!(!profile_matches(&p, &identity(), "uuid"));
    }
}

/// Bounded legacy local-container extraction into an empty disposable directory.
/// No device/tunnel required. Never uses the permissive general IPA unzip helper.
pub(super) fn stage_local(arg: &str, out: &str) -> Result<serde_json::Value> {
    let req: RestoreRequest = serde_json::from_str(arg).map_err(err)?;
    if !valid_id(&req.bundle_id) { return Err("Invalid local app ID".into()); }
    let metadata = std::fs::symlink_metadata(&req.archive_path).map_err(err)?;
    if !metadata.is_file() || metadata.len() > MAX_TOTAL + 32 * 1024 * 1024 { return Err("Invalid local archive".into()); }
    let mut zip = ZipArchive::new(File::open(&req.archive_path).map_err(err)?).map_err(err)?;
    if zip.len() > MAX_FILES { return Err("Too many local backup entries".into()); }
    let dest = Path::new(out);
    if !std::fs::symlink_metadata(dest).map_err(err)?.is_dir() || std::fs::read_dir(dest).map_err(err)?.next().is_some() {
        return Err("Restore staging must be an empty directory".into());
    }
    let mut seen = BTreeSet::new(); let mut total = 0u64;
    let prefix = format!("{}/", req.bundle_id);
    for i in 0..zip.len() {
        let mut e = zip.by_index(i).map_err(err)?;
        let raw = e.name().to_string();
        let raw = raw.strip_prefix(&prefix).unwrap_or(&raw).trim_end_matches('/');
        if raw.is_empty() && e.is_dir() { continue; }
        if !safe_path(&format!("Documents/{raw}")) || !seen.insert(path_key(raw)) || e.is_symlink()
            || e.unix_mode().is_some_and(|m| !matches!(m & 0o170000, 0 | 0o040000 | 0o100000))
            || e.size() > MAX_FILE { return Err("Unsafe local backup entry".into()); }
        total = total.checked_add(e.size()).ok_or("Local archive size overflow")?;
        if total > MAX_TOTAL { return Err("Local backup exceeds transfer limit".into()); }
        let target = dest.join(raw);
        if e.is_dir() { std::fs::create_dir_all(target).map_err(err)?; continue; }
        std::fs::create_dir_all(target.parent().ok_or("Invalid local target")?).map_err(err)?;
        let expected = e.size(); let mut count = 0u64;
        let mut file = File::options().write(true).create_new(true).open(target).map_err(err)?;
        let mut buffer = vec![0; CHUNK];
        loop {
            let n = e.read(&mut buffer).map_err(err)?;
            if n == 0 { break; }
            count += n as u64;
            if count > expected { return Err("Local archive expanded beyond declared size".into()); }
            file.write_all(&buffer[..n]).map_err(err)?;
        }
        if count != expected { return Err("Truncated local archive".into()); }
    }
    Ok(serde_json::json!({"complete": true}))
}

#[cfg(test)]
#[path = "app_data_backup_tests.rs"]
mod transfer_tests;
