import base64
import contextlib
import copy
import hashlib
import hmac
import http.client
import io
import json
import os
from pathlib import Path
import plistlib
import stat
import tempfile
import threading
import unittest
from unittest.mock import patch
import zipfile
from datetime import datetime, timedelta, timezone
from mirsa_ashell import auth, source
from mirsa_ashell.api import Session, make_server
from mirsa_ashell.archive import inspect_ipa
from mirsa_ashell.errors import BoundaryError
from mirsa_ashell.handoff import serialize, transient_workspace, remove_orphaned_workspaces
from mirsa_ashell.net import require_https, RestrictedRedirect
from mirsa_ashell.security import StateStore


def make_ipa(path, extras=None, bundle="com.alaa.mirsa", executable="Mirsa"):
    with zipfile.ZipFile(path,"w",zipfile.ZIP_DEFLATED) as z:
        z.writestr("Payload/Mirsa.app/Info.plist",plistlib.dumps({"CFBundleIdentifier":bundle,"CFBundleExecutable":executable}))
        z.writestr("Payload/Mirsa.app/Mirsa",b"synthetic-test-not-a-real-executable")
        for name,value in (extras or []): z.writestr(name,value)


def catalog(**changes):
    v={"version":"1.0","downloadURL":"https://github.com/Alaaaya/Mirsa-iOS/releases/download/1/Mirsa.ipa", "sha256":"a"*64,"size":1024}
    v.update(changes)
    return {"apps":[{"bundleIdentifier":"com.alaa.mirsa","versions":[v]}]}


class PrivateStoreTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.path=Path(self.tmp.name)/"private";self.store=StateStore(self.path)
    def tearDown(self): self.tmp.cleanup()
    def test_permissions(self):
        self.store.save({"schema":1});self.assertEqual(stat.S_IMODE(self.path.stat().st_mode),0o700)
        self.assertEqual(stat.S_IMODE((self.path/"state.json").stat().st_mode),0o600)
    def test_roundtrip_and_atomic_cleanup(self):
        self.store.save({"schema":1,"gs_token":"SYNTHETIC"});self.assertEqual(self.store.load()["gs_token"],"SYNTHETIC")
        self.assertEqual(list(self.path.glob(".state-*")),[])
    def test_unknown_password_rejected(self):
        for k in ("password","appleid.password","arbitrary"):
            with self.subTest(k=k),self.assertRaises(BoundaryError):self.store.save({"schema":1,k:"TEST"})
    def test_state_symlink_rejected(self):
        outside=Path(self.tmp.name)/"outside";outside.write_text('{"schema":1}');(self.path/"state.json").symlink_to(outside)
        with self.assertRaises(OSError): self.store.load()
    def test_directory_symlink_rejected(self):
        alias=Path(self.tmp.name)/"alias";alias.symlink_to(self.path,target_is_directory=True)
        with self.assertRaises(BoundaryError): StateStore(alias)
    def test_insecure_mode_rejected(self):
        self.path.chmod(0o755)
        with self.assertRaises(BoundaryError):StateStore(self.path)
    def test_insecure_state_rejected(self):
        self.store.save({"schema":1});(self.path/"state.json").chmod(0o644)
        with self.assertRaises(BoundaryError):self.store.load()
    def test_identity_preserved(self):
        identity={"team_id":"T","certificate_sha256":"a"*64,"device_udid":"D","bundle_ids":{"com.alaa.mirsa":"com.alaa.mirsa"}}
        self.store.save({"schema":1,"account_id":"A","identity":identity})
        for k in identity:
            new=copy.deepcopy(identity);new[k]="CHANGED" if k!="bundle_ids" else {"com.alaa.mirsa":"other"}
            with self.subTest(k=k),self.assertRaises(BoundaryError):self.store.save({"schema":1,"account_id":"A","identity":new})
        self.assertEqual(self.store.load()["identity"],identity)
    def test_account_cannot_silently_change(self):
        self.store.save({"schema":1,"account_id":"A"})
        with self.assertRaises(BoundaryError):self.store.save({"schema":1,"account_id":"B"})
    def test_lock_exclusive(self):
        with self.store.locked():
            with self.assertRaises(BoundaryError):
                with StateStore(self.path).locked():pass
    def test_oversized_state_rejected(self):
        (self.path/"state.json").write_bytes(b" "*(1024**2+1));(self.path/"state.json").chmod(0o600)
        with self.assertRaises(BoundaryError):self.store.load()


class NetworkTests(unittest.TestCase):
    def test_https_allowlist(self):
        self.assertEqual(require_https("https://gsa.apple.com/test",{"gsa.apple.com"}),"https://gsa.apple.com/test")
    def test_bad_endpoints(self):
        for url in ("http://gsa.apple.com/","https://gsa.apple.com.attacker.test/","https://gsa.apple.com:444/","https://u:p@gsa.apple.com/","https://gsa.apple.com/#token","https://127.0.0.1/","https://@gsa.apple.com/","https://gsa.apple.com:nope/","https://gsa.apple.com/\ntest"):
            with self.subTest(url=url),self.assertRaises(BoundaryError):require_https(url,{"gsa.apple.com"})
    def test_redirect_drops_credentials(self):
        from urllib.request import Request
        old=Request("https://github.com/a",headers={"Authorization":"SECRET","Cookie":"SECRET"})
        new=RestrictedRedirect({"github.com"},True).redirect_request(old,None,302,"",{},"https://github.com/b")
        self.assertIsNone(new.get_header("Authorization"));self.assertIsNone(new.get_header("Cookie"))
    def test_auth_redirect_refused(self):
        from urllib.request import Request
        with self.assertRaises(BoundaryError):RestrictedRedirect({"gsa.apple.com"}).redirect_request(Request("https://gsa.apple.com/a"),None,302,"",{},"https://gsa.apple.com/b")
    def test_cross_host_refused(self):
        from urllib.request import Request
        with self.assertRaises(BoundaryError):RestrictedRedirect({"github.com"},True).redirect_request(Request("https://github.com/a"),None,302,"",{},"https://evil.test/b")


