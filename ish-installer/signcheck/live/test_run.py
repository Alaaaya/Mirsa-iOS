import unittest, types, tempfile
from pathlib import Path
from unittest.mock import patch
import run
S = lambda kind: types.SimpleNamespace(kind=kind)
class Fake:
    def __init__(self, states):
        self.states=iter(states); self.calls=0; self.sends=0; self.verifies=0
    def login_inner(self, password):
        self.calls+=1
        value=next(self.states)
        if isinstance(value, Exception): raise value
        return S(value)
    def send_trusted_device_2fa(self):
        self.sends+=1; return S("needs_device_2fa_verification")
    def verify_trusted_device_2fa(self, code):
        self.verifies+=1; return S("needs_login")
class Tests(unittest.TestCase):
    def test_success_one(self):
        f=Fake(["logged_in"]); run.login_once(f,"synthetic"); self.assertEqual(f.calls,1)
    def test_auth_error_no_retry(self):
        f=Fake([RuntimeError("synthetic")])
        with self.assertRaises(RuntimeError):run.login_once(f,"synthetic")
        self.assertEqual(f.calls,1)
    def test_lock_no_retry(self):
        f=Fake(["needs_login"])
        with self.assertRaises(run.BoundaryError):run.login_once(f,"synthetic")
        self.assertEqual(f.calls,1)
    def test_mandatory_2fa_continuation(self):
        f=Fake(["needs_device_2fa","logged_in"])
        with patch.object(run,"password_prompt",side_effect=["","123456"]):run.login_once(f,"synthetic")
        self.assertEqual((f.calls,f.sends,f.verifies),(2,1,1))
    def test_wrong_code_no_retry(self):
        f=Fake(["needs_device_2fa"]);f.verify_trusted_device_2fa=lambda _:S("needs_device_2fa_verification")
        with patch.object(run,"password_prompt",side_effect=["","123456"]),self.assertRaises(run.BoundaryError):run.login_once(f,"synthetic")
        self.assertEqual(f.calls,1)
    def test_second_auth_error_no_retry(self):
        f=Fake(["needs_device_2fa",RuntimeError("synthetic")])
        with patch.object(run,"password_prompt",side_effect=["","123456"]),self.assertRaises(RuntimeError):run.login_once(f,"synthetic")
        self.assertEqual(f.calls,2)
    def test_sms_never_silently_retries(self):
        f=Fake(["needs_sms_2fa"])
        with patch.object(run,"password_prompt",return_value="0"), self.assertRaises(run.BoundaryError):run.login_once(f,"synthetic")
        self.assertEqual(f.calls,1)
    def test_bundle_boundary(self):
        self.assertTrue(run.allowed_bundle("com.alaa.mirsa.signcheck.S72V3W2Y49"))
        for b in run.PROTECTED | {"com.alaa.mirsa.signcheck", "com.alaa.mirsa.signcheck.../"}:
            self.assertFalse(run.allowed_bundle(b))
    def test_private_storage_never_overwrites(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"secret";run.private_write(p,b"synthetic")
            self.assertEqual(p.stat().st_mode&0o777,0o600)
            with self.assertRaises(FileExistsError):run.private_write(p,b"replace")
    def test_compiled_payload(self):run.verify_payload()
if __name__=="__main__":unittest.main()
