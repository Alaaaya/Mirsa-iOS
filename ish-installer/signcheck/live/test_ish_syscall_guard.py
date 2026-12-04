"""Static guard: shipped installer Python must not use calls the App Store iSH
build answers with SIGSYS ("Bad system call", process killed, no report).

wifi22 (ae92a0b1) was killed by signal.getitimer() -> getitimer, i386 syscall
105, which iSH does not implement. Timer signals and thread spawning are also
kept out of the installer: timeouts use socket timeouts plus time.monotonic().
Vendored third-party terminal libraries (prompt_toolkit etc.) are not scanned;
they already ran on device.
"""
import ast
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent
FORBIDDEN_ATTRS = {
    "getitimer", "setitimer", "alarm", "ITIMER_REAL", "ITIMER_VIRTUAL", "ITIMER_PROF",
    "SIGALRM", "SIGVTALRM", "timer_create", "pthread_kill", "sigwait", "sigtimedwait",
    "sigwaitinfo", "pidfd_open", "eventfd", "memfd_create", "copy_file_range",
    "splice", "posix_spawn", "start_new_thread", "Thread", "Timer",
    "ThreadPoolExecutor", "ProcessPoolExecutor", "fork",
}
FORBIDDEN_IMPORTS = {"ctypes", "multiprocessing", "concurrent.futures", "_thread"}


def shipped_sources():
    files = [ROOT / "run.py", ROOT / "mirsa_tui.py", ROOT / "mirsa_progress.py"]
    files += sorted((ROOT / "vendor" / "mirsa_ashell").glob("*.py"))
    return [f for f in files if f.exists()]


def violations(source, name="<source>"):
    found = []
    for node in ast.walk(ast.parse(source, name)):
        if isinstance(node, ast.Attribute) and node.attr in FORBIDDEN_ATTRS:
            found.append((node.lineno, node.attr))
        elif isinstance(node, ast.ImportFrom):
            if (node.module or "") in FORBIDDEN_IMPORTS:
                found.append((node.lineno, node.module))
            for alias in node.names:
                if alias.name in FORBIDDEN_ATTRS:
                    found.append((node.lineno, alias.name))
        elif isinstance(node, ast.Import):
            for alias in node.names:
                if alias.name in FORBIDDEN_IMPORTS:
                    found.append((node.lineno, alias.name))
    return found


class IshSyscallGuard(unittest.TestCase):
    def test_detector_flags_the_wifi22_pattern(self):
        bad = "import signal\nsignal.getitimer(signal.ITIMER_REAL)\nsignal.setitimer(signal.ITIMER_REAL, 1)\n"
        names = {n for _, n in violations(bad)}
        self.assertTrue({"getitimer", "setitimer", "ITIMER_REAL"} <= names)
        self.assertTrue(violations("import threading\nthreading.Thread(target=print).start()\n"))
        self.assertFalse(violations("import socket\ns=socket.socket()\ns.settimeout(3)\n"))

    def test_shipped_installer_sources_are_ish_safe(self):
        sources = shipped_sources()
        self.assertGreater(len(sources), 10)
        report = []
        for path in sources:
            for line, name in violations(path.read_text(encoding="utf-8"), str(path)):
                report.append("%s:%d %s" % (path.relative_to(ROOT), line, name))
        self.assertEqual(report, [])


if __name__ == "__main__":
    unittest.main()
