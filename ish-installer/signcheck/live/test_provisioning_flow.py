"""Full production main through mocked developer provisioning. Offline only.

Frozen SRP/OpenSSL AES-GCM fixtures are independent from production decoding.
Portal fields are hand-authored from public contracts, never captured accounts.
Only HTTPS opener, attestation provider, local device helper and the final
local-signing boundary are mocked. No developer/provisioning helper is replaced.
"""
import base64
import contextlib
import copy
import gzip
from email.message import Message
from datetime import datetime, timedelta
import io
import json
from pathlib import Path
import plistlib
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import urlsplit
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.x509.oid import NameOID
import run
from mirsa_ashell import grandslam, net
from mirsa_ashell.devsession import DeveloperSession, DeveloperError, decode_response
from mirsa_ashell.errors import BoundaryError
from test_apptokens import FIXTURES, et, TOKEN
from test_auth_diagnostics import VECTORS, Provider, Data, init_response
from test_full_push_flow import FullFlow, GS
from test_sms import DEVICE, VALIDATE

PORTAL=json.loads(Path(__file__).with_name('test_provisioning_vectors.json').read_text())
TEAM='A1B2C3D4E5'; BUNDLE='com.alaa.mirsa.signcheck.'+TEAM
class StopAfterProvisioning(Exception):pass

def encode(value,shape):
    if shape.startswith('gzip-'):return gzip.compress(encode(value,shape[5:]),mtime=0)
    if shape=='json':
        def convert(o):
            if isinstance(o,bytes):return base64.b64encode(o).decode()
            raise TypeError()
        return json.dumps(value,default=convert).encode()
    b=plistlib.dumps(value,fmt=plistlib.FMT_BINARY if shape=='binary' else plistlib.FMT_XML)
    if shape=='headerless-plist':return b[b.index(b'<plist'):]
    if shape=='headerless-dict':return b[b.index(b'<dict>'):b.rindex(b'</plist>')].strip()
    return b

