// No location payload is logged, stored, interpreted or transmitted.
use std::{
    fs::File,
    io::{self, Read},
    sync::atomic::{AtomicU64, Ordering::Relaxed},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
static V4: AtomicU64 = AtomicU64::new(0);
static V6: AtomicU64 = AtomicU64::new(0);
static FAIL: AtomicU64 = AtomicU64::new(0);
static ROUNDS: AtomicU64 = AtomicU64::new(0);
// 0 absent, 1 opening, 2 opened/read pending, 3 receiving, 4 reopen backoff.
static READER: AtomicU64 = AtomicU64::new(0);
static RESTARTS: AtomicU64 = AtomicU64::new(0);
static READS: AtomicU64 = AtomicU64::new(0);
pub fn sent(v6: bool, ok: bool) {
    if ok {
        if v6 { &V6 } else { &V4 }
    } else {
        &FAIL
    }
    .fetch_add(1, Relaxed);
}
pub fn round() {
    ROUNDS.fetch_add(1, Relaxed);
}
fn stalled(elapsed: Duration) -> bool {
    elapsed >= Duration::from_secs(2)
}
pub fn gap(worker: &str, elapsed: Duration) {
    if stalled(elapsed) {
        eprintln!(
            "[diag] stall worker={} gap_ms={} (suspension or scheduling delay, not proof)",
            worker,
            elapsed.as_millis()
        );
    }
}
enum Action {
    Continue,
    Retry,
    Data,
}
fn action(result: &io::Result<usize>) -> Action {
    match result {
        Ok(0) => Action::Retry,
        Ok(_) => Action::Data,
        Err(e) if e.kind() == io::ErrorKind::Interrupted => Action::Continue,
        Err(_) => Action::Retry,
    }
}
fn reader() {
    loop {
        READER.store(1, Relaxed);
        match File::open("/dev/location") {
            Ok(mut file) => {
                READER.store(2, Relaxed);
                eprintln!(
                    "[diag] background reader opened; awaiting read (not proof of permission)"
                );
                let mut discard = [0u8; 256];
                loop {
                    let result = file.read(&mut discard);
                    match action(&result) {
                        Action::Data => {
                            discard.fill(0);
                            READS.fetch_add(1, Relaxed);
                            READER.store(3, Relaxed);
                        }
                        Action::Continue => continue,
                        Action::Retry => {
                            // Log only error class; never the read buffer.
                            eprintln!(
                                "[diag] background reader ended reason={:?}",
                                result.as_ref().err().map(io::Error::kind)
                            );
                            break;
                        }
                    }
                }
            }
            Err(e) => eprintln!("[diag] background reader open failed kind={:?}", e.kind()),
        }
        READER.store(4, Relaxed);
        RESTARTS.fetch_add(1, Relaxed);
        crate::compat::sleep(Duration::from_secs(2));
    }
}
pub fn start() {
    if std::path::Path::new("/dev/location").exists() {
        std::thread::spawn(reader);
    } else {
        eprintln!("[diag] background device absent");
    }
    if !crate::DEBUG.load(Relaxed) {
        return;
    }
    std::thread::spawn(|| {
        let mut previous = Instant::now();
        let mut report = Instant::now();
        loop {
            crate::compat::sleep(Duration::from_millis(250));
            let elapsed = previous.elapsed();
            previous = Instant::now();
            gap("heartbeat", elapsed);
            if report.elapsed() >= Duration::from_secs(2) || stalled(elapsed) {
                let epoch = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_secs();
                let state = match READER.load(Relaxed) {
                    0 => "absent",
                    1 => "opening",
                    2 => "open/read-pending",
                    3 => "receiving",
                    _ => "retry-in-2s",
                };
                eprintln!(
                    "[diag] unix={} rounds={} udp_ok_v4={} udp_ok_v6={} udp_fail={} reader={} reads={} restarts={} (send success is not delivery)",
                    epoch,
                    ROUNDS.load(Relaxed),
                    V4.load(Relaxed),
                    V6.load(Relaxed),
                    FAIL.load(Relaxed),
                    state,
                    READS.load(Relaxed),
                    RESTARTS.load(Relaxed)
                );
                report = Instant::now();
            }
        }
    });
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reader_retries_eof_and_errors_but_preserves_interrupted_read() {
        assert!(matches!(action(&Ok(0)), Action::Retry));
        assert!(matches!(action(&Ok(12)), Action::Data));
        assert!(matches!(
            action(&Err(io::ErrorKind::PermissionDenied.into())),
            Action::Retry
        ));
        assert!(matches!(
            action(&Err(io::ErrorKind::Interrupted.into())),
            Action::Continue
        ));
    }
    #[test]
    fn stall_threshold_ignores_normal_ticks() {
        assert!(!stalled(Duration::from_millis(250)));
        assert!(!stalled(Duration::from_millis(1999)));
        assert!(stalled(Duration::from_secs(2)));
        assert!(stalled(Duration::from_secs(30)));
    }
}
