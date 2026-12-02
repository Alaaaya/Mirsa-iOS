import base64
import hashlib
import json
import plistlib
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from mirsa_ashell import provisioning as prov
from mirsa_ashell.devsession import DeveloperError, DeveloperSession
from mirsa_ashell.errors import BoundaryError
from mirsa_ashell.mobileprovision import (parse_mobileprovision,
                                          verify_mobileprovision,
                                          _chain_builds_to_pinned,
                                          APPLE_WWDR_G3_DER_B64)

FIXTURE = Path(__file__).parent / "fixtures" / "test.mobileprovision.b64"
SIGNER_CERT = Path(__file__).parent / "fixtures" / "test-signer-cert.der.b64"


def _fixture_bytes(path):
    """The CMS/cert fixtures are stored base64 (the snapshot push is
    UTF-8 only, so binary fixtures cannot be committed directly)."""
    return base64.b64decode(path.read_text())


class FakeDevSession:
    """A canned developer-services backend. `responses` maps endpoint ->
    a dict (or a callable returning one). Records every call."""

    def __init__(self, responses=None):
        self.responses = responses or {}
        self.calls = []

    def get(self, endpoint, body=None, ios=True):
        self.calls.append((endpoint, body, ios))
        handler = self.responses.get(endpoint)
        if handler is None:
            raise DeveloperError(-1, "Unexpected endpoint " + endpoint)
        if callable(handler):
            return handler(body)
        return handler


def _cert_der_for(key):
    from cryptography import x509
    from cryptography.x509.oid import NameOID
    from cryptography.hazmat.primitives import hashes, serialization
    subject = issuer = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Test")])
    cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(issuer)
            .public_key(key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(datetime.now(timezone.utc) - timedelta(days=1))
            .not_valid_after(datetime.now(timezone.utc) + timedelta(days=365))
            .sign(key, hashes.SHA256()))
    return cert.public_bytes(serialization.Encoding.DER)


class HelpersTests(unittest.TestCase):
    def test_team_suffixed_bundle_id(self):
        self.assertEqual(prov.team_suffixed_bundle_id("com.alaa.mirsa", "A1B2C3D4E5"),
                         "com.alaa.mirsa.A1B2C3D4E5")
        self.assertEqual(prov.extension_bundle_id("com.alaa.mirsa", "A1B2C3D4E5", ".liveactivity"),
                         "com.alaa.mirsa.A1B2C3D4E5.liveactivity")
        self.assertEqual(prov.app_group_id("com.alaa.mirsa", "A1B2C3D4E5"),
                         "group.com.alaa.mirsa.A1B2C3D4E5")
        with self.assertRaises(BoundaryError):
            prov.team_suffixed_bundle_id("", "A1B2C3D4E5")

    def test_normalize_app_name(self):
        self.assertEqual(prov.normalize_app_name("Mirsa"), "Mirsa")
        self.assertEqual(prov.normalize_app_name("Mirsa! App"), "MirsaApp")
        self.assertEqual(prov.normalize_app_name("مرسى"), "App")
        self.assertEqual(prov.normalize_app_name(""), "App")

    def test_csr_roundtrip(self):
        from cryptography import x509
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import padding
        key = prov.generate_private_key()
        pem = prov.build_csr(key)
        csr = x509.load_pem_x509_csr(pem)
        # The CSR signature verifies with the public key.
        csr.public_key().verify(csr.signature, csr.tbs_certrequest_bytes,
                                padding.PKCS1v15(), hashes.SHA256())
        # isideload DN, byte-identical (ORGNIZATION typo included).
        self.assertEqual(csr.subject.rfc4514_string(),
                         "CN=CN,O=ORGNIZATION,L=LOCAL,ST=STATE,C=US")
        self.assertEqual(
            csr.public_key().public_bytes(serialization.Encoding.DER,
                serialization.PublicFormat.SubjectPublicKeyInfo),
            key.public_key().public_bytes(serialization.Encoding.DER,
                serialization.PublicFormat.SubjectPublicKeyInfo))
        # PKCS#8 DER round-trip.
        der = prov.private_key_to_der(key)
        key2 = prov.load_private_key(der)
        self.assertEqual(prov.private_key_to_der(key2), der)


