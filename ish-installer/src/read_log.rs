// Fixed, bounded metadata only. Never print response bodies, keys or identities.
use std::{
    fs::{File, OpenOptions},
    io::{self, Seek, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
    path::Path,
    sync::{Mutex, OnceLock},
    time::{Instant, SystemTime, UNIX_EPOCH},
};
static LOG: OnceLock<Mutex<File>> = OnceLock::new();
pub fn init(dir: &Path) -> io::Result<()> {
    let meta = std::fs::symlink_metadata(dir)?;
    if !meta.is_dir() || meta.permissions().mode() & 0o077 != 0 {
        return Err(io::Error::other(
            "diagnostic directory must already be private",
        ));
    }
    let file = OpenOptions::new()
        .create(true)
        .write(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(dir.join("read-device-debug.log"))?;
    let meta = file.metadata()?;
    if !meta.is_file() || meta.nlink() != 1 || meta.uid() != unsafe { libc::getuid() } {
        return Err(io::Error::other(
            "diagnostic path must be an owned regular single-link file",
        ));
    }
    file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    file.set_len(0)?;
    LOG.set(Mutex::new(file))
        .map_err(|_| io::Error::other("diagnostics already initialized"))?;
    record("read-device version=0.3.2 variant=verified-route-fallback local-only no-record-write");
    Ok(())
}
pub fn record(message: &str) {
    // Only fixed stages, local endpoint addresses, counters and error classes are passed to this logger.
    // Do not enable global debug: upstream messages may contain private data.
    if std::env::args().any(|a| a == "--diagnose-device") {
        std::println!("{message}");
    }
    if let Some(log) = LOG.get() {
        if let Ok(mut file) = log.lock() {
            if file.metadata().is_ok_and(|m| m.len() > 64 * 1024) {
                let _ = file.set_len(0);
                let _ = file.rewind();
            }
            let now = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis();
            let _ = writeln!(file, "{now} {message}");
            let _ = file.flush();
        }
    }
}
fn error(name: &str, err: &(dyn std::error::Error + 'static)) {
    let mut source = Some(err);
    for _ in 0..6 {
        let Some(err) = source else { break };
        if let Some(io) = err.downcast_ref::<io::Error>() {
            record(&format!(
                "stage={name} error kind={:?} os={:?}",
                io.kind(),
                io.raw_os_error()
            ));
            return;
        }
        source = err.source();
    }
    record(&format!("stage={name} error non-io (payload suppressed)"));
}
pub fn checked<T>(name: &str, result: io::Result<T>) -> io::Result<T> {
    match &result {
        Ok(_) => record(&format!("stage={name} ok")),
        Err(err) => error(name, err),
    }
    result
}
pub async fn stage<T, F>(name: &str, future: F) -> crate::Result<T>
where
    F: std::future::Future<Output = crate::Result<T>>,
{
    record(&format!("stage={name} begin"));
    let start = Instant::now();
    let result = future.await;
    match &result {
        Ok(_) => record(&format!(
            "stage={name} ok elapsed_ms={}",
            start.elapsed().as_millis()
        )),
        Err(err) => error(name, err.as_ref()),
    }
    result
}
