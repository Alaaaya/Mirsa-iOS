"""Offline actual-artifact and pre-native startup coverage. Never uses real transport."""
import contextlib,io,json,os,plistlib,subprocess,tempfile,unittest,zipfile
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import patch
import run_setup as s
from mirsa_ashell import installer_report as reporter
from mirsa_ashell.net import error_summary

class StartupDiagnostics(unittest.TestCase):
 def args(self):
  return NS(setup_ipa=s.r.ROOT/'Mirsa-Setup.ipa',setup_ipa_sha256=s.EXPECTED_SETUP_SHA256,
            setup_metadata=s.r.ROOT/'setup-source-376f723.json',approved_attempt='approved-once-synthetic-startup')
 def test_actual_reviewed_artifact_and_all_pins(self):
  a=self.args();self.assertEqual(s.artifact(a.setup_ipa,a.setup_ipa_sha256,a.setup_metadata),a.setup_ipa)
  for pin in json.loads((s.r.ROOT/'vendor-pins.json').read_text())['files']:
   self.assertEqual(s.hashlib.sha256((s.r.ROOT/pin['path']).read_bytes()).hexdigest(),pin['sha256'])
 def test_actual_artifact_synthetic_home_reaches_adapter_no_auth(self):
  with tempfile.TemporaryDirectory() as d,patch.object(s.Path,'home',return_value=Path(d)),patch.object(s.sys.stdin,'isatty',return_value=True),patch.object(s.r.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['synthetic'],stderr='MIRSA_INSTALL_V1 substage=install-proxy-checkin class=MissingService protocol=none\nsecret@example.invalid')),patch.object(s.r,'credential_form') as cred:
   with self.assertRaises(s.r.InstallError) as e:s.main(self.args())
   self.assertIn('stage=device-connection substage=install-proxy-checkin local_class=MissingService',error_summary(e.exception))
   cred.assert_not_called();self.assertFalse((Path(d)/'.mirsa/signcheck/apple-login-attempted').exists())
 def test_consumed_marker_blocks_before_native_preserves_identity(self):
  with tempfile.TemporaryDirectory() as d,patch.object(s.Path,'home',return_value=Path(d)),patch.object(s.sys.stdin,'isatty',return_value=True),patch.object(s.r,'device_command') as native:
   private=Path(d)/'.mirsa/signcheck';private.mkdir(parents=True,mode=0o700)
   marker=private/'apple-login-attempted';marker.write_bytes(b'synthetic existing marker')
   with self.assertRaises(s.BoundaryError) as e:s.main(self.args())
   self.assertIn('substage=signing-preflight',error_summary(e.exception));native.assert_not_called()
   self.assertEqual(marker.read_bytes(),b'synthetic existing marker')
 def test_hash_layout_failures_have_distinct_safe_substages(self):
  a=self.args()
  with self.assertRaises(s.BoundaryError) as e:s.artifact(a.setup_ipa,'0'*64,a.setup_metadata)
  self.assertIn('substage=signing-artifact-hash',error_summary(e.exception))
  with tempfile.TemporaryDirectory() as d:
   ipa=Path(d)/'bad.ipa'
   with zipfile.ZipFile(ipa,'w') as z:z.writestr('invalid',b'x'*2048)
   sha=s.hashlib.sha256(ipa.read_bytes()).hexdigest();meta=Path(d)/'source.json';meta.write_text(json.dumps(dict(source_commit=s.SOURCE_COMMIT,artifact_sha256=sha)))
   with self.assertRaises(s.BoundaryError) as e:s.artifact(ipa,sha,meta)
   self.assertIn('substage=signing-inventory',error_summary(e.exception))
 def test_args_redacted_and_actual_report_adapter_no_network(self):
  out=io.StringIO()
  with patch.object(reporter,'_attempted',False),patch.object(reporter,'_post',return_value=True) as post,patch.dict(os.environ,{'MIRSA_INSTALLER_COMMIT':'a'*40}),contextlib.redirect_stderr(out):
   self.assertEqual(s.cli(['--unknown','secret@example.invalid','/private/UDID']),1)
   payload=json.loads(post.call_args.args[0]);self.assertEqual(payload,dict(installer_commit='a'*40,stage='startup',substage='update-input',local_class='ValueError'))
   self.assertNotIn('secret@',out.getvalue());self.assertNotIn('/private',out.getvalue());self.assertIn(reporter.SUCCESS_MESSAGE,out.getvalue());self.assertIn('reason=invalid-arguments',out.getvalue())
 def test_extended_local_details_not_forwarded(self):
  e=s.r.InstallError('afc-write','OperationError');e._mirsa_stage='session-handoff'
  e.afc=('afc-write',8,'ObjectNotFound','redacted')
  with patch.object(reporter,'_attempted',False),patch.object(reporter,'_post',return_value=True) as post,patch.dict(os.environ,{'MIRSA_INSTALLER_COMMIT':'a'*40}),contextlib.redirect_stderr(io.StringIO()):
   s.report_failure(e)
   payload=json.loads(post.call_args.args[0]);self.assertEqual(set(payload),{'installer_commit','stage','substage','local_class','protocol_error'});self.assertEqual(payload['stage'],'device-install')
 def test_reporting_failure_visible_not_success(self):
  out=io.StringIO()
  with patch.object(reporter,'_attempted',False),patch.object(reporter,'_post',return_value=False),patch.dict(os.environ,{'MIRSA_INSTALLER_COMMIT':'a'*40}),contextlib.redirect_stderr(out):s.report_failure(ValueError('secret@example.invalid'))
  self.assertIn(reporter.UNAVAILABLE_MESSAGE,out.getvalue());self.assertNotIn(reporter.SUCCESS_MESSAGE,out.getvalue());self.assertNotIn('secret@',out.getvalue())
 def test_timeout_fixed_summary(self):
  with patch.object(s.r,'device_command',side_effect=subprocess.TimeoutExpired(['secret'],510)):
   with self.assertRaises(s.r.InstallError) as e:s.device_command(['helper','--setup-info','private'])
  self.assertIn('local_class=TimeoutError',error_summary(e.exception));self.assertNotIn('secret',error_summary(e.exception))
 def test_setup_install_streams_fixed_progress(self):
  with patch.object(s.r,'_real_subprocess_run',return_value=True),patch.object(s.r,'stream_helper',return_value=NS(returncode=0)) as stream,patch.object(s.r,'device_command') as old:
   s.device_command(['helper','--install-setup-verified','ipa','snapshot']);stream.assert_called_once();old.assert_not_called()
