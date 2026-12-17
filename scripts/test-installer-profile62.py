#!/usr/bin/env python3
"""Execute production refresh policy against a deterministic portal contract."""
import importlib.util
import sys
import types
import unittest
from datetime import datetime, timezone, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
package = types.ModuleType("profile62_test")
package.__path__ = []
sys.modules[package.__name__] = package
p = types.ModuleType(package.__name__ + ".provisioning")
sign = types.ModuleType(package.__name__ + ".sign")
errors = types.ModuleType(package.__name__ + ".errors")
class BoundaryError(Exception):
    pass
errors.BoundaryError = BoundaryError
for module in (p, sign, errors):
    sys.modules[module.__name__] = module
spec = importlib.util.spec_from_file_location(package.__name__ + ".refresh", ROOT/"ashell-installer298/profile_refresh62.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
NOW = datetime(2026,12,17,tzinfo=timezone.utc)
S = types.SimpleNamespace

def profile(days=7, devices=None, certs=None, entitlements=None):
    return S(plist={"ExpirationDate": NOW+timedelta(days=days),
        "ProvisionedDevices": devices or ["u1","u2"],
        "DeveloperCertificates": certs or [b"cert1",b"cert2"],
        "Entitlements": entitlements or {"application-identifier":"T.bundle"}})

class Session:
    def __init__(self):
        self.calls = []
        self.renewed = b"new"
    def get(self, action, parameters):
        self.calls.append((action, parameters))
        if action == "downloadTeamProvisioningProfile":
            return {"provisioningProfile":{"encodedProfile":b"old","name":"Existing","provisioningProfileId":"P"}}
        if action == "regenProvisioningProfile":
            return {"provisioningProfile":{"encodedProfile":self.renewed}}
        raise AssertionError(action)

class Tests(unittest.TestCase):
    def setUp(self):
        self.session = Session()
        self.profiles = {b"old":profile(4), b"new":profile()}
        sign.validate_profile = lambda encoded,*args: self.profiles[encoded]
        p.list_development_certs = lambda *args: [S(cert_der=b"cert1",certificate_id="c1"),S(cert_der=b"cert2",certificate_id="c2")]
        p.list_devices = lambda *args: [{"deviceNumber":"u1","deviceId":"d1"},{"deviceNumber":"u2","deviceId":"d2"}]
    def run_policy(self):
        return m.download_fresh(self.session,S(team_id="T"),S(app_id_id="A"),S(cert_der=b"cert1"),"u1","bundle",now=NOW)
    def test_older_profile_refreshed_preserves_every_member(self):
        self.assertEqual(self.run_policy(),b"new")
        request = self.session.calls[-1]
        self.assertEqual(request[0],"regenProvisioningProfile")
        self.assertEqual(request[1]["certificateIds"],["c1","c2"])
        self.assertEqual(request[1]["deviceIds"],["d1","d2"])
    def test_already_fresh_avoids_regeneration(self):
        self.profiles[b"old"] = profile()
        self.assertEqual(self.run_policy(),b"old")
        self.assertEqual(len(self.session.calls),1)
    def test_stale_server_response_rejected(self):
        self.session.renewed = b"old"
        with self.assertRaisesRegex(BoundaryError,"older profile"):
            self.run_policy()
    def test_unknown_device_aborts_before_mutation(self):
        p.list_devices = lambda *args: []
        with self.assertRaisesRegex(BoundaryError,"preserve"):
            self.run_policy()
        self.assertEqual(len(self.session.calls),1)
    def test_unknown_certificate_aborts_before_mutation(self):
        p.list_development_certs = lambda *args: []
        with self.assertRaises(BoundaryError):
            self.run_policy()
        self.assertEqual(len(self.session.calls),1)
    def test_changed_entitlements_rejected(self):
        self.profiles[b"new"] = profile(entitlements={"application-identifier":"OTHER"})
        with self.assertRaisesRegex(BoundaryError,"changed"):
            self.run_policy()
    def test_removed_device_rejected(self):
        self.profiles[b"new"] = profile(devices=["u1"])
        with self.assertRaises(BoundaryError):
            self.run_policy()
    def test_validator_failure_never_regenerates(self):
        def reject(*args):
            raise BoundaryError("Invalid CMS")
        sign.validate_profile = reject
        with self.assertRaisesRegex(BoundaryError,"CMS"):
            self.run_policy()
        self.assertEqual(len(self.session.calls),1)
    def test_decode_strict_and_bounded(self):
        for value in ("???",b"",None,123):
            with self.assertRaises(BoundaryError):
                m.decode({"encodedProfile":value})
    def test_freshness_uses_real_expiry(self):
        self.assertFalse(m.fresh(profile(4),NOW))
        self.assertTrue(m.fresh(profile(7),NOW))
        self.assertTrue(m.fresh(profile(365),NOW))
if __name__ == "__main__":
    unittest.main()
