"""Offline tests for local-signing diagnostics only (substage, class, reason,
bundle position, progress lines, preflight note, report forwarding).

Signing behaviour and the session refusal are unchanged; these tests only
check what is printed and forwarded when something fails.
"""
import contextlib
import errno
import io
import os
import re
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "vendor"))

import run
from mirsa_ashell import net, sign, integrity, update, installer_report
from mirsa_ashell.errors import BoundaryError, SIGNING_REASONS, signing_refusal, signing_reason_scope
from mirsa_ashell.net import diagnostic_stage, diagnostic_substage, error_summary, signing_bundle

SECRET = "person@example.org 00008110-001234560A12345E token=abc /root/.mirsa/signcheck"
COMMIT = "b" * 40

try:
    sys.path.insert(0, str(ROOT / "vendor" / "tests"))
    import test_sign as fixtures  # payload-only fixture module
except ImportError:  # pragma: no cover - repo checkout without vendor/tests
    fixtures = None


def summary_of(fn, substage=None, bundle=None):
    try:
        with diagnostic_stage("local-signing"):
            with contextlib.ExitStack() as stack:
                if bundle is not None:
                    stack.enter_context(signing_bundle(*bundle))
                if substage is not None:
                    stack.enter_context(diagnostic_substage(substage))
                fn()
    except (Exception, KeyboardInterrupt) as exc:
        return error_summary(exc)
    raise AssertionError("expected failure")


def raiser(exc):
    def fn():
        raise exc
    return fn


class SummaryFields(unittest.TestCase):
    def test_session_exists_is_named(self):
        self.assertEqual(
            summary_of(raiser(signing_refusal("Refuse replacing existing session", "session-exists")),
                       "signing-session-write"),
            "stage=local-signing substage=signing-session-write local_class=BoundaryError reason=session-exists")

    def test_session_write_race_is_session_exists(self):
        s = summary_of(raiser(FileExistsError(errno.EEXIST, SECRET)), "signing-session-write")
        self.assertIn("local_class=FileExistsError reason=session-exists", s)
        self.assertNotIn("example.org", s)

    def test_memory_with_bundle_position(self):
        self.assertEqual(
            summary_of(raiser(MemoryError()), "signing-codedirectory", (1, 2, "main")),
            "stage=local-signing substage=signing-codedirectory local_class=MemoryError reason=memory bundle=1/2 role=main")

    def test_integrity_wins_over_verify_mismatch(self):
        s = summary_of(lambda: integrity.require(False), "signing-verify-outer", (2, 2, "extension"))
        self.assertEqual(s, "stage=local-signing substage=signing-verify-outer local_class=BoundaryError reason=integrity bundle=2/2 role=extension")

    def test_untagged_boundary(self):
        self.assertIn("reason=verify-mismatch", summary_of(raiser(BoundaryError(SECRET)), "signing-verify-inner"))
        self.assertIn("reason=refused", summary_of(raiser(BoundaryError(SECRET)), "signing-inventory"))

    def test_zip_scope_and_classes(self):
        def scoped():
            with signing_reason_scope("zip"):
                raise BoundaryError(SECRET)
        self.assertIn("local_class=BoundaryError reason=zip", summary_of(scoped, "signing-extract"))
        self.assertIn("local_class=BadZipFile reason=zip", summary_of(raiser(zipfile.BadZipFile(SECRET)), "signing-extract"))

    def test_disk_full(self):
        self.assertIn("local_class=OSError reason=disk-full",
                      summary_of(raiser(OSError(errno.ENOSPC, SECRET)), "signing-zip"))

    def test_update_metadata_keeps_metadata_field(self):
        s = summary_of(lambda: update.require(False, "bundle-mismatch"), "signing-profiles")
        self.assertIn("reason=metadata", s)
        self.assertIn("metadata=bundle-mismatch", s)

    def test_scope_never_overrides_metadata_or_explicit_reason(self):
        def nested():
            with signing_reason_scope("profile-invalid"):
                update.require(False, "team-mismatch")
        self.assertIn("reason=metadata", summary_of(nested, "signing-profiles"))
        def explicit():
            with signing_reason_scope("zip"):
                raise signing_refusal("x", "key-cert-mismatch")
        self.assertIn("reason=key-cert-mismatch", summary_of(explicit, "signing-extract"))

    def test_unknown_class_is_unlisted_and_messages_never_printed(self):
        class PrivateUpstreamFailure(Exception):
            pass
        s = summary_of(raiser(PrivateUpstreamFailure(SECRET)), "signing-cms", (1, 1, "main"))
        self.assertEqual(s, "stage=local-signing substage=signing-cms local_class=unlisted reason=unexpected bundle=1/1 role=main")
        for part in SECRET.split():
            self.assertNotIn(part, s)

    def test_interrupted(self):
        self.assertIn("local_class=KeyboardInterrupt reason=interrupted",
                      summary_of(raiser(KeyboardInterrupt()), "signing-bundle"))

    def test_no_substage_still_names_class_and_reason(self):
        self.assertEqual(summary_of(raiser(MemoryError())),
                         "stage=local-signing local_class=MemoryError reason=memory")

    def test_invalid_reason_or_bundle_is_never_printed(self):
        exc = BoundaryError("x")
        exc.signing_reason = SECRET
        exc._mirsa_signing_bundle = (1, 2, SECRET)
        s = summary_of(raiser(exc), "signing-bundle")
        self.assertTrue(s.endswith("reason=refused"), s)
        self.assertEqual(signing_refusal("x", SECRET).signing_reason, "unexpected")

    def test_other_stages_unchanged(self):
        try:
            with diagnostic_stage("developer-provisioning"), diagnostic_substage("developer-profile"):
                raise BoundaryError(SECRET)
        except BoundaryError as exc:
            self.assertEqual(error_summary(exc), "stage=developer-provisioning substage=developer-profile local_class=BoundaryError")

    def test_every_used_label_is_registered(self):
        used = set()
        for path in (ROOT / "run.py", ROOT / "vendor" / "mirsa_ashell" / "sign.py"):
            used |= set(re.findall(r'diagnostic_substage\("(signing-[a-z-]+)"\)', path.read_text()))
        self.assertTrue(used, "no signing labels found")
        self.assertLessEqual(used, net.SIGNING_SUBSTAGES)
        self.assertLessEqual(net.SIGNING_SUBSTAGES, net.SUBSTAGES)
        self.assertTrue({"session-exists", "memory", "key-cert-mismatch", "profile-invalid",
                         "integrity", "zip", "unexpected"} <= SIGNING_REASONS)


