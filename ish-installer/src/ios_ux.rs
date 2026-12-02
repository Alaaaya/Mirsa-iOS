use std::{
    fs::OpenOptions,
    io::Write,
    path::Path,
    process::{Command, Stdio},
};

fn write_clipboard(path: &Path, pin: &str) -> std::io::Result<()> {
    OpenOptions::new()
        .write(true)
        .truncate(true)
        .open(path)
        .and_then(|mut file| file.write_all(pin.as_bytes()))
}

pub fn copy_pin(pin: &str) -> bool {
    // Truncate is essential: iSH otherwise reads the old clipboard on open.
    // Never create a file at this path when not running under iSH.
    let result = write_clipboard(Path::new("/dev/clipboard"), pin);
    let copied = result.is_ok();
    match result {
        Ok(()) => println!("تم نسخ الرمز للحافظة. الصقه في الإعدادات."),
        Err(_) => println!("تعذّر النسخ للحافظة. احفظ الرمز قبل مغادرة iSH."),
    }
    copied
}
pub fn try_open_settings() {
    if !Path::new("/dev/clipboard").exists() {
        return;
    }
    let path = std::env::var_os("PATH").unwrap_or_default();
    let opener = std::env::split_paths(&path)
        .map(|dir| dir.join("open"))
        .find(|p| p.is_file());
    let Some(opener) = opener else {
        println!(
            "فتح الإعدادات تلقائياً غير متاح بهالنسخة. افتحها يدوياً، الخصوصية والأمان، نمط المطور."
        );
        return;
    };
    // A zero exit status only means the opener accepted the request, not that
    // iOS navigated to the requested pane. These private schemes are unverified.
    std::thread::spawn(move || {
        crate::compat::sleep(std::time::Duration::from_secs(3));
        for url in [
            "App-prefs:root=Privacy&path=DEVELOPER_MODE",
            "prefs:root=Privacy&path=DEVELOPER_MODE",
            "App-prefs:",
        ] {
            if matches!(Command::new(&opener).arg(url).stdin(Stdio::null())
                .stdout(Stdio::null()).stderr(Stdio::null()).status(),Ok(s) if s.success())
            {
                println!("طلبت فتح الإعدادات. إذا ما وصلت، افتح الخصوصية والأمان، نمط المطور يدوياً.");
                return;
            }
        }
        println!("ما قدرت أفتح الإعدادات. افتحها يدوياً، الخصوصية والأمان، نمط المطور.");
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn clipboard_truncates_and_does_not_create() {
        let path = std::env::temp_dir().join(format!("mirsa-clipboard-{}", std::process::id()));
        assert!(!path.exists());
        assert!(write_clipboard(&path, "001234").is_err());
        assert!(!path.exists());
        std::fs::write(&path, b"old clipboard longer than six digits").unwrap();
        write_clipboard(&path, "001234").unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"001234");
        std::fs::remove_file(path).unwrap();
    }
}
