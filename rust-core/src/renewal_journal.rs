//! One atomic, fsynced operation receipt. No secrets or append-only reports.
use serde_json::Value;
use std::{
    fs::{self, File, OpenOptions},
    io::Write,
    path::Path,
};
pub fn read(path: &Path) -> Result<Value, String> {
    let bytes = fs::read(path).map_err(|e| format!("Reading renewal receipt: {e}"))?;
    serde_json::from_slice(&bytes).map_err(|e| format!("Decoding renewal receipt: {e}"))
}
pub fn write(path: &Path, value: &Value) -> Result<(), String> {
    let parent = path.parent().ok_or("Renewal receipt needs a parent")?;
    let tmp = path.with_extension("partial");
    let result = (|| -> Result<(), Box<dyn std::error::Error>> {
        let bytes = serde_json::to_vec(value)?;
        let mut options = OpenOptions::new();
        options.write(true).create(true).truncate(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&tmp)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        fs::rename(&tmp, path)?;
        File::open(parent)?.sync_all()?;
        Ok(())
    })();
    result.map_err(|e| format!("Saving durable renewal receipt: {e}"))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn receipt_survives_restart_and_failed_replacement() {
        let dir = std::env::temp_dir().join(format!("renew-journal-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("receipt.json");
        write(&path, &serde_json::json!({"stage":"submitted"})).unwrap();
        assert_eq!(read(&path).unwrap()["stage"], "submitted");
        // A failed replacement must leave the previous durable proof intact.
        fs::create_dir(path.with_extension("partial")).unwrap();
        assert!(write(&path, &serde_json::json!({"stage":"confirmed"})).is_err());
        assert_eq!(read(&path).unwrap()["stage"], "submitted");
        fs::remove_dir(path.with_extension("partial")).unwrap();
        write(
            &path,
            &serde_json::json!({"stage":"confirmed", "expires":123}),
        )
        .unwrap();
        assert_eq!(read(&path).unwrap()["expires"], 123);
        fs::remove_dir_all(dir).unwrap();
    }
}
