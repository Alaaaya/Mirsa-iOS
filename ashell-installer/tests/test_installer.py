"""Part 5 installer tests (offline, no device). Run:
PYTHONPATH=. <venv>/python tests/test_installer.py
The device session, account and provision result are fakes; the IPA,
signing and handoff are real."""
import json
import plistlib
import shutil
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent.parent))

from cryptography.hazmat.primitives import serialization

from mirsa_ashell import installer, sign
from mirsa_ashell.errors import BoundaryError
from mirsa_ashell.handoff import HANDOFF_NAME, PAIRING_NAME
from mirsa_ashell.pairing import generate_pairing_file
from mirsa_ashell.provisioning import (AppId, DevelopmentCertificate, Profile,
                                       ProvisionResult, Team)
from test_sign import (_make_app_bundle, _make_ipa, _make_key_cert,
                       _make_profile, TEAM, UDID)


class FakeAnisetteState:
    def __init__(self):
        self.keychain_identifier = bytes(range(16))
        self.adi_pb = b"fake-adi-pb"


class FakeProvider:
    def __init__(self, provisioned=True):
        self.state = FakeAnisetteState() if provisioned else None


class FakeAccount:
    def __init__(self, email="test@example.com", provisioned=True):
        self.email = email
        self.anisette = FakeProvider(provisioned)
        self.spd = {"adsid": "FAKE-ADSID"}


class FakeDeviceSession:
    """Records upload/install; captures the signed IPA for inspection."""
    def __init__(self, scratch, fail_install=False):
        self.udid = UDID
        self.pairing_file = generate_pairing_file("test-host")
        self.scratch = Path(scratch)
        self.fail_install = fail_install
        self.install_calls = []
        self.uploaded_ipa = None

    def install_ipa(self, local_ipa_path, device_path=None, options=None,
                    upload_progress=None, install_progress=None):
        self.install_calls.append(str(local_ipa_path))
        if self.fail_install:
            raise BoundaryError("Simulated install failure")
        captured = self.scratch / "uploaded.ipa"
        shutil.copyfile(local_ipa_path, captured)
        self.uploaded_ipa = captured
        if upload_progress is not None:
            upload_progress(100, 100)
        if install_progress is not None:
            install_progress(100)
        return {"Status": "Complete"}