class SourceTests(unittest.TestCase):
    def test_select_exact_mirsa(self):self.assertEqual(source.select(catalog()).bundle,"com.alaa.mirsa")
    def test_no_setup_choice(self):
        with self.assertRaises(BoundaryError):source.select(catalog(),"setup")
    def test_source_sha_is_not_ipa(self):
        with self.assertRaises(BoundaryError):source.select(catalog(sha256=None,sourceSHA256="b"*64))
    def test_repo_allowlist(self):
        for url in ("https://github.com/attacker/Mirsa/releases/download/a/Mirsa.ipa","https://example.test/a.ipa","http://github.com/Alaaaya/Mirsa/releases/download/a/Mirsa.ipa"):
            with self.subTest(url=url),self.assertRaises(BoundaryError):source.select(catalog(downloadURL=url))
    def test_ambiguous_catalog(self):
        c=catalog();c["apps"]*=2
        with self.assertRaises(BoundaryError):source.select(c)
    def test_sha_conflict(self):
        with self.assertRaises(BoundaryError):source.select(catalog(),expected_sha256="b"*64)
    def test_invalid_sizes(self):
        for size in (None,True,0,-1,1024**3+1):
            with self.subTest(size=size),self.assertRaises(BoundaryError):source.select(catalog(size=size))
    def test_stream_verified(self):
        blob=b"synthetic-test-artifact";r=source.select(catalog(size=len(blob),sha256=hashlib.sha256(blob).hexdigest()))
        with tempfile.TemporaryDirectory() as d:
            with patch("mirsa_ashell.source.build_opener") as op:
                op.return_value.open.return_value=io.BytesIO(blob)
                p=source.download(r,d);self.assertEqual(p.read_bytes(),blob);self.assertEqual(stat.S_IMODE(p.stat().st_mode),0o600)
    def test_bad_digest_removes_partial(self):
        with tempfile.TemporaryDirectory() as d,patch("mirsa_ashell.source.build_opener") as op:
            op.return_value.open.return_value=io.BytesIO(b"x"*1024)
            with self.assertRaises(BoundaryError):source.download(source.select(catalog()),d)
            self.assertEqual(list(Path(d).iterdir()),[])
    def test_size_overrun_removes_partial(self):
        with tempfile.TemporaryDirectory() as d,patch("mirsa_ashell.source.build_opener") as op:
            op.return_value.open.return_value=io.BytesIO(b"x"*1025)
            with self.assertRaises(BoundaryError):source.download(source.select(catalog()),d)
            self.assertEqual(list(Path(d).iterdir()),[])


class ArchiveTests(unittest.TestCase):
    def setUp(self):self.tmp=tempfile.TemporaryDirectory();self.p=Path(self.tmp.name)/"test.ipa"
    def tearDown(self):self.tmp.cleanup()
    def test_valid_identity(self):
        make_ipa(self.p);self.assertEqual(inspect_ipa(self.p,"com.alaa.mirsa")["bundle"],"com.alaa.mirsa")
    def test_traversal(self):
        for path in ("../escape","/absolute","Payload/../escape","Payload/./a","Payload//a","C:/a","Payload\\a"):
            with self.subTest(path=path):
                make_ipa(self.p,[(path,b"bad")])
                with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")
    def test_symlink(self):
        make_ipa(self.p)
        with zipfile.ZipFile(self.p,"a") as z:
            i=zipfile.ZipInfo("Payload/Mirsa.app/link");i.external_attr=(stat.S_IFLNK|0o777)<<16;z.writestr(i,"/etc/passwd")
        with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")
    def test_case_collision(self):
        make_ipa(self.p,[("Payload/Mirsa.app/mirsa",b"bad")])
        with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")
    def test_parent_file_collision(self):
        make_ipa(self.p,[("parent",b"x"),("parent/child",b"x")])
        with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")
    def test_download_inventory_is_not_signing_approval(self):
        make_ipa(self.p,[("Payload/Mirsa.app/PlugIns/X.appex/Info.plist",plistlib.dumps({"CFBundleIdentifier":"com.alaa.mirsa.extension"}))])
        info=inspect_ipa(self.p,"com.alaa.mirsa",download_only=True)
        self.assertFalse(info["signing_validated"]);self.assertEqual(info["nested_bundles"][0]["bundle"],"com.alaa.mirsa.extension")
        with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")
    def test_wrong_identity(self):
        make_ipa(self.p,bundle="com.attacker.app")
        with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")
    def test_nested_bundle_refused(self):
        make_ipa(self.p,[("Payload/Mirsa.app/PlugIns/X.appex/Info.plist",b"x")])
        with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")
    def test_executable_required(self):
        make_ipa(self.p,executable="missing")
        with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")
    def test_bomb_ratio(self):
        make_ipa(self.p,[("Payload/Mirsa.app/huge",b"0"*(2*1024**2))])
        with self.assertRaises(BoundaryError):inspect_ipa(self.p,"com.alaa.mirsa")


class FakeApple:
    def __init__(self,email,password,tamper=False,status=""):
        self.email=email;self.password=password;self.tamper=tamper;self.status=status
    def lookup(self):return "https://gsa.apple.com/test-only"
    def exchange(self,url,envelope):
        from srp import _pysrp as s
        from cryptography.hazmat.primitives.ciphers import Cipher,algorithms,modes
        from cryptography.hazmat.primitives.padding import PKCS7
        r=envelope["Request"]
        if r["o"]=="init":
            salt=b"SYNTHETIC-SALT";derived=auth.password_key(self.password,salt,1000,"s2k")
            N,g=s.get_ng(s.NG_2048,None,None);x=s.gen_x(hashlib.sha256,salt,self.email,derived)
            verifier=s.long_to_bytes(pow(g,x,N))
            self.verifier=s.Verifier(self.email,salt,verifier,r["A2k"],hash_alg=s.SHA256,ng_type=s.NG_2048,bytes_b=b"b"*256)
            salt,B=self.verifier.get_challenge()
            return {"Response":{"Status":{"ec":0},"s":salt,"B":B,"i":1000,"sp":"s2k","c":"TEST-CHALLENGE"}}
        m2=self.verifier.verify_session(r["M1"]);assert m2 is not None
        key=self.verifier.get_session_key();pad=PKCS7(128).padder();p=plistlib.dumps({"adsid":"SYNTHETIC","token":"NOT-A-REAL-TOKEN"});p=pad.update(p)+pad.finalize()
        enc=Cipher(algorithms.AES(hmac.digest(key,b"extra data key:","sha256")),modes.CBC(hmac.digest(key,b"extra data iv:","sha256")[:16])).encryptor()
        return {"Response":{"Status":{"ec":0,"au":self.status},"M2":b"x"*32 if self.tamper else m2,"spd":enc.update(p)+enc.finalize()}}