class DevSessionTests(unittest.TestCase):
    def test_envelope_and_headers(self):
        seen = {}
        def fake_request(url, *, hosts, data=None, headers=None, maximum=4 * 1024 * 1024):
            seen["url"] = url
            seen["headers"] = headers
            seen["body"] = plistlib.loads(data)
            return plistlib.dumps({"resultCode": 0, "teams": []})
        from mirsa_ashell.anisette import AnisetteData
        data = AnisetteData({"X-Mme-Device-Id": "D", "X-Apple-I-MD": "M",
                             "X-Apple-I-MD-M": "MM", "X-Apple-I-MD-LU": "L",
                             "X-Apple-I-MD-RINFO": "R"})
        session = DeveloperSession(lambda: data, "FAKE-TOKEN", "FAKE-ADSID")
        with patch("mirsa_ashell.net.request", fake_request):
            out = session.get("listTeams", ios=False)
        self.assertEqual(out, {"resultCode": 0, "teams": []})
        # listTeams has NO ios/ segment.
        self.assertIn("listTeams.action", seen["url"])
        self.assertNotIn("/ios/", seen["url"])
        self.assertEqual(seen["body"]["clientId"], "XABBG36SBA")
        self.assertEqual(seen["body"]["protocolVersion"], "QH65B2")
        self.assertEqual(seen["body"]["requestId"], seen["body"]["requestId"].upper())
        self.assertEqual(seen["body"]["userLocale"], ["en_US"])
        self.assertEqual(seen["headers"]["X-Apple-GS-Token"], "FAKE-TOKEN")
        self.assertEqual(seen["headers"]["X-Apple-I-Identity-Id"], "FAKE-ADSID")
        self.assertEqual(seen["headers"]["X-Apple-I-MD"], "M")
        # An ios endpoint has the ios/ segment.
        with patch("mirsa_ashell.net.request", fake_request):
            session.get("listDevices", {"teamId": "T"})
        self.assertIn("/ios/listDevices.action", seen["url"])

    def test_error_mapping(self):
        def fake_request(url, *, hosts, data=None, headers=None, maximum=4 * 1024 * 1024):
            return plistlib.dumps({"resultCode": 7460, "resultString": "max",
                                   "userString": "Too many certificates"})
        from mirsa_ashell.anisette import AnisetteData
        session = DeveloperSession(lambda: AnisetteData({}), "T", "A")
        with patch("mirsa_ashell.net.request", fake_request):
            with self.assertRaises(DeveloperError) as cm:
                session.get("submitDevelopmentCSR", {})
        self.assertEqual(cm.exception.code, 7460)