def _make_provision_result(key, cert, main_bundle):
    key_der = key.private_bytes(serialization.Encoding.DER,
                                serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption())
    cert_der = cert.public_bytes(serialization.Encoding.DER)
    profiles = {
        main_bundle: Profile(profile_id="P1", uuid="U1", name="p1",
                             encoded_profile=_make_profile(key, cert, main_bundle),
                             app_id_id="AID-1"),
        main_bundle + ".liveactivity": Profile(
            profile_id="P2", uuid="U2", name="p2",
            encoded_profile=_make_profile(key, cert, main_bundle + ".liveactivity"),
            app_id_id="AID-2"),
    }
    return ProvisionResult(
        team=Team(team_id=TEAM, name="Test Team"),
        certificate=DevelopmentCertificate(
            certificate_id="C1", serial_number="S1", machine_id="M1",
            machine_name="Mirsa", cert_der=cert_der),
        private_key_der=key_der, profiles=profiles,
        app_ids={main_bundle: AppId(app_id_id="AID-1", identifier=main_bundle,
                                    name="Mirsa")},
        app_group="group.com.alaa.mirsa.%s" % TEAM)


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.private_dir = self.root / "private"
        self.private_dir.mkdir(mode=0o700)
        self.scratch = self.root / "scratch"
        self.scratch.mkdir()
        self.key, self.cert = _make_key_cert()
        self.main_bundle = "com.alaa.mirsa.%s" % TEAM
        self.provision = _make_provision_result(self.key, self.cert, self.main_bundle)
        app = _make_app_bundle(self.root / "src", "com.alaa.mirsa")
        self.ipa_path = self.root / "Mirsa.ipa"
        _make_ipa(app, self.ipa_path)

    def tearDown(self):
        self.tmp.cleanup()

    def _run_install(self, fail_install=False):
        device = FakeDeviceSession(self.scratch, fail_install=fail_install)
        account = FakeAccount()
        with patch("mirsa_ashell.mobileprovision._chain_builds_to_pinned",
                   return_value=True):
            return installer.install_mirsa(
                device, account, "secret-password", self.provision,
                self.ipa_path, self.private_dir,
                secret_bundle_approved=True), device

    def test_install_embeds_handoff_and_cleans_up(self):
        result, device = self._run_install()
        self.assertEqual(result["Status"], "Complete")
        self.assertEqual(result["bundle_id"], self.main_bundle)
        self.assertEqual(len(device.install_calls), 1)
        # The uploaded IPA contains the handoff files inside the app.
        with zipfile.ZipFile(device.uploaded_ipa) as z:
            names = z.namelist()
            app_prefix = "Payload/Mirsa.app/"
            self.assertIn(app_prefix + HANDOFF_NAME, names)
            self.assertIn(app_prefix + PAIRING_NAME, names)
            handoff = json.loads(z.read(app_prefix + HANDOFF_NAME))
            self.assertEqual(handoff["appleid.email"], "test@example.com")
            self.assertEqual(handoff["appleid.password"], "secret-password")
            import hashlib
            storage_key = "kv." + hashlib.sha256(b"test@example.com").hexdigest() + "/key"
            self.assertIn(storage_key, handoff)
            self.assertIn("kv.anisette_state", handoff)
            pairing = plistlib.loads(z.read(app_prefix + PAIRING_NAME))
            self.assertIn("public_key", pairing)
            self.assertIn("identifier", pairing)
        # No transient workspace or leftover files in the private dir.
        self.assertEqual(list(self.private_dir.glob("handoff-transient-*")), [])
        self.assertEqual(list(self.private_dir.iterdir()), [])

    def test_install_failure_still_cleans_up(self):
        with self.assertRaises(BoundaryError):
            self._run_install(fail_install=True)
        self.assertEqual(list(self.private_dir.glob("handoff-transient-*")), [])
        self.assertEqual(list(self.private_dir.iterdir()), [])

    def test_missing_approval_does_nothing(self):
        device = FakeDeviceSession(self.scratch)
        account = FakeAccount()
        with self.assertRaises(BoundaryError):
            installer.install_mirsa(
                device, account, "secret-password", self.provision,
                self.ipa_path, self.private_dir,
                secret_bundle_approved=False)
        self.assertEqual(device.install_calls, [])
        self.assertEqual(list(self.private_dir.iterdir()), [])

    def test_orphaned_workspace_is_cleaned_first(self):
        orphan = self.private_dir / "handoff-transient-stale"
        orphan.mkdir(mode=0o700)
        (orphan / "junk.txt").write_text("stale")
        self._run_install()
        self.assertFalse(orphan.exists())

    def test_not_logged_in_rejected(self):
        device = FakeDeviceSession(self.scratch)
        account = FakeAccount()
        account.spd = None
        with self.assertRaises(BoundaryError):
            installer.install_mirsa(
                device, account, "secret-password", self.provision,
                self.ipa_path, self.private_dir,
                secret_bundle_approved=True)
        self.assertEqual(device.install_calls, [])


class HandoffMaterialTests(unittest.TestCase):
    def setUp(self):
        self.key, self.cert = _make_key_cert()
        self.main_bundle = "com.alaa.mirsa.%s" % TEAM
        self.provision = _make_provision_result(self.key, self.cert, self.main_bundle)
        self.pairing = generate_pairing_file("test-host").to_bytes()

    def test_material_has_password_and_anisette(self):
        account = FakeAccount()
        material = installer.build_handoff_material(
            account, "pw123", self.provision, self.pairing)
        mapping = json.loads(material.keychain_json)
        self.assertEqual(mapping["appleid.email"], "test@example.com")
        self.assertEqual(mapping["appleid.password"], "pw123")
        self.assertIn("kv.anisette_state", mapping)
        self.assertTrue(material.includes_saved_password)
        self.assertEqual(material.pairing_plist, self.pairing)

    def test_unprovisioned_anisette_omits_state(self):
        account = FakeAccount(provisioned=False)
        material = installer.build_handoff_material(
            account, "pw123", self.provision, self.pairing)
        mapping = json.loads(material.keychain_json)
        self.assertNotIn("kv.anisette_state", mapping)


