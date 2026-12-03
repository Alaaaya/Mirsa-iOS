"""Offline only, independently OpenSSL-generated frozen SPD vectors."""
import hashlib
import hmac
import json
import plistlib
import socket
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch, MagicMock
import run
sys.path.insert(0, str(Path(__file__).parent / 'vendor'))
from mirsa_ashell import auth, grandslam, net
from mirsa_ashell.errors import BoundaryError
from test_auth_diagnostics import VECTORS, OfflineGS, Provider, init_response, response
D=json.loads(Path(__file__).with_name('test_spd_reference_vectors.json').read_text())
KEY=bytes.fromhex(D['K'])
F={v['name']:v for v in D['fixtures']}
def cipher(name): return bytes.fromhex(F[name]['ciphertext_hex'])

class Tests(unittest.TestCase):
    def setUp(self):
        for name in ('connect','connect_ex'):
            p=patch.object(socket.socket,name,side_effect=AssertionError('NETWORK FORBIDDEN'))
            p.start();self.addCleanup(p.stop)
        p=patch.object(socket,'getaddrinfo',side_effect=AssertionError('DNS FORBIDDEN'))
        p.start();self.addCleanup(p.stop)

    def failure(self, data, substage, key=KEY):
        with self.assertRaises(Exception) as raised:
            with net.diagnostic_stage('apple-account-auth'),net.diagnostic_substage('spd-decrypt'):
                auth.decrypt_payload(key,data)
        text=net.error_summary(raised.exception)
        self.assertIn('substage='+substage,text)
        for secret in ('synthetic-only','secret-DO-NOT-PRINT',KEY.hex(),data.hex() if isinstance(data,bytes) and data else 'never-print-this'):
            self.assertNotIn(secret,text)
        return text

    def test_independent_openssl_hmac_values(self):
        self.assertEqual(hmac.digest(KEY,b'extra data key:','sha256').hex(),D['aes_key'])
        self.assertEqual(hmac.digest(KEY,b'extra data iv:','sha256')[:16].hex(),D['iv'])

    def test_original_header_sniff_rejects_valid_fragment(self):
        raw=bytes.fromhex(F['xml-dict-fragment']['plaintext_hex'])
        with self.assertRaises(plistlib.InvalidFileException):plistlib.loads(raw)
        self.assertEqual(plistlib.loads(raw,fmt=plistlib.FMT_XML),{'adsid':'synthetic-only'})

    def test_openssl_fixtures_valid_formats(self):
        for name in ('xml-dict-fragment','xml-plist-no-declaration','xml-full','binary','json-dict'):
            with self.subTest(name=name):
                self.assertEqual(auth.decrypt_payload(KEY,cipher(name)),{'adsid':'synthetic-only'})

    def test_binary_uid_not_converted_or_rejected(self):
        self.assertEqual(auth.decrypt_payload(KEY,cipher('binary-uid')),{'uid':plistlib.UID(7)})

    def test_invalid_ciphertext_precedes_crypto(self):
        for data in (None,'secret-DO-NOT-PRINT',b'',b'x',b'x'*((1024**2)+16)):
            with patch.object(auth.hmac,'digest',side_effect=AssertionError('NO KDF')):
                self.assertIn('local=spd-invalid-ciphertext',self.failure(data,'spd-input'))

    def test_invalid_key_precedes_crypto(self):
        for key in (None,b'x'*31,b'x'*33,'secret-DO-NOT-PRINT'):
            self.assertIn('local=spd-invalid-key',self.failure(cipher('xml-dict-fragment'),'spd-input',key))

    def test_padding_failure_separate_from_parse(self):
        # Deterministically break the last plaintext padding byte using CBC's
        # preceding block, not a random ciphertext mutation.
        data=bytearray(cipher('xml-dict-fragment'));data[-17]^=0xff
        self.assertIn('local_class=ValueError',self.failure(bytes(data),'spd-padding'))

    def test_malformed_xml_json_and_entity_safe_diagnostics(self):
        for name in ('malformed-xml','malformed-json','json-nan','xml-entity'):
            with self.subTest(name=name):
                self.assertIn('local_class=',self.failure(cipher(name),'spd-parse'))

    def test_wrong_payload_type(self):
        for name in ('xml-array','json-array'):
            self.assertIn('local=spd-invalid-payload-type',self.failure(cipher(name),'spd-type'))

    def test_srp_server_proof_required_before_spd(self):
        v=VECTORS[0]
        gs=OfflineGS([init_response(v),response(M2=b'x'*32,spd=cipher('xml-dict-fragment'))])
        account=grandslam.AppleAccount(v['email'],Provider(),gs)
        with patch.object(grandslam.os,'urandom',return_value=bytes.fromhex(v['a'])),patch.object(grandslam,'decrypt_payload') as decrypt:
            with self.assertRaises(BoundaryError):account.login_inner(v['password'])
            decrypt.assert_not_called()
        self.assertFalse(account.spd)

    def test_spd_failure_after_verified_srp_no_account_session(self):
        v=VECTORS[0];gs=OfflineGS([init_response(v),response(M2=bytes.fromhex(v['M2']),spd=None)])
        account=grandslam.AppleAccount(v['email'],Provider(),gs)
        with patch.object(grandslam.os,'urandom',return_value=bytes.fromhex(v['a'])):
            with self.assertRaises(BoundaryError) as raised:account.login_inner(v['password'])
        self.assertIn('substage=spd-input',net.error_summary(raised.exception))
        self.assertFalse(account.spd)
        self.assertEqual(len(gs.calls),2)

    def test_main_spd_failure_keeps_marker_and_never_requests_token(self):
        v=VECTORS[0];gs=OfflineGS([init_response(v),response(M2=bytes.fromhex(v['M2']),spd=None)])
        account=grandslam.AppleAccount(v['email'],Provider(),gs)
        with tempfile.TemporaryDirectory() as d:
            def device(args,**kw):Path(args[-1]).write_bytes(plistlib.dumps({'udid':'A'*40}))
            provider=MagicMock();provider.get_client_info.return_value={'client_info':'public','user_agent':'public'}
            provider.state.is_provisioned.return_value=True
            with patch.object(Path,'home',return_value=Path(d)),patch.object(run.sys.stdin,'isatty',return_value=True),patch.object(run.subprocess,'run',side_effect=device),patch.object(run,'servers',return_value=[{'url':'https://example.com','kind':2}]),patch.object(run,'NoResyncProvider',return_value=provider),patch('builtins.input',side_effect=['',v['email'],'']),patch.object(run,'password_prompt',return_value=v['password']),patch.object(run,'AppleAccount',return_value=account),patch.object(account,'get_app_token') as token,patch.object(grandslam.os,'urandom',return_value=bytes.fromhex(v['a'])):
                with self.assertRaises(BoundaryError) as raised:run.main()
                token.assert_not_called()
                self.assertIn('substage=spd-input',net.error_summary(raised.exception))
            private=Path(d)/'.mirsa/signcheck'
            self.assertTrue((private/'apple-login-attempted').exists())
            self.assertFalse((private/'session-for-mirsa.plist').exists())
            self.assertEqual(len(gs.calls),2)

    def test_real_srp_passes_verified_K_to_decoder(self):
        v=VECTORS[0];gs=OfflineGS([init_response(v),response(M2=bytes.fromhex(v['M2']),spd=b'synthetic-encrypted')])
        account=grandslam.AppleAccount(v['email'],Provider(),gs)
        with patch.object(grandslam.os,'urandom',return_value=bytes.fromhex(v['a'])),patch.object(grandslam,'decrypt_payload',return_value={'adsid':'synthetic-only'}) as decrypt:
            self.assertEqual(account.login_inner(v['password']).kind,'logged_in')
        decrypt.assert_called_once_with(bytes.fromhex(v['K']),b'synthetic-encrypted')

if __name__=='__main__':unittest.main()
