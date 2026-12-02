use std::io::Write;
use unicode_width::UnicodeWidthStr;

fn size() -> (usize, usize) {
    let mut ws: libc::winsize = unsafe { std::mem::zeroed() };
    // SAFETY: ioctl receives a valid writable winsize; no private request.
    if unsafe { libc::ioctl(libc::STDOUT_FILENO, libc::TIOCGWINSZ, &mut ws) } == 0
        && ws.ws_col >= 8
        && ws.ws_row >= 4
    {
        (usize::from(ws.ws_col), usize::from(ws.ws_row))
    } else {
        (80, 24)
    }
}
fn frame(pin: &str, caption: &str, cols: usize, rows: usize) -> String {
    let spaced = pin
        .chars()
        .map(|c| c.to_string())
        .collect::<Vec<_>>()
        .join(" ");
    let mut lines = if cols >= spaced.len() + 4 {
        let edge = format!("+{}+", "-".repeat(spaced.len() + 2));
        vec![edge.clone(), format!("| {spaced} |"), edge]
    } else if cols >= spaced.len() {
        vec![spaced]
    } else {
        vec![pin.to_owned()]
    };
    lines.push(String::new());
    lines.extend(caption.lines().map(str::to_owned));
    let top = rows.saturating_sub(lines.len()) / 2;
    let mut out = String::from("\x1b[2J\x1b[H");
    // Absolute cursor placement avoids wrapping or scrolling the centered panel.
    for (i, line) in lines.iter().enumerate() {
        let col = cols.saturating_sub(line.width()) / 2 + 1;
        out.push_str(&format!("\x1b[{};{}H{}", top + i + 1, col, line));
    }
    out
}
pub fn show(pin: &str, caption: &str) {
    if crate::DEBUG.load(std::sync::atomic::Ordering::Relaxed) {
        std::println!(
            "\n+------------------+\n|     {pin}       |\n+------------------+\n{caption}"
        );
        return;
    }
    let (cols, rows) = size();
    let _ = std::io::stdout().write_all(frame(pin, caption, cols, rows).as_bytes());
    let _ = std::io::stdout().flush();
}
#[cfg(test)]
mod tests {
    #[test]
    fn centers_and_clears() {
        let panel = super::frame("709364", "منسوخ، الصقه بالإعدادات", 80, 24);
        assert!(panel.starts_with("\x1b[2J\x1b[H"));
        assert!(panel.contains("| 7 0 9 3 6 4 |"));
        assert!(!panel.contains("█"));
        assert!(!panel.contains("UDP"));
        for row in panel.split('H').skip(1) {
            assert!(row.split('\x1b').next().unwrap_or("").width() <= 80);
        }
    }
    use unicode_width::UnicodeWidthStr;
    #[test]
    fn narrow_terminal_falls_back_to_digits() {
        assert!(super::frame("000001", "الكود", 8, 10).contains("000001"));
    }
}
