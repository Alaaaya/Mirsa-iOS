"""Synthetic full auth/2FA/token regression, offline below real HTTPS wrapper.

Frozen GCM bytes come from system OpenSSL EVP, not production AESGCM.
SPD uses independent system openssl enc. No live account/device/service calls.
"""
import ast
import sys
import base64
import contextlib
from datetime import datetime, timezone
import hashlib
import hmac
import io
import json
from pathlib import Path
import plistlib
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

import run
from mirsa_ashell import grandslam, net
from mirsa_ashell.errors import BoundaryError, AppleStatusError
from test_auth_diagnostics import VECTORS, Provider, init_response
from test_full_push_flow import FullFlow, GS
from test_sms import DEVICE, VALIDATE

FIXTURES=json.loads(Path(__file__).with_name('test_apptokens_vectors.json').read_text())
SK=bytes.fromhex(FIXTURES['sk_hex']);APP='com.apple.gs.xcode.auth'
TOKEN='SYNTHETIC-TOKEN-DO-NOT-PRINT'
def et(name):return base64.b64decode(FIXTURES['cases'][name]['et_b64'])
def raw(name):return base64.b64decode(FIXTURES['cases'][name]['plaintext_b64'])
class StopBeforeProvisioning(Exception):pass

class TokenFlow(unittest.TestCase):
    def flow(self, name='headerless-dict', outer='xml', twofa=True, reject=None, blob=None, real_credentials=False):
        v=VECTORS[0];requests=[];prompts=[];ui=io.StringIO();out=io.StringIO();proofs=[0];tokens=[];accounts=[]
        class ProviderStub(Provider):
            state=SimpleNamespace(is_provisioned=lambda:True)
            def __init__(self,*args):pass
            def get_client_info(self):return {'client_info':'synthetic-client','user_agent':'synthetic-agent'}
        class Reply:
            def __init__(self,b,status=200):self.b=b;self.status=status
            def read(self,n):return self.b[:n]
            def __enter__(self):return self
            def __exit__(self,*args):pass
        def envelope(value,shape):
            b=plistlib.dumps(value)
            if shape=='xml':return b
            if shape=='headerless-plist':return b[b.index(b'<plist'):]
            if shape=='headerless-dict':return b[b.index(b'<dict>'):b.rindex(b'</plist>')].strip()
            if shape=='binary':return plistlib.dumps(value,fmt=plistlib.FMT_BINARY)
            raise AssertionError('Fixture shape')
        case=self
        class Opener:
            def open(self,req,timeout):
                requests.append(req)
                if req.full_url==grandslam.GSA_LOOKUP:
                    return Reply(plistlib.dumps({'urls':{'gsService':GS,'trustedDeviceSecondaryAuth':DEVICE,'validateCode':VALIDATE}}))
                if req.full_url==GS:
                    value=plistlib.loads(req.data)['Request'];op=value['o']
                    case.assertEqual(req.get_method(),'POST')
                    if op=='init':return Reply(plistlib.dumps(init_response(v)))
                    if op=='complete':
                        proofs[0]+=1
                        return Reply(plistlib.dumps({'Response':{'Status':{'ec':0,'au':'trustedDeviceSecondaryAuth' if twofa and proofs[0]==1 else ''},'M2':bytes.fromhex(v['M2']),'spd':base64.b64decode(FIXTURES['spd_ciphertext_b64'])}}))
                    case.assertEqual(op,'apptokens');case.assertEqual(value['app'],[APP])
                    case.assertEqual(value['u'],'123');case.assertEqual(value['t'],'SYNTHETIC-IDMS-NO-PRINT')
                    case.assertEqual(value['c'],b'synthetic-continuation')
                    case.assertEqual(value['checksum'],hmac.digest(SK,b'apptokens123'+APP.encode(),'sha256'))
                    if reject:raise reject
                    if blob is not None:return Reply(blob)
                    return Reply(envelope({'Response':{'Status':{'ec':0},'et':et(name)}},outer))
                if req.full_url==DEVICE:return Reply(b'')
                if req.full_url==VALIDATE:
                    case.assertEqual(req.get_header('Security-code'),'123456')
                    return Reply(plistlib.dumps({'ec':0}))
                raise AssertionError('Unexpected URL')
        def prompt(p):
            prompts.append(p)
            if p.kind=='choice':return ''
            return FullFlow().code_prompt(p,ui)
        def developer(headers,token,adsid):
            tokens.append(token);self.assertEqual(token,TOKEN);self.assertEqual(adsid,'123')
            raise StopBeforeProvisioning()
        original_account=run.AppleAccount
        def account(*args):
            value=original_account(*args);accounts.append(value);return value
        with tempfile.TemporaryDirectory(prefix='synthetic-token-main-') as d,contextlib.ExitStack() as stack:
            home=Path(d)
            def child(args):
                self.assertEqual(args[1],'--test-info')
                Path(args[2]).write_bytes(plistlib.dumps({'udid':'0'*40}))
            patches=[
                (run.Path,'home',lambda:home),(run.sys.stdin,'isatty',lambda:True),
                (run,'servers',lambda:[{'kind':2,'url':'https://synthetic.invalid'}]),
                (run,'NoResyncProvider',ProviderStub),(run,'device_command',child),
                (run,'password_prompt',prompt),(net,'tls_context',lambda _:None),
                (net,'build_opener',lambda *args:Opener()),
                (grandslam.os,'urandom',lambda n:bytes.fromhex(v['a']) if n==256 else b'x'*n),
                (run,'DeveloperSession',developer),(run,'AppleAccount',account),
            ]
            if not real_credentials:patches.append((run,'credential_form',lambda:(v['email'],v['password'])))
            for obj,key,value in patches:stack.enter_context(patch.object(obj,key,value))
            pause=stack.enter_context(patch('builtins.input',side_effect=AssertionError('No extra disclosure pause')))
            stack.enter_context(contextlib.redirect_stdout(out))
            try:run.main()
            except BaseException as exc:error=exc
            else:self.fail('Expected synthetic stop')
            pause.assert_not_called()
            marker=home/'.mirsa/signcheck/apple-login-attempted'
            self.assertEqual(marker.read_bytes(),b'One approved local sign-in attempt consumed. Do not retry without new approval.\n')
            self.assertFalse((home/'.mirsa/signcheck/session-for-mirsa.plist').exists())
            self.assertFalse((home/'.mirsa/signcheck/signing-key.der').exists())
            saved=marker.read_bytes()
            # A second invocation must stop before catalog/account/token calls.
            count=len(requests)
            with self.assertRaises(BoundaryError):run.main()
            self.assertEqual(len(requests),count);self.assertEqual(marker.read_bytes(),saved)
        self.assertEqual(len(accounts),1);self.assertIsNone(accounts[0].spd);self.assertIsNone(accounts[0]._password)
        self.assertEqual(len([r for r in requests if r.data and plistlib.loads(r.data)['Request']['o']=='apptokens']),1)
        self.assertEqual(proofs[0],2 if twofa else 1)
        self.assertEqual(len([r for r in requests if r.full_url==DEVICE]),int(twofa))
        self.assertEqual(len([r for r in requests if r.full_url==VALIDATE]),int(twofa))
        text=out.getvalue()
        self.assertIn('This service sees your IP and device attestation,',text)
        self.assertNotIn('Press Enter',text)
        for secret in (TOKEN,'SYNTHETIC-IDMS-NO-PRINT',v['email'],v['password'],'123456'):
            self.assertNotIn(secret,text)
        self.assertNotIn('123456',ui.getvalue())
        self.assertFalse(any('\u0600'<=c<='\u06ff' for c in text))
        return error,tokens,requests,prompts,ui.getvalue()

    def test_real_main_srp_2fa_decrypt_and_apptokens_all_supported_plaintexts(self):
        for name in ('xml','headerless-plist','headerless-dict','binary','json','xml-date','binary-date','json-date','status200'):
            with self.subTest(name=name):
                error,tokens,requests,prompts,screen=self.flow(name)
                self.assertIsInstance(error,StopBeforeProvisioning)
                self.assertEqual(tokens,[TOKEN]);self.assertEqual(len(prompts),2)
                self.assertIn('Verify',screen)

    def test_real_main_apptokens_response_headerless_and_binary_envelopes(self):
        for outer in ('xml','headerless-plist','headerless-dict','binary'):
            with self.subTest(outer=outer):
                error,tokens,*_=self.flow(outer=outer)
                self.assertIsInstance(error,StopBeforeProvisioning);self.assertEqual(tokens,[TOKEN])

    def test_real_main_no_challenge_protocol_path_is_preserved_offline_not_device_claim(self):
        error,tokens,*_=self.flow(twofa=False)
        self.assertIsInstance(error,StopBeforeProvisioning);self.assertEqual(tokens,[TOKEN])

    def test_real_main_bad_decrypted_shapes_fail_closed_without_retry_or_provisioning(self):
        for name,stage in [('empty','parse'),('base64','parse'),('list','parse'),('json-nan','parse'),('missing-token','fields'),('token-wrong-type','fields'),('status403','fields'),('statusbool','fields'),('malformed','parse'),('entity','parse')]:
            with self.subTest(name=name):
                error,tokens,*_=self.flow(name)
                self.assertIsInstance(error,BoundaryError);self.assertEqual(tokens,[])
                summary=net.error_summary(error)
                self.assertIn('stage=apple-account-token substage=apptokens-'+stage,summary)
                self.assertNotIn(TOKEN,summary);self.assertNotIn('SYNTHETIC',summary)

    def test_real_main_bad_outer_formats_and_base64_et_never_trigger_guessing(self):
        for blob in (b'',b'not a plist',base64.b64encode(raw('xml')),b'{"Response":{"Status":{"ec":0},"et":"YmFk"}}',b'{"Response":{"Status":{"ec":0},"et":null}}'):
            error,tokens,*_=self.flow(blob=blob)
            self.assertIsInstance(error,BoundaryError);self.assertEqual(tokens,[])
            self.assertIn('substage=apptokens-',net.error_summary(error))

    def test_real_main_account_errors_stop_once(self):
        for blob in (plistlib.dumps({'Response':{'Status':{'ec':-22406,'em':TOKEN}}}),b'{"Response":{"Status":{"ec":-22406,"em":"SYNTHETIC"}}}'):
            error,tokens,*_=self.flow(blob=blob)
            self.assertIsInstance(error,AppleStatusError);self.assertEqual(tokens,[])
            self.assertIn('ec=-22406 em=[redacted]',net.error_summary(error))
        for status in (401,403,429):
            error,tokens,*_=self.flow(reject=HTTPError(GS,status,TOKEN,{},io.BytesIO(b'')))
            self.assertIsInstance(error,BoundaryError);self.assertEqual(tokens,[])
            self.assertIn('HTTP='+str(status),net.error_summary(error))

