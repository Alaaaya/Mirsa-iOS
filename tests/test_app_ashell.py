"""Offline-only application wiring tests. Network and credentials are mocked."""
import ast, contextlib, copy, hashlib, importlib.util, json, os, plistlib, sys, tempfile, unittest
from pathlib import Path
from types import SimpleNamespace as NS, ModuleType
from unittest.mock import patch, Mock
ROOT=Path(__file__).resolve().parents[1]/'ashell-port-installer'
sys.path[:0]=[str(ROOT/'app'),str(ROOT/'app/vendor'),str(ROOT)]
spec=importlib.util.spec_from_file_location('port_app_run',ROOT/'app/run.py'); app=importlib.util.module_from_spec(spec);spec.loader.exec_module(app)
from mirsa_ashell import update, devsession, provisioning, certificate_choice, provision_resume, grandslam
from device_transport.adapter import ProgressEvent, DeviceTransport, TransportError, UnknownOutcome
from device_transport.snapshot import SnapshotError
from device_transport import adapter as real_adapter
TEAM='A1B2C3D4E5'
def snapshot():
    def component(bundle):
        return {'CFBundleIdentifier':bundle,'TeamIdentifier':TEAM,'Entitlements':{'application-identifier':TEAM+'.'+bundle,update.TEAM_KEY:TEAM,'get-task-allow':True,update.KEYCHAIN:[TEAM+'.*',TEAM+'.'+bundle],update.GROUP:['group.'+update.SOURCE]}}
    main=component(update.SOURCE);main['PlugIns']={'live':component(update.SOURCE+'.liveactivity')}
    return {'udid':'0'*40,'apps':{update.SOURCE:main},'catalog_complete':True}

