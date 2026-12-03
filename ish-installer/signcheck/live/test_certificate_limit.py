"""No account material. Real public-key checks and mocked portal only."""
from datetime import datetime, timedelta
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.x509.oid import NameOID
from mirsa_ashell import certificate_choice as c, provisioning as p
from mirsa_ashell.errors import BoundaryError
from mirsa_ashell.devsession import DeveloperError
import test_provisioning_flow as provision_fixture
StopAfterProvisioning = provision_fixture.StopAfterProvisioning

def make_cert(key, expired=False):
    now=datetime.utcnow()
    subject=x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,'Fixture certificate')])
    der=(x509.CertificateBuilder().subject_name(subject).issuer_name(subject)
         .public_key(key.public_key()).serial_number(12)
         .not_valid_before(now-timedelta(days=10))
         .not_valid_after(now+timedelta(days=-1 if expired else 10))
         .sign(key,hashes.SHA256()).public_bytes(serialization.Encoding.DER))
    return p.DevelopmentCertificate('id','0C','','',der)

class CertificateChoice(unittest.TestCase):
    def test_validity_and_public_key_must_match(self):
        key=p.generate_private_key();other=p.generate_private_key()
        self.assertTrue(c.valid_match(make_cert(key),key))
        for cert in (make_cert(key,True),make_cert(other),p.DevelopmentCertificate('','','','',b'bad')):
            self.assertFalse(c.valid_match(cert,key))

    def test_local_key_reuse_without_csr_or_revoke(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'.mirsa';root.mkdir(mode=0o700)
            keys=root/'keys';keys.mkdir(mode=0o700)
            key=p.generate_private_key();path=keys/'signing-key.der'
            path.write_bytes(p.private_key_to_der(key));path.chmod(0o600)
            cert=make_cert(key)
            with patch.object(p,'list_development_certs',return_value=[cert]),patch.object(p,'submit_development_csr') as submit,patch.object(p,'revoke_development_cert') as revoke:
                result,chosen=c.retrieve(None,None,p.generate_private_key(),d,lambda _:self.fail('No prompt'))
            self.assertIs(result,cert);self.assertEqual(c.public_key(key),c.public_key(chosen))
            submit.assert_not_called();revoke.assert_not_called()

    def test_local_scan_rejects_symlinks_permissions_large_and_other_dirs(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'.mirsa';root.mkdir(mode=0o700)
            keys=root/'keys';keys.mkdir(mode=0o700)
            data=p.private_key_to_der(p.generate_private_key())
            target=Path(d)/'outside.der';target.write_bytes(data);target.chmod(0o600)
            (keys/'linked-key.der').symlink_to(target)
            bad=keys/'bad-key.der';bad.write_bytes(data);bad.chmod(0o644)
            huge=keys/'large-key.der';huge.write_bytes(b'x'*(c.MAX_KEY_BYTES+1));huge.chmod(0o600)
            other=root/'unrelated';other.mkdir(mode=0o700)
            (other/'private-key.der').write_bytes(data)
            self.assertEqual(list(c.local_keys(d)),[])

    def test_key_search_is_bounded(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'.mirsa';root.mkdir(mode=0o700)
            keys=root/'keys';keys.mkdir(mode=0o700)
            for i in range(70):(keys/('ignore'+str(i))).touch()
            self.assertEqual(list(c.local_keys(d)),[])

    def test_missing_metadata_and_controls_never_become_terminal_commands(self):
        cert=p.DevelopmentCertificate('', 'AA', '', 'Side\x1b]0;ATTACK\x07\n\u202eStore',None,name='N\x1b[2J')
        prompts=[]
        with self.assertRaises(BoundaryError):c.choose_one([cert],lambda q:prompts.append(q) or '')
        text=prompts[0].message+str(prompts[0].options)
        self.assertNotIn('\x1b',text);self.assertNotIn('\x07',text);self.assertNotIn('\u202e',text)
        self.assertIn('Expiry (unavailable)',text)
        self.assertEqual(prompts[0].options[0],('Cancel without revoking',''))

    def test_duplicate_names_have_unique_full_serial_and_separate_confirmation(self):
        certs=[p.DevelopmentCertificate('',x,'','Same',None,name='Duplicate') for x in ('AA','BB')]
        prompts=[]
        def choose(q):
            prompts.append(q);return 'certificate-1' if len(prompts)==1 else 'revoke-one'
        self.assertIs(c.choose_one(certs,choose),certs[1])
        self.assertEqual(len(prompts),2);self.assertIn('Serial BB',prompts[1].message)
        self.assertEqual(prompts[1].options[0][1],'')
        self.assertIn('Serial AA',prompts[0].options[1][0])

    def test_serial_collisions_missing_and_invalid_serial_not_selectable(self):
        certs=[p.DevelopmentCertificate('',x,'','Same',None) for x in ('AA','00aa','','\x1bAA')]
        prompts=[]
        with self.assertRaises(BoundaryError):c.choose_one(certs,lambda q:prompts.append(q) or 'certificate-0')
        self.assertEqual(prompts[0].options,(('Cancel without revoking',''),))

    def test_forged_multiselect_and_confirm_values_decline(self):
        cert=p.DevelopmentCertificate('','AA','','Name',None)
        for answers in (['certificate-0,certificate-1'],['certificate-0','yes'],['certificate-0',''],['revoke-one']):
            iterator=iter(answers)
            with self.assertRaises(BoundaryError):c.choose_one([cert],lambda _:next(iterator,''))

    def test_certificate_list_bounded(self):
        with patch.object(p,'list_development_certs',return_value=[None]*101):
            with self.assertRaises(BoundaryError):c.certificates(None,None)

class CertificateFullMain(unittest.TestCase):
    def flow(self,*args,**kwargs):return provision_fixture.ProvisionFlow().flow(*args,**kwargs)
    def test_full_main_limit_default_declines_no_revoke(self):
        error,requests,prompts,validated=self.flow(certificate_case='quota')
        self.assertIsInstance(error,BoundaryError);self.assertFalse(validated)
        self.assertEqual(sum('submitDevelopmentCSR' in r.full_url for r in requests),1)
        self.assertFalse(any('revoke' in r.full_url for r in requests))
        self.assertIn('Serial AA',prompts[-1].message);self.assertIn('Missing metadata',prompts[-1].message)

    def test_full_main_selection_then_default_no_revoke(self):
        error,requests,_,_=self.flow(certificate_case='quota',certificate_choices=('certificate-1',''))
        self.assertIsInstance(error,BoundaryError);self.assertFalse(any('revoke' in r.full_url for r in requests))

    def test_full_main_cancel_never_revokes(self):
        error,requests,_,_=self.flow(certificate_case='quota',certificate_choices=('cancel',))
        self.assertIsInstance(error,KeyboardInterrupt);self.assertFalse(any('revoke' in r.full_url for r in requests))

    def test_full_main_explicit_one_revoke_then_exactly_one_resubmit(self):
        error,requests,prompts,validated=self.flow(certificate_case='quota',certificate_choices=('certificate-1','revoke-one'))
        self.assertIsInstance(error,StopAfterProvisioning);self.assertEqual(len(validated),1)
        self.assertEqual(sum('submitDevelopmentCSR' in r.full_url for r in requests),2)
        self.assertEqual(sum('revokeDevelopmentCert' in r.full_url for r in requests),1)

    def test_full_main_revoke_error_no_resubmit_or_retry(self):
        error,requests,_,_=self.flow(certificate_case='revoke-error',certificate_choices=('certificate-1','revoke-one'))
        self.assertIsInstance(error,DeveloperError)
        self.assertEqual(sum('submitDevelopmentCSR' in r.full_url for r in requests),1)
        self.assertEqual(sum('revokeDevelopmentCert' in r.full_url for r in requests),1)

    def test_full_main_second_limit_stops_without_second_revoke(self):
        error,requests,_,_=self.flow(certificate_case='second-limit',certificate_choices=('certificate-1','revoke-one'))
        self.assertIsInstance(error,DeveloperError)
        self.assertEqual(sum('submitDevelopmentCSR' in r.full_url for r in requests),2)
        self.assertEqual(sum('revokeDevelopmentCert' in r.full_url for r in requests),1)