class InstallActionTests(unittest.TestCase):
    def test_validation(self):
        from mirsa_ashell.api import Session, _install_action
        with tempfile.TemporaryDirectory() as tmp:
            session = Session(tmp)
            # No signed IPA yet: install is refused even with a valid body.
            with self.assertRaises(BoundaryError):
                _install_action(session, {"approve": True, "host": "127.0.0.1",
                                          "pairing_port": 1234})
            session.sign_status = "done"
            session.signed_ipa = Path(tmp) / "Mirsa-signed.ipa"
            session.signed_ipa.write_bytes(b"SIGNED-TEST-IPA")
            with self.assertRaises(BoundaryError):
                _install_action(session, {"host": "127.0.0.1",
                                          "pairing_port": 1234})
            with self.assertRaises(BoundaryError):
                _install_action(session, {"approve": True,
                                          "host": "127.0.0.1"})
            with self.assertRaises(BoundaryError):
                _install_action(session, {"approve": True, "host": "127.0.0.1",
                                          "pairing_port": 70000})

    def test_starts_background_install(self):
        from mirsa_ashell.api import Session, _install_action
        with tempfile.TemporaryDirectory() as tmp:
            session = Session(tmp)
            session.sign_status = "done"
            session.signed_ipa = Path(tmp) / "Mirsa-signed.ipa"
            session.signed_ipa.write_bytes(b"SIGNED-TEST-IPA")
            with patch.object(Session, "_run_install") as run:
                out = _install_action(session, {"approve": True,
                                                "host": "127.0.0.1",
                                                "pairing_port": 1234})
            self.assertEqual(out, {"ok": True, "install_status": "installing"})
            self.assertEqual(session.install_status, "installing")
            run.assert_called_once_with("127.0.0.1", 1234)
            # A second call while installing is a no-op 202.
            out = _install_action(session, {"approve": True, "host": "127.0.0.1",
                                            "pairing_port": 1234})
            self.assertEqual(out, {"ok": True, "install_status": "installing"})

    def test_run_sign_then_install_end_to_end_with_fakes(self):
        """Session._run_sign then _run_install: pairing file -> sign ->
        pair -> install -> done; the signed IPA is deleted afterwards."""
        from mirsa_ashell.api import Session
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            private_dir = root / "private"
            private_dir.mkdir(mode=0o700)
            session = Session(str(private_dir))
            # Save a real pairing file where the worker looks for it.
            pairing = generate_pairing_file("test-host")
            pairing.save(str(private_dir / "pairing.plist"))
            key, cert = _make_key_cert()
            main_bundle = "com.alaa.mirsa.%s" % TEAM
            session.apple_account = FakeAccount()
            session.provision_result = _make_provision_result(key, cert, main_bundle)
            session.provision_udid = UDID
            app = _make_app_bundle(root / "src", "com.alaa.mirsa")
            ipa_path = root / "Mirsa.ipa"
            _make_ipa(app, ipa_path)
            session.downloaded = ipa_path
            scratch = root / "scratch"
            scratch.mkdir()
            fake_device = FakeDeviceSession(scratch)

            class FakeDeviceSessionClass:
                def __init__(self, host, pairing_port, pairing_file):
                    self._fake = fake_device
                    self.host = host
                    self.pairing_port = pairing_port
                    self.pairing_file = pairing_file
                    self.udid = None

                def pair(self, pin_callback):
                    return 12345

                def open_services(self):
                    self.udid = UDID
                    return UDID

                def install_ipa(self, *a, **k):
                    return self._fake.install_ipa(*a, **k)

                def close(self):
                    pass

            with patch("mirsa_ashell.mobileprovision._chain_builds_to_pinned",
                       return_value=True), \
                 patch("mirsa_ashell.device.DeviceSession", FakeDeviceSessionClass):
                session._run_sign("secret-password")
            self.assertEqual(session.sign_status, "done")
            self.assertIsNone(session.sign_error)
            self.assertEqual(session.sign_result["bundle_id"], main_bundle)
            signed_ipa = private_dir / "Mirsa-signed.ipa"
            self.assertTrue(signed_ipa.is_file())
            # The signed IPA embeds the handoff.
            with zipfile.ZipFile(signed_ipa) as z:
                self.assertIn("Payload/Mirsa.app/" + HANDOFF_NAME, z.namelist())
            with patch("mirsa_ashell.mobileprovision._chain_builds_to_pinned",
                       return_value=True), \
                 patch("mirsa_ashell.device.DeviceSession", FakeDeviceSessionClass):
                session._run_install("127.0.0.1", 12345)
            self.assertEqual(session.install_status, "done")
            self.assertIsNone(session.install_error)
            self.assertEqual(session.install_result["bundle_id"], main_bundle)
            self.assertEqual(len(fake_device.install_calls), 1)
            # The signed IPA is deleted after the install; only the
            # pairing file (needed for the next run) remains.
            self.assertFalse(signed_ipa.exists())
            self.assertEqual(list(private_dir.glob("handoff-transient-*")), [])
            self.assertEqual([p.name for p in private_dir.iterdir()], ["pairing.plist"])


