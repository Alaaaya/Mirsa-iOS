"""Offline regression of shipped wifi13 metadata diagnostic gap, no real device."""
import ast,contextlib,copy,hashlib,io,json,plistlib,subprocess,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace
import run
from mirsa_ashell import update,net,install_diagnostics as diag
from mirsa_ashell.errors import BoundaryError
from test_install_integrity import metadata,TEST_TEAM

class ReachedPublicCatalog(Exception):pass

class StartupMetadata(unittest.TestCase):
 def flow(self,snapshot=None,raw=None,helper_error=None,late_vpn=False,old_marker=False):
    calls=[]
    # Simulate VPN initially unavailable, becoming available while discovery waits.
    # The helper returns once; Python does NOT retry the helper, lookup or auth.
    vpn={'available':not late_vpn}
    def child(args):
        calls.append(args[1])
        if late_vpn:vpn['available']=True
        if helper_error:raise helper_error
        Path(args[2]).write_bytes(raw if raw is not None else plistlib.dumps(snapshot))
    def catalog():calls.append('public-catalog');raise ReachedPublicCatalog()
    def forbidden(*args,**kwargs):raise AssertionError('account or attestation reached')
    with tempfile.TemporaryDirectory() as tmp:
        home=Path(tmp);marker=home/'.mirsa/signcheck/apple-login-attempted'
        if old_marker:marker.parent.mkdir(parents=True);marker.write_bytes(b'keep old consumed marker')
        with contextlib.ExitStack()as stack:
            for p in [patch.object(run,'UPDATE_MODE',True),patch.object(run.Path,'home',lambda:home),patch.object(run.sys.stdin,'isatty',lambda:True),patch.object(run,'device_command',child),patch.object(run,'servers',catalog),patch.object(run,'NoResyncProvider',forbidden),patch.object(run,'NoRetryGrandSlam',forbidden),patch.object(run,'credential_form',forbidden),patch.object(run,'AppleAccount',forbidden),patch.object(run,'login_once',forbidden),patch('builtins.print')]:stack.enter_context(p)
            try:run.main()
            except BaseException as e:error=e
            else:raise AssertionError('flow must stop')
        self.assertEqual(marker.exists(),old_marker)
        if old_marker:self.assertEqual(marker.read_bytes(),b'keep old consumed marker')
    return error,calls,vpn

 def test_legacy_app_id_prefix_stops_before_catalog_credentials_or_account(self):
    from test_install_integrity import reuse_metadata
    value=reuse_metadata();main=value['apps'][update.SOURCE]
    for part in (main,next(iter(main['PlugIns'].values()))):
        ent=part['Entitlements'];ent['application-identifier']='Z9Y8X7W6V5.'+update.SOURCE
        ent['keychain-access-groups']=['Z9Y8X7W6V5.'+update.SOURCE]
    error,calls,_=self.flow(value)
    self.assertIsInstance(error,BoundaryError)
    self.assertIn('metadata=unsupported-app-id-prefix',net.error_summary(error))
    self.assertNotIn('team-mismatch',net.error_summary(error))
    self.assertEqual(calls,['--mirsa-update-info'])

 def test_exact_missing_entitlements_shape_previously_only_startup_now_fixed_reason(self):
    snapshot={'udid':'0'*40,'apps':{'com.alaa.mirsa':{'CFBundleIdentifier':'com.alaa.mirsa','TeamIdentifier':TEST_TEAM}},'catalog_complete':True}
    error,calls,_=self.flow(snapshot)
    self.assertEqual(calls,['--mirsa-update-info'])
    self.assertEqual(net.error_summary(error),'stage=device-metadata substage=update-main-identity metadata=missing-entitlements local_class=BoundaryError')

 def test_local_snapshot_read_errors_are_not_lookup_or_account_errors(self):
    for raw in (b'PRIVATE-ACCOUNT-TOKEN',b'x'*(1024*1024+1)):
        error,calls,_=self.flow(raw=raw)
        summary=net.error_summary(error)
        self.assertIn('stage=device-metadata substage=device-snapshot-read',summary)
        self.assertIn('local_class=',summary);self.assertNotIn('PRIVATE',summary)
        self.assertEqual(calls,['--mirsa-update-info'])

 def test_missing_empty_ambiguous_catalog_and_wrong_team_remain_failclosed(self):
    valid=metadata();bundle=update.SOURCE
    cases=[({'catalog_complete':True},'missing-app-catalog'),({'catalog_complete':True,'apps':{bundle:{},bundle+'.B2C3D4E5F6':{}}},'ambiguous-installed-app')]
    for additions,reason in cases:
        value={'udid':'0'*40};value.update(additions)
        e,c,_=self.flow(value);self.assertIn('metadata='+reason,net.error_summary(e));self.assertEqual(c,['--mirsa-update-info'])
    value=copy.deepcopy(valid);value['apps'][bundle]['Entitlements']['com.apple.developer.team-identifier']='PRIVATE-WRONGTEAM'
    e,_,_=self.flow(value);self.assertIn('metadata=team-mismatch',net.error_summary(e));self.assertNotIn('PRIVATE',net.error_summary(e))

 def test_all_main_and_extension_metadata_fields_have_fixed_private_failure_labels(self):
    b=update.SOURCE
    for extension in (False,True):
        for key,reason in [('Entitlements','missing-entitlements'),('GroupContainers','missing-group-containers'),('CFBundleIdentifier','bundle-mismatch')]:
            value=metadata();main=value['apps'][b];component=next(iter(main['PlugIns'].values()))if extension else main
            del component[key]
            e,c,_=self.flow(value);summary=net.error_summary(e)
            self.assertIn('substage=update-'+('extension'if extension else 'main')+'-identity',summary)
            self.assertIn('metadata='+reason,summary);self.assertEqual(c,['--mirsa-update-info'])
        for key,reason in [(update.GROUP,'missing-app-groups'),('keychain-access-groups','missing-keychain-groups'),('get-task-allow','missing-debug-entitlement')]:
            value=metadata();main=value['apps'][b];component=next(iter(main['PlugIns'].values()))if extension else main
            del component['Entitlements'][key]
            e,_,_=self.flow(value);self.assertIn('metadata='+reason,net.error_summary(e))

 def test_late_vpn_success_then_valid_metadata_reaches_catalog_once_not_account(self):
    for bundle in (update.SOURCE,update.SOURCE+'.'+TEST_TEAM):
        e,c,v=self.flow(metadata(bundle),late_vpn=True)
        self.assertIsInstance(e,ReachedPublicCatalog);self.assertTrue(v['available'])
        self.assertEqual(c,['--mirsa-update-info','public-catalog'])

 def test_late_vpn_does_not_fix_missing_metadata_or_trigger_auth_retry(self):
    e,c,v=self.flow({'udid':'0'*40,'apps':{}},late_vpn=True)
    self.assertTrue(v['available']);self.assertEqual(c,['--mirsa-update-info'])
    self.assertIsInstance(e,BoundaryError)

 def test_lookup_failure_and_late_vpn_transport_failure_keep_native_stage_no_retry(self):
    for substage,cls in [('install-preflight','OperationError'),('install-proxy-connect','ConnectionError'),('install-proxy-checkin','TimeoutError')]:
        stderr='MIRSA_INSTALL_V1 substage='+substage+' class='+cls+' protocol=none\nPRIVATE-TOKEN'
        with patch.object(run.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['helper'],stderr=stderr)):
            with self.assertRaises(diag.InstallError)as caught:run.device_command(['helper','--mirsa-update-info','private'])
        e,c,v=self.flow(helper_error=caught.exception,late_vpn=True)
        summary=net.error_summary(e)
        self.assertEqual(c,['--mirsa-update-info']);self.assertIn('stage=device-connection substage='+substage,summary);self.assertNotIn('PRIVATE',summary)
        self.assertNotIn('metadata=',summary)
    with patch.object(run.subprocess,'run',side_effect=subprocess.TimeoutExpired('helper',510)):
        with self.assertRaises(diag.InstallError)as caught:run.device_command(['helper','--mirsa-update-info','private'])
    self.assertIn('stage=device-connection substage=install-total local_class=TimeoutError',net.error_summary(caught.exception))

 def test_consumed_marker_not_reset_after_successful_metadata(self):
    e,c,_=self.flow(metadata(),old_marker=True)
    self.assertIsInstance(e,BoundaryError);self.assertEqual(c,['--mirsa-update-info'])

 def test_arbitrary_or_forged_reason_values_never_printed(self):
    for reason in ('PRIVATE-TOKEN','group.private', 'missing-entitlements\nSECRET'):
        e=BoundaryError('PRIVATE');e.update_reason=reason
        self.assertNotIn('metadata=',net.error_summary(e));self.assertNotIn('PRIVATE',net.error_summary(e))
    class Forged(Exception):pass
    e=Forged('PRIVATE');e.update_reason='missing-entitlements'
    self.assertNotIn('metadata=',net.error_summary(e))

 def test_stage_survives_context_reset_and_nested_failures_keep_most_specific_substage(self):
    with self.assertRaises(BoundaryError)as caught:
        with net.diagnostic_stage('device-metadata'),net.diagnostic_substage('device-snapshot-read'):
            with net.diagnostic_substage('update-main-identity'):
                update.require(False,'missing-entitlements')
    self.assertIn('stage=device-metadata substage=update-main-identity metadata=missing-entitlements',net.error_summary(caught.exception))
    self.assertEqual(net._STAGE.get(),'startup');self.assertIsNone(net._SUBSTAGE.get())

if __name__=='__main__':unittest.main()