class ProvisionFlow(unittest.TestCase):
    def flow(self,shape='xml',failure=None,real_credentials=False,teams=None,reuse=False,key_error=False,content_encoding=None, certificate_case=None, certificate_choices=(),post_sign_failure=None):
        v=VECTORS[0];requests=[];prompts=[];out=io.StringIO();ui=io.StringIO();accounts=[]
        proofs=[0];certs=[];apps=[];keys=[];devices=[];validated=[];info_calls=[];issued=[0]
        home=None;case=self; quota=[False]; choice_answers=iter(certificate_choices)
        class ProviderStub(Provider):
            state=SimpleNamespace(is_provisioned=lambda:True)
            def __init__(self,*a):pass
            def get_client_info(self):return {'client_info':'synthetic-client','user_agent':'synthetic-agent'}
        class Reply:
            def __init__(self,b,status=200,encoding=None):
                self.b=b;self.status=status;self.headers=Message()
                if encoding is not None:self.headers['Content-Encoding']=encoding
            def read(self,n):return self.b[:n]
            def __enter__(self):return self
            def __exit__(self,*a):pass
        def portal_reply(blob):
            encoding = content_encoding if content_encoding is not None else ('gzip' if shape.startswith('gzip-') else None)
            return Reply(blob,encoding=encoding)
        def certificate(csr):
            subject=x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,'Offline fixture')])
            # The CSR/key comes from real main, certificate independently issued
            # locally. No server data, private key or production signer consulted.
            key=run.p.load_private_key((home/'.mirsa/signcheck/signing-key.der').read_bytes())
            keys.append(key)
            return (x509.CertificateBuilder().subject_name(subject).issuer_name(subject)
                    .public_key(csr.public_key()).serial_number(123)
                    .not_valid_before(datetime(2026,1,1)).not_valid_after(datetime(2027,1,1))
                    .sign(key,hashes.SHA256()).public_bytes(serialization.Encoding.DER))
        class Opener:
            def open(self,req,timeout):
                requests.append(req);url=req.full_url
                if url==grandslam.GSA_LOOKUP:
                    return Reply(plistlib.dumps({'urls':{'gsService':GS,'trustedDeviceSecondaryAuth':DEVICE,'validateCode':VALIDATE}}))
                if url==GS:
                    value=plistlib.loads(req.data)['Request']
                    if value['o']=='init':return Reply(plistlib.dumps(init_response(v)))
                    if value['o']=='complete':
                        proofs[0]+=1
                        return Reply(plistlib.dumps({'Response':{'Status':{'ec':0,'au':'trustedDeviceSecondaryAuth' if proofs[0]==1 else ''},'M2':bytes.fromhex(v['M2']),'spd':base64.b64decode(FIXTURES['spd_ciphertext_b64'])}}))
                    case.assertEqual(value['o'],'apptokens')
                    return Reply(plistlib.dumps({'Response':{'Status':{'ec':0},'et':et('headerless-dict')}}))
                if url==DEVICE:return Reply(b'')
                if url==VALIDATE:return Reply(plistlib.dumps({'ec':0}))
                case.assertEqual(urlsplit(url).hostname,'developerservices2.apple.com')
                endpoint=urlsplit(url).path.rsplit('/',1)[1][:-7]
                case.assertTrue(endpoint in PORTAL or endpoint=='revokeDevelopmentCert')
                case.assertEqual(req.get_method(),'POST')
                body=plistlib.loads(req.data)
                case.assertEqual(body['clientId'],'XABBG36SBA')
                case.assertEqual(body['protocolVersion'],'QH65B2')
                case.assertEqual(urlsplit(url).path,'/services/QH65B2/'+('' if endpoint=='listTeams' else 'ios/')+endpoint+'.action')
                for h,value in {
                    'User-agent':'Xcode','Accept':'text/x-xml-plist','Accept-language':'en-us',
                    'X-apple-app-info':'com.apple.gs.xcode.auth',
                    'X-xcode-version':grandslam.XCODE_VERSION,
                    'X-mme-client-info':'synthetic-client',
                    'X-apple-locale':'en_US','X-apple-i-locale':'en_US',
                    'X-apple-i-identity-id':'123','X-apple-gs-token':TOKEN,
                }.items():case.assertEqual(req.get_header(h),value,h)
                if failure and endpoint==failure[0]:
                    response=failure[1]
                    if isinstance(response,BaseException):raise response
                    return portal_reply(response if isinstance(response,bytes) else encode(response,shape))
                value=copy.deepcopy(PORTAL.get(endpoint,{'resultCode':0}))
                if endpoint=='listTeams' and teams is not None:value['teams']=teams
                if endpoint!='listTeams':case.assertEqual(body['teamId'],TEAM)
                if endpoint=='listAllDevelopmentCerts':value['certificates']=copy.deepcopy(certs)
                if endpoint=='revokeDevelopmentCert':
                    case.assertEqual(body['serialNumber'],'BB')
                    if certificate_case=='revoke-error':
                        return portal_reply(encode({'resultCode':7252},shape))
                    certs[:]=[c for c in certs if c.get('serialNumber')!='BB']
                if endpoint=='submitDevelopmentCSR':
                    issued[0]+=1
                    if certificate_case and not quota[0]:
                        quota[0]=True
                        certs.extend([
                            {'serialNumber':'AA','name':'Duplicate','machineName':'Mirsa'},
                            {'serialNumber':'BB','name':'Duplicate','machineName':'SideStore'},
                            {'name':'Missing metadata'},
                        ])
                        return portal_reply(encode({'resultCode':7460},shape))
                    if certificate_case=='second-limit':
                        return portal_reply(encode({'resultCode':7460},shape))
                    case.assertEqual(issued[0],2 if certificate_case else 1)
                    case.assertEqual(body['machineName'],'Mirsa')
                    csr=x509.load_pem_x509_csr(body['csrContent'].encode())
                    case.assertTrue(csr.is_signature_valid)
                    certs.append({'certificateId':'SYNTHETIC-CERT-ID','serialNumber':'7B','machineId':'SYNTHETIC-MACHINE','machineName':'Mirsa','certContent':certificate(csr)})
                if endpoint=='listDevices':value['devices']=copy.deepcopy(devices)
                if endpoint=='addDevice':
                    case.assertEqual(body['DTDK_Platform'],'ios')
                    case.assertEqual(body['deviceNumber'],'0'*40);devices.append(value['device'])
                if endpoint=='listAppIds':value['appIds']=copy.deepcopy(apps)
                if endpoint=='addAppId':
                    case.assertEqual(body['identifier'],BUNDLE);apps.append(value['appId'])
                if endpoint=='downloadTeamProvisioningProfile':
                    case.assertEqual(body['appIdId'],'SYNTHETIC-APP-ID')
                    if shape.removeprefix('gzip-')!='json':value['provisioningProfile']['encodedProfile']=b'SYNTHETIC-PROFILE'
                return portal_reply(encode(value,shape))
        def choose(p):
            prompts.append(p)
            value=next(choice_answers,'')
            if value=='cancel':raise KeyboardInterrupt()
            return value
        def prompt(p):
            prompts.append(p)
            return '' if p.kind=='choice' else FullFlow().code_prompt(p,ui)
        real_account=run.AppleAccount
        def account(*a):
            value=real_account(*a);accounts.append(value);return value
        def validate(profile,cert,udid,team,bundle):
            validated.append((profile,cert,udid,team,bundle))
            self.assertEqual(profile,b'SYNTHETIC-PROFILE')
            self.assertEqual(udid,'0'*40);self.assertEqual(team,TEAM);self.assertEqual(bundle,BUNDLE)
            key=run.p.load_private_key((home/'.mirsa/signcheck/signing-key.der').read_bytes())
            self.assertEqual(run.p._cert_public_key_bytes(cert),key.public_key().public_bytes(serialization.Encoding.DER,serialization.PublicFormat.SubjectPublicKeyInfo))
            if post_sign_failure is None:raise StopAfterProvisioning()
        real_device_command=run.device_command
        with tempfile.TemporaryDirectory(prefix='offline-provision-main-') as d,contextlib.ExitStack() as stack:
            home=Path(d)
            if reuse:
                private=home/'.mirsa/signcheck';private.mkdir(parents=True,mode=0o700)
                key=run.p.generate_private_key();run.private_write(private/'signing-key.der',run.p.private_key_to_der(key))
                csr=x509.load_pem_x509_csr(run.p.build_csr(key))
                certs.append({'certificateId':'SYNTHETIC-CERT-ID','serialNumber':'7B','machineId':'SYNTHETIC-MACHINE','machineName':'Mirsa','certContent':certificate(csr)})
            def child(args):
                info_calls.append(args[1])
                if args[1]=='--install-test' and post_sign_failure is not None:
                    import subprocess
                    with patch.object(run.subprocess,'run',side_effect=subprocess.CalledProcessError(1,args,stderr=post_sign_failure)):
                        return real_device_command(args)
                case.assertEqual(args[1],'--test-info')
                Path(args[2]).write_bytes(plistlib.dumps({'udid':'0'*40}))
            patches=[
                (run.Path,'home',lambda:home),(run.sys.stdin,'isatty',lambda:True),
                (run,'servers',lambda:[{'kind':2,'url':'https://synthetic.invalid'}]),
                (run,'NoResyncProvider',ProviderStub),(run,'device_command',child),
                (run,'password_prompt',prompt),(run,'choice_prompt',choose),(run,'AppleAccount',account),
                (net,'tls_context',lambda _:None),(net,'build_opener',lambda *a:Opener()),
                (grandslam.os,'urandom',lambda n:bytes.fromhex(v['a']) if n==256 else b'x'*n),
                (run.sign,'validate_profile',validate)]
            if post_sign_failure is not None:
                patches.append((run.sign,'sign_ipa',lambda *a,**kw:(home/'synthetic-signed.ipa',{'bundle_id':BUNDLE,'verified':True})))
                patches.append((run.sign,'verify_signed_ipa',lambda *a,**kw:{'verified':True}))
            if not real_credentials:patches.append((run,'credential_form',lambda:(v['email'],v['password'])))
            if key_error:patches.append((run.p,'generate_private_key',lambda:(_ for _ in ()).throw(PermissionError('PRIVATE-FILE-PATH'))))
            for obj,name,value in patches:stack.enter_context(patch.object(obj,name,value))
            stack.enter_context(patch('builtins.input',side_effect=AssertionError('No extra pause')))
            stack.enter_context(contextlib.redirect_stdout(out))
            try:run.main()
            except BaseException as exc:error=exc
            else:self.fail('Synthetic stop expected')
            marker=home/'.mirsa/signcheck/apple-login-attempted';saved=marker.read_bytes()
            self.assertEqual(saved,b'One approved local sign-in attempt consumed. Do not retry without new approval.\n')
            self.assertEqual((home/'.mirsa/signcheck/session-for-mirsa.plist').exists(),post_sign_failure is not None)
            count=len(requests)
            with self.assertRaises(BoundaryError):run.main()
            self.assertEqual(len(requests),count);self.assertEqual(marker.read_bytes(),saved)
        self.assertEqual(info_calls,['--test-info']+(['--install-test']if post_sign_failure is not None else [])+['--test-info'])
        self.assertEqual(len(accounts),1);self.assertIsNone(accounts[0].spd);self.assertIsNone(accounts[0]._password)
        self.assertEqual(proofs[0],2)
        text=out.getvalue()+net.error_summary(error)
        for secret in (TOKEN,'SYNTHETIC-IDMS-NO-PRINT',v['email'],v['password'],'123456','PRIVATE-TEAM','PRIVATE-PROFILE','PRIVATE-FILE-PATH','PRIVATE-REJECTED'):
            self.assertNotIn(secret,text)
        self.assertFalse(any('\u0600'<=c<='\u06ff' for c in text))
        return error,requests,prompts,validated

    def test_full_production_main_all_portal_response_shapes_through_profile(self):
        for shape in ('xml','headerless-plist','headerless-dict','binary','json'):
            with self.subTest(shape=shape):
                error,requests,prompts,validated=self.flow(shape)
                self.assertIsInstance(error,StopAfterProvisioning);self.assertEqual(len(validated),1)
                self.assertEqual(len(prompts),2)
                self.assertEqual(len([r for r in requests if 'submitDevelopmentCSR.action' in r.full_url]),1)
                self.assertFalse(any('revoke' in r.full_url for r in requests))

    def test_existing_matching_certificate_reused_without_csr(self):
        error,requests,_,validated=self.flow(reuse=True)
        self.assertIsInstance(error,StopAfterProvisioning);self.assertEqual(len(validated),1)
        self.assertFalse(any('submitDevelopmentCSR' in r.full_url for r in requests))

    def test_real_main_each_portal_operation_rejection_has_safe_code_and_no_retry(self):
        for endpoint,operation in (
            ('listTeams','list-teams'),('listAllDevelopmentCerts','list-certificates'),
            ('submitDevelopmentCSR','submit-csr'),('listDevices','list-devices'),
            ('addDevice','add-device'),('listAppIds','list-appids'),('addAppId','add-appid'),
            ('downloadTeamProvisioningProfile','download-profile')):
            with self.subTest(endpoint=endpoint):
                error,requests,_,validated=self.flow(failure=(endpoint,PORTAL['errors'][0]))
                summary=net.error_summary(error)
                if endpoint=='submitDevelopmentCSR':
                    self.assertIsInstance(error,BoundaryError)
                    self.assertFalse(any('revoke' in r.full_url for r in requests))
                    continue
                self.assertIsInstance(error,DeveloperError)
                self.assertIn('stage=developer-provisioning substage=developer-response-status',summary)
                self.assertIn('developer_code=7460',summary);self.assertIn('local_class=DeveloperError',summary)
                self.assertIn('operation=developer-'+operation,summary);self.assertIn('HTTP=200',summary)
                self.assertNotIn('clientId=',summary);self.assertEqual(validated,[])
                self.assertEqual(len([r for r in requests if endpoint+'.action' in r.full_url]),1)

    def test_real_main_developer_http_errors_stop_no_retry_and_redact(self):
        for status in (401,403,429,500):
            bad=HTTPError('https://developerservices2.apple.com/PRIVATE?token=SECRET',status,'PRIVATE-REJECTED',{},io.BytesIO(b'SECRET'))
            error,requests,_,_=self.flow(failure=('listTeams',bad))
            summary=net.error_summary(error)
            self.assertIn('HTTP='+str(status),summary);self.assertIn('substage=developer-list-teams',summary)
            self.assertNotIn('SECRET',summary);self.assertNotIn('PRIVATE',summary)
            self.assertEqual(len([r for r in requests if 'listTeams.action' in r.full_url]),1)

    def test_real_main_ambiguous_teams_and_bad_bundle_never_sign_or_select_silently(self):
        cases=[([], 'developer-select-team'),([PORTAL['listTeams']['teams'][0]]*2,'developer-select-team'),
               ([dict(PORTAL['listTeams']['teams'][0],teamId='PRIVATE-INVALID-ID')],'developer-bundle')]
        for teams,substage in cases:
            error,requests,_,validated=self.flow(teams=teams)
            self.assertIsInstance(error,BoundaryError);self.assertEqual(validated,[])
            self.assertIn('substage='+substage,net.error_summary(error))
            self.assertIn('local_class=BoundaryError',net.error_summary(error))
            self.assertFalse(any('Development' in r.full_url for r in requests))

    def test_real_main_key_file_failures_have_safe_class(self):
        error,*_=self.flow(key_error=True)
        self.assertIn('substage=developer-key',net.error_summary(error))
        self.assertIn('local_class=PermissionError',net.error_summary(error))

    def test_real_main_malformed_response_parse_type_and_missing_code(self):
        for blob,stage in [(b'<dict>','parse'),(b'[]','parse'),(b'{}','status'),
                           (b'{"resultCode":true}','status'),(b'{"resultCode":NaN}','parse')]:
            error,*_=self.flow(failure=('listTeams',blob))
            summary=net.error_summary(error)
            self.assertIn('substage=developer-response-'+stage,summary)
            self.assertIn('operation=developer-list-teams',summary);self.assertIn('HTTP=200',summary)

