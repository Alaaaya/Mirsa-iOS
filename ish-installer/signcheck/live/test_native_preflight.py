"""Safe native preflight diagnostics, synthetic failures only, no real connection."""
import subprocess,unittest
from types import SimpleNamespace
from unittest.mock import patch
import run
from mirsa_ashell import install_diagnostics as diag,net

BASE='MIRSA_INSTALL_V1 substage=install-preflight class=IsolationError protocol=none'
DETAIL='MIRSA_PREFLIGHT_V1 reason=plugins-dictionary component=main team=valid'
class NativePreflightDiagnostics(unittest.TestCase):
 def test_every_fixed_native_descriptor_roundtrips_without_values(self):
    for reason in diag.PREFLIGHT_REASONS:
     for component in diag.PREFLIGHT_COMPONENTS:
      for team in diag.PREFLIGHT_TEAMS:
       line='MIRSA_PREFLIGHT_V1 reason='+reason+' component='+component+' team='+team
       error=diag.from_stderr(BASE+'\n'+line+'\nPRIVATE-SECRET-UDID-ACCOUNT')
       self.assertEqual(error.preflight,(reason,component,team))
       summary=diag.summary(error)
       self.assertIn('preflight_reason='+reason,summary)
       self.assertIn('preflight_component='+component,summary)
       self.assertIn('preflight_team='+team,summary)
       self.assertNotIn('PRIVATE',summary)
 def test_old_native_failure_stays_readable_without_invented_reason(self):
    error=diag.from_stderr(BASE)
    self.assertEqual(error.local_class,'IsolationError')
    self.assertIsNone(error.preflight)
    self.assertNotIn('preflight_reason',diag.summary(error))
 def test_malformed_unknown_and_duplicate_details_are_discarded(self):
    for detail in (DETAIL+'\n'+DETAIL,DETAIL+' token=PRIVATE',DETAIL.replace('plugins-dictionary','PRIVATE'),DETAIL.replace('main','PRIVATE'),DETAIL.replace('valid','S72V3W2Y49'),DETAIL.replace('team=valid','team=valid\x1b'),DETAIL.replace('component=main','component=main\u202e'),DETAIL+'\nMIRSA_PREFLIGHT_V1 invalid',DETAIL.replace('reason=plugins-dictionary','reason='+'x'*100)):
     error=diag.from_stderr(BASE+'\n'+detail)
     self.assertEqual(error.local_class,'IsolationError')
     self.assertIsNone(error.preflight)
     self.assertNotIn('preflight_reason',diag.summary(error))
 def test_preflight_detail_cannot_attach_to_wrong_failure_or_ambiguous_status(self):
    for base in ('',BASE+'\n'+BASE,BASE.replace('install-preflight','afc-close'),BASE.replace('IsolationError','OperationError'),BASE.replace('IsolationError','PRIVATE')):
     error=diag.from_stderr(base+'\n'+DETAIL)
     self.assertIsNone(error.preflight)
     self.assertNotIn('preflight_reason',diag.summary(error))
 def test_legacy_prefix_has_explicit_safe_reason(self):
    error=diag.from_stderr(BASE.replace('IsolationError','UnsupportedAppIdentifierPrefix')+'\n'+DETAIL.replace('plugins-dictionary','unsupported-app-id-prefix'))
    self.assertEqual(error.local_class,'UnsupportedAppIdentifierPrefix')
    self.assertIn('preflight_reason=unsupported-app-id-prefix',diag.summary(error))
 def test_forged_detail_attrs_are_revalidated_at_output(self):
    for value in (None,[],{},'PRIVATE',('PRIVATE','main','valid'),('plugins-dictionary','PRIVATE','valid'),('plugins-dictionary','main','PRIVATE'),('plugins-dictionary','main',[]),['plugins-dictionary','main','valid']):
     error=diag.InstallError('install-preflight','IsolationError');error.preflight=value
     self.assertNotIn('preflight_reason',diag.summary(error))
 def test_only_helper_failure_snapshot_mode_selects_device_connection_stage(self):
    for mode,stage in (('--mirsa-update-info','device-connection'),('--install-mirsa-update','device-install'),('--install-test','device-install')):
     with patch.object(run.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['helper'],stderr='PRIVATE-DEVICE\n'+BASE+'\n'+DETAIL)):
      with self.assertRaises(diag.InstallError)as caught:run.device_command(['helper',mode,'private-file'])
     text=net.error_summary(caught.exception)
     self.assertIn('stage='+stage,text)
     self.assertIn('preflight_reason=plugins-dictionary preflight_component=main preflight_team=valid',text)
     self.assertNotIn('PRIVATE',text)
 def test_oversize_or_nontext_stderr_has_no_details(self):
    for value in (None,b'PRIVATE',[],BASE+'\n'+DETAIL+'\n'+'x'*8192):
     error=diag.from_stderr(value)
     self.assertEqual(error.local_class,'HelperExit')
     self.assertIsNone(error.preflight)
 def test_ios_code_and_safe_message_preserved_without_raw_description(self):
    for code,message in diag.IOS_MESSAGES.items():
     base='MIRSA_INSTALL_V1 substage=install-status class=DeviceInstallError protocol='+code
     error=diag.from_stderr(base+'\nPRIVATE-DEVICE-ERROR-DESCRIPTION')
     text=diag.summary(error)
     self.assertIn('protocol_error='+code,text)
     self.assertIn('ios_message='+message,text)
     self.assertNotIn('PRIVATE',text)
 def test_fixed_relaxed_warning_preserved_without_values(self):
    line='MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable'
    error=diag.from_stderr(BASE+'\n'+line+'\nPRIVATE')
    self.assertIn('preflight_warning=identity-policy-relaxed',diag.summary(error))
    error.warning='PRIVATE'
    self.assertNotIn('preflight_warning',diag.summary(error))
 def test_native_success_warning_from_stderr_is_fixed_and_safe(self):
    line='MIRSA_PREFLIGHT_WARN_V1 reason=identity-policy-relaxed component=main team=unavailable'
    with patch.object(run.subprocess,'run',return_value=SimpleNamespace(stdout='PRIVATE',stderr=line+'\nPRIVATE')),patch.object(run,'progress')as output:
     run.device_command(['helper','--mirsa-update-info','private'])
    self.assertEqual(output.call_count,1)
    text=output.call_args[0][0]
    self.assertIn('iOS decides compatibility',text)
    self.assertNotIn('PRIVATE',text)
 def test_success_stderr_never_becomes_diagnostic_failure(self):
    with patch.object(run.subprocess,'run',return_value=SimpleNamespace(stdout='',stderr=BASE+'\n'+DETAIL)):
     self.assertIsNone(run.device_command(['helper','--mirsa-update-info','private']))