class MobileProvisionTests(unittest.TestCase):
    def test_parse_fixture(self):
        p = parse_mobileprovision(_fixture_bytes(FIXTURE))
        self.assertEqual(p.uuid, "11111111-2222-3333-4444-555555555555")
        self.assertEqual(p.team_identifier, "TESTTEAMID")
        self.assertEqual(p.entitlements["application-identifier"],
                         "TESTTEAMID.com.alaa.mirsa.TESTTEAMID")
        self.assertIn("4011111111111111111111111111111111111111",
                      p.provisioned_devices)
        self.assertEqual(len(p.certificates), 1)
        self.assertIsNotNone(p.message_digest_attr())

    def test_verify_reaches_chain_for_test_signer(self):
        # All must-checks + digest + signature pass; only the Apple chain
        # fails (the fixture signer is a test key, not Apple).
        p = parse_mobileprovision(_fixture_bytes(FIXTURE))
        with self.assertRaises(BoundaryError) as cm:
            verify_mobileprovision(p, team_id="TESTTEAMID",
                bundle_id="com.alaa.mirsa.TESTTEAMID",
                udid="4011111111111111111111111111111111111111",
                our_cert_der=_fixture_bytes(SIGNER_CERT),
                expected_app_groups=["group.com.alaa.mirsa.TESTTEAMID"])
        self.assertEqual(str(cm.exception), "Profile chain does not build to an Apple root")

    def test_verify_rejects_wrong_team_udid_bundle_group_and_tamper(self):
        p = parse_mobileprovision(_fixture_bytes(FIXTURE))
        cert = _fixture_bytes(SIGNER_CERT)
        udid = "4011111111111111111111111111111111111111"
        base = dict(team_id="TESTTEAMID", bundle_id="com.alaa.mirsa.TESTTEAMID",
                    udid=udid, our_cert_der=cert,
                    expected_app_groups=["group.com.alaa.mirsa.TESTTEAMID"])
        for label, change in [
            ("team", dict(team_id="WRONG")),
            ("udid", dict(udid="0" * 40)),
            ("bundle", dict(bundle_id="com.alaa.mirsa.WRONG")),
            ("group", dict(expected_app_groups=["group.missing"])),
        ]:
            kw = dict(base); kw.update(change)
            with self.subTest(label=label), self.assertRaises(BoundaryError):
                verify_mobileprovision(p, **kw)
        p2 = parse_mobileprovision(_fixture_bytes(FIXTURE))
        p2.plist_bytes = p2.plist_bytes + b" "
        with self.assertRaises(BoundaryError):
            verify_mobileprovision(p2, **base)

    def test_chain_walker(self):
        from cryptography import x509
        wwdr = x509.load_der_x509_certificate(base64.b64decode(APPLE_WWDR_G3_DER_B64))
        self.assertTrue(_chain_builds_to_pinned([wwdr]))
        p = parse_mobileprovision(_fixture_bytes(FIXTURE))
        self.assertFalse(_chain_builds_to_pinned(p.certificates))

    def test_pinned_certs_load_and_match_fingerprints(self):
        import hashlib
        from mirsa_ashell.mobileprovision import (APPLE_ROOT_CA_DER_B64,
                                                 APPLE_ROOT_CA_G3_DER_B64)
        wwdr = base64.b64decode(APPLE_WWDR_G3_DER_B64)
        root = base64.b64decode(APPLE_ROOT_CA_DER_B64)
        root_g3 = base64.b64decode(APPLE_ROOT_CA_G3_DER_B64)
        self.assertEqual(hashlib.sha256(wwdr).hexdigest(),
                         "dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f")
        self.assertEqual(hashlib.sha256(root).hexdigest(),
                         "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024")
        self.assertEqual(hashlib.sha256(root_g3).hexdigest(),
                         "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179")


