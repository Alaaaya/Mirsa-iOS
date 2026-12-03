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
if __name__=='__main__':unittest.main()
