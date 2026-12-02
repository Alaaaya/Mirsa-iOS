use std::io;
pub struct Terminal {
    original: Option<libc::termios>,
}
impl Terminal {
    pub fn enter() -> io::Result<Self> {
        let mut original = unsafe { std::mem::zeroed::<libc::termios>() };
        if unsafe { libc::tcgetattr(0, &mut original) } != 0 {
            if unsafe { libc::isatty(0) } == 0 {
                return Ok(Self { original: None });
            }
            return Err(io::Error::last_os_error());
        }
        let mut active = original;
        // Read Enter/q/Ctrl-C as bytes, even if an earlier program left raw mode.
        active.c_lflag &= !(libc::ICANON | libc::ECHO | libc::ISIG);
        active.c_oflag |= libc::OPOST | libc::ONLCR;
        active.c_cc[libc::VMIN] = 1;
        active.c_cc[libc::VTIME] = 0;
        if unsafe { libc::tcsetattr(0, libc::TCSANOW, &active) } != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(Self {
            original: Some(original),
        })
    }
}
impl Drop for Terminal {
    fn drop(&mut self) {
        if let Some(mut original) = self.original {
            // Restore the saved settings, repairing a stale raw terminal too.
            original.c_lflag |= libc::ICANON | libc::ECHO | libc::ISIG;
            original.c_oflag |= libc::OPOST | libc::ONLCR;
            unsafe {
                libc::tcsetattr(0, libc::TCSANOW, &original);
            }
        }
        use std::io::Write;
        let _ = io::stdout().write_all(b"\x1b[?25h\r\n");
    }
}
