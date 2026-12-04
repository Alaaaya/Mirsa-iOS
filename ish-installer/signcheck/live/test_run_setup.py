import contextlib,hashlib,json,os,plistlib,tempfile,unittest,zipfile
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import patch,MagicMock
import run_setup as s

class SetupRoute(unittest.TestCase):
 def artifact(self,d,bundle=s.BUNDLE):
  ipa=Path(d)/"Setup.ipa"
  with zipfile.ZipFile(ipa,"w") as z:
   z.writestr("Payload/Setup.app/Info.plist",plistlib.dumps(dict(CFBundleIdentifier=bundle,UIFileSharingEnabled=False)))
   z.writestr("Payload/Setup.app/Setup",b"synthetic"*500)
  digest=hashlib.sha256(ipa.read_bytes()).hexdigest()
  metadata=Path(d)/"Setup.source.json";metadata.write_text(json.dumps(dict(source_commit="376f723",artifact_sha256=digest)))
  return ipa,digest,metadata
 def test_artifact_exact_metadata_small_setup_no_fullmirsa_fallback(self):
  with tempfile.TemporaryDirectory() as d:
   ipa,sha,meta=self.artifact(d);self.assertEqual(s.artifact(ipa,sha,meta),ipa)
   with self.assertRaises(s.BoundaryError):s.artifact(ipa,"0"*64,meta)
   with self.assertRaises(s.BoundaryError):s.artifact(ipa,"bad",meta)
   meta.write_text(json.dumps(dict(source_commit="wrong",artifact_sha256=sha)))
   with self.assertRaises(s.BoundaryError):s.artifact(ipa,sha,meta)
  with tempfile.TemporaryDirectory() as d:
   ipa,sha,meta=self.artifact(d,"com.alaa.mirsa")
   with self.assertRaises(s.BoundaryError):s.artifact(ipa,sha,meta)
 def test_main_rejects_unreviewed_pin_before_credentials_or_device(self):
  with patch.object(s.r,"device_command") as native,patch.object(s.r,"credential_form") as credentials:
   with self.assertRaises(s.BoundaryError):s.main(NS(setup_ipa_sha256="0"*64))
   native.assert_not_called();credentials.assert_not_called()
 def test_cancel_before_material_preparation_or_native_transfer(self):
  with tempfile.TemporaryDirectory() as d,patch.object(s.r,"progress"),patch.object(s.r,"choice_prompt",return_value="cancel"),patch.object(s.transfer,"prepare") as prep,patch.object(s.transfer,"send_prepared") as send:
   with self.assertRaises(s.BoundaryError):s.finish_transfer("signed","key",b"cert","x@y","0"*40,"helper",d)
   prep.assert_not_called();send.assert_not_called()
   self.assertEqual(list(Path(d).iterdir()),[])
 def test_prepare_failure_cleans_generated_file(self):
  with tempfile.TemporaryDirectory() as d,patch.object(s,"confirm_transfer"):
   def fail(*args):Path(args[6]).write_bytes(b"synthetic");raise RuntimeError("safe synthetic")
   with patch.object(s.transfer,"prepare",side_effect=fail),patch.object(s.transfer,"send_prepared") as send:
    with self.assertRaises(RuntimeError):s.finish_transfer("signed","key",b"cert","x@y","0"*40,"helper",d)
    send.assert_not_called();self.assertFalse((Path(d)/"setup-transfer-input.json").exists())
 def test_window_notice_covers_return_import_and_no_automatic_retry(self):
  with patch.object(s.r,"progress") as progress,patch.object(s.r,"choice_prompt",return_value="cancel"):
   with self.assertRaises(s.BoundaryError):s.confirm_transfer()
   text=progress.call_args.args[0]
   for part in ("10 دقائق","من فتح Setup","ترجع تفتحه ليستورد","Apple والبناء خلصوا","بدون إعادة تلقائية"):
    self.assertIn(part,text)
 def test_cancel_during_native_transfer_cleans_only_generated_input(self):
  with tempfile.TemporaryDirectory() as d,patch.object(s,"confirm_transfer"):
   identity=Path(d)/"retained-key.der";identity.write_bytes(b"existing-synthetic-key")
   def prepare(*args):Path(args[6]).write_bytes(b"synthetic-input")
   with patch.object(s.transfer,"prepare",side_effect=prepare),patch.object(s.transfer,"send_prepared",side_effect=KeyboardInterrupt):
    with self.assertRaises(KeyboardInterrupt):s.finish_transfer("signed","key",b"cert","x@y","0"*40,"helper",d)
   self.assertFalse((Path(d)/"setup-transfer-input.json").exists())
   self.assertEqual(identity.read_bytes(),b"existing-synthetic-key")
 def test_full_production_caller_same_signing_certificate_and_oneattempt(self):
  with tempfile.TemporaryDirectory() as d,contextlib.ExitStack() as stack:
   home=Path(d);ipa,sha,meta=self.artifact(d);root=home/"program";root.mkdir();(root/"vendor-pins.json").write_text('{"files":[]}')
   args=NS(setup_ipa=ipa,setup_ipa_sha256=sha,setup_metadata=meta,approved_attempt="approved-once-synthetic-setup-1")
   provider=NS(state=NS(is_provisioned=lambda:True),get_client_info=lambda:{},get_anisette_data=lambda:{})
   account=NS(spd={"adsid":"synthetic"},get_app_token=lambda:NS(token="synthetic-token"),drop=MagicMock())
   key=object();cert=NS(cert_der=b"same-exact-synthetic-cert");team=NS(team_id="ABCDEFGHIJ")
   commands=[]
   def native(args):
    commands.append(args)
    if args[1]=="--setup-info":Path(args[2]).write_bytes(plistlib.dumps({"udid":"0"*40}))
   patches=[
    (s,"EXPECTED_SETUP_SHA256",sha),
    (s.Path,"home",lambda:home),(s.sys.stdin,"isatty",lambda:True),(s.r,"ROOT",root),
    (s.r,"device_command",native),(s.r,"_real_subprocess_run",lambda:False),(s,"servers",lambda:[{"kind":2,"url":"https://synthetic.invalid"}]),
    (s.r,"NoResyncProvider",lambda *a:provider),(s.r,"NoRetryGrandSlam",lambda **k:object()),
    (s.r,"credential_form",lambda:("test@example.invalid","synthetic-password")),(s.r,"login_once",lambda *a:None),
    (s,"AppleAccount",lambda *a:account),(s,"DeveloperSession",lambda *a:NS()),
    (s.p,"list_teams",lambda *a:[team]),(s.p,"generate_private_key",lambda:key),
    (s.p,"private_key_to_der",lambda k:b"synthetic-key"),(s,"retrieve",lambda *a:(cert,key)),
    (s,"preserve_key",lambda *a:None),(s.p,"ensure_device_registered",lambda *a:None),
    (s.p,"register_app_ids",lambda *a:{s.BUNDLE:{}}),(s,"profile_for",lambda *a:b"profile"),
    (s.sign,"SigningIdentity",lambda key,cert:NS(cert_der=cert)),(s.sign,"verify_signed_ipa",lambda *a:True),
    (s.r,"progress",lambda *a:None)]
   for obj,name,value in patches:stack.enter_context(patch.object(obj,name,value))
   def sign(*a,**kw):
    self.assertIs(a[1].cert_der,cert.cert_der);self.assertTrue(kw["setup_identity"])
    out=home/"signed.ipa";out.write_bytes(b"signed-synthetic");return out,{"bundle_id":s.BUNDLE}
   stack.enter_context(patch.object(s.sign,"sign_ipa",side_effect=sign))
   finish=stack.enter_context(patch.object(s,"finish_transfer"))
   s.main(args)
   finish.assert_called_once()
   passed=finish.call_args.args
   self.assertIs(passed[1],key);self.assertIs(passed[2],cert.cert_der)
   self.assertEqual([x[1] for x in commands],["--setup-info","--install-setup-verified"])
   marker=home/".mirsa/signcheck/apple-login-attempted";self.assertTrue(marker.exists())
   saved=marker.read_bytes();n=len(commands)
   with self.assertRaises(s.BoundaryError):s.main(args)
   self.assertEqual(len(commands),n);self.assertEqual(marker.read_bytes(),saved)
   self.assertTrue((home/".mirsa/signcheck/signing-key.der").exists())
   self.assertEqual(account.drop.call_count,1)
if __name__=="__main__":unittest.main()