class AuthTests(unittest.TestCase):
    def test_matches_independent_own_engine_rust_vector(self):
        f=json.loads((Path(__file__).parent/"fixtures/srp-own-engine.json").read_text())
        s=auth._srp();u=s.User(f["email"],auth.password_key(f["password"],bytes.fromhex(f["salt"]),f["iterations"],f["protocol"]),hash_alg=s.SHA256,ng_type=s.NG_2048,bytes_a=bytes.fromhex(f["a"]))
        self.assertEqual(u.start_authentication()[1].hex(),f["A"])
        self.assertEqual(u.process_challenge(bytes.fromhex(f["salt"]),bytes.fromhex(f["B"])).hex(),f["M1"])
        self.assertEqual(u.K.hex(),f["session_key"])
        self.assertTrue(hmac.compare_digest(u.H_AMK,bytes.fromhex(f["M2"])))
    def test_forces_pure_backend(self):
        self.assertEqual(auth._srp().__name__,"srp._pysrp")
        import sys
        self.assertIsNone(sys.modules.get("srp._ctsrp"))
    def test_password_key_vectors(self):
        digest=hashlib.sha256(b"TEST-PASSWORD").digest();salt=b"test-salt"
        self.assertEqual(auth.password_key("TEST-PASSWORD",salt,1000,"s2k"),hashlib.pbkdf2_hmac("sha256",digest,salt,1000,32))
        self.assertEqual(auth.password_key("TEST-PASSWORD",salt,1000,"s2k_fo"),hashlib.pbkdf2_hmac("sha256",digest.hex().encode(),salt,1000,32))
    def test_pbkdf_bounds(self):
        for i in (None,True,0,999,1000001):
            with self.subTest(i=i),self.assertRaises(BoundaryError):auth.password_key("x",b"test-salt",i,"s2k")
    def test_unknown_password_protocol(self):
        with self.assertRaises(BoundaryError):auth.password_key("x",b"test-salt",1000,"plaintext")
    def test_consent_before_transport(self):
        with self.assertRaises(BoundaryError):auth.srp_exchange("a@b","TEST",{},None)
    def test_injected_urlbag_refused(self):
        tr=type("BadTransport",(),{"lookup":lambda _:"https://evil.test/login"})()
        with self.assertRaises(BoundaryError):auth.srp_exchange("a@b","TEST",{"X-Apple-I-MD":"test","X-Apple-I-MD-M":"test"},tr,consent=True)
    def test_complete_offline_srp_exchange(self):
        r=auth.srp_exchange("Example@Test.invalid","TEST-PASSWORD",{"X-Apple-I-MD":"test","X-Apple-I-MD-M":"test"},FakeApple("Example@Test.invalid","TEST-PASSWORD"),consent=True,secret=b"a"*256)
        self.assertEqual(r.status,"srp_verified");self.assertEqual(r.payload["adsid"],"SYNTHETIC");self.assertNotIn("SYNTHETIC",repr(r))
    def test_two_factor_is_not_login_success(self):
        r=auth.srp_exchange("a@b","TEST",{"X-Apple-I-MD":"test","X-Apple-I-MD-M":"test"},FakeApple("a@b","TEST",status="trustedDeviceSecondaryAuth"),consent=True)
        self.assertEqual(r.status,"trustedDeviceSecondaryAuth")
    def test_tampered_m2_never_decrypted(self):
        with patch("mirsa_ashell.auth.decrypt_payload") as decrypt:
            with self.assertRaises(BoundaryError):auth.srp_exchange("a@b","TEST",{"X-Apple-I-MD":"test","X-Apple-I-MD-M":"test"},FakeApple("a@b","TEST",tamper=True),consent=True)
            decrypt.assert_not_called()
    def test_cpd_rejects_password(self):
        with self.assertRaises(BoundaryError):auth.srp_exchange("a@b","TEST",{"password":"TEST"},None,consent=True)
    def test_ciphertext_shape(self):
        for enc in (None,b"",b"short"):
            with self.subTest(enc=enc),self.assertRaises(BoundaryError):auth.decrypt_payload(b"x"*32,enc)


class FakeAnisette:
    """Fixed anisette headers + resync recording, no network."""
    def __init__(self):
        from mirsa_ashell.anisette import AnisetteData, AnisetteState
        self.state = AnisetteState()
        self.resync_calls = []
        self._data = AnisetteData({"X-Mme-Device-Id": "TEST-DEVICE-ID",
            "X-Apple-I-MD": "TEST-MD", "X-Apple-I-MD-M": "TEST-MD-M"},
            rinfo="TEST-RINFO")
    def get_anisette_data(self):
        return self._data
    def get_client_info(self):
        return {"client_info": "TEST-CLIENT-INFO", "user_agent": "TEST-AGENT"}
    def resync(self, sim):
        self.resync_calls.append(sim)
        return self._data


