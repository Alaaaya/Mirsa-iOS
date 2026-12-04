import base64, importlib, json, os, plistlib, tempfile, unittest, zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
import sys
sys.path.insert(0,str(Path(__file__).parent/"vendor"))
import setup_secure_transfer as st

class TransferTests(unittest.TestCase):
 def fixture(self,d):
  d=Path(d); d.chmod(0o700)
  pairing=d/"pairing.plist"; pairing.write_bytes(plistlib.dumps({"mirsa_schema":2,"test":"synthetic"}));pairing.chmod(0o600)
  ipa=d/"synthetic.ipa"
  with zipfile.ZipFile(ipa,"w") as z:
   z.writestr("Payload/Setup.app/Info.plist",plistlib.dumps({"CFBundleIdentifier":st.BUNDLE,"UIFileSharingEnabled":False}))
   z.writestr("Payload/Setup.app/embedded.mobileprovision",b"synthetic-profile")
  profile={"TeamIdentifier":["ABCDEFGHIJ"],"ApplicationIdentifierPrefix":["0123456789"],
  "Entitlements":{"application-identifier":"0123456789."+st.BUNDLE},"DeveloperCertificates":[b"synthetic-cert"],"ProvisionedDevices":["0000-ABCDEF"]}
  return ipa,pairing,profile,d/"input.json"
 def prepare(self,ipa,pairing,profile,out):
  with patch.object(st,"parse_mobileprovision",return_value=SimpleNamespace(plist=profile)),patch.object(st.p,"private_key_to_der",return_value=b"synthetic-key"),patch.object(st.sign,"SigningIdentity",return_value=object()),patch.object(st.sign,"verify_signed_ipa") as verifier:
   result=st.prepare(ipa,object(),b"synthetic-cert","test@example.invalid","0000-ABCDEF",pairing,out)
   verifier.assert_called_once()
   return result
 def test_allowlisted_identity_and_private_storage(self):
  with tempfile.TemporaryDirectory() as d:
   ipa,pairing,profile,out=self.fixture(d)
   self.prepare(ipa,pairing,profile,out)
   self.assertEqual(out.stat().st_mode&0o777,0o600)
   data=json.loads(out.read_text())
   self.assertEqual(set(data),{"schema","email","team","prefix","bundle","device_udid","certificate_der","private_key_pkcs8","pairing_plist"})
   self.assertEqual(data["prefix"],"0123456789")
   self.assertEqual(base64.b64decode(data["private_key_pkcs8"]),b"synthetic-key")
   with self.assertRaises(FileExistsError):self.prepare(ipa,pairing,profile,out)
 def test_no_follow_no_permissive_record_and_no_output(self):
  with tempfile.TemporaryDirectory() as d:
   ipa,pairing,profile,out=self.fixture(d)
   pairing.chmod(0o644)
   with self.assertRaises(st.BoundaryError):self.prepare(ipa,pairing,profile,out)
   self.assertFalse(out.exists())
   pairing.chmod(0o600);real=pairing.with_suffix(".real");pairing.rename(real);pairing.symlink_to(real)
   with self.assertRaises(OSError):self.prepare(ipa,pairing,profile,out)
   self.assertFalse(out.exists())
 def test_identity_mismatch_and_filesharing_rejected(self):
  with tempfile.TemporaryDirectory() as d:
   ipa,pairing,profile,out=self.fixture(d)
   profile["Entitlements"]["application-identifier"]="ABCDEFGHIJ."+st.BUNDLE
   with self.assertRaises(st.BoundaryError):self.prepare(ipa,pairing,profile,out)
   self.assertFalse(out.exists())
 def test_setup_private_group_first_full_mirsa_unchanged(self):
  allowed={"keychain-access-groups":["0123456789.*"]}
  shared="0123456789.com.alaa.mirsa.shared"
  request={"keychain-access-groups":[shared]}
  setup,_=st.sign.constrain(request,allowed,"0123456789",st.BUNDLE,"ABCDEFGHIJ",{})
  self.assertEqual(setup["keychain-access-groups"],["0123456789."+st.BUNDLE,shared])
  main,_=st.sign.constrain(request,allowed,"0123456789","com.alaa.mirsa.ABCDEFGHIJ","ABCDEFGHIJ",{})
  self.assertEqual(main["keychain-access-groups"],[shared])
  with self.assertRaises(st.BoundaryError):
   st.sign.constrain(request,{"keychain-access-groups":[shared]},"0123456789",st.BUNDLE,"ABCDEFGHIJ",{})
 def test_setup_legacy_prefix_groups_bound_to_profile_not_team(self):
  ent={"application-identifier":"0123456789."+st.BUNDLE,"keychain-access-groups":["0123456789.*"]}
  parsed=SimpleNamespace(plist={"ApplicationIdentifierPrefix":["0123456789"]},entitlements=ent)
  groups=["0123456789."+st.BUNDLE,"0123456789.shared"]
  self.assertEqual(st.sign.setup_existing_groups(parsed,groups),groups)
  for bad in [[],["ABCDEFGHIJ.shared"],["0123456789.shared","0123456789.shared"],[None]]:
   with self.assertRaises(st.BoundaryError):st.sign.setup_existing_groups(parsed,bad)
  parsed.plist["ApplicationIdentifierPrefix"]=["ABCDEFGHIJ"]
  with self.assertRaises(st.BoundaryError):st.sign.setup_existing_groups(parsed,groups)
 def test_real_setup_sign_and_double_verify_legacy_prefix(self):
  import shutil
  from test_sign_diagnostics import fixtures
  from cryptography.hazmat.primitives import serialization,hashes
  from cryptography.hazmat.primitives.serialization import pkcs7
  key,cert=fixtures._make_key_cert()
  der=cert.public_bytes(serialization.Encoding.DER)
  key_der=key.private_bytes(serialization.Encoding.DER,serialization.PrivateFormat.PKCS8,serialization.NoEncryption())
  original=st.sign.parse_mobileprovision(fixtures._make_profile(key,cert,st.BUNDLE)).plist
  prefix="0123456789"
  original["ApplicationIdentifierPrefix"]=[prefix]
  original["Entitlements"]["application-identifier"]=prefix+"."+st.BUNDLE
  original["Entitlements"]["keychain-access-groups"]=[prefix+".*"]
  profile=pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(original)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
  groups=[prefix+".shared",prefix+"."+st.BUNDLE]
  with tempfile.TemporaryDirectory() as d,patch("mirsa_ashell.mobileprovision._chain_builds_to_pinned",return_value=True):
   d=Path(d);app=fixtures._make_app_bundle(d/"src",st.BUNDLE);shutil.rmtree(app/"PlugIns")
   ipa=d/"Setup.ipa";fixtures._make_ipa(app,ipa)
   identity=st.sign.SigningIdentity(key_der,der)
   signed,report=st.sign.sign_ipa(ipa,identity,{st.BUNDLE:profile},fixtures.TEAM,fixtures.UDID,d/"work",setup_identity=True,setup_keychain_groups=groups)
   self.assertEqual(report["bundle_id"],st.BUNDLE)
   self.assertTrue(st.sign.verify_signed_ipa(signed,st.BUNDLE,identity,{st.BUNDLE:profile}))
   with zipfile.ZipFile(signed) as z:
    executable=z.read("Payload/Mirsa.app/Mirsa")
   ent=st.sign.codesign.read_entitlements(executable)
   self.assertEqual(ent["application-identifier"],prefix+"."+st.BUNDLE)
   self.assertEqual(ent["com.apple.developer.team-identifier"],fixtures.TEAM)
   self.assertEqual(ent["keychain-access-groups"],[prefix+"."+st.BUNDLE,prefix+".shared"])
 def test_foreground_only_cleanup_even_failure_preserves_identity(self):
  with tempfile.TemporaryDirectory() as d:
   ipa,pairing,profile,out=self.fixture(d);self.prepare(ipa,pairing,profile,out)
   original=pairing.read_bytes();calls=[]
   def fail(args):calls.append(args);raise RuntimeError("synthetic")
   with self.assertRaises(RuntimeError):st.send_prepared("helper",out,fail)
   self.assertEqual(calls,[["helper","--setup-secure-transfer",str(out)]])
   self.assertFalse(out.exists());self.assertEqual(pairing.read_bytes(),original)
if __name__=="__main__":unittest.main()
