"""Offline exact-wire and bounded-transaction fixtures, never live accounts."""
import base64
import contextlib
import copy
import io
import json
import plistlib
import socket
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from urllib.error import HTTPError
import run
from mirsa_ashell import grandslam, net
from mirsa_ashell.errors import AppleStatusError, BoundaryError
from test_run import Fake, S
from test_auth_diagnostics import Provider

AUTH = grandslam.GSA_AUTH
SEND = grandslam.GSA_AUTH_VERIFY_PHONE
VERIFY = grandslam.GSA_AUTH_VERIFY_CODE
DEVICE = "https://gsa.apple.com/auth/verify/trusteddevice"
VALIDATE = "https://gsa.apple.com/grandslam/GsService2/validate"
SECRET = "synthetic@example.invalid SECRET-PASSWORD TOKEN 491234567890"
NUMBERS = [{"id": 37, "masked_number": "•••• 90"}, {"id": 82, "masked_number": "•••• 44"}]
def encoded(value):
    return json.dumps(value).encode()
def http_error(status, value, url=SEND):
    return HTTPError(url, status, SECRET, {}, io.BytesIO(encoded(value)))
def error_body(ec):
    return {"serviceErrors":[{"code":str(ec),"message":SECRET}]}
def challenge(number_id=37):
    return {"mode":"sms","type":"verification","authenticationType":"hsa2",
            "trustedPhoneNumber":{"id":number_id},"trustedPhoneNumbers":[{"id":number_id}],
            "securityCode":{"length":6,"tooManyCodesSent":False,"tooManyCodesValidated":False,
                            "securityCodeLocked":False,"securityCodeCooldown":False}}

class SMSFake(Fake):
    def __init__(self, states):
        super().__init__(states)
        self.numbers=copy.deepcopy(NUMBERS)
        self.fetches=0; self.sms=[]; self.sms_verified=[]
    def get_trusted_numbers(self):
        self.fetches+=1
        return self.numbers
    def send_sms_2fa(self, number_id):
        self.sms.append(number_id)
        return SimpleNamespace(kind="needs_sms_2fa_verification",selected_number_id=number_id)
    def verify_sms_2fa(self, code, number_id):
        self.sms_verified.append((code,number_id))
        return S("needs_login")

