"""OFFLINE ONLY. Independent published SRP fixture vectors, never Apple requests."""
import contextlib
import hashlib
import io
import json
import plistlib
import socket
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError
sys.path.insert(0, str(Path(__file__).parent / "vendor"))
import run
from mirsa_ashell import auth, grandslam, net
from mirsa_ashell.errors import AppleStatusError, BoundaryError, apple_error_from_body
VECTORS = json.loads(Path(__file__).with_name("test_srp_reference_vectors.json").read_text())["vectors"]
SECRET = "synthetic@example.invalid password:DO-NOT-PRINT token:DO-NOT-PRINT\r\n"

class Data:
    def get_headers(self):
        return {"X-Apple-I-MD":"synthetic-md","X-Apple-I-MD-M":"synthetic-mdm"}
    def get_rinfo(self):
        return "17106176"

class Provider:
    def get_anisette_data(self):
        return Data()
    def resync(self, _):
        raise AssertionError("No resync permitted")

class OfflineGS(grandslam.GrandSlam):
    def __init__(self, responses):
        super().__init__()
        self.responses=list(responses)
        self.calls=[]
    def get_url(self, key):
        return "https://gsa.apple.com/grandslam/GsService2"
    def plist_request(self, url, body, **kw):
        self.calls.append(body)
        return self.responses.pop(0)

def response(ec=0, **fields):
    return {"Response":{"Status":{"ec":ec,"em":SECRET},**fields}}

def init_response(vector):
    return response(s=bytes.fromhex(vector["salt"]), B=bytes.fromhex(vector["B"]),
                    i=vector["iterations"], sp=vector["protocol"], c="synthetic-continuation")