class FakeGrandSlam(__import__("mirsa_ashell.grandslam", fromlist=["GrandSlam"]).GrandSlam):
    """Synthetic GrandSlam server: SRP verifier + GCM app token + 2FA."""
    def __init__(self, email, password, status="", hsc=None, fail_first_init=False):
        super().__init__(client_info="TEST-CLIENT-INFO", user_agent="TEST-AGENT")
        self.email = email; self.password = password; self.status = status
        self.hsc = hsc; self.fail_first_init = fail_first_init
        self.init_count = 0; self.init_a2k = []; self.sk = b"S" * 32
        # After a 2FA code verifies, a re-login comes back logged in.
        self.verified = False
        self._bag = {"gsService": "https://gsa.apple.com/test-only/gsService",
            "midStartProvisioning": "https://gsa.apple.com/test-only/midStart",
            "midFinishProvisioning": "https://gsa.apple.com/test-only/midFinish",
            "trustedDeviceSecondaryAuth": "https://gsa.apple.com/test-only/trustedDevice",
            "validateCode": "https://gsa.apple.com/test-only/validateCode"}
    def fetch_url_bag(self):
        return dict(self._bag)
    def get_url(self, key):
        if key not in self._bag:
            raise BoundaryError("Apple service URL missing")
        return self._bag[key]
    def raw_get(self, url, headers):
        if url.endswith("/trustedDevice"):
            return b"{}"
        if "gsa.apple.com/auth" in url:
            return json.dumps({"trustedPhoneNumbers": [{"id": 1,
                "numberWithDialCode": "+49 170 12", "lastTwoDigits": "12",
                "pushMode": "sms"}]}).encode()
        raise BoundaryError("FakeGrandSlam: unexpected GET")
    def raw_post_json(self, url, body, headers):
        if url.endswith("/verify/phone"):
            return b"{}"
        if url.endswith("/verify/phone/securitycode"):
            try:
                code = json.loads(body).get("securityCode", {}).get("code", "")
            except Exception:
                code = ""
            if code == "123456":
                self.verified = True
                return json.dumps({}).encode()
            return json.dumps({"serviceErrors": [{"code": -21669}]}).encode()
        raise BoundaryError("FakeGrandSlam: unexpected POST")
    def _spd(self, key):
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
        from cryptography.hazmat.primitives.padding import PKCS7
        payload = {"adsid": "SYNTHETIC", "GsIdmsToken": "SYNTHETIC-TOKEN",
            "sk": self.sk, "c": "TEST-C", "fn": "Test", "ln": "User"}
        pad = PKCS7(128).padder()
        p = pad.update(plistlib.dumps(payload)) + pad.finalize()
        enc = Cipher(algorithms.AES(hmac.digest(key, b"extra data key:", "sha256")),
            modes.CBC(hmac.digest(key, b"extra data iv:", "sha256")[:16])).encryptor()
        return enc.update(p) + enc.finalize()
    def plist_request(self, url, body, extra_headers=None, retries=3):
        from srp import _pysrp as s
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        r = body.get("Request", {}) if isinstance(body, dict) else {}
        if url.endswith("/validateCode"):
            code = (extra_headers or {}).get("security-code", "")
            ec = 0 if code == "123456" else -21669
            if ec == 0:
                self.verified = True
            return {"Response": {"Status": {"ec": ec}}}
        if url.endswith("/trustedDevice"):
            return {"Response": {"Status": {"ec": 0}}}
        if url.endswith("/midStart"):
            return {"Response": {"Status": {"ec": 0}, "spim": "TEST-SPIM"}}
        if url.endswith("/midFinish"):
            return {"Response": {"Status": {"ec": 0}, "ptm": "TEST-PTM", "tk": "TEST-TK"}}
        if r.get("o") == "init":
            self.init_count += 1
            self.init_a2k.append(r.get("A2k"))
            if self.fail_first_init and self.init_count == 1:
                return {"Response": {"Status": {"ec": 1, "hsc": 434,
                    "X-Apple-I-MD-DATA": "TEST-SIM-BASE64"}}}
            salt = b"SYNTHETIC-SALT"
            derived = auth.password_key(self.password, salt, 1000, "s2k")
            N, g = s.get_ng(s.NG_2048, None, None)
            x = s.gen_x(hashlib.sha256, salt, self.email, derived)
            verifier = s.Verifier(self.email, salt, s.long_to_bytes(pow(g, x, N)),
                r["A2k"], hash_alg=s.SHA256, ng_type=s.NG_2048, bytes_b=b"b" * 256)
            self.verifier = verifier
            salt, B = verifier.get_challenge()
            return {"Response": {"Status": {"ec": 0}, "s": salt, "B": B,
                "i": 1000, "sp": "s2k", "c": "TEST-CHALLENGE"}}
        if r.get("o") == "complete":
            m2 = self.verifier.verify_session(r["M1"])
            assert m2 is not None
            key = self.verifier.get_session_key()
            status = {"ec": 0, "au": "" if self.verified else self.status}
            if self.hsc is not None and not self.verified:
                status["hsc"] = self.hsc
            return {"Response": {"Status": status, "M2": m2, "spd": self._spd(key)}}
        if r.get("o") == "apptokens":
            from cryptography.hazmat.primitives.ciphers.aead import AESGCM
            inner = plistlib.dumps({"status-code": 200, "t": {"com.apple.gs.xcode.auth":
                {"token": "FAKE-APP-TOKEN", "duration": 3600, "expiry": 9999999999}}})
            iv = b"I" * 16
            et = b"XYZ" + iv + AESGCM(self.sk).encrypt(iv, inner, b"XYZ")
            return {"Response": {"Status": {"ec": 0}, "et": et}}
        raise BoundaryError("FakeGrandSlam: unexpected request")


class GrandSlamTests(unittest.TestCase):
    def _account(self, **kw):
        from mirsa_ashell.grandslam import AppleAccount
        gs = FakeGrandSlam("Example@Test.invalid", "TEST-PASSWORD", **kw)
        return AppleAccount("Example@Test.invalid", FakeAnisette(), grandslam=gs), gs

    def test_login_happy_path_and_app_token(self):
        from mirsa_ashell.grandslam import decrypt_gcm
        account, gs = self._account()
        state = account.login_inner("TEST-PASSWORD")
        self.assertEqual(state.kind, "logged_in")
        self.assertEqual(account.get_name(), ("Test", "User"))
        token = account.get_app_token()
        self.assertEqual(token.token, "FAKE-APP-TOKEN")
        self.assertEqual(token.duration, 3600)

    def test_bag_missing_key(self):
        account, gs = self._account()
        with self.assertRaises(BoundaryError):
            gs.get_url("noSuchKey")

    def test_hsc_434_resync_retries_same_a2k(self):
        account, gs = self._account(fail_first_init=True)
        state = account.login_inner("TEST-PASSWORD")
        self.assertEqual(state.kind, "logged_in")
        self.assertEqual(gs.init_count, 2)
        self.assertEqual(len(gs.init_a2k), 2)
        self.assertEqual(gs.init_a2k[0], gs.init_a2k[1])
        self.assertEqual(account.anisette.resync_calls, ["TEST-SIM-BASE64"])

    def test_hsc_409_goes_straight_to_verify(self):
        account, gs = self._account(status="trustedDeviceSecondaryAuth", hsc=409)
        state = account.login_inner("TEST-PASSWORD")
        self.assertEqual(state.kind, "needs_device_2fa_verification")

    def test_device_2fa_full_loop(self):
        account, gs = self._account(status="trustedDeviceSecondaryAuth")
        replies = iter(["devices", "code:123456"])
        state = account.login("TEST-PASSWORD", two_factor_callback=lambda s: next(replies))
        self.assertEqual(state.kind, "logged_in")
        # Two SRP rounds: the first (2FA required) and the re-login after verify.
        self.assertEqual(gs.init_count, 2)

    def test_device_2fa_wrong_code_retries(self):
        account, gs = self._account(status="trustedDeviceSecondaryAuth")
        replies = iter(["devices", "code:000000", "code:123456"])
        state = account.login("TEST-PASSWORD", two_factor_callback=lambda s: next(replies))
        self.assertEqual(state.kind, "logged_in")

    def test_device_2fa_abort(self):
        account, gs = self._account(status="trustedDeviceSecondaryAuth")
        with self.assertRaises(BoundaryError):
            account.login("TEST-PASSWORD", two_factor_callback=lambda s: "abort")

    def test_gcm_vector(self):
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        from mirsa_ashell.grandslam import decrypt_gcm
        sk = b"K" * 32
        iv = b"V" * 16
        plain = plistlib.dumps({"status-code": 200})
        et = b"XYZ" + iv + AESGCM(sk).encrypt(iv, plain, b"XYZ")
        self.assertEqual(decrypt_gcm(et, sk), plain)
        with self.assertRaises(BoundaryError):
            decrypt_gcm(b"BAD" + et[3:], sk)
        with self.assertRaises(BoundaryError):
            decrypt_gcm(et, b"short")

    def test_sms_flow(self):
        account, gs = self._account(status="secondaryAuth")
        replies = iter(["sms:1", "code:123456"])
        state = account.login("TEST-PASSWORD", two_factor_callback=lambda s: next(replies))
        self.assertEqual(state.kind, "logged_in")