class ProvisioningTests(unittest.TestCase):
    def _team(self):
        return prov.Team(team_id="TESTTEAMID", name="Test Team")

    def test_retrieve_reuses_matching_cert(self):
        key = prov.generate_private_key()
        cert_der = _cert_der_for(key)
        session = FakeDevSession({
            "listAllDevelopmentCerts": {"resultCode": 0, "certificates": [{
                "certificateId": "C1", "serialNumber": "S1", "machineId": "M1",
                "machineName": "Mirsa", "certContent": cert_der}]},
        })
        cert = prov.retrieve_certificate(session, self._team(), key)
        self.assertEqual(cert.certificate_id, "C1")
        # No CSR was submitted.
        self.assertNotIn("submitDevelopmentCSR", [c[0] for c in session.calls])

    def test_retrieve_submits_csr_when_no_match(self):
        key = prov.generate_private_key()
        other_key = prov.generate_private_key()
        other_der = _cert_der_for(other_key)
        my_der = _cert_der_for(key)
        state = {"listed": 0}
        def list_certs(body):
            state["listed"] += 1
            if state["listed"] == 1:
                return {"resultCode": 0, "certificates": [{
                    "certificateId": "C1", "serialNumber": "S1", "machineId": "M1",
                    "machineName": "Mirsa", "certContent": other_der}]}
            return {"resultCode": 0, "certificates": [{
                "certificateId": "REQ1", "serialNumber": "S2", "machineId": "M2",
                "machineName": "Mirsa", "certContent": my_der}]}
        session = FakeDevSession({
            "listAllDevelopmentCerts": list_certs,
            "submitDevelopmentCSR": {"resultCode": 0, "certRequest": {"certRequestId": "REQ1"}},
        })
        cert = prov.retrieve_certificate(session, self._team(), key)
        self.assertEqual(cert.certificate_id, "REQ1")
        self.assertIn("submitDevelopmentCSR", [c[0] for c in session.calls])

    def test_retrieve_7460_revokes_user_chosen_serial(self):
        key = prov.generate_private_key()
        my_der = _cert_der_for(key)
        revoked = []
        submitted = []
        issued = []
        def list_certs(body):
            if revoked and issued:
                return {"resultCode": 0, "certificates": [{
                    "certificateId": "REQ2", "serialNumber": "S2", "machineId": "M2",
                    "machineName": "Mirsa", "certContent": my_der}]}
            if revoked:
                return {"resultCode": 0, "certificates": []}
            return {"resultCode": 0, "certificates": [{
                "certificateId": "C1", "serialNumber": "SERIAL-1", "machineId": "M1",
                "machineName": "Old Mac", "certContent": my_der}]}
        def submit(body):
            submitted.append(body)
            if revoked:
                issued.append(True)
                return {"resultCode": 0, "certRequest": {"certRequestId": "REQ2"}}
            raise DeveloperError(7460, "max certs")
        def revoke(body):
            revoked.append(body["serialNumber"])
            return {"resultCode": 0}
        session = FakeDevSession({
            "listAllDevelopmentCerts": list_certs,
            "submitDevelopmentCSR": submit,
            "revokeDevelopmentCert": revoke,
        })
        chosen = []
        def on_max(certs):
            chosen.extend(c.serial_number for c in certs)
            return [c.serial_number for c in certs]
        cert = prov.retrieve_certificate(session, self._team(), key, on_max_certs=on_max)
        self.assertEqual(cert.certificate_id, "REQ2")
        self.assertEqual(chosen, ["SERIAL-1"])
        self.assertEqual(revoked, ["SERIAL-1"])
        self.assertEqual(len(submitted), 2)

    def test_ensure_device_registered_adds_and_35_is_success(self):
        team = self._team()
        session = FakeDevSession({
            "listDevices": {"resultCode": 0, "devices": []},
            "addDevice": {"resultCode": 0, "device": {"deviceNumber": "U" * 40, "name": "iPhone"}},
        })
        out = prov.ensure_device_registered(session, team, "iPhone", "U" * 40)
        self.assertEqual(out["deviceNumber"], "U" * 40)
        # Error 35 (already registered) is success.
        def add_35(body):
            raise DeveloperError(35, "already registered")
        session2 = FakeDevSession({
            "listDevices": {"resultCode": 0, "devices": []},
            "addDevice": add_35,
        })
        out = prov.ensure_device_registered(session2, team, "iPhone", "U" * 40)
        self.assertEqual(out["deviceNumber"], "U" * 40)

    def test_register_app_ids_reuse_main(self):
        team = self._team()
        session = FakeDevSession({
            "listAppIds": {"resultCode": 0, "appIds": [], "maxQuantity": 10,
                           "availableQuantity": 10},
            "addAppId": lambda body: {"resultCode": 0, "appId": {
                "appIdId": "AID-" + body["identifier"], "identifier": body["identifier"],
                "name": body["name"], "features": {}}},
        })
        # After adding, list returns the new id.
        added = {}
        orig_list = session.responses["listAppIds"]
        def list_after(body):
            ids = [{"appIdId": "AID-" + i, "identifier": i, "name": "Mirsa",
                    "features": {}} for i in added]
            return {"resultCode": 0, "appIds": ids, "maxQuantity": 10,
                    "availableQuantity": 10 - len(ids)}
        def add(body):
            added[body["identifier"]] = True
            return {"resultCode": 0, "appId": {"appIdId": "AID-" + body["identifier"],
                    "identifier": body["identifier"], "name": body["name"], "features": {}}}
        session.responses["addAppId"] = add
        session.responses["listAppIds"] = list_after
        out = prov.register_app_ids(session, team,
            {"com.alaa.mirsa.TESTTEAMID": "Mirsa"})
        self.assertEqual(out["com.alaa.mirsa.TESTTEAMID"].app_id_id,
                         "AID-com.alaa.mirsa.TESTTEAMID")
        # Only one add (main only, reuse_main).
        self.assertEqual(len(added), 1)

    def test_provision_all_reuse_main(self):
        team = self._team()
        key = prov.generate_private_key()
        cert_der = _cert_der_for(key)
        profile_blob = _fixture_bytes(FIXTURE)
        session = FakeDevSession({
            "listTeams": {"resultCode": 0, "teams": [{"teamId": "TESTTEAMID",
                "name": "Test Team", "type": "Company/Organization", "status": "active"}]},
            "listAllDevelopmentCerts": {"resultCode": 0, "certificates": [{
                "certificateId": "C1", "serialNumber": "S1", "machineId": "M1",
                "machineName": "Mirsa", "certContent": cert_der}]},
            "listDevices": {"resultCode": 0, "devices": [{
                "name": "iPhone", "deviceId": "D1", "deviceNumber": "U" * 40, "status": "active"}]},
            "listAppIds": {"resultCode": 0, "appIds": [], "maxQuantity": 10,
                           "availableQuantity": 10},
            "addAppId": lambda body: {"resultCode": 0, "appId": {
                "appIdId": "AID-" + body["identifier"], "identifier": body["identifier"],
                "name": body["name"], "features": {}}},
            "listApplicationGroups": {"resultCode": 0, "applicationGroupList": []},
            "addApplicationGroup": {"resultCode": 0, "applicationGroup": {
                "identifier": "group.com.alaa.mirsa.TESTTEAMID"}},
            "updateAppId": {"resultCode": 0},
            "assignApplicationGroupToAppId": {"resultCode": 0},
            "downloadTeamProvisioningProfile": {"resultCode": 0, "provisioningProfile": {
                "encodedProfile": base64.b64encode(profile_blob).decode(),
                "filename": "test.mobileprovision", "provisioningProfileId": "P1",
                "name": "test", "UUID": "11111111-2222-3333-4444-555555555555"}},
        })
        added = {}
        def list_after(body):
            ids = [{"appIdId": "AID-" + i, "identifier": i, "name": "Mirsa",
                    "features": {}} for i in added]
            return {"resultCode": 0, "appIds": ids, "maxQuantity": 10,
                    "availableQuantity": 10 - len(ids)}
        def add(body):
            added[body["identifier"]] = True
            return {"resultCode": 0, "appId": {"appIdId": "AID-" + body["identifier"],
                    "identifier": body["identifier"], "name": body["name"], "features": {}}}
        session.responses["listAppIds"] = list_after
        session.responses["addAppId"] = add
        result = prov.provision_all(session, device_udid="U" * 40, device_name="iPhone",
            main_bundle="com.alaa.mirsa", extension_suffixes=[".liveactivity"],
            app_name="Mirsa", extensions_behavior="reuse_main", private_key=key)
        self.assertEqual(result.team.team_id, "TESTTEAMID")
        self.assertEqual(result.certificate.certificate_id, "C1")
        self.assertEqual(result.app_group, "group.com.alaa.mirsa.TESTTEAMID")
        # ReuseMain: only the main App ID registered, one profile.
        self.assertEqual(list(result.app_ids), ["com.alaa.mirsa.TESTTEAMID"])
        self.assertEqual(list(result.profiles), ["com.alaa.mirsa.TESTTEAMID"])
        self.assertEqual(prov.load_private_key(result.private_key_der).key_size, 2048)


if __name__ == "__main__":
    unittest.main()