class DecoderTests(unittest.TestCase):
    def test_independent_frozen_gcm_vectors_decrypt_byte_exactly(self):
        for name in FIXTURES['cases']:
            self.assertEqual(grandslam.decrypt_gcm(et(name),SK),raw(name))
            self.assertEqual(hashlib.sha256(raw(name)).hexdigest(),FIXTURES['cases'][name]['plaintext_sha256'])

    def test_old_auto_plist_sniffer_reproduces_invalidfile(self):
        for name in ('headerless-dict','json'):
            with self.assertRaises(plistlib.InvalidFileException):plistlib.loads(raw(name))
            value=grandslam.parse_app_token_dictionary(raw(name))
            self.assertEqual(value['t'][APP]['token'],TOKEN)
            self.assertNotIn('status-code',value)

    def test_binary_xml_dates_and_json_date_metadata(self):
        expected=int(datetime(2030,1,2,3,4,5,tzinfo=timezone.utc).timestamp())
        for name in ('xml-date','binary-date','json-date'):
            value=grandslam.parse_app_token_dictionary(raw(name))['t'][APP]
            self.assertEqual(grandslam._token_time(value['expiry'],date=True),expected)
        for value in (None,{},[],True,float('nan'),float('inf'),'invalid',-1,2**64):
            self.assertEqual(grandslam._token_time(value),0)

    def test_encrypted_input_bounds_version_and_invalid_tag(self):
        from cryptography.exceptions import InvalidTag
        for value in (None,'base64',b'',b'x'*35,b'XYZ'+b'x'*(1024*1024+33)):
            with self.assertRaises(BoundaryError):grandslam.decrypt_gcm(value,SK)
        for key in (None,b'bad','k'*32):
            with self.assertRaises(BoundaryError):grandslam.decrypt_gcm(et('xml'),key)
        for position in (3,19,-1):
            bad=bytearray(et('xml'));bad[position]^=1
            with self.assertRaises(InvalidTag):grandslam.decrypt_gcm(bad,SK)

    def test_dictionary_bounds_entities_invalid_utf8_and_nonfinite(self):
        for blob in (None,'not bytes',b'',b'x'*(1024*1024+1),b'\xff',b'{"x":Infinity}',b'[]',b'<plist><string>SYNTHETIC</string></plist>',raw('entity')):
            with self.assertRaises(BoundaryError):grandslam.parse_app_token_dictionary(blob)

    def test_safe_diagnostics_never_reflect_secret_messages_or_classes(self):
        for name,stage in (('malformed','apptokens-parse'),('empty','apptokens-parse')):
            try:
                with net.diagnostic_stage('apple-account-token'),net.diagnostic_substage(stage):
                    grandslam.parse_app_token_dictionary(raw(name))
            except Exception as exc:
                text=net.error_summary(exc)
                self.assertIn('local=apptokens-invalid-payload',text)
                self.assertNotIn('SYNTHETIC',text);self.assertNotIn(TOKEN,text)
        from cryptography.exceptions import InvalidTag
        try:
            with net.diagnostic_stage('apple-account-token'),net.diagnostic_substage('apptokens-decrypt'):
                raise InvalidTag(TOKEN)
        except InvalidTag as exc:
            self.assertIn('local_class=InvalidTag',net.error_summary(exc))
            self.assertNotIn(TOKEN,net.error_summary(exc))

    def test_working_srp_and_2fa_ast_frozen_to_physical_success_build(self):
        # Frozen AST hashes from immutable 4927c49a production source, not
        # implementation-dependent runtime mocks. Token parser alone changes.
        expected=json.loads(Path(__file__).with_name('test_apptokens_auth_pins.json').read_text())
        expected=expected["3.9" if sys.version_info[:2] == (3,9) else "3.12"]
        modules={'grandslam':ast.parse(Path(grandslam.__file__).read_text()),'run':ast.parse(Path(run.__file__).read_text())}
        for path,sha in expected.items():
            module,*names=path.split('.');node=modules[module]
            for name in names:node=next(x for x in node.body if isinstance(x,(ast.FunctionDef,ast.ClassDef)) and x.name==name)
            self.assertEqual(hashlib.sha256(ast.dump(node,include_attributes=False).encode()).hexdigest(),sha,path)

if __name__=='__main__':unittest.main()
