use std::io::Write;
use unicode_width::UnicodeWidthStr;

const DIGITS: [[&str; 7]; 10] = [
    [
        " ### ", "## ##", "## ##", "## ##", "## ##", "## ##", " ### ",
    ],
    [
        "  #  ", " ##  ", "  #  ", "  #  ", "  #  ", "  #  ", "#####",
    ],
    [
        " ### ", "#   #", "    #", "   # ", "  #  ", " #   ", "#####",
    ],
    [
        "#### ", "    #", "    #", " ### ", "    #", "    #", "#### ",
    ],
    [
        "   # ", "  ## ", " # # ", "#  # ", "#####", "   # ", "   # ",
    ],
    [
        "#####", "#    ", "#    ", "#### ", "    #", "    #", "#### ",
    ],
    [
        " ### ", "#    ", "#    ", "#### ", "#   #", "#   #", " ### ",
    ],
    [
        "#####", "    #", "   # ", "  #  ", " #   ", " #   ", " #   ",
    ],
    [
        " ### ", "#   #", "#   #", " ### ", "#   #", "#   #", " ### ",
    ],
    [
        " ### ", "#   #", "#   #", " ####", "    #", "    #", " ### ",
    ],
];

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
    let digits: Vec<usize> = pin.bytes().map(|b| usize::from(b - b'0')).collect();
    let base = digits.len() * 6 - 1;
    let sx = ((cols.saturating_sub(2)) / base).clamp(1, 3);
    let sy = ((rows.saturating_sub(5)) / 7).clamp(1, 3);
    let mut lines = Vec::new();
    if cols < base {
        lines.push(pin.to_owned());
    } else {
        for row in 0..7 {
            let mut line = String::new();
            for (i, d) in digits.iter().enumerate() {
                if i > 0 {
                    line.push_str(&" ".repeat(sx));
                }
                for c in DIGITS[*d][row].chars() {
                    for _ in 0..sx {
                        line.push(if c == '#' { '█' } else { ' ' });
                    }
                }
            }
            for _ in 0..sy {
                lines.push(line.clone());
            }
        }
    }
    lines.push(String::new());
    lines.push(caption.to_owned());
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
        assert!(panel.contains("█"));
        assert!(!panel.contains("UDP"));
        for row in panel.split('H').skip(1) {
            assert!(row.split('\x1b').next().unwrap_or("").width() <= 80);
        }
    }
    use unicode_width::UnicodeWidthStr;
    #[test]
    fn narrow_terminal_falls_back_to_digits() {
        assert!(super::frame("000001", "الكود", 20, 10).contains("000001"));
    }
}
