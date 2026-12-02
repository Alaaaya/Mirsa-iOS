// iSH does not implement clock_nanosleep(267), which Rust sleep uses.
// Use the supported legacy poll(168) syscall directly, not libc ppoll wrappers.
#[cfg(target_arch = "x86")]
pub fn sleep(duration: std::time::Duration) {
    let deadline = std::time::Instant::now() + duration;
    loop {
        let remaining = deadline.saturating_duration_since(std::time::Instant::now());
        if remaining.is_zero() {
            return;
        }
        let ms = remaining.as_millis().max(1).min(i32::MAX as u128) as libc::c_int;
        // SAFETY: nfds is zero, so the null pollfd pointer is never dereferenced.
        let status =
            unsafe { libc::syscall(libc::SYS_poll, std::ptr::null::<libc::pollfd>(), 0u32, ms) };
        if status < 0 && std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted {
            eprintln!(
                "syscall(poll, nfds=0, timeout={ms}) failed ({})",
                std::io::Error::last_os_error()
            );
            return;
        }
    }
}
#[cfg(test)]
mod tests {
    #[test]
    fn supported_sleep_returns() {
        let start = std::time::Instant::now();
        super::sleep(std::time::Duration::from_millis(20));
        assert!(start.elapsed() >= std::time::Duration::from_millis(15));
    }
}

// ViSH runs an ARM64 Linux guest, not iSH syscall translation.
#[cfg(not(target_arch = "x86"))]
pub fn sleep(duration: std::time::Duration) {
    std::thread::sleep(duration);
}