class SignActionTests(unittest.TestCase):
    def test_validation(self):
        from mirsa_ashell.api import Session, _sign_action
        with tempfile.TemporaryDirectory() as tmp:
            session = Session(tmp)
            with self.assertRaises(BoundaryError):
                _sign_action(session, {"approve": True})
            with self.assertRaises(BoundaryError):
                _sign_action(session, {"password": "pw"})

    def test_starts_background_sign(self):
        from mirsa_ashell.api import Session, _sign_action
        with tempfile.TemporaryDirectory() as tmp:
            session = Session(tmp)
            with patch.object(Session, "_run_sign") as run:
                out = _sign_action(session, {"password": "pw", "approve": True})
            self.assertEqual(out, {"ok": True, "sign_status": "signing"})
            self.assertEqual(session.sign_status, "signing")
            run.assert_called_once_with("pw")
            # A second call while signing is a no-op 202.
            out = _sign_action(session, {"password": "pw", "approve": True})
            self.assertEqual(out, {"ok": True, "sign_status": "signing"})

    def test_run_sign_requires_prerequisites(self):
        from mirsa_ashell.api import Session
        with tempfile.TemporaryDirectory() as tmp:
            session = Session(tmp)
            session._run_sign("pw")
            self.assertEqual(session.sign_status, "failed")
            self.assertIsNotNone(session.sign_error)


