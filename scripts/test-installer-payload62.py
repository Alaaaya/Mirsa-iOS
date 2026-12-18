#!/usr/bin/env python3
"""Exercise unpublished payload packaging, never execute archived Python."""
import ast
import io
import json
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "ashell-installer298"))
import build_profile_payload62 as policy
from patch_payload62 import MODULE

# Exact reviewed function fixture is appended below before test execution.
PROFILE = None


def fixture(extra=None):
    files = {
        "app/vendor/mirsa_ashell/provision_resume.py": PROFILE.encode(),
        "app/run.py": b"# existing endpoint, identity, and IPA pins remain unchanged\n",
    }
    files.update(extra or {})
    files["manifest.json"] = json.dumps({"files": {
        name: policy.digest(data) for name, data in files.items()
    }}).encode()
    return files


def pack(files):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in files.items():
            archive.writestr(name, data)
    return out.getvalue()


class PayloadTests(unittest.TestCase):
    def test_exact_three_file_delta_and_manifest_roundtrip(self):
        before = fixture()
        source = pack(before)
        result = policy.build(source, policy.digest(source))
        after = policy.read_payload(result, policy.digest(result))
        policy.manifest_pins(after)
        self.assertEqual(after["app/run.py"], before["app/run.py"])
        self.assertEqual(len(after), len(before) + 1)
        changed = {k for k in before if before[k] != after[k]}
        self.assertEqual(changed, {"manifest.json", MODULE})
        module = after[MODULE].decode()
        ast.parse(module)
        self.assertIn("download_fresh(session, team, app_id, cert, udid, bundle)", module)
        self.assertNotIn("reusing validated cached profile", module)
        ast.parse(after["app/vendor/mirsa_ashell/profile_refresh62.py"])
        self.assertEqual(result, policy.build(source, policy.digest(source)))

    def test_unknown_source_hash_rejected(self):
        source = pack(fixture())
        for pin in ("0" * 64, "", "z" * 64):
            with self.assertRaises(ValueError):
                policy.build(source, pin)

    def test_missing_and_incorrect_manifest_coverage_rejected(self):
        for mode in ("missing", "extra", "tampered"):
            files = fixture()
            if mode == "missing":
                files["uncovered.py"] = b"uncovered"
            elif mode == "extra":
                manifest = json.loads(files["manifest.json"])
                manifest["files"]["absent.py"] = "0" * 64
                files["manifest.json"] = json.dumps(manifest).encode()
            else:
                files["app/run.py"] += b"# tampered"
            source = pack(files)
            with self.assertRaises(ValueError):
                policy.build(source, policy.digest(source))

    def test_unknown_profile_policy_rejected_despite_valid_manifest(self):
        files = fixture()
        files["app/vendor/mirsa_ashell/provision_resume.py"] += b"\n# unrelated module note\n"
        # A harmless addition outside the pinned function is preserved.
        files["manifest.json"] = json.dumps({"files": {
            k: policy.digest(v) for k, v in files.items() if k != "manifest.json"
        }}).encode()
        source = pack(files)
        result = policy.build(source, policy.digest(source))
        after = policy.read_payload(result, policy.digest(result))
        self.assertTrue(after["app/vendor/mirsa_ashell/provision_resume.py"].endswith(b"# unrelated module note\n"))
        files = fixture()
        key = "app/vendor/mirsa_ashell/provision_resume.py"
        files[key] = files[key].replace(b"MAX_PROFILE", b"UNREVIEWED_LIMIT")
        files["manifest.json"] = json.dumps({"files": {
            k: policy.digest(v) for k, v in files.items() if k != "manifest.json"
        }}).encode()
        source = pack(files)
        with self.assertRaises(ValueError):
            policy.build(source, policy.digest(source))

    def test_unsafe_and_duplicate_archive_members_rejected(self):
        for name in ("../escape", "/absolute", "a/../escape", "a\\escape", "C:escape", "a//b", "a/./b"):
            source = pack(fixture({name: b"x"}))
            with self.assertRaises(ValueError):
                policy.build(source, policy.digest(source))
        out = io.BytesIO()
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            with zipfile.ZipFile(out, "w") as archive:
                archive.writestr("duplicate", b"a")
                archive.writestr("duplicate", b"b")
        source = out.getvalue()
        with self.assertRaises(ValueError):
            policy.read_payload(source, policy.digest(source))
        out = io.BytesIO()
        with zipfile.ZipFile(out, "w") as archive:
            link = zipfile.ZipInfo("link")
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(link, "elsewhere")
        source = out.getvalue()
        with self.assertRaises(ValueError):
            policy.read_payload(source, policy.digest(source))

    def test_cli_never_overwrites_existing_output(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            payload = root / "source.zip"
            source = pack(fixture())
            payload.write_bytes(source)
            output = root / "existing.zip"
            output.write_bytes(b"protected existing release")
            result = subprocess.run([sys.executable, str(ROOT / "ashell-installer298/build_profile_payload62.py"),
                "--payload", str(payload), "--source-sha256", policy.digest(source),
                "--output", str(output)], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(output.read_bytes(), b"protected existing release")
            self.assertEqual(payload.read_bytes(), source)

PROFILE = 'def profile_for(private, session, team, app_id, cert, udid, bundle):\n    # Full context binds selection; validation is still mandatory on every use.\n    context = "\\0".join((team.team_id, app_id.app_id_id, udid, bundle,\n                          hashlib.sha256(cert.cert_der).hexdigest()))\n    path = Path(private) / ("resume-profile-" + hashlib.sha256(context.encode()).hexdigest() + ".mobileprovision")\n    old = read_private(path, MAX_PROFILE)\n    if old is not None:\n        try:\n            sign.validate_profile(old, cert.cert_der, udid, team.team_id, bundle)\n        except (BoundaryError, ValueError, TypeError):\n            # Expired/incompatible cache is preserved until a verified replacement\n            # exists. Never use an invalid profile and never revoke anything.\n            pass\n        else:\n            emit("Profile: reusing validated cached profile.")\n            return old\n        emit("Profile: cached profile no longer valid. Downloading a fresh one.")\n    else:\n        emit("Profile: no cached profile. Downloading.")\n    encoded = p.download_team_provisioning_profile(session, team, app_id).encoded_profile\n    if not isinstance(encoded, bytes) or len(encoded) > MAX_PROFILE:\n        raise BoundaryError("Invalid downloaded signing profile")\n    sign.validate_profile(encoded, cert.cert_der, udid, team.team_id, bundle)\n    write_private(path, encoded)\n    return encoded'

if __name__ == "__main__":
    unittest.main()