class Tests(unittest.TestCase):
    def setUp(self):
        self.block=patch.object(socket.socket,"connect",side_effect=AssertionError("NETWORK FORBIDDEN"))
        self.block.start()
        self.addCleanup(self.block.stop)

    def summary(self, value, label="srp-init"):
        try:
            with net.diagnostic_stage("apple-account-auth"),net.diagnostic_substage(label):
                grandslam.GrandSlam.check_response(value)
        except Exception as exc:
            text=net.error_summary(exc)
            self.assertNotIn(SECRET,text)
            self.assertNotIn("synthetic@example",text)
            self.assertNotIn("DO-NOT-PRINT",str(exc))
            return text
        self.fail("Expected rejection")

    def test_independent_srp_vectors(self):
        s=auth._srp()
        for v in VECTORS:
            with self.subTest(protocol=v["protocol"],short_A=v["A"]=="02"):
                key=auth.password_key(v["password"],bytes.fromhex(v["salt"]),v["iterations"],v["protocol"])
                self.assertEqual(key.hex(),v["password_key"])
                user=s.User(v["email"],key,hash_alg=s.SHA256,ng_type=s.NG_2048,bytes_a=bytes.fromhex(v["a"]))
                self.assertEqual(format(user.N,"x"),v["N"]);self.assertEqual(user.g,v["g"])
                self.assertEqual(format(user.k,"x"),v["k"])
                self.assertEqual(user.start_authentication()[1].hex(),v["A"])
                proof=user.process_challenge(bytes.fromhex(v["salt"]),bytes.fromhex(v["B"]))
                for attribute in ("u","x","S"):
                    expected=int(v[attribute],16)
                    self.assertEqual(getattr(user,attribute),expected)
                self.assertEqual(user.K.hex(),v["K"])
                self.assertEqual(proof.hex(),v["M1"])
                self.assertEqual(user.H_AMK.hex(),v["M2"])
                user.verify_session(bytes.fromhex(v["M2"]))
                self.assertEqual(user.get_session_key().hex(),v["K"])

    def test_init_nested_apple_codes_and_redaction(self):
        for ec in (-20209,-22406):
            text=self.summary(response(ec))
            self.assertIn("ec="+str(ec),text);self.assertIn("em=[redacted]",text)
            self.assertIn("substage=srp-init",text)
    def test_numeric_string_ec(self):
        self.assertIn("ec=-20209",self.summary(response("-20209")))
    def test_malformed_response_and_missing_fields(self):
        for value in (None,[],{},{"Response":[]},{"Response":{"Status":{}}},response(True),response("secret")):
            self.assertIn("local=malformed-",self.summary(value))
    def test_arbitrary_upstream_em_not_retained(self):
        for value in (SECRET,{"secret":SECRET},[SECRET],None,123):
            try:grandslam.GrandSlam.check_response({"Response":{"Status":{"ec":-22406,"em":value}}})
            except AppleStatusError as exc:
                self.assertEqual(vars(exc),{"apple_ec":-22406,"apple_em_present":True})
                self.assertNotIn("DO-NOT-PRINT",repr(exc))
    def test_em_absent(self):
        self.assertIn("em=[absent]",self.summary({"Response":{"Status":{"ec":-20209}}}))
    def test_recoverable_2fa_code(self):
        r=grandslam.GrandSlam.check_response(response("-21669"),recoverable=(-21669,))
        self.assertEqual(r["Status"]["ec"],-21669)
    def test_successful_http_status_with_nested_apple_error(self):
        class R(dict):pass
        value=R(response(-22406));value.http_status=200
        value.endpoint="https://gsa.apple.com/grandslam/GsService2?secret="+SECRET
        text=self.summary(value)
        self.assertIn("HTTP=200",text);self.assertNotIn("?secret",text)
    def test_http_plist_error_keeps_status_code_and_cause(self):
        err=HTTPError("https://gsa.apple.com/grandslam/GsService2",403,SECRET,{},io.BytesIO(plistlib.dumps(response(-20209))))
        gs=run.NoRetryGrandSlam()
        with patch.object(net,"request",side_effect=err):
            try:
                with net.diagnostic_stage("apple-account-auth"),net.diagnostic_substage("srp-init"):
                    gs.plist_request("https://gsa.apple.com/grandslam/GsService2",{})
            except BoundaryError as exc:
                self.assertIs(exc.__cause__.__cause__,err)
                text=net.error_summary(exc)
                self.assertIn("HTTP=403",text);self.assertIn("ec=-20209",text);self.assertNotIn(SECRET,text)
            else:self.fail("Expected error")
    def test_http_success_invalid_plist_retains_status(self):
        blob=net.ResponseBytes(b"invalid")
        blob.http_status=200
        with patch.object(net,"request",return_value=blob):
            with self.assertRaises(Exception) as raised:
                grandslam.GrandSlam().plist_request("https://gsa.apple.com/grandslam/GsService2",{})
        self.assertIn("HTTP=200",net.error_summary(raised.exception))
    def test_bounded_json_service_error_parser(self):
        for body in (plistlib.dumps(response(-20209)),
                     json.dumps({"serviceErrors":[{"code":"-20209","message":SECRET}]}).encode()):
            exc=apple_error_from_body(body)
            self.assertEqual(exc.apple_ec,-20209)
            self.assertTrue(exc.apple_em_present)
        for body in (b"x"*65537,b"invalid",b'{"serviceErrors":[{"code":{"secret":"no"}}]}',b'{"Status":{"ec":true}}'):
            self.assertIsNone(apple_error_from_body(body))
    def test_real_srp_init_failure_one_transport_call(self):
        gs=OfflineGS([response(-20209)]);a=grandslam.AppleAccount(VECTORS[0]["email"],Provider(),gs)
        with self.assertRaises(AppleStatusError) as raised:a.login_inner("synthetic")
        self.assertIn("substage=srp-init",net.error_summary(raised.exception))
        self.assertEqual(len(gs.calls),1)
    def test_real_srp_complete_failure_one_round(self):
        v=VECTORS[0];gs=OfflineGS([init_response(v),response(-22406)])
        a=grandslam.AppleAccount(v["email"],Provider(),gs)
        with patch.object(grandslam.os,"urandom",return_value=bytes.fromhex(v["a"])):
            with self.assertRaises(AppleStatusError) as raised:a.login_inner(v["password"])
        self.assertIn("substage=srp-complete",net.error_summary(raised.exception))
        self.assertEqual(len(gs.calls),2)
        self.assertEqual(gs.calls[1]["Request"]["M1"].hex(),v["M1"])
    def test_wrong_protocol_before_complete(self):
        v=VECTORS[0];r=init_response(v);r["Response"]["sp"]="unknown"
        gs=OfflineGS([r]);a=grandslam.AppleAccount(v["email"],Provider(),gs)
        with self.assertRaises(BoundaryError) as raised:a.login_inner(v["password"])
        self.assertIn("local=unsupported-protocol",net.error_summary(raised.exception))
        self.assertIn("substage=srp-init-parse",net.error_summary(raised.exception))
        self.assertEqual(len(gs.calls),1)
    def test_missing_continuation_before_complete(self):
        v=VECTORS[0];r=init_response(v);del r["Response"]["c"]
        gs=OfflineGS([r]);a=grandslam.AppleAccount(v["email"],Provider(),gs)
        with self.assertRaises(BoundaryError) as raised:a.login_inner(v["password"])
        self.assertIn("local=missing-init-fields",net.error_summary(raised.exception))
        self.assertEqual(len(gs.calls),1)
    def test_missing_dependency_fails_before_network_marker_and_prompt(self):
        failure=ModuleNotFoundError(SECRET,name="srp")
        with patch.object(auth,"_srp",side_effect=failure),patch.object(run,"servers") as servers,patch.object(run,"private_write") as marker,patch.object(run,"password_prompt") as prompt,patch.object(run.subprocess,"run") as device:
            with self.assertRaises(ModuleNotFoundError) as raised:run.main()
            for fn in (servers,marker,prompt,device):fn.assert_not_called()
        self.assertIn("substage=dependency-preflight",net.error_summary(raised.exception))
        self.assertIn("module=srp",net.error_summary(raised.exception))
    def test_missing_module_name_not_reflected_unless_allowlisted(self):
        exc=ModuleNotFoundError(SECRET,name=SECRET)
        self.assertEqual(net.error_summary(exc),"stage=startup")
    def test_twofactor_nested_status_diagnostics(self):
        gs=OfflineGS([response(-22406)])
        a=grandslam.AppleAccount("synthetic@example.invalid",Provider(),gs)
        a.spd={"adsid":"synthetic","GsIdmsToken":"synthetic"}
        with patch.object(gs,"raw_get",return_value=plistlib.dumps(response(-22406))) as wire, self.assertRaises(AppleStatusError) as raised:a.verify_trusted_device_2fa("123456")
        self.assertIn("substage=twofactor-verify",net.error_summary(raised.exception))
        wire.assert_called_once()
    def test_no_secret_in_dependency_bundle_and_pins_consistent(self):
        pins=json.loads((run.ROOT/"vendor-pins.json").read_text())
        for item in pins["files"]:
            if item["path"].startswith("vendor/"):
                self.assertEqual(hashlib.sha256((run.ROOT/item["path"]).read_bytes()).hexdigest(),item["sha256"])
        self.assertEqual(auth._srp().__name__,"srp._pysrp")

if __name__=="__main__":unittest.main()