class Wifi18Regression(unittest.TestCase):
 def test_compact_shared_marker_prevents_false_equality_without_application_id(self):
    from mirsa_ashell import update
    main=update.component({'Entitlements':{}},update.SOURCE)
    for equal in (False,True):
     ext=update.component({'Entitlements':{},'_mirsa_entitlements_equal_main':equal},update.SOURCE+'.liveactivity',main_bundle=update.SOURCE,main=main)
     self.assertEqual(ext['profile_bundle'],update.SOURCE if equal else update.SOURCE+'.liveactivity')
 def test_new_snapshot_safe_reason_is_printed_and_reported_in_strict_schema(self):
    from mirsa_ashell import installer_report
    for reason in ('snapshot-size','snapshot-serialization','device-binding'):
     error=diag.from_stderr(BASE+'\nMIRSA_PREFLIGHT_V1 reason='+reason+' component=catalog team=unavailable')
     error._mirsa_stage='device-connection'
     text=diag.summary(error)
     self.assertIn('preflight_reason='+reason,text)
     payload=installer_report.build_payload(text,'a'*40)
     self.assertIsNotNone(payload)
     self.assertEqual(payload['preflight_reason'],reason)
     self.assertEqual(payload['preflight_component'],'catalog')
     self.assertEqual(payload['preflight_team'],'unavailable')
 def test_report_preflight_all_fixed_enums_and_hostile_fields(self):
    from mirsa_ashell import installer_report as report
    base='stage=device-connection substage=install-preflight local_class=IsolationError protocol_error=none'
    for reason in diag.PREFLIGHT_REASONS:
     for component in diag.PREFLIGHT_COMPONENTS:
      for team in diag.PREFLIGHT_TEAMS:
       fields=' preflight_reason='+reason+' preflight_component='+component+' preflight_team='+team
       payload=report.build_payload(base+fields,'a'*40)
       self.assertEqual(payload['preflight_reason'],reason)
       self.assertEqual(payload['preflight_component'],component)
       self.assertEqual(payload['preflight_team'],team)
    fields={'preflight_reason':'snapshot-size','preflight_component':'catalog','preflight_team':'unavailable'}
    for key in fields:
     for bad in ('PRIVATE-SECRET','secret@example.org','S72V3W2Y49','','snapshot-size\x1b','snapshot-size\u202e'):
      changed=dict(fields);changed[key]=bad
      self.assertIsNone(report.build_payload(base+' '+ ' '.join(k+'='+v for k,v in changed.items()),'a'*40))
     text=base+' '+' '.join(k+'='+v for k,v in fields.items())
     self.assertIsNone(report.build_payload(text+' '+key+'='+fields[key],'a'*40))
     self.assertIsNone(report.build_payload(base+' '+' '.join(k+'='+v for k,v in fields.items() if k!=key),'a'*40))
    self.assertIsNone(report.build_payload(text.replace('install-preflight','install-status'),'a'*40))