class DeveloperContracts(unittest.TestCase):
    def test_response_shapes_independent_fixture(self):
        value={'resultCode':0,'teams':[{'teamId':TEAM}]}
        for shape in ('xml','headerless-plist','headerless-dict','binary','json'):
            self.assertEqual(decode_response(encode(value,shape)),value)

    def test_old_decoder_reproduces_failure_on_headerless_and_json(self):
        value=PORTAL['listTeams']
        for shape in ('headerless-dict','json'):
            with self.assertRaises(plistlib.InvalidFileException):plistlib.loads(encode(value,shape))
            self.assertEqual(decode_response(encode(value,shape)),value)

    def test_parser_rejects_entities_non_dict_oversize_empty_bad_encoding(self):
        for b in (b'',b'x'*(4*1024*1024+1),b'[]',b'null',b'{"resultCode":NaN}',b'<!DOCTYPE plist [<!ENTITY x "SECRET">]><plist><dict/></plist>',b'\xff'):
            with self.assertRaises(Exception):decode_response(b)

    def test_headers_match_reference_and_numeric_routing_is_text(self):
        class Numeric(Data):
            def get_rinfo(self):return 17106176
        session=DeveloperSession(lambda:Numeric(),'synthetic-token',123)
        session.client_info='synthetic-client';h=session.headers()
        self.assertEqual(h['X-Apple-I-MD-RINFO'],'17106176');self.assertEqual(h['X-Apple-I-Identity-Id'],'123')
        self.assertEqual(h['User-Agent'],'Xcode');self.assertEqual(h['X-MMe-Client-Info'],'synthetic-client')
        self.assertEqual(h['X-Xcode-Version'],grandslam.XCODE_VERSION)
        self.assertTrue(all(isinstance(v,str) for v in h.values()))

    def test_invalid_header_fails_before_mock_transport(self):
        for bad in ('secret\r\nInjected: secret',object(),True):
            session=DeveloperSession(lambda:Data(),bad,'123')
            with patch.object(net,'request') as transport:
                with self.assertRaises(BoundaryError) as caught:
                    with net.diagnostic_stage('developer-provisioning'):session.get('listTeams',ios=False)
                transport.assert_not_called()
            summary=net.error_summary(caught.exception)
            self.assertIn('substage=developer-headers',summary);self.assertNotIn('secret',summary)

    def test_developer_code_status_normalization_and_upstream_message_not_retained(self):
        for code in (7460,'7460'):
            error=DeveloperError(code,'PRIVATE-ACCOUNT-DETAIL')
            self.assertEqual(error.developer_code,7460)
            self.assertNotIn('PRIVATE',str(error))
        for code in (True,{},'PRIVATE',2**40):
            self.assertIsNone(DeveloperError(code).developer_code)

if __name__=='__main__':unittest.main()

class PostSignatureInstallRegression(unittest.TestCase):
    def test_full_main_physical_generic_failure_and_safe_native_status(self):
        from mirsa_ashell.install_diagnostics import InstallError
        for stderr,stage in [('private device error hidden','install-helper'),('MIRSA_INSTALL_V1 substage=install-status class=DeviceInstallError protocol=ApplicationVerificationFailed','install-status')]:
            error,requests,_,_=ProvisionFlow().flow(post_sign_failure=stderr)
            self.assertIsInstance(error,InstallError);self.assertEqual(error.substage,stage)
            self.assertNotIn('private device',net.error_summary(error))
            self.assertEqual(len([r for r in requests if 'submitDevelopmentCSR.action' in r.full_url]),1)
