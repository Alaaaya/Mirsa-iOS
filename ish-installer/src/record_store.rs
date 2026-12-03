//! Explicit pairing replacement only. No legacy fallback reader.
use crate::Result;
use std::{fs::{self, OpenOptions, File}, io::{Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt}, path::{Path, PathBuf}, os::fd::AsRawFd};

fn check_dir(dir: &Path) -> Result<()> {
    let m = fs::symlink_metadata(dir)?;
    if !m.is_dir() || m.permissions().mode() & 0o077 != 0 || m.uid() != unsafe { libc::getuid() } {
        return Err("pairing directory must be private and owned".into());
    }
    Ok(())
}
pub fn snapshot(dir: &Path) -> Result<Vec<u8>> {
    check_dir(dir)?;
    let f = OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(dir.join("pairing.plist"))?;
    let m = f.metadata()?;
    if !m.is_file() || m.nlink() != 1 || m.uid() != unsafe { libc::getuid() }
        || m.permissions().mode() & 0o077 != 0 || m.len() > 1024*1024 { return Err("unsafe pairing record".into()); }
    let mut bytes = Vec::new(); f.take(1024*1024+1).read_to_end(&mut bytes)?;
    if bytes.len() > 1024*1024 { return Err("record too large".into()); }
    Ok(bytes)
}
pub struct Lease { _file: File }
pub fn lease(dir: &Path) -> Result<Lease> {
    if !dir.exists() {
        let mut b = fs::DirBuilder::new();
        use std::os::unix::fs::DirBuilderExt;
        b.mode(0o700).create(dir)?;
    }
    check_dir(dir)?;
    let path = dir.join("pairing-write.lock");
    let file = OpenOptions::new().write(true).create(true).mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK).open(&path)?;
    let m = file.metadata()?;
    if !m.is_file() || m.nlink()!=1 || m.uid()!=unsafe {libc::getuid()} || m.permissions().mode()&0o077!=0 {
        return Err("unsafe pairing lock".into());
    }
    // Kernel-owned lock releases even on forced termination. Never unlink its inode.
    if unsafe {libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB)} != 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    Ok(Lease { _file:file })
}
pub fn publish(dir: &Path, bytes: &[u8], old: Option<&[u8]>) -> Result<()> {
    check_dir(dir)?;
    let target = dir.join("pairing.plist");
    if let Some(old) = old {
        if snapshot(dir)? != old { return Err("pairing record changed during confirmation".into()); }
        // A private COPY, not a hard link. Never read by the live loader.
        let path = dir.join(format!("pairing.legacy-{:016x}.backup", rand::random::<u64>()));
        let mut backup = OpenOptions::new().write(true).create_new(true).mode(0o600)
            .custom_flags(libc::O_NOFOLLOW).open(&path)?;
        backup.write_all(old)?; backup.sync_all()?;
    } else if fs::symlink_metadata(&target).is_ok() { return Err("record already exists".into()); }
    let tmp = dir.join(format!("pairing.{:016x}.pending", rand::random::<u64>()));
    let mut f = OpenOptions::new().write(true).create_new(true).mode(0o600)
        .custom_flags(libc::O_NOFOLLOW).open(&tmp)?;
    let result: Result<()> = (|| {
        f.write_all(bytes)?; f.sync_all()?;
        if let Some(old) = old {
            if snapshot(dir)? != old { return Err("pairing record changed before publish".into()); }
            fs::rename(&tmp, &target)?;
        } else { fs::hard_link(&tmp, &target)?; fs::remove_file(&tmp)?; }
        File::open(dir)?.sync_all()?;
        Ok(())
    })();
    if result.is_err() { let _ = fs::remove_file(&tmp); }
    result
}
#[cfg(test)]
mod tests {
    use super::*;
    fn temp() -> PathBuf { std::env::temp_dir().join(format!("mirsa-store-{:016x}",rand::random::<u64>())) }
    #[test] fn migration_backup_and_atomic_permissions() {
        let dir=temp(); let guard=lease(&dir).unwrap();
        publish(&dir,b"legacy",None).unwrap();
        let old=snapshot(&dir).unwrap();
        publish(&dir,b"schema2",Some(&old)).unwrap();
        assert_eq!(snapshot(&dir).unwrap(),b"schema2");
        let backups:Vec<_>=fs::read_dir(&dir).unwrap().map(|e|e.unwrap().path()).filter(|p|p.extension().is_some_and(|e|e=="backup")).collect();
        assert_eq!(backups.len(),1); assert_eq!(fs::read(&backups[0]).unwrap(),old);
        assert_eq!(fs::metadata(&backups[0]).unwrap().permissions().mode()&0o777,0o600);
        assert!(publish(&dir,b"bad",Some(&old)).is_err());
        assert_eq!(snapshot(&dir).unwrap(),b"schema2");
        assert!(lease(&dir).is_err()); drop(guard);fs::remove_dir_all(dir).unwrap();
    }
    #[test] fn symlink_and_shared_record_fail_without_changes() {
        let dir=temp();let guard=lease(&dir).unwrap();let foreign=dir.join("foreign");fs::write(&foreign,b"protected").unwrap();
        std::os::unix::fs::symlink(&foreign,dir.join("pairing.plist")).unwrap();
        assert!(snapshot(&dir).is_err());assert!(publish(&dir,b"bad",None).is_err());
        assert_eq!(fs::read(&foreign).unwrap(),b"protected");
        drop(guard);fs::remove_dir_all(dir).unwrap();
    }
    #[test] fn interrupted_writer_lock_is_reusable_and_snapshot_never_reads_backups() {
        let dir=temp();let lock=lease(&dir).unwrap();
        assert!(lease(&dir).is_err());drop(lock);
        let lock=lease(&dir).unwrap();
        fs::write(dir.join("pairing.legacy-fixture.backup"),b"never fallback").unwrap();
        assert!(snapshot(&dir).is_err());
        publish(&dir,b"fresh",None).unwrap();assert_eq!(snapshot(&dir).unwrap(),b"fresh");
        drop(lock);fs::remove_dir_all(dir).unwrap();
    }
    #[test] fn insecure_and_hardlinked_records_and_changed_snapshot_are_preserved() {
        let dir=temp();let _lock=lease(&dir).unwrap();publish(&dir,b"old",None).unwrap();
        let p=dir.join("pairing.plist");
        fs::set_permissions(&p,fs::Permissions::from_mode(0o644)).unwrap();
        assert!(snapshot(&dir).is_err());
        assert!(publish(&dir,b"bad",Some(b"old")).is_err());assert_eq!(fs::read(&p).unwrap(),b"old");
        fs::set_permissions(&p,fs::Permissions::from_mode(0o600)).unwrap();
        fs::hard_link(&p,dir.join("second-link")).unwrap();assert!(snapshot(&dir).is_err());
        fs::remove_file(dir.join("second-link")).unwrap();
        let old=snapshot(&dir).unwrap();fs::write(&p,b"newer").unwrap();
        assert!(publish(&dir,b"bad",Some(&old)).is_err());assert_eq!(snapshot(&dir).unwrap(),b"newer");
        fs::remove_dir_all(dir).unwrap();
    }
    #[test] fn insecure_or_symlink_directory_and_symlink_lock_are_refused() {
        let dir=temp();let lock=lease(&dir).unwrap();drop(lock);
        fs::set_permissions(&dir,fs::Permissions::from_mode(0o755)).unwrap();
        assert!(lease(&dir).is_err());fs::set_permissions(&dir,fs::Permissions::from_mode(0o700)).unwrap();
        let alias=temp();std::os::unix::fs::symlink(&dir,&alias).unwrap();assert!(lease(&alias).is_err());
        fs::remove_file(alias).unwrap();fs::remove_file(dir.join("pairing-write.lock")).unwrap();
        let foreign=dir.join("protected");fs::write(&foreign,b"keep").unwrap();
        std::os::unix::fs::symlink(&foreign,dir.join("pairing-write.lock")).unwrap();assert!(lease(&dir).is_err());
        assert_eq!(fs::read(foreign).unwrap(),b"keep");fs::remove_dir_all(dir).unwrap();
    }

}
