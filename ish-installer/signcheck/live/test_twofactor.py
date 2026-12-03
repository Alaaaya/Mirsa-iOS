"""Offline fixtures only. No account, provisioning or device requests."""
import base64
import contextlib
import io
import json
import socket
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
import run
from mirsa_ashell import grandslam, net
from test_auth_diagnostics import VECTORS, Provider, OfflineGS, init_response
from test_run import Fake, S

class Tests(unittest.TestCase):
    def setUp(self):
        for name, obj, attr in (("socket",socket.socket,"connect"),("dns",socket,"getaddrinfo")):
            block=patch.object(obj,attr,side_effect=AssertionError("NETWORK FORBIDDEN"))
            block.start();self.addCleanup(block.stop)

    def test_409_actual_srp_state_offers_single_requested_delivery(self):
        v=VECTORS[0]
        done={"Response":{"Status":{"ec":0,"au":"trustedDeviceSecondaryAuth","hsc":409},
                          "M2":bytes.fromhex(v["M2"]),"spd":b"synthetic"}}
        gs=OfflineGS([init_response(v),done])
        a=grandslam.AppleAccount(v["email"],Provider(),gs)
        with patch.object(grandslam.os,"urandom",return_value=bytes.fromhex(v["a"])),patch.object(grandslam,"decrypt_payload",return_value={"adsid":"123","GsIdmsToken":"synthetic"}):
            state=a.login_inner(v["password"])
        self.assertEqual(state.kind,"needs_device_2fa_verification")
        self.assertNotIn("already sent",state.message)
        with patch.object(a,"login_inner",side_effect=[state,S("logged_in")]) as login,patch.object(a,"send_trusted_device_2fa",return_value=S("needs_device_2fa_verification")) as send,patch.object(a,"verify_trusted_device_2fa",return_value=S("needs_login")) as verify,patch.object(run,"password_prompt",side_effect=["","123456"]):
            run.login_once(a,v["password"])
        self.assertEqual(login.call_count,2);send.assert_called_once_with();verify.assert_called_once_with("123456")
        self.assertEqual(len(gs.calls),2)

    def test_active_code_manual_input_does_not_resend(self):
        f=Fake(["needs_device_2fa_verification","logged_in"])
        with patch.object(run,"password_prompt",return_value="123456"):run.login_once(f,"synthetic")
        self.assertEqual((f.calls,f.sends,f.verifies),(2,0,1))

    def test_active_code_request_then_blank_stops_without_repeat(self):
        f=Fake(["needs_device_2fa_verification"])
        with patch.object(run,"password_prompt",side_effect=["",""]),self.assertRaises(run.BoundaryError):run.login_once(f,"synthetic")
        self.assertEqual((f.calls,f.sends,f.verifies),(1,1,0))

    def test_initial_send_then_blank_does_not_resend(self):
        f=Fake(["needs_device_2fa"])
        with patch.object(run,"password_prompt",return_value=""),self.assertRaises(run.BoundaryError):run.login_once(f,"synthetic")
        self.assertEqual((f.calls,f.sends,f.verifies),(1,1,0))

    def test_request_failure_preserves_code_prompt_without_verify_or_login_retry(self):
        f=Fake(["needs_device_2fa_verification"])
        err=HTTPError("https://gsa.apple.com/auth/verify/trusteddevice",429,"SECRET",{},io.BytesIO(b"SECRET"))
        with patch.object(f,"send_trusted_device_2fa",side_effect=err) as send,patch.object(run,"password_prompt",return_value="") as prompt, self.assertRaises(run.BoundaryError):
            run.login_once(f,"synthetic")
        self.assertEqual(f.calls,1);send.assert_called_once();self.assertEqual(prompt.call_count,2);self.assertTrue(prompt.call_args.args[0].sms_fallback);self.assertEqual(f.verifies,0)

    def test_wrong_code_after_requested_trigger_stops(self):
        f=Fake(["needs_device_2fa_verification"])
        with patch.object(f,"verify_trusted_device_2fa",return_value=S("needs_device_2fa_verification")) as verify,patch.object(run,"password_prompt",side_effect=["","123456"]),self.assertRaises(run.BoundaryError):
            run.login_once(f,"synthetic")
        self.assertEqual((f.calls,f.sends),(1,1));verify.assert_called_once()

    def test_malformed_code_does_not_trigger_or_verify(self):
        for code in ("bad","１２３４５６","12345","1234567"):
            f=Fake(["needs_device_2fa_verification"])
            with patch.object(run,"password_prompt",return_value=code),self.assertRaises(run.BoundaryError):run.login_once(f,"synthetic")
            self.assertEqual((f.calls,f.sends,f.verifies),(1,0,0))

    def test_get_trigger_uses_bag_url_correct_identity_and_complete_headers(self):
        gs=run.NoRetryGrandSlam(client_info="synthetic-client",user_agent="synthetic-agent")
        gs._bag={"trustedDeviceSecondaryAuth":"https://gsa.apple.com/auth/verify/trusteddevice"}
        a=grandslam.AppleAccount("fixture@example.invalid",Provider(),gs)
        a.spd={"adsid":"123456","GsIdmsToken":"synthetic-token"}
        with patch.object(net,"request",return_value=b"synthetic html") as request:
            state=a.send_trusted_device_2fa()
        self.assertEqual(state.kind,"needs_device_2fa_verification")
        request.assert_called_once()
        args,kw=request.call_args
        self.assertEqual(args[0],gs._bag["trustedDeviceSecondaryAuth"])
        self.assertNotIn("data",kw)  # no data means GET
        headers=kw["headers"]
        self.assertEqual(base64.b64decode(headers["X-Apple-Identity-Token"]),b"123456:synthetic-token")
        expected={"X-Mme-Client-Info":"synthetic-client","User-Agent":"synthetic-agent",
                  "X-Apple-I-MD":"synthetic-md","X-Apple-I-MD-M":"synthetic-mdm",
                  "X-Apple-I-MD-RINFO":"17106176","Accept-Language":"en-us",
                  "Content-Type":"text/x-xml-plist","Accept":"text/x-xml-plist",
                  "X-Xcode-Version":grandslam.XCODE_VERSION,"X-Apple-App-Info":grandslam.XCODE_APP_INFO}
        for k,v in expected.items():self.assertEqual(headers[k],v)
        self.assertNotIn("security-code",headers)

    def test_trigger_429_not_retried_and_secrets_not_logged(self):
        gs=run.NoRetryGrandSlam(client_info="SECRET-CLIENT",user_agent="SECRET-UA")
        gs._bag={"trustedDeviceSecondaryAuth":"https://gsa.apple.com/auth/verify/trusteddevice"}
        a=grandslam.AppleAccount("fixture@example.invalid",Provider(),gs)
        a.spd={"adsid":"SECRET-ADSID","GsIdmsToken":"SECRET-TOKEN"}
        err=HTTPError(gs._bag["trustedDeviceSecondaryAuth"],429,"SECRET-EM",{},io.BytesIO(b"SECRET-BODY"))
        out=io.StringIO()
        with contextlib.redirect_stdout(out),contextlib.redirect_stderr(out),patch.object(net,"request",side_effect=err) as request:
            with self.assertRaises(HTTPError) as raised:a.send_trusted_device_2fa()
        request.assert_called_once()
        summary=net.error_summary(raised.exception)
        self.assertIn("HTTP=429",summary);self.assertIn("substage=twofactor-request",summary)
        self.assertNotIn("SECRET",summary+out.getvalue())

    def test_untrusted_bag_cannot_receive_identity(self):
        gs=run.NoRetryGrandSlam()
        for url in ("http://gsa.apple.com/auth","https://evil.invalid/auth"):
            gs._bag={"trustedDeviceSecondaryAuth":url}
            a=grandslam.AppleAccount("fixture@example.invalid",Provider(),gs)
            a.spd={"adsid":"123","GsIdmsToken":"synthetic-token"}
            with patch.object(net,"request") as request,self.assertRaises(run.BoundaryError):a.send_trusted_device_2fa()
            request.assert_not_called()

    def test_missing_spd_stops_before_network(self):
        a=grandslam.AppleAccount("fixture@example.invalid",Provider(),run.NoRetryGrandSlam())
        with patch.object(net,"request") as request,self.assertRaises(run.BoundaryError):a.send_trusted_device_2fa()
        request.assert_not_called()

if __name__=="__main__":unittest.main()