class AnisetteV3Tests(unittest.TestCase):
    def test_state_roundtrip_and_rejection(self):
        from mirsa_ashell.anisette import AnisetteState
        s = AnisetteState()
        s2 = AnisetteState.from_plist_bytes(s.to_plist_bytes())
        self.assertEqual(s2.keychain_identifier, s.keychain_identifier)
        self.assertEqual(len(s.get_md_lu()), 32)
        self.assertTrue(s.get_device_id())
        with self.assertRaises(BoundaryError):
            AnisetteState(keychain_identifier=b"short")
        with self.assertRaises(BoundaryError):
            AnisetteState.from_plist_bytes(plistlib.dumps({"keychain_identifier": b"short"}))

    def test_cpd_pruned_to_exact_keys(self):
        from mirsa_ashell.anisette import AnisetteData
        from mirsa_ashell.grandslam import build_cpd
        data = AnisetteData({"X-Mme-Device-Id": "D", "X-Apple-I-MD": "M",
            "X-Apple-I-MD-M": "MM", "X-Apple-I-MD-RINFO": "R"})
        cpd = build_cpd(data)
        self.assertNotIn("X-Apple-I-MD-RINFO", cpd)
        self.assertNotIn("X-Apple-I-MD-LU", cpd)
        self.assertEqual(cpd["X-Mme-Device-Id"], "D")
        self.assertEqual(cpd["X-Apple-I-MD"], "M")


class WebSocketTests(unittest.TestCase):
    def test_frame_roundtrip(self):
        from mirsa_ashell.websocket import encode_frame, decode_frame
        for payload in (b"hello", b"x" * 200, b"y" * 70000):
            for mask in (True, False):
                frame = encode_frame(payload, mask=mask)
                op, fin, out, n = decode_frame(frame)
                self.assertEqual((op, fin, out, n), (1, True, payload, len(frame)))
        f1 = encode_frame(b"hel", fin=False, opcode=0x1)
        f2 = encode_frame(b"lo", fin=True, opcode=0x0)
        self.assertEqual(decode_frame(f1)[2], b"hel")
        self.assertEqual(decode_frame(f2)[0], 0)
        with self.assertRaises(BoundaryError):
            decode_frame(b"\x81")


class HandoffTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from cryptography import x509
        from cryptography.hazmat.primitives import hashes,serialization
        from cryptography.hazmat.primitives.asymmetric import rsa
        from cryptography.x509.oid import NameOID
        cls.key=rsa.generate_private_key(public_exponent=65537,key_size=2048)
        cls.der=cls.key.private_bytes(serialization.Encoding.DER,serialization.PrivateFormat.PKCS8,serialization.NoEncryption())
        name=x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,"SYNTHETIC TEST ONLY")])
        cert=x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(cls.key.public_key()).serial_number(12345).not_valid_before(datetime(2026,1,1)).not_valid_after(datetime(2027,1,1)).sign(cls.key,hashes.SHA256())
        cls.cert=cert.public_bytes(serialization.Encoding.DER)
        # This tests serialization ONLY, does not claim real valid pairing/cert.
        cls.pairing=plistlib.dumps({"TEST_ONLY":"not-a-real-pairing-record"})
    def material(self,**kwargs):return serialize("User@Example.invalid",self.der,self.cert,self.pairing,**kwargs)
    def test_exact_keychain_schema(self):
        material=self.material(password="SYNTHETIC-PASSWORD",keychain_identifier=b"i"*16,adi_pb=b"SYNTHETIC-ADI")
        fields=json.loads(material.keychain_json);email="User@Example.invalid"
        key="kv."+hashlib.sha256(email.encode()).hexdigest()+"/key"
        self.assertEqual(set(fields),{"appleid.email","appleid.password",key,"kv.anisette_state"})
        self.assertEqual(fields["appleid.password"],"SYNTHETIC-PASSWORD");self.assertEqual(base64.b64decode(fields[key]),self.der)
        state=plistlib.loads(base64.b64decode(fields["kv.anisette_state"]));self.assertEqual(state,{"keychain_identifier":b"i"*16,"adi_pb":b"SYNTHETIC-ADI"})
        self.assertTrue(base64.b64decode(fields["kv.anisette_state"]).startswith(b"<?xml"))
        self.assertEqual(material.pairing_plist,self.pairing);self.assertNotIn("PASSWORD",repr(material))
    def test_email_casing_not_normalized(self):
        fields=json.loads(self.material().keychain_json)
        self.assertIn("kv."+hashlib.sha256(b"User@Example.invalid").hexdigest()+"/key",fields)
        self.assertNotIn("kv."+hashlib.sha256(b"user@example.invalid").hexdigest()+"/key",fields)
    def test_partial_does_not_claim_full_session(self):
        m=self.material();self.assertFalse(m.includes_saved_password);self.assertNotIn("appleid.password",json.loads(m.keychain_json))
    def test_bad_anisette_state(self):
        for kw in ({"adi_pb":b"x"},{"keychain_identifier":b"x"},{"keychain_identifier":b"x","adi_pb":b"x"}):
            with self.subTest(kw=kw),self.assertRaises(BoundaryError):self.material(**kw)
    def test_mismatched_key_refused(self):
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric import rsa
        k=rsa.generate_private_key(public_exponent=65537,key_size=2048).private_bytes(serialization.Encoding.DER,serialization.PrivateFormat.PKCS8,serialization.NoEncryption())
        with self.assertRaises(BoundaryError):serialize("a@b",k,self.cert,self.pairing)
    def source_app(self,root):
        app=root/"Source.app";app.mkdir();(app/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"com.alaa.mirsa"}));return app
    def test_success_cleanup_and_original_identity_preserved(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);app=self.source_app(root);(root/"identity.der").write_bytes(self.der)
            with transient_workspace(root,app,self.material(password="SYNTHETIC"),secret_bundle_approved=True) as work:
                self.assertTrue((work["app"]/"MirsaHandoff.json").exists());work["signed_ipa"].write_bytes(b"PRIVATE-TEST-IPA");w=work["workspace"]
                self.assertEqual(stat.S_IMODE((work["app"]/"MirsaHandoff.json").stat().st_mode),0o600)
            self.assertFalse(w.exists());self.assertTrue(app.exists());self.assertEqual((root/"identity.der").read_bytes(),self.der)
    def test_failure_and_cancel_cleanup(self):
        for exception in (RuntimeError,KeyboardInterrupt):
            with self.subTest(exception=exception),tempfile.TemporaryDirectory() as d:
                root=Path(d);app=self.source_app(root)
                with self.assertRaises(exception):
                    with transient_workspace(root,app,self.material(password="SYNTHETIC"),secret_bundle_approved=True) as work:
                        work["signed_ipa"].write_bytes(b"PRIVATE-TEST-IPA");w=work["workspace"];raise exception()
                self.assertFalse(w.exists());self.assertTrue(app.exists())
    def test_no_approval_no_secret_files(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);app=self.source_app(root)
            with self.assertRaises(BoundaryError):
                with transient_workspace(root,app,self.material()):pass
            self.assertEqual(list(root.glob("handoff-transient-*")),[])
    def test_orphan_cleanup_scoped(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);other=root/"identity";other.mkdir();p=root/"handoff-transient-TEST";p.mkdir(mode=0o700);(p/"secret").write_text("TEST")
            self.assertEqual(remove_orphaned_workspaces(root),1);self.assertTrue(other.exists())
    def test_setup_refused(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);app=self.source_app(root);(app/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"com.alaa.mirsa.setup"}))
            with self.assertRaises(BoundaryError):
                with transient_workspace(root,app,self.material(),secret_bundle_approved=True):pass


