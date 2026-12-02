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
        # Part 1 device layer is implemented (not device-tested); Apple auth
        # and signing are still missing, so the full flow stays blocked.
        for k in ("pairing","device","install"):self.assertTrue(j["capabilities"]["steps"][k])
        for k in ("apple","sign","refresh"):self.assertFalse(j["capabilities"]["steps"][k])
        self.assertNotIn(self.session.token,json.dumps(j));self.assertEqual(headers["Cache-Control"],"no-store")
    def test_auth_required_even_get(self):
        self.assertEqual(self.request(headers={"Authorization":"Bearer WRONG"})[0],401)
    def test_non_ascii_auth_is_refused_without_crash(self):
        self.assertEqual(self.request(headers={"Authorization":"Bearer é"})[0],401)
    def test_bad_origin_refused(self):self.assertEqual(self.request(headers={"Origin":"https://evil.test"})[0],403)
    def test_bad_host_refused(self):self.assertEqual(self.request(headers={"Host":"evil.test"})[0],403)
    def test_post_origin_required(self):self.assertEqual(self.request("/api/download","POST","{}",{"Origin":"null"})[0],403)
    def test_dead_stages_do_not_parse_credentials(self):
        for stage in ("apple","pairing","sign","install","refresh","handoff"):
            with self.subTest(stage=stage):
                status,_,data=self.request("/api/"+stage,"POST",'{"password":"SYNTHETIC_SECRET"}')
                self.assertEqual(status,501);self.assertNotIn("SYNTHETIC_SECRET",json.dumps(data))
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
        self.session.started-=1801;self.assertEqual(self.request()[0],401)
    def test_catalog_download_route_integration(self):
        p=Path(self.tmp.name)/"synthetic.ipa";make_ipa(p);release=source.select(catalog(size=p.stat().st_size,sha256=hashlib.sha256(p.read_bytes()).hexdigest()))
        with patch("mirsa_ashell.api.public_json",return_value=catalog()),patch("mirsa_ashell.api.select",return_value=release),patch("mirsa_ashell.api.download",return_value=p):
            status,_,data=self.request("/api/download","POST",'{"app":"mirsa","channel":"stable"}')
        self.assertEqual(status,200);self.assertTrue(data["verified_download"]);self.assertFalse(self.session.state()["device_verified"])
        self.assertEqual(self.session.state()["steps"]["download"],"done")


if __name__=="__main__":unittest.main()
