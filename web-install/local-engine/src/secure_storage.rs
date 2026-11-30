//! Private local storage. No storage key or value is included in diagnostic errors.
use crate::private::State;
use isideload::util::storage::SideloadingStorage;
use rootcause::prelude::*;
use sha2::{Digest, Sha256};
use std::{ffi::CString, fs::File, io::{Read, Write}, os::{fd::FromRawFd, unix::fs::MetadataExt}, sync::Arc};

pub struct SecureStorage(pub Arc<State>);
fn filename(key: &str) -> CString {
    CString::new(format!("secret-{:x}.json", Sha256::digest(key.as_bytes()))).unwrap()
}
impl SecureStorage {
    fn open(&self, name: &CString) -> Result<Option<File>, Report> {
        let fd = unsafe { libc::openat(self.0.dir_fd(), name.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC) };
        if fd < 0 {
            if std::io::Error::last_os_error().kind() == std::io::ErrorKind::NotFound { return Ok(None); }
            bail!("Private storage could not be opened");
        }
        let file = unsafe { File::from_raw_fd(fd) };
        let m = file.metadata()?;
        if !m.is_file() || m.uid() != unsafe { libc::geteuid() } || m.mode() & 0o077 != 0 || m.nlink() != 1 {
            bail!("Private storage has unsafe permissions or file type");
        }
        Ok(Some(file))
    }
}
impl SideloadingStorage for SecureStorage {
    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        let Some(file) = self.open(&filename(key))? else { return Ok(None); };
        if file.metadata()?.len() > 1_048_576 { bail!("Private storage value exceeds limit"); }
        let mut value = String::new();
        file.take(1_048_577).read_to_string(&mut value)?;
        if value.len() > 1_048_576 { bail!("Private storage value exceeds limit"); }
        Ok(Some(value))
    }
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        if value.len() > 1_048_576 { bail!("Private storage value exceeds limit"); }
        let name = filename(key);
        self.open(&name)?; // Refuse unsafe existing destination, never follow it.
        let temporary = CString::new(format!(".write-{}", uuid::Uuid::new_v4())).unwrap();
        let fd = unsafe { libc::openat(self.0.dir_fd(), temporary.as_ptr(),
            libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW | libc::O_CLOEXEC, 0o600) };
        if fd < 0 { bail!("Cannot create private atomic write"); }
        let mut file = unsafe { File::from_raw_fd(fd) };
        let result = (|| -> std::io::Result<()> {
            file.write_all(value.as_bytes())?;
            file.sync_all()?;
            let result = unsafe { libc::renameat(self.0.dir_fd(), temporary.as_ptr(), self.0.dir_fd(), name.as_ptr()) };
            if result != 0 { return Err(std::io::Error::last_os_error()); }
            if unsafe { libc::fsync(self.0.dir_fd()) } != 0 { return Err(std::io::Error::last_os_error()); }
            Ok(())
        })();
        if result.is_err() {
            unsafe { libc::unlinkat(self.0.dir_fd(), temporary.as_ptr(), 0); }
            bail!("Cannot persist private storage");
        }
        Ok(())
    }
    fn delete(&self, key: &str) -> Result<(), Report> {
        let name = filename(key);
        self.open(&name)?;
        let result = unsafe { libc::unlinkat(self.0.dir_fd(), name.as_ptr(), 0) };
        if result != 0 && std::io::Error::last_os_error().kind() != std::io::ErrorKind::NotFound {
            bail!("Cannot delete private storage");
        }
        if unsafe { libc::fsync(self.0.dir_fd()) } != 0 { bail!("Cannot sync private storage"); }
        Ok(())
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::{PermissionsExt, symlink};
    #[test]
    fn hashed_private_atomic_roundtrip() {
        let dir = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let storage = SecureStorage(Arc::new(State::open(dir.path()).unwrap()));
        assert!(storage.retrieve("a/../../secret").unwrap().is_none());
        storage.store("a/../../secret", "one").unwrap();
        storage.store("a/../../secret", "two").unwrap();
        assert_eq!(storage.retrieve("a/../../secret").unwrap().as_deref(), Some("two"));
        let entries = std::fs::read_dir(dir.path()).unwrap().map(|x| x.unwrap()).collect::<Vec<_>>();
        assert_eq!(entries.len(), 1);
        let m = entries[0].metadata().unwrap();
        assert_eq!(m.mode() & 0o777, 0o600);
        assert!(!entries[0].file_name().to_string_lossy().contains("a/"));
        storage.delete("a/../../secret").unwrap();
        assert!(storage.retrieve("a/../../secret").unwrap().is_none());
    }
    #[test]
    fn provisioning_state_isolated_by_service() {
        let dir = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let state = Arc::new(State::open(dir.path()).unwrap());
        let one = ScopedStorage { store: SecureStorage(state.clone()), scope: "one".into() };
        let two = ScopedStorage { store: SecureStorage(state), scope: "two".into() };
        one.store("provisioning", "private-one").unwrap();
        assert!(two.retrieve("provisioning").unwrap().is_none());
        two.store("provisioning", "private-two").unwrap();
        assert_eq!(one.retrieve("provisioning").unwrap().unwrap(), "private-one");
    }
    #[test]
    fn rejects_symlink_hardlink_and_public_file() {
        let dir = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let storage = SecureStorage(Arc::new(State::open(dir.path()).unwrap()));
        let name = filename("x");
        let destination = dir.path().join(name.to_str().unwrap());
        symlink("/etc/passwd", &destination).unwrap();
        assert!(storage.retrieve("x").is_err());
        assert!(storage.store("x", "bad").is_err());
        std::fs::remove_file(&destination).unwrap();
        storage.store("x", "safe").unwrap();
        std::fs::hard_link(&destination, dir.path().join("link")).unwrap();
        assert!(storage.store("x", "bad").is_err());
        std::fs::remove_file(dir.path().join("link")).unwrap();
        std::fs::set_permissions(&destination, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(storage.retrieve("x").is_err());
        assert!(storage.store("x", "bad").is_err());
    }
}

/// Keep third-party provisioning state isolated when the chosen server changes.
pub struct ScopedStorage { pub store: SecureStorage, pub scope: String }
impl SideloadingStorage for ScopedStorage {
    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> { self.store.retrieve(&format!("{}/{}", self.scope, key)) }
    fn store(&self, key: &str, value: &str) -> Result<(), Report> { self.store.store(&format!("{}/{}", self.scope, key), value) }
    fn delete(&self, key: &str) -> Result<(), Report> { self.store.delete(&format!("{}/{}", self.scope, key)) }
}