class DeviceActionTests(unittest.TestCase):
    def test_validation(self):
        from mirsa_ashell.api import Session, _device_action
        with tempfile.TemporaryDirectory() as tmp:
            session = Session(tmp)
            # No pairing file yet: auto mode and manual mode both refuse.
            with self.assertRaises(BoundaryError):
                _device_action(session, {})
            with self.assertRaises(BoundaryError):
                _device_action(session, {"host": "127.0.0.1", "pairing_port": 1234})
            # A port outside 1..65535 is refused even with a pairing file.
            generate_pairing_file("test-host").save(str(Path(tmp) / "pairing.plist"))
            with self.assertRaises(BoundaryError):
                _device_action(session, {"host": "127.0.0.1", "pairing_port": 70000})
            with self.assertRaises(BoundaryError):
                _device_action(session, {"host": "127.0.0.1", "pairing_port": "1234"})

    def test_fetch_udid_with_fake_device(self):
        from mirsa_ashell.api import Session, _device_action
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            session = Session(str(root))
            pairing = generate_pairing_file("test-host")
            pairing.save(str(root / "pairing.plist"))

            class FakeDeviceSession:
                def __init__(self, host, pairing_port, pairing_file, timeout=10.0):
                    self.host = host
                    self.pairing_port = pairing_port
                    self.timeout = timeout

                def pair(self, pin_callback):
                    return 12345

                def open_services(self):
                    return UDID

                def device_value(self, key, domain=None):
                    return {"DeviceName": "iPhone", "ProductType": "iPhone16,2",
                            "ProductVersion": "27.0.1"}.get(key)

                def close(self):
                    pass

            with patch("mirsa_ashell.device.DeviceSession", FakeDeviceSession):
                out = _device_action(session, {"host": "127.0.0.1", "pairing_port": 1234})
            self.assertEqual(out["udid"], UDID)
            self.assertEqual(out["discovered"], "manual")
            self.assertEqual(out["device"]["model"], "iPhone 15 Pro Max")
            self.assertEqual(out["device"]["ios_version"], "27.0.1")
            self.assertEqual(session.device_udid, UDID)
            # The working address is remembered for the install step.
            self.assertEqual(session.device_host, "127.0.0.1")
            self.assertEqual(session.device_port, 1234)
            saved = json.loads((root / "device.json").read_text())
            self.assertEqual(saved["pairing_port"], 1234)
            self.assertEqual(saved["udid"], UDID)

    def test_auto_device_uses_saved_port_first(self):
        from mirsa_ashell.api import Session, _device_action
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            session = Session(str(root))
            generate_pairing_file("test-host").save(str(root / "pairing.plist"))
            (root / "device.json").write_text(json.dumps(
                {"host": "127.0.0.1", "pairing_port": 52345, "udid": UDID}))

            tried = []

            class FakeDeviceSession:
                def __init__(self, host, pairing_port, pairing_file, timeout=10.0):
                    tried.append(pairing_port)

                def pair(self, pin_callback):
                    return 12345

                def open_services(self):
                    return UDID

                def device_value(self, key, domain=None):
                    return None

                def close(self):
                    pass

            with patch("mirsa_ashell.device.discover_pairing_ports", return_value=[52345]), \
                 patch("mirsa_ashell.device.DeviceSession", FakeDeviceSession):
                out = _device_action(session, {})
            self.assertEqual(tried, [52345])
            self.assertEqual(out["discovered"], "saved")
            self.assertEqual(session.device_port, 52345)

    def test_auto_device_falls_back_to_mdns(self):
        from mirsa_ashell.api import Session, _device_action
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            session = Session(str(root))
            generate_pairing_file("test-host").save(str(root / "pairing.plist"))

            class FakeDeviceSession:
                def __init__(self, host, pairing_port, pairing_file, timeout=10.0):
                    self.pairing_port = pairing_port

                def pair(self, pin_callback):
                    if self.pairing_port == 51000:
                        raise BoundaryError("Cannot reach device")
                    return 12345

                def open_services(self):
                    return UDID

                def device_value(self, key, domain=None):
                    return None

                def close(self):
                    pass

            with patch("mirsa_ashell.device.discover_pairing_ports", return_value=[51000, 52346]), \
                 patch("mirsa_ashell.device.DeviceSession", FakeDeviceSession):
                out = _device_action(session, {})
            self.assertEqual(out["pairing_port"], 52346)
            self.assertEqual(out["discovered"], "mdns")
            self.assertEqual(session.device_port, 52346)

    def test_auto_device_no_candidates_is_unreachable(self):
        from mirsa_ashell.api import Session, _device_action
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            session = Session(str(root))
            generate_pairing_file("test-host").save(str(root / "pairing.plist"))
            with patch("mirsa_ashell.device.discover_pairing_ports", return_value=[]):
                with self.assertRaises(BoundaryError):
                    _device_action(session, {})


if __name__ == "__main__":
    unittest.main(verbosity=1)
