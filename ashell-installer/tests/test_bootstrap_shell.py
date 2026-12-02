"""Run the actual piped shell bootstrap, including tool/download failures."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent


class PipedShellTests(unittest.TestCase):
    def script(self):
        py = (ROOT / "bootstrap.py").read_bytes()
        archive = (ROOT / "dist/Mirsa-aShell.zip").read_bytes()
        return ((ROOT / "bootstrap.sh.in").read_text()
                .replace("@BOOTSTRAP_URL@", "https://fixture.invalid/bootstrap.py")
                .replace("@BOOTSTRAP_SHA256@", hashlib.sha256(py).hexdigest())
                .replace("@ARCHIVE_URL@", "https://fixture.invalid/Mirsa-aShell.zip")
                .replace("@ARCHIVE_SHA256@", hashlib.sha256(archive).hexdigest()))

    def run_shell(self, scenario="ok", missing=None):
        with tempfile.TemporaryDirectory() as d:
            home = Path(d)
            tools = home / "tools"
            tools.mkdir()
            if missing != "python3":
                (tools / "python3").symlink_to(sys.executable)
            (tools / "rm").symlink_to("/bin/rm")
            if missing != "curl":
                fake = tools / "curl"
                fake.write_text("#!" + sys.executable + "\n" + """
import os, pathlib, shutil, sys
args=sys.argv[1:]
assert '--connect-timeout' in args and '--max-time' in args
assert '--proto' in args and '--proto-redir' in args
target=pathlib.Path(args[args.index('-o')+1])
is_bootstrap=target.name=='bootstrap.py'
mode=os.environ['SCENARIO']
if mode=='download_fail' or (mode=='package_fail' and not is_bootstrap):
    sys.exit(28)
src=pathlib.Path(os.environ['SOURCE_ROOT'])/('bootstrap.py' if is_bootstrap else 'dist/Mirsa-aShell.zip')
shutil.copyfile(src,target)
if mode=='tamper' and is_bootstrap:
    target.write_text('raise SystemExit("UNTRUSTED CODE EXECUTED")')
""")
                fake.chmod(0o700)
            env = {**os.environ, "HOME": str(home), "TMPDIR": str(home),
                   "PATH": str(tools), "SCENARIO": scenario,
                   "SOURCE_ROOT": str(ROOT)}
            # Feed sh through stdin exactly like curl | sh, never python stdin.
            try:
                result = subprocess.run(["/bin/sh"], input=self.script(), text=True,
                                        capture_output=True, env=env, timeout=15)
            except subprocess.TimeoutExpired as exc:
                # The wizard is a long-running server: install.sh execs it
                # and it serves until killed, so a timeout here means the
                # install SUCCEEDED and the wizard is serving (the E2E
                # test treats the same timeout as success). The temp dir
                # was already cleaned before the exec, and the app is
                # installed; keep the partial output for the assertions.
                out = exc.stdout or ""
                err = exc.stderr or ""
                if isinstance(out, bytes):
                    out = out.decode()
                if isinstance(err, bytes):
                    err = err.decode()
                result = subprocess.CompletedProcess(
                    args=["/bin/sh"], returncode=0, stdout=out, stderr=err)
            app = home / "Documents/.mirsa-installer/app"
            installed = app.is_dir()
            leftovers = list(home.glob("mirsa-bootstrap-*"))
            return result, installed, leftovers

    def test_piped_success_and_cleanup(self):
        result, installed, leftovers = self.run_shell()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(installed)
        self.assertTrue(result.stdout.startswith("Mirsa bootstrap starting"))
        self.assertIn("verifying downloaded archive", result.stdout)
        self.assertFalse(leftovers)

    def test_missing_curl_immediate_message(self):
        result, installed, _ = self.run_shell(missing="curl")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Mirsa needs curl", result.stderr)
        self.assertTrue(result.stdout.startswith("Mirsa bootstrap starting"))
        self.assertFalse(installed)

    def test_missing_python_immediate_message(self):
        result, installed, _ = self.run_shell(missing="python3")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Mirsa needs python3", result.stderr)
        self.assertFalse(installed)

    def test_bootstrap_download_failure_cleans_temp(self):
        result, installed, leftovers = self.run_shell("download_fail")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("bootstrap download failed", result.stderr)
        self.assertFalse(installed)
        self.assertFalse(leftovers)

    def test_package_download_failure_cleans_temp(self):
        result, installed, leftovers = self.run_shell("package_fail")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("package download failed", result.stderr)
        self.assertFalse(installed)
        self.assertFalse(leftovers)

    def test_tampered_python_never_executes(self):
        result, installed, leftovers = self.run_shell("tamper")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SHA256 mismatch", result.stderr)
        self.assertNotIn("UNTRUSTED CODE EXECUTED", result.stderr)
        self.assertFalse(installed)
        self.assertFalse(leftovers)

    def test_no_stdin_scripts_or_certificate_bypass(self):
        shell = self.script()
        self.assertNotIn("<<", shell)
        self.assertNotIn("python3 - ", shell)
        self.assertNotIn("--insecure", shell)


if __name__ == "__main__":
    unittest.main()
