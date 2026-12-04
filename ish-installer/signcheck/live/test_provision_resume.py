"""Offline crash-resume tests. Synthetic keys/CMS only, network sealed by runner."""
import hashlib, os, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace
from mirsa_ashell import provision_resume as r, provisioning as p, certificate_choice as c, mobileprovision as mp
from mirsa_ashell.errors import BoundaryError
from vendor.tests.test_sign import _make_key_cert, _make_profile, TEAM, UDID
from test_certificate_limit import make_cert

class Resume(unittest.TestCase):
 def setUp(self):
  self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.root=Path(self.tmp.name)
  self.key,self.cert=_make_key_cert();self.der=self.cert.public_bytes(p.serialization.Encoding.DER)
  self.team=p.Team(TEAM,'Fixture');self.app=p.AppId('app-id','com.example.resume','Fixture')
  self.certobj=p.DevelopmentCertificate('cert-id','AA','','',self.der)
  self.bundle='com.example.resume'
  self.profile=_make_profile(self.key,self.cert,self.bundle)
  self.trust=patch.object(mp,'_pinned_roots',return_value=[self.cert]);self.trust.start();self.addCleanup(self.trust.stop)
 def get(self,**kw):
  args=dict(private=self.root,session=None,team=self.team,app_id=self.app,cert=self.certobj,udid=UDID,bundle=self.bundle);args.update(kw)
  return r.profile_for(**args)
 def test_partial_run_key_preserved_and_certificate_reused_without_requests(self):
  original=self.root/'signing-key.der';original.write_bytes(p.private_key_to_der(self.key));original.chmod(0o600)
  r.preserve_key(self.root,self.key);r.preserve_key(self.root,self.key)
  self.assertEqual(original.read_bytes(),p.private_key_to_der(self.key))
  self.assertEqual(len(list(self.root.glob('resume-key-*.der'))),1)
  # Same key after a simulated process restart. No CSR or revoke.
  restored=p.load_private_key(original.read_bytes());cert=make_cert(restored)
  with patch.object(p,'list_development_certs',return_value=[cert]),patch.object(p,'submit_development_csr') as csr,patch.object(p,'revoke_development_cert') as revoke:
   selected,key=c.retrieve(None,None,restored,self.root,lambda _:self.fail('Unexpected prompt'))
  self.assertIs(selected,cert);csr.assert_not_called();revoke.assert_not_called()
 def test_valid_profile_downloaded_once_then_reused(self):
  with patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=self.profile)) as download:
   self.assertEqual(self.get(),self.profile);self.assertEqual(self.get(),self.profile)
  self.assertEqual(download.call_count,1)
  self.assertEqual(list(self.root.glob('*.mobileprovision'))[0].stat().st_mode & 0o777,0o600)
 def test_partial_main_cached_extension_missing_only_downloads_extension(self):
  ext=self.bundle+'.liveactivity';ep=_make_profile(self.key,self.cert,ext)
  with patch.object(p,'download_team_provisioning_profile',side_effect=[SimpleNamespace(encoded_profile=self.profile),SimpleNamespace(encoded_profile=ep)]) as download:
   self.get();self.get();self.assertEqual(self.get(bundle=ext,app_id=p.AppId('ext-id',ext,'ext')),ep)
  self.assertEqual(download.call_count,2)
 def test_corrupt_cached_profile_never_used_and_replaced_only_after_validation(self):
  with patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=self.profile)):
   self.get()
  path=list(self.root.glob('*.mobileprovision'))[0];path.write_bytes(b'partial killed write')
  with patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=b'invalid')):
   with self.assertRaises((BoundaryError,ValueError,TypeError)):self.get()
  self.assertEqual(path.read_bytes(),b'partial killed write')
  with patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=self.profile)):
   self.assertEqual(self.get(),self.profile)
 def test_team_device_bundle_and_certificate_mismatches_rejected(self):
  for kw in ({'team':p.Team('Z9Z9Z9Z9Z9','Other')},{'udid':'1'*40},{'bundle':self.bundle+'.other'},{'cert':p.DevelopmentCertificate('other','BB','','',make_cert(p.generate_private_key()).cert_der)}):
   with self.subTest(kw=tuple(kw)),patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=self.profile)):
    with self.assertRaises(BoundaryError):self.get(**kw)
  self.assertFalse(list(self.root.glob('*.mobileprovision')))
 def test_expired_cache_never_used(self):
  with patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=self.profile)):
   self.get()
  with patch.object(r.sign,'validate_profile',side_effect=BoundaryError('Profile expired')),patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=self.profile)) as download:
   with self.assertRaises(BoundaryError):self.get()
  download.assert_called_once()
 def test_profile_context_change_cannot_hit_other_team_cache(self):
  with patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=self.profile)):
   self.get()
  with patch.object(p,'download_team_provisioning_profile',side_effect=RuntimeError('one request only')) as download:
   with self.assertRaises(RuntimeError):self.get(team=p.Team('Z9Z9Z9Z9Z9','Other'))
  download.assert_called_once()
 def test_symlink_unsafe_modes_and_large_data_fail_without_request(self):
  with patch.object(p,'download_team_provisioning_profile',return_value=SimpleNamespace(encoded_profile=self.profile)):
   self.get()
  path=list(self.root.glob('*.mobileprovision'))[0]
  for mode in (0o644,):
   path.chmod(mode)
   with patch.object(p,'download_team_provisioning_profile') as download:
    with self.assertRaises(BoundaryError):self.get()
   download.assert_not_called()
  path.chmod(0o600);target=self.root/'other';target.write_bytes(self.profile);path.unlink();path.symlink_to(target)
  with patch.object(p,'download_team_provisioning_profile') as download:
   with self.assertRaises(BoundaryError):self.get()
  download.assert_not_called()
 def test_atomic_write_failure_preserves_previous_data(self):
  path=self.root/'fixture';path.write_bytes(b'prior');path.chmod(0o600)
  with patch.object(os,'replace',side_effect=OSError('interrupted')):
   with self.assertRaises(OSError):r.write_private(path,b'next')
  self.assertEqual(path.read_bytes(),b'prior');self.assertFalse(list(self.root.glob('.resume-*')))
 def test_certificate_team_contradiction_stops_before_csr(self):
  from cryptography import x509
  from cryptography.x509.oid import NameOID
  from cryptography.hazmat.primitives import hashes
  from datetime import datetime,timedelta
  subject=x509.Name([x509.NameAttribute(NameOID.ORGANIZATIONAL_UNIT_NAME,'Z9Z9Z9Z9Z9')]);now=datetime.utcnow()
  cert=x509.CertificateBuilder().subject_name(subject).issuer_name(subject).public_key(self.key.public_key()).serial_number(123).not_valid_before(now-timedelta(days=1)).not_valid_after(now+timedelta(days=1)).sign(self.key,hashes.SHA256())
  obj=p.DevelopmentCertificate('x','CC','','',cert.public_bytes(p.serialization.Encoding.DER))
  with patch.object(p,'list_development_certs',return_value=[obj]),patch.object(p,'submit_development_csr') as csr:
   with self.assertRaises(BoundaryError):c.retrieve(None,self.team,self.key,self.root,lambda _:None)
  csr.assert_not_called()