class Tests(unittest.TestCase):
    def setUp(self):
        for obj, attr in ((socket.socket,"connect"),(socket,"getaddrinfo")):
            block=patch.object(obj,attr,side_effect=AssertionError("NETWORK FORBIDDEN"))
            block.start();self.addCleanup(block.stop)
        self.out=io.StringIO()
        redirect=contextlib.redirect_stdout(self.out);redirect.__enter__()
        self.addCleanup(redirect.__exit__,None,None,None)

    def account(self):
        gs=run.NoRetryGrandSlam(client_info="synthetic-client",user_agent="synthetic-agent")
        gs._bag={"trustedDeviceSecondaryAuth":DEVICE,"validateCode":VALIDATE}
        a=grandslam.AppleAccount("fixture@example.invalid",Provider(),gs)
        a.spd={"adsid":"123456","GsIdmsToken":"synthetic-token"}
        return a

    def headers(self, headers, sms=True, code=None):
        expected={"Content-Type":"application/json" if sms else "text/x-xml-plist",
                  "Accept":"application/json" if sms else "text/x-xml-plist",
                  "Accept-Language":"en-us","User-Agent":"synthetic-agent",
                  "X-Mme-Client-Info":"synthetic-client",
                  "X-Apple-App-Info":grandslam.XCODE_APP_INFO,
                  "X-Xcode-Version":grandslam.XCODE_VERSION,
                  "X-Apple-I-MD":"synthetic-md","X-Apple-I-MD-M":"synthetic-mdm",
                  "X-Apple-I-MD-RINFO":"17106176","Connection":"close",
                  "X-Apple-Identity-Token":base64.b64encode(b"123456:synthetic-token").decode()}
        if code is not None:expected["security-code"]=code
        self.assertEqual(headers,expected)

    def test_exact_sms_get_put_post_wire(self):
        a=self.account()
        responses=[encoded({"trustedPhoneNumbers":[{"id":37,"numberWithDialCode":"+49 1234567890","lastTwoDigits":"90"}]}),b"{}",b""]
        with patch.object(net,"request",side_effect=responses) as wire:
            numbers=a.get_trusted_numbers()
            sent=a.send_sms_2fa(numbers[0]["id"])
            verified=a.verify_sms_2fa("123456",numbers[0]["id"])
        self.assertEqual(numbers,[NUMBERS[0]])
        self.assertEqual((sent.kind,sent.selected_number_id,verified.kind),("needs_sms_2fa_verification",37,"needs_login"))
        calls=wire.call_args_list
        self.assertEqual(len(calls),3)
        for call,url,method,body in zip(calls,[AUTH,SEND,VERIFY],["GET","PUT","POST"],[None,{"phoneNumber":{"id":37},"mode":"sms"},{"securityCode":{"code":"123456"},"phoneNumber":{"id":37},"mode":"sms"}]):
            args,kw=call;self.assertEqual(args,(url,))
            self.assertEqual(kw.get("method","GET"),method)
            self.assertEqual(kw["hosts"],grandslam.APPLE_HOSTS)
            self.headers(kw["headers"])
            self.assertEqual(json.loads(kw["data"]) if "data" in kw else None,body)

    def test_http_request_really_uses_put(self):
        # Exercise urllib Request construction, not merely the JSON helper mock.
        class Reply:
            status=200
            def read(self,size):return b"{}"
            def __enter__(self):return self
            def __exit__(self,*args):pass
        seen=[]
        class Opener:
            def open(self,req,timeout):
                seen.append(req);return Reply()
        with patch.object(net,"build_opener",return_value=Opener()):
            self.account().send_sms_2fa(37)
        self.assertEqual(len(seen),1);req=seen[0]
        self.assertEqual(req.get_method(),"PUT");self.assertEqual(req.full_url,SEND)
        self.assertEqual(json.loads(req.data),{"phoneNumber":{"id":37},"mode":"sms"})

    def test_exact_device_get_verify_no_post(self):
        a=self.account()
        with patch.object(net,"request",side_effect=[b"html",plistlib.dumps({"ec":0})]) as wire:
            a.send_trusted_device_2fa()
            self.assertEqual(a.verify_trusted_device_2fa("123456").kind,"needs_login")
        self.assertEqual(len(wire.call_args_list),2)
        for call,url,code in zip(wire.call_args_list,[DEVICE,VALIDATE],[None,"123456"]):
            args,kw=call;self.assertEqual(args,(url,))
            self.assertNotIn("data",kw);self.assertEqual(kw.get("method","GET"),"GET")
            self.headers(kw["headers"],sms=False,code=code)

    def test_server_only_ids_and_masking_singular_and_plural(self):
        for payload in ({"trustedPhoneNumbers":[{"id":37,"numberWithDialCode":"+49 1234567890"}]},
                        {"trustedPhoneNumber":{"id":37,"lastTwoDigits":"90"}},
                        {"trustedPhoneNumbers":[{"id":37,"numberWithDialCode":SECRET,"lastTwoDigits":SECRET}]}):
            a=self.account()
            with patch.object(net,"request",return_value=encoded(payload)):
                numbers=a.get_trusted_numbers()
            self.assertEqual(numbers,[NUMBERS[0]])
            self.assertNotIn("491234567890",repr(numbers));self.assertNotIn(SECRET,repr(numbers))

    def test_numbers_malformed_empty_duplicates_invalid_ids_fail_closed(self):
        for payload in ({},{"trustedPhoneNumbers":[]},{"trustedPhoneNumbers":{}},
                        {"trustedPhoneNumbers":[None]},{"trustedPhoneNumbers":[{"id":"37"}]},
                        {"trustedPhoneNumbers":[{"id":True}]},{"trustedPhoneNumbers":[{"id":0}]},
                        {"trustedPhoneNumbers":[{"id":37},{"id":37}]},
                        {"trustedPhoneNumbers":[{"id":2**32}]},
                        {"trustedPhoneNumbers":[{"id":n+1} for n in range(33)]}):
            with patch.object(net,"request",return_value=encoded(payload)) as wire,self.assertRaises(BoundaryError):
                self.account().get_trusted_numbers()
            wire.assert_called_once()

    def test_numbers_application_error_has_safe_code(self):
        with patch.object(net,"request",return_value=encoded(error_body(-22406))),self.assertRaises(AppleStatusError) as raised:
            self.account().get_trusted_numbers()
        text=net.error_summary(raised.exception)
        self.assertIn("substage=twofactor-numbers",text);self.assertIn("ec=-22406",text)
        self.assertNotIn(SECRET,text)

    def test_codes_ascii_only_and_bad_ids_never_contact_provider(self):
        a=self.account()
        for code in ("","12345","１２３４５６","1234567"," 123456",SECRET):
            with patch.object(a.anisette,"get_anisette_data") as provider,patch.object(net,"request") as wire:
                for fn,args in ((a.verify_sms_2fa,(code,37)),(a.verify_trusted_device_2fa,(code,))):
                    with self.assertRaises(BoundaryError):fn(*args)
                wire.assert_not_called();provider.assert_not_called()
        for value in (None,True,"37",0,-1,2**32):
            with patch.object(net,"request") as wire:
                for fn,args in ((a.verify_sms_2fa,("123456",value)),(a.send_sms_2fa,(value,))):
                    with self.assertRaises(BoundaryError):fn(*args)
                wire.assert_not_called()

    def test_sms_http_401_429_wrong_code_no_retries_or_success(self):
        for status in (401,429,403,500):
            for ec in (-22979,-22981,-21669):
                for action in ("send","verify","numbers","device"):
                    url={"send":SEND,"verify":VERIFY,"numbers":AUTH,"device":DEVICE}[action]
                    err=http_error(status,error_body(ec),url)
                    a=self.account()
                    fn,args={"send":(a.send_sms_2fa,(37,)),"verify":(a.verify_sms_2fa,("123456",37)),
                             "numbers":(a.get_trusted_numbers,()),"device":(a.send_trusted_device_2fa,())}[action]
                    with patch.object(net,"request",side_effect=err) as wire,self.assertRaises(HTTPError) as raised:
                        fn(*args)
                    wire.assert_called_once()
                    text=net.error_summary(raised.exception)
                    self.assertIn("HTTP="+str(status),text);self.assertIn("ec="+str(ec),text)
                    self.assertNotIn("SECRET",text)

    def test_sms_wrong_code_200_and_400_stops(self):
        for status in (200,400):
            response=encoded(error_body(-21669))
            kwargs={"return_value":response} if status==200 else {"side_effect":http_error(status,error_body(-21669),VERIFY)}
            with patch.object(net,"request",**kwargs) as wire,self.assertRaises(BoundaryError if status==200 else HTTPError):
                self.account().verify_sms_2fa("123456",37)
            wire.assert_called_once()

    def test_malformed_200_responses_not_successful(self):
        for data in (b"[]",b"null",b"bad",b"x"*65537,encoded({"serviceErrors":[{"code":SECRET}]}),encoded({"ec":SECRET})):
            for action in ("send","verify"):
                a=self.account()
                fn,args=(a.send_sms_2fa,(37,)) if action=="send" else (a.verify_sms_2fa,("123456",37))
                with patch.object(net,"request",return_value=data),self.assertRaises(BoundaryError):fn(*args)
        for fn in ("send_sms_2fa","verify_sms_2fa"):
            a=self.account();args=(37,) if fn=="send_sms_2fa" else ("123456",37)
            with patch.object(net,"request",return_value=encoded({"ec":-22406,"em":SECRET})),self.assertRaises(AppleStatusError):
                getattr(a,fn)(*args)

    def test_412_only_exact_unlocked_same_phone_challenge(self):
        with patch.object(net,"request",side_effect=http_error(412,challenge())) as wire:
            self.assertEqual(self.account().send_sms_2fa(37).kind,"needs_sms_2fa_verification")
        wire.assert_called_once()
        invalid=[{},challenge(82)]
        for field in ("mode","type","authenticationType","trustedPhoneNumbers","securityCode"):
            bad=challenge();bad[field]=None;invalid.append(bad)
        for key in ("tooManyCodesSent","tooManyCodesValidated","securityCodeLocked","securityCodeCooldown"):
            for badvalue in (True,None,"false",0):
                bad=challenge();bad["securityCode"][key]=badvalue;invalid.append(bad)
        for bad in invalid:
            with patch.object(net,"request",side_effect=http_error(412,bad)) as wire,self.assertRaises((HTTPError,BoundaryError)):
                self.account().send_sms_2fa(37)
            wire.assert_called_once()

    def test_active_challenge_codes_never_resend(self):
        for ec in (-22979,-22981):
            for status in (400,409,412):
                with patch.object(net,"request",side_effect=http_error(status,error_body(ec))) as wire:
                    result=self.account().send_sms_2fa(37)
                self.assertEqual((result.kind,result.selected_number_id),("needs_sms_2fa_verification",37))
                wire.assert_called_once()

    def test_device_200_rejected_code_no_retry(self):
        for response in ({"ec":-21669,"em":SECRET},{"Status":{"ec":-22406,"em":SECRET}}):
            with patch.object(net,"request",return_value=plistlib.dumps(response)) as wire,self.assertRaises(AppleStatusError) as raised:
                self.account().verify_trusted_device_2fa("123456")
            wire.assert_called_once();self.assertNotIn(SECRET,net.error_summary(raised.exception))

    def test_direct_sms_multiple_number_selection_no_push(self):
        for initial in ("needs_device_2fa","needs_device_2fa_verification","needs_sms_2fa"):
            f=SMSFake([initial,"logged_in"])
            with patch.object(run,"password_prompt",side_effect=["2","123456"]),patch.object(run,"choice_prompt",return_value="2"):
                run.login_once(f,"synthetic")
            self.assertEqual((f.calls,f.sends,f.verifies,f.fetches),(2,0,0,1))
            self.assertEqual((f.sms,f.sms_verified),([82],[("123456",82)]))
        text=self.out.getvalue()
        from mirsa_progress import lines
        self.assertIn("Stay in iSH",text)
        self.assertIn("Delivery is not guaranteed",text)
        for word in ("Settings","Safari","الإعدادات",SECRET):self.assertNotIn(word,text)

    def test_409_default_enter_requests_one_push_then_same_process_code(self):
        f=SMSFake(["needs_device_2fa_verification","logged_in"])
        with patch.object(run,"password_prompt",side_effect=["","123456"]):
            run.login_once(f,"synthetic")
        self.assertEqual((f.calls,f.sends,f.verifies,f.fetches),(2,1,1,0))

    def test_push_to_sms_crosspath_only_sms_verification_and_one_continuation(self):
        f=SMSFake(["needs_device_2fa_verification","logged_in"])
        f.numbers=[NUMBERS[0]]
        with patch.object(run,"DELIVERY_COOLDOWN",0),patch.object(run,"password_prompt",side_effect=["","2","123456"]),patch.object(run,"choice_prompt",side_effect=["send", ""]):
            run.login_once(f,"synthetic")
        self.assertEqual((f.calls,f.sends,f.verifies,f.fetches),(2,1,0,1))
        self.assertEqual((f.sms,f.sms_verified),([37],[("123456",37)]))

    def test_sms_only_enter_is_explicit_single_delivery_not_phone_id_one(self):
        f=SMSFake(["needs_sms_2fa","logged_in"]);f.numbers=[NUMBERS[0]]
        with patch.object(run,"password_prompt",side_effect=["","123456"]),patch.object(run,"choice_prompt",return_value=""):
            run.login_once(f,"synthetic")
        self.assertEqual(f.sms,[37]);self.assertEqual(f.sends,0);self.assertEqual(f.calls,2)

    def test_existing_code_option_no_send_in_both_paths(self):
        for initial in ("needs_sms_2fa","needs_device_2fa_verification","needs_device_2fa"):
            for choices in (["1","123456"],["123456"]):
                f=SMSFake([initial,"logged_in"])
                with patch.object(run,"password_prompt",side_effect=choices):
                    run.login_once(f,"synthetic")
                self.assertEqual((f.calls,f.sends,f.verifies,f.fetches),(2,0,1,0))
                self.assertEqual(f.sms,[])

    def test_sms_number_selection_no_default_guess_no_send(self):
        for selection in ("","0","3","82","bad","１２",SECRET):
            f=SMSFake(["needs_device_2fa"])
            with patch.object(run,"password_prompt",return_value="2"),patch.object(run,"choice_prompt",return_value=selection),self.assertRaises(BoundaryError):
                run.login_once(f,"synthetic")
            self.assertEqual((f.calls,f.sends,f.verifies),(1,0,0));self.assertEqual(f.sms,[])

    def test_sms_cancel_all_prompts_and_no_marker_change(self):
        with tempfile.TemporaryDirectory() as directory:
            marker=Path(directory)/"apple-login-attempted";marker.write_bytes(b"consumed")
            before=marker.read_bytes()
            for path in ("choice","phone","code","after-push"):
                f=SMSFake(["needs_device_2fa_verification"])
                f.numbers=[NUMBERS[0]]
                prompts={"choice":[KeyboardInterrupt()],"phone":["2"],"code":["2",KeyboardInterrupt()],
                         "after-push":["",KeyboardInterrupt()]}[path]
                with patch.object(run,"password_prompt",side_effect=prompts),patch.object(run,"choice_prompt",side_effect=KeyboardInterrupt() if path=="phone" else [""]),self.assertRaises(KeyboardInterrupt):
                    run.login_once(f,"synthetic")
                self.assertEqual(f.calls,1);self.assertEqual(f.verifies,0);self.assertEqual(f.sms_verified,[])
                self.assertEqual(marker.read_bytes(),before)

    def test_sms_invalid_empty_or_wrong_code_no_login_continuation(self):
        for code in ("","bad","12345","１２３４５６"):
            f=SMSFake(["needs_device_2fa"]);f.numbers=[NUMBERS[0]]
            with patch.object(run,"password_prompt",side_effect=["2",code]),patch.object(run,"choice_prompt",return_value=""),self.assertRaises(BoundaryError):
                run.login_once(f,"synthetic")
            self.assertEqual(f.calls,1);self.assertEqual(f.sms,[37]);self.assertEqual(f.sms_verified,[])
        f=SMSFake(["needs_device_2fa"]);f.numbers=[NUMBERS[0]]
        with patch.object(f,"verify_sms_2fa",return_value=S("needs_sms_2fa_verification")) as verify,patch.object(run,"password_prompt",side_effect=["2","123456"]),patch.object(run,"choice_prompt",return_value=""),self.assertRaises(BoundaryError):
            run.login_once(f,"synthetic")
        self.assertEqual(f.calls,1);verify.assert_called_once_with("123456",37)

    def test_failures_never_fallback_auto_resend_or_restart(self):
        for step in ("get_trusted_numbers","send_sms_2fa","verify_sms_2fa"):
            f=SMSFake(["needs_device_2fa"]);f.numbers=[NUMBERS[0]]
            with patch.object(f,step,side_effect=RuntimeError(SECRET)) as fn,patch.object(run,"password_prompt",side_effect=["2","123456"]),patch.object(run,"choice_prompt",return_value=""),self.assertRaises(RuntimeError):
                run.login_once(f,"synthetic")
            self.assertEqual(f.calls,1);self.assertEqual(f.sends,0);fn.assert_called_once()
        f=SMSFake(["needs_device_2fa_verification"])
        with patch.object(f,"send_trusted_device_2fa",side_effect=RuntimeError(SECRET)),patch.object(run,"password_prompt",return_value=""),self.assertRaises(RuntimeError):
            run.login_once(f,"synthetic")
        self.assertEqual(f.fetches,0);self.assertEqual(f.sms,[])

    def test_sms_continuation_unfinished_or_failed_not_repeated(self):
        for final in ("needs_device_2fa","needs_sms_2fa",RuntimeError(SECRET)):
            f=SMSFake(["needs_device_2fa",final]);f.numbers=[NUMBERS[0]]
            with patch.object(run,"password_prompt",side_effect=["2","123456"]),patch.object(run,"choice_prompt",return_value=""),self.assertRaises((BoundaryError,RuntimeError)):
                run.login_once(f,"synthetic")
            self.assertEqual(f.calls,2);self.assertEqual(f.sms,[37])
            self.assertEqual(f.sms_verified,[("123456",37)])

    def test_anisette_transport_never_receives_account_or_2fa_material(self):
        from mirsa_ashell import anisette
        from test_anisette import Memory, HEADERS
        provider=run.NoResyncProvider("https://anisette.example.invalid",Memory())
        provider.state.adi_pb=b"synthetic-adi"
        a=self.account();a.anisette=provider
        actions=[(a.get_trusted_numbers,(),encoded({"trustedPhoneNumber":{"id":37,"lastTwoDigits":"90"}})),
                 (a.send_sms_2fa,(37,),b"{}"),(a.verify_sms_2fa,("975310",37),b"{}"),
                 (a.send_trusted_device_2fa,(),b"html"),
                 (a.verify_trusted_device_2fa,("975310",),plistlib.dumps({"ec":0}))]
        with patch.object(anisette,"request",return_value=encoded(HEADERS)) as external:
            for fn,args,response in actions:
                provider._data=None
                with patch.object(net,"request",return_value=response):fn(*args)
        self.assertEqual(external.call_count,5)
        for args,kw in external.call_args_list:
            self.assertEqual(args,("https://anisette.example.invalid/v3/get_headers",))
            body=json.loads(kw["data"])
            self.assertEqual(set(body),{"identifier","adi_pb"})
            self.assertEqual(kw["headers"],{"Content-Type":"application/json","Accept":"application/json"})
            text=repr((args,kw))
            for secret in ("fixture@example.invalid","synthetic-token","123456:","975310","SECRET-PASSWORD"):
                self.assertNotIn(secret,text)

    def test_main_sms_cancellation_consumes_marker_and_reentry_cannot_authenticate(self):
        from unittest.mock import MagicMock
        with tempfile.TemporaryDirectory() as directory:
            home=Path(directory)
            def device(args,**kwargs):
                Path(args[-1]).write_bytes(plistlib.dumps({"udid":"A"*40}))
            provider=MagicMock()
            provider.state.is_provisioned.return_value=True
            provider.get_client_info.return_value={"client_info":"public","user_agent":"public"}
            f=SMSFake(["needs_device_2fa_verification"])
            f.numbers=[NUMBERS[0]];f.drop=MagicMock();f.get_app_token=MagicMock()
            with patch.object(Path,"home",return_value=home),patch.object(run.sys.stdin,"isatty",return_value=True),patch.object(run.subprocess,"run",side_effect=device),patch.object(run,"servers",return_value=[{"url":"https://anisette.example.invalid","kind":2}]),patch.object(run,"NoResyncProvider",return_value=provider),patch.object(run,"AppleAccount",return_value=f),patch("builtins.input",return_value=""),patch.object(run,"credential_form",return_value=("fixture@example.invalid","SECRET-PASSWORD")),patch.object(run,"choice_prompt",return_value=""),patch.object(run,"password_prompt",side_effect=["2",KeyboardInterrupt()]),self.assertRaises(KeyboardInterrupt):
                run.main()
            self.assertEqual(f.calls,1);self.assertEqual(f.sms,[37])
            self.assertEqual(f.sms_verified,[]);f.drop.assert_called_once();f.get_app_token.assert_not_called()
            marker=home/".mirsa/signcheck/apple-login-attempted"
            self.assertTrue(marker.exists());before=marker.read_bytes()
            self.assertNotIn(b"SECRET",before)
            with patch.object(Path,"home",return_value=home),patch.object(run.sys.stdin,"isatty",return_value=True),patch.object(run.subprocess,"run",side_effect=device),patch.object(run,"servers") as catalog,patch.object(run,"NoResyncProvider") as p,patch.object(run,"AppleAccount") as account,self.assertRaisesRegex(BoundaryError,"already used"):
                run.main()
            catalog.assert_not_called();p.assert_not_called();account.assert_not_called()
            self.assertEqual(marker.read_bytes(),before)

    def test_sms_bad_challenge_or_explicit_cancel_cannot_verify_or_continue(self):
        f=SMSFake(["needs_device_2fa"])
        with patch.object(run,"password_prompt",return_value="0"),self.assertRaises(BoundaryError):
            run.login_once(f,"synthetic")
        self.assertEqual((f.calls,f.sends,f.fetches),(1,0,0))
        for result in (S("needs_login"),SimpleNamespace(kind="needs_sms_2fa_verification",selected_number_id=82)):
            f=SMSFake(["needs_device_2fa"]);f.numbers=[NUMBERS[0]]
            with patch.object(f,"send_sms_2fa",return_value=result) as send,patch.object(run,"password_prompt",return_value="2"),patch.object(run,"choice_prompt",return_value=""),self.assertRaises(BoundaryError):
                run.login_once(f,"synthetic")
            self.assertEqual(f.calls,1);self.assertEqual(f.sms_verified,[]);send.assert_called_once_with(37)

if __name__=="__main__":unittest.main()