class APITests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.session=Session(self.tmp.name);self.server=make_server(self.session)
        self.thread=threading.Thread(target=self.server.serve_forever,daemon=True);self.thread.start()
        self.origin="http://127.0.0.1:"+str(self.server.server_port)
    def tearDown(self):self.server.shutdown();self.server.server_close();self.thread.join();self.tmp.cleanup()
    def request(self,path="/api/state",method="GET",body=None,headers=None):
        h={"Authorization":"Bearer "+self.session.token}
        if method=="POST":h.update({"Origin":self.origin,"Content-Type":"application/json"})
        h.update(headers or {});c=http.client.HTTPConnection("127.0.0.1",self.server.server_port,timeout=5)
        c.request(method,path,body=body,headers=h);r=c.getresponse();data=r.read();out=(r.status,dict(r.getheaders()),json.loads(data) if "application/json" in r.getheader("Content-Type","") else data);c.close();return out
    def test_state_is_honestly_blocked(self):
        code,headers,j=self.request();self.assertEqual(code,200);self.assertFalse(j["device_verified"]);self.assertEqual(j["stage"],"blocked")
        # Parts 1-6 are implemented and unit-tested (not device-verified);
        # only refresh is still missing, so the full flow stays blocked.
        for k in ("pairing","device","install","apple","sign"):self.assertTrue(j["capabilities"]["steps"][k])
        for k in ("refresh",):self.assertFalse(j["capabilities"]["steps"][k])
        self.assertNotIn(self.session.token,json.dumps(j));self.assertEqual(headers["Cache-Control"],"no-store")
    def test_state_reports_wizard_steps(self):
        from types import SimpleNamespace
        from mirsa_ashell.grandslam import LoginState
        from mirsa_ashell.pairing import generate_pairing_file
        # Pairing file present, device fetched, Apple logged in, download
        # done, sign done: every step reports done.
        generate_pairing_file("test-host").save(str(Path(self.tmp.name)/"pairing.plist"))
        self.session.device_udid = "U"*40
        self.session.apple_state = LoginState("logged_in")
        self.session.downloaded = Path(self.tmp.name)/"Mirsa.ipa"
        self.session.sign_status = "done"
        self.session.sign_result = {"bundle_id": "com.alaa.mirsa", "warnings": []}
        self.session.provision_result = SimpleNamespace(
            team=SimpleNamespace(team_id="T1", name="Test Team"),
            certificate=SimpleNamespace(certificate_id="C1", serial_number="S1"),
            app_group="group.test",
            profiles={"com.alaa.mirsa": SimpleNamespace(uuid="U1", name="p1")})
        code,_,j=self.request()
        self.assertEqual(code,200)
        for k in ("pairing","device","apple","download","sign"):
            self.assertEqual(j["steps"][k],"done")
        self.assertEqual(j["steps"]["install"],"todo")
        self.assertEqual(j["apple"]["kind"],"logged_in")
        self.assertEqual(j["provision"]["team"]["teamId"],"T1")
        self.assertEqual(j["sign_status"],"done")
        self.assertEqual(j["sign_result"]["bundle_id"],"com.alaa.mirsa")
        self.assertEqual(j["device_udid"],"U"*40)
        # One-button progress: 4 of 6 stages done, install is current.
        self.assertEqual(j["progress_pct"],67)
        self.assertEqual(j["stage_index"],4)
        self.assertEqual([s["key"] for s in j["stages"]],
                         ["download","apple","provision","sign","install","setup"])
        self.assertEqual([s["status"] for s in j["stages"]],
                         ["done","done","done","done","active","todo"])
        self.assertEqual(j["tunnel"],"connected")
        self.assertEqual(j["vpn"],"running")
        self.assertIsNone(j["device_host"])
        self.assertIsNone(j["device_port"])
    def test_sign_uses_stored_login_password(self):
        # The one-button run signs with the password the login held in
        # RAM: {approve:true} alone starts the worker. Without any
        # stored password it is refused (400), never a silent sign.
        self.session.apple_password = "SYNTHETIC_SECRET"
        status,_,data=self.request("/api/sign","POST",'{"approve":true}')
        self.assertEqual(status,202);self.assertEqual(data["sign_status"],"signing")
        self.assertNotIn("SYNTHETIC_SECRET",json.dumps(data))
    def test_sign_without_password_is_refused(self):
        self.session.apple_password = None
        status,_,data=self.request("/api/sign","POST",'{"approve":true}')
        self.assertEqual(status,400);self.assertNotIn("SYNTHETIC_SECRET",json.dumps(data))
    def test_install_uses_remembered_device_address(self):
        # The install step takes host/port from the auto-pair remembered
        # in this session; the body only carries the approval.
        self.session.device_host = "127.0.0.1"
        self.session.device_port = 52345
        self.session.sign_status = "done"
        self.session.signed_ipa = str(Path(self.tmp.name)/"Mirsa-signed.ipa")
        Path(self.session.signed_ipa).write_bytes(b"fake-signed-ipa")
        status,_,data=self.request("/api/install","POST",'{"approve":true}')
        self.assertEqual(status,202);self.assertEqual(data["install_status"],"installing")
    def test_install_without_device_address_is_refused(self):
        self.session.sign_status = "done"
        self.session.signed_ipa = str(Path(self.tmp.name)/"Mirsa-signed.ipa")
        Path(self.session.signed_ipa).write_bytes(b"fake-signed-ipa")
        status,_,data=self.request("/api/install","POST",'{"approve":true}')
        self.assertEqual(status,400)
    def test_sign_endpoint_starts_background(self):
        import time
        # A valid sign body starts the background worker (202); the
        # worker fails offline without prerequisites, never reflecting
        # the password.
        status,_,data=self.request("/api/sign","POST",'{"password":"SYNTHETIC_SECRET","approve":true}')
        self.assertEqual(status,202);self.assertEqual(data["sign_status"],"signing")
        self.assertNotIn("SYNTHETIC_SECRET",json.dumps(data))
        for _ in range(50):
            if self.session.sign_status in ("done","failed"):break
            time.sleep(0.1)
        self.assertEqual(self.session.sign_status,"failed")
        self.assertIsNotNone(self.session.sign_error)
    def test_auth_required_even_get(self):
        self.assertEqual(self.request(headers={"Authorization":"Bearer WRONG"})[0],401)
    def test_non_ascii_auth_is_refused_without_crash(self):
        self.assertEqual(self.request(headers={"Authorization":"Bearer é"})[0],401)
    def test_bad_origin_refused(self):self.assertEqual(self.request(headers={"Origin":"https://evil.test"})[0],403)
    def test_bad_host_refused(self):self.assertEqual(self.request(headers={"Host":"evil.test"})[0],403)
    def test_post_origin_required(self):
        # WKWebView sends Origin: null (or none); that is accepted and
        # protection relies on the token + loopback Host. A null Origin
        # with a bad body therefore fails on the body (400), not on the
        # Origin, while a foreign Origin is still refused (403).
        self.assertEqual(self.request("/api/download","POST","{}", {"Origin":"null"})[0],400)
        self.assertEqual(self.request("/api/download","POST","{}", {"Origin":"https://evil.test"})[0],403)
    def test_dead_stages_do_not_parse_credentials(self):
        # Still-dead stages return 501 without touching the body.
        for stage in ("pairing","refresh","handoff"):
            with self.subTest(stage=stage):
                status,_,data=self.request("/api/"+stage,"POST",'{"password":"SYNTHETIC_SECRET"}')
                self.assertEqual(status,501);self.assertNotIn("SYNTHETIC_SECRET",json.dumps(data))
        # Sign and device are live endpoints now (Part 6): a bad body is
        # 400 with a fixed message, never reflecting the secret. Install
        # is live too: a bad body is 400 with a fixed message.
        status,_,data=self.request("/api/sign","POST",'{"password":"SYNTHETIC_SECRET"}')
        self.assertEqual(status,400);self.assertNotIn("SYNTHETIC_SECRET",json.dumps(data))
        status,_,data=self.request("/api/device","POST",'{"password":"SYNTHETIC_SECRET"}')
        self.assertEqual(status,400);self.assertNotIn("SYNTHETIC_SECRET",json.dumps(data))
        status,_,data=self.request("/api/install","POST",'{"password":"SYNTHETIC_SECRET"}')
        self.assertEqual(status,400);self.assertNotIn("SYNTHETIC_SECRET",json.dumps(data))
        self.assertNotIn("SYNTHETIC_SECRET",json.dumps(list(self.session.events)))
    def test_unknown_route(self):self.assertEqual(self.request("/api/missing")[0],404)
    def test_path_traversal_refused(self):
        for route in ("/../state.json","/%2e%2e/state.json","/state.json","/api/state?token=x"):
            with self.subTest(route=route):self.assertIn(self.request(route)[0],(400,404))
    def test_static_only_allowlist(self):
        status,h,body=self.request("/");self.assertEqual(status,200);self.assertIn(b'charset="utf-8"',body.lower());self.assertIn("frame-ancestors 'none'",h["Content-Security-Policy"])
    def test_pairing_code_not_fabricated(self):
        status,_,j=self.request("/api/pairing-code");self.assertEqual(status,200);self.assertIsNone(j["code"]);self.assertFalse(j["available"])
    def test_download_requires_correct_selection(self):self.assertEqual(self.request("/api/download","POST",'{"app":"setup","channel":"stable"}')[0],400)
    def test_post_maximum(self):self.assertEqual(self.request("/api/download","POST","x"*16385)[0],413)
    def test_media_type(self):self.assertEqual(self.request("/api/download","POST","{}",{"Content-Type":"text/plain"})[0],415)
    def test_expired_session(self):
        self.session.created-=86401;self.assertEqual(self.request()[0],401)
    def test_apple_endpoint_status_and_abort(self):
        status,_,data=self.request("/api/apple","POST",'{"action":"status"}')
        self.assertEqual(status,200);self.assertEqual(data["apple"]["kind"],"idle")
        status,_,data=self.request("/api/apple","POST",'{"action":"abort"}')
        self.assertEqual(status,200);self.assertEqual(data["apple"]["kind"],"idle")
    def test_apple_endpoint_rejects_bad_start(self):
        status,_,data=self.request("/api/apple","POST",'{"action":"start","email":"a@b"}')
        self.assertEqual(status,400);self.assertEqual(data["error"]["code"],"apple_rejected")
        status,_,data=self.request("/api/apple","POST",'{"action":"code","code":"123456"}')
        self.assertEqual(status,400);self.assertEqual(data["error"]["code"],"apple_rejected")
    def test_apple_endpoint_full_login_offline(self):
        from mirsa_ashell.grandslam import LoginState
        class FakeProvider:
            def __init__(self, url, storage): pass
            def get_client_info(self): return {"client_info": "TEST", "user_agent": "TEST"}
            def get_anisette_data(self): return None
        class FakeAccount:
            def __init__(self, email, provider, grandslam=None): self.email=email
            def login_inner(self, password): return LoginState("logged_in")
            def get_name(self): return ("Test", "User")
            def drop(self): pass
        with patch("mirsa_ashell.anisette.RemoteV3AnisetteProvider", FakeProvider), \
             patch("mirsa_ashell.grandslam.AppleAccount", FakeAccount):
            status,_,data=self.request("/api/apple","POST",
                '{"action":"start","email":"a@b","password":"TEST","server":"https://example.invalid","consent":"I AGREE"}')
        self.assertEqual(status,200);self.assertEqual(data["apple"]["kind"],"logged_in")
        self.assertEqual(data["name"]["first"],"Test")
        self.assertNotIn("TEST",json.dumps(data))
    def test_provision_requires_login(self):
        status,_,data=self.request("/api/provision","POST",
            '{"udid":"%s","bundle":"com.alaa.mirsa"}' % ("U"*40))
        self.assertEqual(status,400);self.assertEqual(data["error"]["code"],"provision_rejected")
    def test_provision_full_offline(self):
        import base64
        from mirsa_ashell.grandslam import LoginState
        from mirsa_ashell import provisioning as prov
        # Fake logged-in account in this Session.
        class FakeAnisette:
            def get_anisette_data(self): return None
        class FakeToken:
            token = "FAKE-APP-TOKEN"; duration = 3600
        class FakeAccount:
            adsid = "FAKE-ADSID"
            anisette = FakeAnisette()
            def get_app_token(self): return FakeToken()
        self.session.apple_account = FakeAccount()
        self.session.apple_state = LoginState("logged_in")
        # Fake developer-services backend (reuse the provisioning test
        # fixture profile).
        profile_blob = base64.b64decode((Path(__file__).parent/"fixtures"/"test.mobileprovision.b64").read_text())
        from tests.test_provisioning import _cert_der_for
        key = prov.generate_private_key()
        cert_der = _cert_der_for(key)
        class FakeDevSession:
            def __init__(self, *a, **k): self.added = {}
            def get(self, endpoint, body=None, ios=True):
                if endpoint == "listTeams":
                    return {"resultCode": 0, "teams": [{"teamId": "TESTTEAMID",
                        "name": "Test Team", "type": "Company/Organization", "status": "active"}]}
                if endpoint == "listAllDevelopmentCerts":
                    return {"resultCode": 0, "certificates": [{
                        "certificateId": "C1", "serialNumber": "S1", "machineId": "M1",
                        "machineName": "Mirsa", "certContent": cert_der}]}
                if endpoint == "listDevices":
                    return {"resultCode": 0, "devices": [{
                        "name": "iPhone", "deviceId": "D1",
                        "deviceNumber": "4011111111111111111111111111111111111111",
                        "status": "active"}]}
                if endpoint == "listAppIds":
                    ids = [{"appIdId": "AID-" + i, "identifier": i, "name": "Mirsa",
                            "features": {}} for i in self.added]
                    return {"resultCode": 0, "appIds": ids, "maxQuantity": 10,
                            "availableQuantity": 10 - len(ids)}
                if endpoint == "addAppId":
                    self.added[body["identifier"]] = True
                    return {"resultCode": 0, "appId": {"appIdId": "AID-" + body["identifier"],
                        "identifier": body["identifier"], "name": body["name"], "features": {}}}
                if endpoint == "listApplicationGroups":
                    return {"resultCode": 0, "applicationGroupList": []}
                if endpoint == "addApplicationGroup":
                    return {"resultCode": 0, "applicationGroup": {
                        "identifier": "group.com.alaa.mirsa.TESTTEAMID"}}
                if endpoint in ("updateAppId", "assignApplicationGroupToAppId"):
                    return {"resultCode": 0}
                if endpoint == "downloadTeamProvisioningProfile":
                    return {"resultCode": 0, "provisioningProfile": {
                        "encodedProfile": base64.b64encode(profile_blob).decode(),
                        "filename": "test.mobileprovision", "provisioningProfileId": "P1",
                        "name": "test", "UUID": "11111111-2222-3333-4444-555555555555"}}
                raise AssertionError("unexpected endpoint " + endpoint)
        # The fixture profile is for TESTTEAMID/com.alaa.mirsa.TESTTEAMID
        # with UDID 40HEXUDID... and dev cert == the fixture signer cert,
        # so provision against that identity (not the generated key).
        # Use the fixture signer cert as our cert: patch retrieve to
        # return it directly.
        from mirsa_ashell.mobileprovision import parse_mobileprovision
        fixture_cert = parse_mobileprovision(profile_blob).developer_certificates[0]
        class FakeCert:
            certificate_id = "C1"; serial_number = "S1"; machine_id = "M1"
            machine_name = "Mirsa"; cert_der = fixture_cert
        with patch("mirsa_ashell.devsession.DeveloperSession", FakeDevSession), \
             patch("mirsa_ashell.provisioning.retrieve_certificate",
                   return_value=FakeCert()), \
             patch("mirsa_ashell.provisioning.generate_private_key",
                   return_value=key), \
             patch("mirsa_ashell.mobileprovision._chain_builds_to_pinned",
                   return_value=True):
            status,_,data=self.request("/api/provision","POST",
                '{"udid":"4011111111111111111111111111111111111111","bundle":"com.alaa.mirsa","device_name":"iPhone"}')
        # The profile verify uses the fixture cert; the UDID must match
        # the fixture (40HEXUDID...), which it does.
        self.assertEqual(status,200);self.assertTrue(data["ok"])
        self.assertEqual(data["provision"]["team"]["teamId"],"TESTTEAMID")
        self.assertEqual(len(data["provision"]["profiles"]),1)
    def test_catalog_download_route_integration(self):
        p=Path(self.tmp.name)/"synthetic.ipa";make_ipa(p);release=source.select(catalog(size=p.stat().st_size,sha256=hashlib.sha256(p.read_bytes()).hexdigest()))
        with patch("mirsa_ashell.api.public_json",return_value=catalog()),patch("mirsa_ashell.api.select",return_value=release),patch("mirsa_ashell.api.download",return_value=p):
            status,_,data=self.request("/api/download","POST",'{"app":"mirsa","channel":"stable"}')
            # Async: 202 at once, the background thread finishes the work.
            self.assertEqual(status,202);self.assertEqual(data["download_status"],"downloading")
            import time as _time
            for _ in range(50):
                _time.sleep(0.1)
                if self.session.download_status=="done":
                    break
            self.assertEqual(self.session.download_status,"done")
        self.assertFalse(self.session.state()["device_verified"])
        self.assertEqual(self.session.state()["steps"]["download"],"done")


if __name__=="__main__":unittest.main()