class ProgressLines(unittest.TestCase):
    def test_throttled_ticks_with_elapsed_seconds(self):
        now = [100.0]
        lines = []
        steps = sign.SigningProgress(lines.append, clock=lambda: now[0])
        steps.say("extracting IPA")
        for i in range(1, 101):
            now[0] += 0.2  # 20 s of per-file work
            steps.tick("extracting IPA, file %d/100" % i)
        self.assertEqual(lines[0], "Signing: extracting IPA (0s elapsed).")
        self.assertEqual(len(lines), 1 + 4)  # one line per 5 s at most
        self.assertTrue(all(re.fullmatch(r"Signing: [A-Za-z0-9 ,/()-]+ \(\d+s elapsed\)\.", l) for l in lines), lines)

    def test_silent_without_sink(self):
        sign.SigningProgress().say("x")
        self.assertIsInstance(sign.as_signing_progress(None), sign.SigningProgress)


class SessionHandoff(unittest.TestCase):
    def test_preflight_note_only_reports(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "session-for-mirsa.plist"
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertFalse(run.session_handoff_preflight(path))
            self.assertEqual(out.getvalue(), "")
            path.write_bytes(b"old")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertTrue(run.session_handoff_preflight(path))
            self.assertIn("Note: an earlier session handoff file exists;", out.getvalue())
            self.assertEqual(path.read_bytes(), b"old")  # preflight never removes it

    def test_existing_session_is_replaced_atomically_0600(self):
        # wifi-24 stopped on a stale file; it is now replaced, never refused.
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "session-for-mirsa.plist"
            path.write_bytes(b"old")
            os.chmod(str(path), 0o644)
            run.write_session_handoff(path, lambda: b"new")
            self.assertEqual((path.read_bytes(), path.stat().st_mode & 0o777), (b"new", 0o600))
            self.assertEqual(sorted(p.name for p in Path(d).iterdir()), ["session-for-mirsa.plist"])

    def test_symlink_at_session_path_is_replaced_not_followed(self):
        with tempfile.TemporaryDirectory() as d:
            target = Path(d) / "elsewhere"
            target.write_bytes(b"keep")
            path = Path(d) / "session-for-mirsa.plist"
            path.symlink_to(target)
            run.write_session_handoff(path, lambda: b"new")
            self.assertFalse(path.is_symlink())
            self.assertEqual((path.read_bytes(), target.read_bytes()), (b"new", b"keep"))

    def test_directory_at_session_path_refused_with_reason(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "session-for-mirsa.plist"
            path.mkdir()
            s = summary_of(lambda: run.write_session_handoff(path, lambda: b"new"))
            self.assertEqual(s, "stage=local-signing substage=signing-session-write local_class=BoundaryError reason=session-exists")

    def test_new_session_written_once(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "session-for-mirsa.plist"
            run.write_session_handoff(path, lambda: b"new")
            self.assertEqual((path.read_bytes(), path.stat().st_mode & 0o777), (b"new", 0o600))


@unittest.skipIf(fixtures is None, "vendor/tests/test_sign.py fixtures are payload-only")
class SignIpaDiagnostics(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        key, cert = fixtures._make_key_cert()
        from cryptography.hazmat.primitives import serialization
        cls.key, cls.cert = key, cert
        cls.key_der = key.private_bytes(serialization.Encoding.DER, serialization.PrivateFormat.PKCS8,
                                        serialization.NoEncryption())
        cls.cert_der = cert.public_bytes(serialization.Encoding.DER)
        cls.main = "com.alaa.mirsa.%s" % fixtures.TEAM
        cls.profiles = {cls.main: fixtures._make_profile(key, cert, cls.main),
                        cls.main + ".liveactivity": fixtures._make_profile(key, cert, cls.main + ".liveactivity")}

    def sign(self, identity=None, profiles=None, patches=(), pinned=True):
        lines = []
        with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as stack:
            tmp = Path(tmp)
            app = fixtures._make_app_bundle(tmp / "src", "com.alaa.mirsa")
            ipa = tmp / "Mirsa.ipa"
            fixtures._make_ipa(app, ipa)
            stack.enter_context(patch("mirsa_ashell.mobileprovision._chain_builds_to_pinned", return_value=pinned))
            for target, kwargs in patches:
                stack.enter_context(patch(target, **kwargs))
            try:
                with diagnostic_stage("local-signing"):
                    sign.sign_ipa(ipa, identity or sign.SigningIdentity(self.key_der, self.cert_der),
                                  self.profiles if profiles is None else profiles,
                                  fixtures.TEAM, fixtures.UDID, tmp / "work", progress=lines.append)
            except (Exception, KeyboardInterrupt) as exc:
                return lines, error_summary(exc)
        return lines, None

    def test_success_prints_fixed_progress(self):
        lines, error = self.sign()
        self.assertIsNone(error)
        text = "\n".join(lines)
        for step in ("checking signing key and certificate", "extracting IPA",
                     "signing bundle 2/2 (extension)", "signing bundle 1/2 (main)",
                     "CodeResources for bundle 1/2 (main)", "code signature for bundle 1/2 (main)",
                     "writing signed IPA", "verifying signed IPA", "verifying bundle 1/2 (main)"):
            self.assertIn("Signing: " + step + " (", text)
        self.assertLess(text.index("bundle 2/2 (extension)"), text.index("signing bundle 1/2 (main)"))
        for secret in (fixtures.TEAM, fixtures.UDID, "com.alaa", "/tmp"):
            self.assertNotIn(secret, text)

    def test_key_certificate_mismatch(self):
        _, other = fixtures._make_key_cert("Other")
        from cryptography.hazmat.primitives import serialization
        identity = sign.SigningIdentity(self.key_der, other.public_bytes(serialization.Encoding.DER))
        _, s = self.sign(identity=identity)
        self.assertEqual(s, "stage=local-signing substage=signing-validate-key local_class=BoundaryError reason=key-cert-mismatch")

    def test_missing_profile(self):
        _, s = self.sign(profiles={})
        self.assertEqual(s, "stage=local-signing substage=signing-profiles local_class=BoundaryError reason=profile-missing")

    def test_untrusted_profile_is_profile_invalid(self):
        _, s = self.sign(pinned=False)
        self.assertEqual(s, "stage=local-signing substage=signing-profiles local_class=BoundaryError reason=profile-invalid")

    def test_memory_in_cms_names_bundle(self):
        _, s = self.sign(patches=[("mirsa_ashell.sign.build_apple_cms", {"side_effect": MemoryError()})])
        self.assertEqual(s, "stage=local-signing substage=signing-cms local_class=MemoryError reason=memory bundle=2/2 role=extension")

    def test_disk_full_while_zipping(self):
        _, s = self.sign(patches=[("mirsa_ashell.archive.repack_ipa", {"side_effect": OSError(errno.ENOSPC, SECRET)})])
        self.assertEqual(s, "stage=local-signing substage=signing-zip local_class=OSError reason=disk-full")

    def test_verify_mismatch_names_bundle(self):
        _, s = self.sign(patches=[("mirsa_ashell.sign._verify_macho_signature", {"side_effect": BoundaryError(SECRET)})])
        self.assertEqual(s, "stage=local-signing substage=signing-verify-inner local_class=BoundaryError reason=verify-mismatch bundle=1/2 role=main")


class ReportForwarding(unittest.TestCase):
    def test_fixed_signing_fields_forwarded(self):
        payload = installer_report.build_payload(
            "stage=local-signing substage=signing-cms local_class=MemoryError reason=memory bundle=2/2 role=extension", COMMIT)
        self.assertEqual(payload, {"installer_commit": COMMIT, "stage": "local-signing", "substage": "signing-cms",
                                   "local_class": "MemoryError", "signing_reason": "memory",
                                   "signing_bundle": "2/2", "signing_role": "extension"})

    def test_session_exists_forwarded(self):
        payload = installer_report.build_payload(
            "stage=local-signing substage=signing-session-write local_class=BoundaryError reason=session-exists", COMMIT)
        self.assertEqual(payload["signing_reason"], "session-exists")
        self.assertEqual(payload["substage"], "signing-session-write")
        self.assertEqual(installer_report.build_payload(
            "stage=local-signing local_class=unlisted reason=unexpected", COMMIT)["local_class"], "unlisted")

    def test_hostile_or_partial_signing_fields_rejected(self):
        base = "stage=local-signing substage=signing-zip local_class=OSError "
        for tail in ("reason=" + "person@example.org", "reason=zip bundle=1/2", "reason=zip bundle=x/2 role=main",
                     "reason=zip bundle=1/2 role=secret", "reason=zip reason=zip"):
            with self.subTest(tail=tail):
                self.assertIsNone(installer_report.build_payload(base + tail, COMMIT))

    def test_signing_fields_ignored_outside_local_signing(self):
        payload = installer_report.build_payload("stage=device-install reason=memory bundle=1/1 role=main", COMMIT)
        self.assertEqual(payload, {"installer_commit": COMMIT, "stage": "device-install"})

    def test_forwarding_switch(self):
        with patch.object(installer_report, "FORWARD_SIGNING_FIELDS", False):
            payload = installer_report.build_payload(
                "stage=local-signing substage=signing-zip local_class=OSError reason=disk-full", COMMIT)
        self.assertEqual(payload, {"installer_commit": COMMIT, "stage": "local-signing",
                                   "substage": "signing-zip", "local_class": "OSError"})


if __name__ == "__main__":
    unittest.main()
