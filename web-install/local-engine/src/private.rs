use crate::{err, Result};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Component, Path, PathBuf};

pub struct State(PathBuf, File);
impl State {
    pub fn open(path: &Path) -> Result<Self> {
        if !path.is_absolute() || path.components().any(|c| matches!(c, Component::ParentDir)) {
            return Err(err("STATE_PATH", "State directory must be an absolute path without parent traversal."));
        }
        let mut walked = PathBuf::new();
        for part in path.components() {
            walked.push(part.as_os_str());
            match fs::symlink_metadata(&walked) {
                Ok(m) if m.is_dir() && !m.file_type().is_symlink() => (),
                Ok(_) => return Err(err("STATE_PATH", "State path must contain only real directories, not symbolic links.")),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                    fs::DirBuilder::new().mode(0o700).create(&walked)
                        .map_err(|_| err("STATE_CREATE", "Cannot create private state directory."))?;
                }
                Err(_) => return Err(err("STATE_PATH", "Cannot inspect state directory.")),
            }
        }
        let m = fs::symlink_metadata(path).map_err(|_| err("STATE_PATH", "Cannot inspect state directory."))?;
        // geteuid has no memory safety preconditions.
        if m.uid() != unsafe { libc::geteuid() } || m.permissions().mode() & 0o077 != 0 {
            return Err(err("STATE_PERMISSIONS", "State directory must be owned by this user and mode 0700. Permissions were not changed automatically."));
        }
        let dir = OpenOptions::new().read(true).custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
            .open(path).map_err(|_| err("STATE_PATH", "Cannot retain private directory handle."))?;
        let retained = dir.metadata().map_err(|_| err("STATE_PATH", "Cannot inspect retained directory."))?;
        if retained.ino() != m.ino() || retained.dev() != m.dev() { return Err(err("STATE_PATH", "Private directory changed while opening.")); }
        Ok(Self(path.to_path_buf(), dir))
    }
    #[cfg(feature = "experimental-signing")]
    pub fn dir_fd(&self) -> std::os::fd::RawFd {
        use std::os::fd::AsRawFd;
        self.1.as_raw_fd()
    }
    pub fn read_pair(&self) -> Result<Vec<u8>> {
        read_secret(&self.0.join("pairing.json"))
    }

    pub fn save_pair(&self, bytes: &[u8]) -> Result<()> {
        let mut tmp = tempfile::NamedTempFile::new_in(&self.0)
            .map_err(|_| err("STATE_WRITE", "Cannot create private pairing record."))?;
        tmp.as_file().set_permissions(fs::Permissions::from_mode(0o600))
            .map_err(|_| err("STATE_WRITE", "Cannot protect pairing record."))?;
        tmp.write_all(bytes).and_then(|_| tmp.as_file().sync_all())
            .map_err(|_| err("STATE_WRITE", "Cannot save pairing record."))?;
        tmp.persist_noclobber(self.0.join("pairing.json"))
            .map_err(|_| err("PAIRING_EXISTS", "Pairing record already exists or cannot be saved. It was not overwritten."))?;
        File::open(&self.0).and_then(|f| f.sync_all())
            .map_err(|_| err("STATE_WRITE", "Cannot sync state directory."))?;
        Ok(())
    }
    pub fn pair_exists(&self) -> bool { self.0.join("pairing.json").symlink_metadata().is_ok() }
    fn open_private(&self, name: &str, create: bool) -> Result<File> {
        let file = OpenOptions::new().read(true).write(create).create(create).mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
            .open(self.0.join(name))
            .map_err(|_| err("STATE_READ", "Cannot open private state file. A saved pairing record is required."))?;
        let m = file.metadata().map_err(|_| err("STATE_READ", "Cannot inspect state file."))?;
        if !m.is_file() || m.uid() != unsafe { libc::geteuid() } || m.mode() & 0o077 != 0 || m.nlink() != 1 {
            return Err(err("STATE_PERMISSIONS", "Private state files must be regular, singly linked, owned by this user, and mode 0600."));
        }
        Ok(file)
    }
    pub fn lock(&self) -> Result<File> {
        let file = self.open_private("operation.lock", true)?;
        use std::os::fd::AsRawFd;
        // flock only uses a valid file descriptor retained by the returned guard.
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
            return Err(err("STATE_BUSY", "Another local engine operation is active."));
        }
        Ok(file)
    }
}
pub fn read_secret(path: &Path) -> Result<Vec<u8>> {
    let mut file = OpenOptions::new().read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
        .open(path).map_err(|_| err("STATE_READ", "Cannot open private pairing file."))?;
    let m = file.metadata().map_err(|_| err("STATE_READ", "Cannot inspect private pairing file."))?;
    if !m.is_file() || m.uid() != unsafe { libc::geteuid() } || m.mode() & 0o077 != 0 || m.nlink() != 1 {
        return Err(err("STATE_PERMISSIONS", "Private pairing file must be regular, singly linked, owned by this user, and mode 0600."));
    }
    if m.len() > 1_048_576 { return Err(err("PAIRING_SIZE", "Pairing record is too large.")); }
    let mut data = Vec::new();
    (&mut file).take(1_048_577).read_to_end(&mut data)
        .map_err(|_| err("STATE_READ", "Cannot read private pairing file."))?;
    if data.len() > 1_048_576 { return Err(err("PAIRING_SIZE", "Pairing record is too large.")); }
    Ok(data)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn private_roundtrip_and_no_overwrite() {
        let dir = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let state = State::open(dir.path()).ok().unwrap();
        state.save_pair(b"private").ok().unwrap();
        assert_eq!(state.read_pair().ok().unwrap(), b"private");
        assert!(state.save_pair(b"replacement").is_err());
    }
    #[test]
    fn refuses_public_state_and_symlinks() {
        let dir = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o755)).unwrap();
        assert!(State::open(dir.path()).is_err());
        let parent = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        std::os::unix::fs::symlink(dir.path(), parent.path().join("linked")).unwrap();
        assert!(State::open(&parent.path().join("linked")).is_err());
    }
    #[test]
    fn lock_excludes_other_operations() {
        let dir = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let state = State::open(dir.path()).ok().unwrap();
        let guard = state.lock().ok().unwrap();
        assert!(state.lock().is_err());
        drop(guard);
        assert!(state.lock().is_ok());
    }
    #[test]
    fn refuses_symlinked_record() {
        let dir = tempfile::Builder::new().permissions(std::fs::Permissions::from_mode(0o700)).tempdir().unwrap();
        let state = State::open(dir.path()).ok().unwrap();
        std::os::unix::fs::symlink("/etc/passwd", dir.path().join("pairing.json")).unwrap();
        assert!(state.read_pair().is_err());
    }
}