class AppWiring(unittest.TestCase):
 def flow(self, value=None, failure=None, confirmed=True, warning=None, state=None, attempt='approved-once-test', concrete=False, background_check=None):
    calls=[]; device=snapshot() if value is None else value
    transport=NS(snapshot=Mock(side_effect=lambda:(calls.append('snapshot'),copy.deepcopy(device))[1]))
    def install(ipa,snap,on_progress=None):
        calls.append('install');self.assertIn('certificate_der',snap);self.assertIn('artifact_sha256',snap);self.assertEqual(snap['target_bundle'],update.SOURCE);self.assertEqual(snap['selected_team'],TEAM)
        on_progress(ProgressEvent('upload',100,100,1,1,100))
        if failure:raise failure
        return NS(confirmed=confirmed,cleanup_warning=warning)
    transport.install=Mock(side_effect=install)
    transport.bind_artifact=Mock(side_effect=lambda *args:calls.append('bind'))
    @contextlib.contextmanager
    def opened(*args,**kwargs):
        calls.append('open');yield transport;calls.append('close')
    adapter=__import__('device_transport')
    if concrete:
        fake_session=NS(udid=device['udid'],properties={'UniqueDeviceID':device['udid']})
        record=NS(peer=NS(udid=device['udid'],identifier='peer',public_key=b'p'*32))
        transport=DeviceTransport(fake_session,record)
        transport._test_commands=[]
        for method,label in [('snapshot','snapshot'),('bind_artifact','bind'),('install','install')]:
            original=getattr(transport,method)
            def invoke(*args,_original=original,_label=label,**kwargs):
                calls.append(_label);return _original(*args,**kwargs)
            setattr(transport,method,Mock(side_effect=invoke))
    class Service:
        def __init__(self):self.command=None
        def send(self,value,timeout=None):
            self.command=value
            if concrete:transport._test_commands.append(value)
        def recv(self,timeout=60,max_size=16 << 20):
            if self.command['Command']=='Lookup':return {'LookupResult':copy.deepcopy(device['apps'])}
            if failure:raise failure
            return {'Status':'Complete','PercentComplete':100}
        def close(self):pass
    class AFC:
        def mkdir(self,path,timeout=None):pass
        def write_file(self,path,stream,total,progress,timeout=600):
            data=stream.read(total);self.assertion=len(data)==total;progress(total,total)
        def remove(self,path,timeout=None):
            if warning:raise OSError('PRIVATE_CLEANUP_DETAIL')
        def close(self):pass
    account=NS(spd={'adsid':'PRIVATE_ADSID'},get_app_token=Mock(return_value=NS(token='PRIVATE_TOKEN')),drop=Mock())
    provider=NS(state=NS(is_provisioned=lambda:True),get_client_info=lambda:{'client_info':'TEST_CLIENT','user_agent':'TEST_AGENT'},get_anisette_data=lambda:{})
    @contextlib.contextmanager
    def settings(home):
        ipa=home/'runtime.ipa';ipa.write_bytes(b'mocked-signed-ipa'*128);private=home/'private'; private.mkdir(mode=0o700,exist_ok=True)
        def signing(*args,**kwargs):calls.append('sign');return ipa,{'bundle_id':update.SOURCE}
        patches=[patch.object(app,'validate_manifest'),patch.object(app.sys.stdin,'isatty',return_value=True),patch.object(app,'servers',return_value=[{'kind':2,'url':'https://ani.sidestore.io'}]),patch.object(app,'NoResyncProvider',return_value=provider),patch.object(app,'NoRetryGrandSlam',return_value=NS(client_info='TEST_CLIENT')),patch.object(app,'credential_form',return_value=('test@example.invalid','PRIVATE_PASSWORD')),patch.object(app,'AppleAccount',return_value=account),patch.object(app,'login_once',side_effect=lambda *a:calls.append('login')),patch.object(app,'DeveloperSession'),patch.object(app.p,'list_teams',return_value=[NS(team_id=TEAM)]),patch.object(app.p,'generate_private_key',return_value=NS()),patch.object(app.p,'private_key_to_der',return_value=b'PRIVATE_KEY'),patch.object(certificate_choice,'retrieve',return_value=(NS(cert_der=b'certificate'),NS())),patch.object(provision_resume,'preserve_key'),patch.object(app.p,'ensure_device_registered'),patch.object(app.p,'register_app_ids',side_effect=lambda s,t,ids:{b:NS(features={app.p.APP_GROUP_FEATURE:True}) for b in ids}),patch.object(app.p,'ensure_app_group',return_value={'identifier':'group.'+update.SOURCE,'applicationGroup':'GROUP1'}),patch.object(app.p,'assign_app_group'),patch.object(provision_resume,'profile_for',return_value=b'profile'),patch.object(app.sign,'SigningIdentity'),patch.object(app.sign,'sign_ipa',side_effect=signing),patch.object(app.sign,'verify_signed_ipa'),patch.object(update,'verify_input'),patch('verify_update_artifact.verify'),patch.object(adapter,'open_transport',side_effect=opened),patch.object(app,'_check_pairing'),patch.object(real_adapter.ServiceConn,'open',side_effect=lambda *a,timeout=None:Service()),patch.object(real_adapter.Afc,'open',side_effect=lambda *a,timeout=None:AFC()),patch.object(real_adapter,'_verify_artifact'),patch.object(app,'progress'),patch.object(app.ui,'start'),patch.object(app.ui,'begin'),patch.object(app.ui,'end'),patch.object(app.ui,'styled'),patch.object(app.ui,'active',return_value=None),patch.object(app,'_safe_failure',return_value='stage=startup local_class=BoundaryError')]
        with contextlib.ExitStack() as stack:
            for p in patches:stack.enter_context(p)
            try:result=app.run_installer(ipa,private,attempt,background_check=background_check);error=None
            except app.InstallerStopped as exc:result=None;error=exc
        yield result,error,private
    if state is not None:
        with settings(state) as r:return r,calls,adapter,transport,account
    with tempfile.TemporaryDirectory() as directory:
        with settings(Path(directory)) as r:
            markers=[str(p.relative_to(r[2])) for p in r[2].rglob('*')];result=(r[0],r[1],markers)
    return result,calls,adapter,transport,account
 def test_actual_main_full_transport_auth_sign_bind_install(self):
    result,calls,adapter,transport,account=self.flow()
    self.assertIsNone(result[1]);self.assertTrue(result[0]['confirmed']);self.assertEqual(calls,['open','snapshot','login','sign','bind','install','close']);account.drop.assert_called_once()
    self.assertTrue(any(x.startswith('attempt-') for x in result[2]));self.assertFalse(any('handoff' in x or 'session-for' in x for x in result[2]))
 def test_background_lost_after_signing_stops_before_bind_or_install(self):
    checks=[]
    def check():
        checks.append(1)
        if len(checks)==5:raise RuntimeError("background no longer active")
    result,calls,*_=self.flow(background_check=check)
    self.assertIsNotNone(result[1]);self.assertIn('sign',calls)
    self.assertNotIn('bind',calls);self.assertNotIn('install',calls)
 def test_confirmed_install_cleanup_warning_is_success(self):
    result,calls,*_=self.flow(warning='already-removed');self.assertTrue(result[0]['confirmed']);self.assertEqual(calls.count('install'),1)
 def test_mid_install_disconnect_never_retries(self):
    result,calls,_,transport,account=self.flow(failure=ConnectionError('PRIVATE_SECRET'));self.assertIsInstance(result[1],app.InstallerStopped);self.assertEqual(calls.count('install'),1);account.drop.assert_called_once()
 def test_unconfirmed_result_is_not_success(self):
    result,calls,*_=self.flow(confirmed=False);self.assertIsNone(result[0]);self.assertEqual(calls.count('install'),1)
 def test_lookup_incomplete_stops_before_auth(self):
    v=snapshot();v['catalog_complete']=False
    result,calls,*_=self.flow(value=v);self.assertIsInstance(result[1],app.InstallerStopped);self.assertNotIn('login',calls);self.assertNotIn('install',calls)
 def test_attempt_cannot_repeat_even_on_transport_failure(self):
    with tempfile.TemporaryDirectory() as d:
        result,calls,*_=self.flow(failure=ConnectionError(),state=Path(d));self.assertIsNotNone(result[1])
        result,calls,*_=self.flow(state=Path(d));self.assertIsNotNone(result[1]);self.assertEqual(calls,[])
 def test_unsafe_attempt_never_connects(self):
    for value in ('../escape','',None,'x'*97):
        result,calls,*_=self.flow(attempt=value);self.assertIsNotNone(result[1]);self.assertEqual(calls,[])
 def test_typed_progress_drops_raw_wire_status(self):
    with patch.object(app,'progress') as out,patch.object(app.ui,'active',return_value=None):
        app.transport_progress(ProgressEvent('install',percent=5,status='PRIVATE_SECRET'))
        self.assertNotIn('PRIVATE_SECRET',str(out.call_args_list))

 def test_concrete_adapter_same_instance_snapshot_bind_install(self):
    result,calls,_,transport,account=self.flow(concrete=True)
    self.assertIsNone(result[1]);self.assertTrue(result[0]['confirmed'])
    self.assertEqual(calls,['open','snapshot','login','sign','bind','install','close'])
    transport.snapshot.assert_called_once();transport.bind_artifact.assert_called_once();transport.install.assert_called_once()
    self.assertTrue(transport._consumed)
    commands=[c['Command'] for c in transport._test_commands]
    self.assertEqual(commands.count('Install'),1);self.assertEqual(set(commands),{'Lookup','Install'})
 def test_concrete_adapter_lost_install_reply_is_unknown_no_retry(self):
    result,calls,_,transport,_=self.flow(concrete=True,failure=ConnectionError('PRIVATE_WIRE'))
    self.assertIsNotNone(result[1]);self.assertEqual(calls.count('install'),1);self.assertTrue(transport._consumed)
 def test_concrete_adapter_cleanup_failure_still_success(self):
    result,calls,_,transport,_=self.flow(concrete=True,warning=True)
    self.assertIsNone(result[1]);self.assertTrue(result[0]['confirmed']);transport.install.assert_called_once()
 def test_typed_progress_counters_and_fixed_status_vocabulary(self):
    with patch.object(app,'_Live') as live:
        app.transport_progress(ProgressEvent('upload',50,100,1,2,50))
        live.return_value.progress_event.assert_called_with(('upload',50,1,2,50,100))
        app.transport_progress(ProgressEvent('install',percent=20,status='InstallingApplication'))
        live.return_value.progress_event.assert_called_with(('install',20,'InstallingApplication'))
        app.transport_progress(ProgressEvent('install',percent=30,status='PRIVATE_SECRET'))
        live.return_value.progress_event.assert_called_with(('install',30,'Other'))
        before=live.call_count
        app.transport_progress({'phase':'install','percent':100})
        app.transport_progress(ProgressEvent('upload',-1,100,1,2,50))
        app.transport_progress(ProgressEvent('install',percent=True,status='Complete'))
        self.assertEqual(live.call_count,before)
 def test_transport_failure_fixed_fields_survive_redaction_and_report(self):
    from mirsa_ashell import installer_report
    for error,expected in [(UnknownOutcome(),('install-status','UnknownOutcome','none')),(TransportError('afc-write','ArtifactChanged'),('afc-write','ArtifactChanged','none')),(TransportError('install-status','DeviceInstallError','ApplicationVerificationFailed'),('install-status','DeviceInstallError','ApplicationVerificationFailed')),(SnapshotError('lookup-timeout'),('install-preflight','ValidationError','none'))]:
        with patch.object(app.ui,'active',return_value=None),patch.object(app,'progress'),patch.object(installer_report,'report_once') as report:
            text=app._safe_failure(error)
            for key,value in zip(('substage','local_class','protocol_error'),expected):self.assertIn(key+'='+value,text)
            payload=installer_report.build_payload(text,installer_commit='a'*40)
            self.assertIsNotNone(payload);self.assertEqual(payload['local_class'],expected[1]);report.assert_called_once()
 def test_transport_arbitrary_metadata_never_reflected(self):
    from mirsa_ashell import installer_report
    with patch.object(app.ui,'active',return_value=None),patch.object(app,'progress'),patch.object(installer_report,'report_once'):
        text=app._safe_failure(TransportError('PRIVATE_STAGE','PRIVATE_CLASS','PRIVATE_PROTOCOL'))
        self.assertNotIn('PRIVATE',text)
 def test_missing_peer_public_key_requires_explicit_repair(self):
    from device_transport.pairing.identity import HostIdentity, PairingRecord, Peer
    from mirsa_ashell import installer_report
    with tempfile.TemporaryDirectory() as d:
        path=Path(d)/'pairing.plist'
        record=PairingRecord(HostIdentity.generate(),Peer(udid='0'*40,identifier='peer',public_key=b''))
        path.write_bytes(record.to_xml());path.chmod(0o600)
        with self.assertRaises(app.PairingRequired):app._check_pairing(d)
        with patch('device_transport.open_transport') as opened, patch.object(app, 'timed_choice_prompt', return_value=''):
            with self.assertRaises(app.PairingRequired):
                with app._open_transport(d):pass
            opened.assert_not_called()
        with patch.object(app.ui,'active',return_value=None),patch.object(app,'progress') as output,patch.object(installer_report,'report_once'):
            text=app._safe_failure(app.PairingRequired())
            self.assertIn('LocalValidationError',text);self.assertIn('same installer command',str(output.call_args_list));self.assertNotIn('private_key',str(output.call_args_list))

