import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BIN = Path(os.environ.get("MIRSA_TEST_BIN", str(ROOT / "target/debug/mirsa-local")))
(ROOT / "test-results/tmp").mkdir(parents=True, exist_ok=True, mode=0o700)
with tempfile.TemporaryDirectory(dir=ROOT / "test-results/tmp") as name:
    root = Path(name)
    ipa = root / "sample.ipa"
    with zipfile.ZipFile(ipa, "w") as z:
        z.writestr("Payload/Mirsa.app/Info.plist", '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.mirsa</string><key>CFBundleExecutable</key><string>Mirsa</string></dict></plist>')
        z.writestr("Payload/Mirsa.app/Mirsa", b"diagnostic fixture only")
    digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
    checks = []
    def check(args, expected_exit, expected_code=None):
        p = subprocess.run([str(BIN), *args], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
        assert p.returncode == expected_exit, (args, p.returncode, p.stdout, p.stderr)
        result = json.loads(p.stdout)
        assert result.get("installed", False) is False
        if expected_code:
            assert result["code"] == expected_code, result
        checks.append({"command": args[0], "exit": p.returncode, "code": result.get("code"), "stage": result.get("stage")})
    check(["verify", "--ipa", str(ipa), "--sha256", digest], 0)
    check(["verify", "--ipa", str(ipa), "--sha256", "0"*64], 1, "DIGEST_MISMATCH")
    check(["install", "--state-dir", str(root / "state"), "--ipa", str(root / "does-not-exist.ipa"), "--sha256", digest], 78, "ON_DEVICE_REQUIRED")
    check(["install", "--experimental-on-device", "--state-dir", str(root / "uncreated"), "--ipa", str(root / "does-not-exist.ipa"), "--sha256", digest], 78, "ON_DEVICE_REQUIRED")
    assert not (root / "uncreated").exists()
    state = root / "state"
    check(["probe", "--state-dir", str(state)], 1, "STATE_READ")
    legacy = root / "legacy.plist"
    legacy.write_text('<?xml version="1.0"?><plist version="1.0"><dict><key>HostID</key><string>legacy</string></dict></plist>')
    legacy.chmod(0o600)
    check(["import-pairing", "--state-dir", str(state), "--pairing-file", str(legacy)], 1, "PAIRING_PARSE")
    public = root / "public"
    public.mkdir(mode=0o755)
    public.chmod(0o755)
    check(["probe", "--state-dir", str(public)], 1, "STATE_PERMISSIONS")
    print(json.dumps({"ok": True, "desktop_cli_checks": checks, "device_tested": False, "installed": False}, indent=2))