if __name__=='__main__':unittest.main()

class SubprocessDiagnostics(unittest.TestCase):
 def run_child(self,code):
  # Isolated interpreter, stubbed reporter transport, no device/network calls.
  result=subprocess.run([os.sys.executable,'-c',code],cwd=s.r.ROOT,text=True,capture_output=True,timeout=15)
  self.assertNotIn('private-secret',result.stdout+result.stderr)
  return result
 def test_import_failure_reports_without_traceback(self):
  code='''import sys,runpy,builtins,json
sys.path.insert(0,'vendor')
from mirsa_ashell import installer_report as report
report._post=lambda body:print('PAYLOAD '+body.decode()) or True
import os
os.environ['MIRSA_INSTALLER_COMMIT']='a'*40
old=builtins.__import__
def hook(name,*args,**kw):
 if name=='run':raise ModuleNotFoundError('private-secret@example.invalid')
 return old(name,*args,**kw)
builtins.__import__=hook
runpy.run_path('run_setup.py',run_name='__main__')
'''
  result=self.run_child(code);self.assertEqual(result.returncode,1);self.assertNotIn('Traceback',result.stderr)
  payload=json.loads(next(x[8:] for x in result.stdout.splitlines() if x.startswith('PAYLOAD ')))
  self.assertEqual(payload['substage'],'dependency-preflight');self.assertEqual(payload['local_class'],'ModuleNotFoundError')
 def test_nonzero_systemexit_does_not_print_exit_message(self):
  code='''import run_setup as s,os
from mirsa_ashell import installer_report as report
report._post=lambda body:print('PAYLOAD '+body.decode()) or True
os.environ['MIRSA_INSTALLER_COMMIT']='a'*40
class Parser:
 def parse_args(self,args):raise SystemExit('private-secret@example.invalid')
s.parser=lambda:Parser()
raise SystemExit(s.cli([]))
'''
  result=self.run_child(code);self.assertEqual(result.returncode,1);self.assertNotIn('Traceback',result.stderr)
  payload=json.loads(next(x[8:] for x in result.stdout.splitlines() if x.startswith('PAYLOAD ')))
  self.assertEqual(payload['substage'],'update-input');self.assertEqual(payload['local_class'],'OSError')
