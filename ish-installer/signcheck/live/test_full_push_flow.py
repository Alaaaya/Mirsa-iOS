"""Full installed main, SRP, real HTTPS wrapper and real code UI, all offline.

Fixtures are synthetic. No Apple/device/provisioning calls, existing state or
credentials. The HTTPS opener is replaced below the production request layer.
"""
import asyncio
import ast
import contextlib
import io
import json
import plistlib
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from urllib.error import HTTPError
from prompt_toolkit.input.defaults import create_pipe_input
from prompt_toolkit.output.vt100 import Vt100_Output
from prompt_toolkit.data_structures import Size
import run
import mirsa_tui
from mirsa_ashell import grandslam, net
from mirsa_ashell.errors import AppleStatusError, BoundaryError
from test_auth_diagnostics import VECTORS, Provider, init_response
from test_sms import DEVICE, VALIDATE

GS='https://gsa.apple.com/grandslam/GsService2'

class StopAfterLogin(Exception):pass

class FullFlow(unittest.TestCase):
    def code_prompt(self,p,raw):
        # Do not bypass the production code form. Show it and wait for
        # explicit synthetic typing, then Enter on the Verify button.
        output=Vt100_Output(raw,lambda:Size(28,80),term='xterm-256color',enable_cpr=False)
        with create_pipe_input() as pipe:
            form=mirsa_tui.code_form(p,input=pipe,output=output)
            async def type_code():
                await asyncio.sleep(.025)
                self.assertFalse(form.app.is_done)
                self.assertEqual(form.buffers[0].text,'')
                self.assertTrue(form.app.renderer.last_rendered_screen)
                pipe.send_text('123456\t\r')
            form.app.pre_run_callables.append(lambda:form.app.create_background_task(type_code()))
            result=form.run()
            self.assertTrue(all(not b.text for b in form.buffers))
            return result[0]

    def flow(self, body, status=200, reject=None):
        v=VECTORS[0];requests=[];screens=[];raw=io.StringIO();out=io.StringIO();proofs=[0]
        class ProviderStub(Provider):
            state=SimpleNamespace(is_provisioned=lambda:True)
            def __init__(self,*args):pass
            def get_client_info(self):return {'client_info':'synthetic-client','user_agent':'synthetic-agent'}
        class Reply:
            def __init__(self,b,status=200):self.b=b;self.status=status
            def read(self,size):return self.b[:size]
            def __enter__(self):return self
            def __exit__(self,*args):pass
        class Opener:
            def open(self,req,timeout):
                requests.append(req)
                if req.full_url==grandslam.GSA_LOOKUP:
                    return Reply(plistlib.dumps({'urls':{'gsService':GS,'trustedDeviceSecondaryAuth':DEVICE,'validateCode':VALIDATE}}))
                if req.full_url==GS:
                    value=plistlib.loads(req.data)['Request']
                    if value['o']=='init':return Reply(plistlib.dumps(init_response(v)))
                    if value['o']=='complete':
                        proofs[0]+=1
                        fields={'ec':0,'au':'trustedDeviceSecondaryAuth' if proofs[0]==1 else ''}
                        return Reply(plistlib.dumps({'Response':{'Status':fields,'M2':bytes.fromhex(v['M2']),'spd':b'synthetic'}}))
                    raise AssertionError('Unexpected SRP operation')
                if req.full_url==DEVICE:
                    if reject:raise reject
                    return Reply(body,status)
                if req.full_url==VALIDATE:return Reply(plistlib.dumps({'ec':0}))
                raise AssertionError('Unexpected URL')
        def prompt(p):
            screens.append(p)
            if p.kind=='choice':return ''
            return self.code_prompt(p,raw)
        with tempfile.TemporaryDirectory(prefix='synthetic-main-') as d,contextlib.ExitStack() as stack:
            def child(args):
                self.assertEqual(args[1],'--test-info')
                Path(args[2]).write_bytes(plistlib.dumps({'udid':'0'*40}))
            for obj,name,value in [
                (run.Path,'home',lambda:Path(d)),(run.sys.stdin,'isatty',lambda:True),
                (run,'servers',lambda:[{'kind':2,'url':'https://synthetic.invalid'}]),
                (run,'NoResyncProvider',ProviderStub),(run,'device_command',child),
                (run,'credential_form',lambda:(v['email'],v['password'])),
                (run,'password_prompt',prompt),(net,'tls_context',lambda _:None),
                (net,'build_opener',lambda *args:Opener()),
                (grandslam.os,'urandom',lambda n:bytes.fromhex(v['a']) if n==256 else b'x'*n),
                (grandslam,'decrypt_payload',lambda *args:{'adsid':'123','GsIdmsToken':'synthetic'}),
            ]:stack.enter_context(patch.object(obj,name,value))
            stack.enter_context(patch('builtins.input',return_value=''))
            stack.enter_context(patch.object(grandslam.AppleAccount,'get_app_token',side_effect=StopAfterLogin))
            stack.enter_context(contextlib.redirect_stdout(out))
            try:run.main()
            except BaseException as exc:error=exc
            else:self.fail('Expected synthetic stop')
            marker=Path(d)/'.mirsa/signcheck/apple-login-attempted'
            self.assertTrue(marker.exists())
            self.assertEqual(marker.read_bytes(),b'One approved local sign-in attempt consumed. Do not retry without new approval.\n')
        self.assertNotIn('123456',raw.getvalue())
        self.assertNotIn('synthetic@example',out.getvalue())
        self.assertFalse(any('\u0600'<=c<='\u06ff' or '\ufe70'<=c<='\ufeff' for c in out.getvalue()))
        self.assertEqual(len([r for r in requests if r.full_url==DEVICE]),1)
        return error,screens,requests,raw.getvalue()

    def test_full_main_all_success_shapes_show_real_code_form_and_wait_for_typing(self):
        bodies=[b'',b'opaque',b'<ui><pinView/><alert><message>SECRET</message></alert></ui>',
                plistlib.dumps({}),plistlib.dumps({'result':'ok'}),
                b'<ui>'+b' '*65536+b'</ui>',b'x'*(4*1024*1024)]
        for status in (200,204,299):
            for body in bodies:
                with self.subTest(status=status,length=len(body)):
                    error,screens,requests,raw=self.flow(body,status)
                    self.assertIsInstance(error,StopAfterLogin)
                    self.assertEqual(len(screens),2);self.assertEqual(screens[1].kind,'code')
                    self.assertIn('Push requested',screens[1].message)
                    self.assertIn('Verify',raw);self.assertIn('Push again',raw)
                    self.assertIn('Send SMS',raw);self.assertNotIn('SECRET',raw)
                    self.assertEqual(len([r for r in requests if r.full_url==GS]),4)
                    self.assertEqual(len([r for r in requests if r.full_url==VALIDATE]),1)

    def test_full_main_real_account_rejections_remain_fatal_without_retry(self):
        cases=[(200,plistlib.dumps({'ec':-22406,'em':'SECRET'}),None),
               (200,json.dumps({'ec':-22406,'padding':'x'*66000}).encode(),None)]
        for status in (401,403,429):
            cases.append((status,b'',HTTPError(DEVICE,status,'SECRET',{},io.BytesIO(b''))))
        for status,body,reject in cases:
            error,screens,requests,raw=self.flow(body,status,reject)
            self.assertIsInstance(error,(AppleStatusError,HTTPError))
            self.assertEqual(len(screens),1)
            self.assertEqual(len([r for r in requests if r.full_url==GS]),2)
            self.assertFalse(raw)

    def test_source_labels_are_english_and_bidi_is_never_imported(self):
        root=Path(__file__).parent
        for name in ('mirsa_tui.py','mirsa_progress.py'):
            tree=ast.parse((root/name).read_text())
            for n in ast.walk(tree):
                if isinstance(n,(ast.Import,ast.ImportFrom)):
                    self.assertNotIn('arabic_reshaper',ast.dump(n));self.assertNotIn('bidi',ast.dump(n))
        tree=ast.parse((root/'run.py').read_text())
        for n in ast.walk(tree):
            if isinstance(n,ast.Call) and isinstance(n.func,ast.Name) and n.func.id in ('progress','Prompt','SystemExit'):
                for x in n.args:
                    if isinstance(x,ast.Constant) and isinstance(x.value,str):
                        self.assertFalse(any('\u0600'<=c<='\u06ff' for c in x.value),x.value)

    def test_native_success_translated_and_user_value_not_reshaped(self):
        out=io.StringIO()
        native='\n'.join(run._DEVICE_PROGRESS)+'\nالجهاز  علاء iPhone\nUNKNOWN-SECRET'
        with patch.object(run.subprocess,'run',return_value=SimpleNamespace(stdout=native)),patch('sys.stdout',out):
            run.device_command(['synthetic'])
        self.assertIn('\nDevice\nعلاء iPhone\n',out.getvalue())
        for label in run._DEVICE_PROGRESS:self.assertNotIn(label,out.getvalue())
        self.assertNotIn('UNKNOWN-SECRET',out.getvalue())

if __name__=='__main__':unittest.main()