class IntegrityAndPolicy(unittest.TestCase):
 def test_manifest_full_inventory_and_hash(self):
    with tempfile.TemporaryDirectory() as d:
        root=Path(d);(root/'a.py').write_text('ok');manifest=root/'manifest.json'
        manifest.write_text(json.dumps({'files':{'a.py':hashlib.sha256(b'ok').hexdigest()}}));app.validate_manifest(root)
        (root/'extra.py').write_text('unexpected')
        with self.assertRaises(app.BoundaryError):app.validate_manifest(root)
        (root/'extra.py').unlink();(root/'a.py').write_text('tampered')
        with self.assertRaises(app.BoundaryError):app.validate_manifest(root)
 def test_manifest_symlink_rejected(self):
    with tempfile.TemporaryDirectory() as d:
        root=Path(d);(root/'a.py').symlink_to('/etc/passwd');(root/'manifest.json').write_text(json.dumps({'files':{'a.py':'0'*64}}))
        with self.assertRaises(app.BoundaryError):app.validate_manifest(root)
 def test_team_wildcard_and_keychain_order_preserved(self):
    plan=update.plan(snapshot());update.selected_team(plan,TEAM)
    ent=plan['components'][update.SOURCE]['entitlements'];self.assertEqual(ent[update.KEYCHAIN],[TEAM+'.*',TEAM+'.'+update.SOURCE])
    allowed=copy.deepcopy(ent);allowed[update.KEYCHAIN]=[TEAM+'.*']
    self.assertEqual(update.requested(plan,update.SOURCE,allowed)[update.KEYCHAIN],[TEAM+'.*',TEAM+'.'+update.SOURCE])
 def test_readonly_network_failure_one_request_no_sleep(self):
    session=object.__new__(devsession.DeveloperSession)
    with patch.object(session,'_request',side_effect=ConnectionError('PRIVATE')) as req,patch.object(devsession.time,'sleep',side_effect=AssertionError('backoff')):
        with self.assertRaises(ConnectionError):session.request('listDevices')
        req.assert_called_once()
 def test_lost_add_stops_no_recovery_lookup(self):
    with patch.object(provisioning,'list_app_ids',return_value=([],10,10)) as lookup,patch.object(provisioning,'add_app_id',side_effect=ConnectionError()) as add:
        with self.assertRaises(ConnectionError):provisioning.register_app_ids(None,None,{'a':'a'})
        self.assertEqual(lookup.call_count,1);add.assert_called_once()
 def test_lost_app_group_stops_no_recovery_lookup(self):
    with patch.object(provisioning,'list_application_groups',return_value=[]) as lookup,patch.object(provisioning,'add_application_group',side_effect=TimeoutError()):
        with self.assertRaises(TimeoutError):provisioning.ensure_app_group(None,None,'n','id')
        lookup.assert_called_once()
 def test_csr_quota_no_revoke_or_retry(self):
    from mirsa_ashell.devsession import DeveloperError
    error=DeveloperError(7460,'quota')
    with patch.object(certificate_choice,'certificates',return_value=[]),patch.object(certificate_choice,'matching_key',return_value=None),patch.object(provisioning,'build_csr',return_value=b'csr'),patch.object(provisioning,'submit_development_csr',side_effect=error) as csr,patch.object(provisioning,'revoke_development_cert') as revoke:
        with self.assertRaises(app.BoundaryError) as stopped:certificate_choice.retrieve(None,None,None,None,None)
        from mirsa_ashell.net import error_summary
        self.assertIn("developer_code=7460",error_summary(stopped.exception))
        csr.assert_called_once();revoke.assert_not_called()
 def test_grandslam_http429_no_retry_even_if_argument_requests_it(self):
    from urllib.error import HTTPError
    import io
    from mirsa_ashell import net
    gs=object.__new__(grandslam.GrandSlam)
    with patch.object(gs,'base_headers',return_value={}),patch.object(net,'request',side_effect=HTTPError('https://gsa.apple.com/x',429,'rate',{},io.BytesIO(b''))) as req:
        with self.assertRaises(app.BoundaryError):gs.plist_request('https://gsa.apple.com/x',{},retries=100)
        req.assert_called_once()
 def test_failure_summary_never_echoes_exception_or_sensitive_values(self):
    from mirsa_ashell import installer_report
    with patch.object(app.ui,'active',return_value=None),patch.object(app,'progress') as output,patch.object(installer_report,'report_once') as report:
        summary=app._safe_failure(ValueError('PRIVATE_PASSWORD PRIVATE_UDID PRIVATE_KEY'))
        self.assertNotIn('PRIVATE',summary);self.assertNotIn('PRIVATE',str(output.call_args_list));report.assert_called_once()
 def test_local_keys_only_injected_state_not_home(self):
    import inspect
    source=inspect.getsource(certificate_choice.local_keys)
    self.assertNotIn('Path.home',source);self.assertIn('Path(home)',source)
    with tempfile.TemporaryDirectory() as d:
        self.assertEqual(list(certificate_choice.local_keys(Path(d)/'missing')),[])
 def test_runtime_has_no_process_or_forbidden_syscalls(self):
    for file in (ROOT/'app').rglob('*.py'):
        tree=ast.parse(file.read_text());
        for node in ast.walk(tree):
            if isinstance(node,(ast.Import,ast.ImportFrom)):
                names=[n.name for n in node.names] if isinstance(node,ast.Import) else [node.module]
                self.assertFalse(any(n and n.split('.')[0]=='subprocess' for n in names),str(file))
            if isinstance(node,ast.Call):
                name=node.func.attr if isinstance(node.func,ast.Attribute) else node.func.id if isinstance(node.func,ast.Name) else ''
                self.assertNotIn(name,{'alarm','setitimer','getitimer'},str(file))

if __name__=='__main__':unittest.main()