class UpdateAbsenceProof(unittest.TestCase):
 def test_existing_and_only_proven_absent_choose_update_or_normal_fresh(self):
    from mirsa_ashell import update
    udid='A'*40
    existing=run.update_snapshot_plan({'udid':udid,'apps':{update.SOURCE:{}},'catalog_complete':True})
    self.assertEqual(existing['mode'],'update')
    self.assertEqual(existing['bundle'],update.SOURCE)
    fresh=run.update_snapshot_plan({'udid':udid,'apps':{},'catalog_complete':True})
    update.selected_team(fresh,'A1B2C3D4E5')
    self.assertEqual(fresh['bundle'],'com.alaa.mirsa.A1B2C3D4E5')
    self.assertNotIn('.ish.',fresh['bundle'])
 def test_malformed_incomplete_ambiguous_halt_before_auth_or_install_and_report_reason(self):
    from mirsa_ashell import installer_report,update
    snapshots=[(None,'metadata-dictionary'),({},'device-binding'),
      ({'udid':'A'*40,'catalog_complete':True},'metadata-dictionary'),
      ({'udid':'A'*40,'apps':{}},'catalog-incomplete'),
      ({'udid':'A'*40,'apps':{},'catalog_complete':False},'catalog-incomplete'),
      ({'udid':'A'*40,'apps':{update.SOURCE:{},update.SOURCE+'.A1B2C3D4E5':{}},'catalog_complete':True},'candidate-count'),
      ({'udid':'A'*40,'apps':{update.SOURCE:False},'catalog_complete':True},'metadata-dictionary')]
    for snapshot,reason in snapshots:
     with patch.object(run,'login_once')as auth,patch.object(run,'device_command')as install:
      with self.assertRaises(diag.InstallError)as caught:run.update_snapshot_plan(snapshot)
      auth.assert_not_called();install.assert_not_called()
     summary=net.error_summary(caught.exception)
     self.assertIn('preflight_reason='+reason,summary)
     self.assertEqual(installer_report.build_payload(summary,'a'*40)['preflight_reason'],reason)
 def test_native_lookup_failures_halt_before_account_and_preserve_exact_safe_reason(self):
    from mirsa_ashell import installer_report
    for reason in ('lookup-malformed','lookup-limit','lookup-timeout','lookup-failed'):
     stderr=BASE+'\nMIRSA_PREFLIGHT_V1 reason='+reason+' component=catalog team=unavailable'
     with patch.object(run.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['helper'],stderr=stderr)),patch.object(run,'login_once')as auth:
      with self.assertRaises(diag.InstallError)as caught:run.device_command(['helper','--mirsa-update-info','private'])
      auth.assert_not_called()
     text=net.error_summary(caught.exception)
     self.assertIn('stage=device-connection',text)
     self.assertEqual(installer_report.build_payload(text,'a'*40)['preflight_reason'],reason)
if __name__=='__main__':unittest.main()

