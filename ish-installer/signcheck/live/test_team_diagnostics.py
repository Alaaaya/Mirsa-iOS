"""Offline synthetic source/type/privacy fixtures, never an Apple/device request."""
import copy,os,unittest
from mirsa_ashell import update,net
from mirsa_ashell.errors import BoundaryError
from test_install_integrity import metadata,TEST_TEAM
import test_update_startup

class TeamDiagnostics(unittest.TestCase):
 def capture(self,value,optional=False,extension=False,missing=False):
    snapshot=metadata();main=snapshot['apps'][update.SOURCE]
    part=next(iter(main['PlugIns'].values()))if extension else main
    target,key=(part,'TeamIdentifier')if optional else (part['Entitlements'],update.TEAM_KEY)
    if missing:target.pop(key,None)
    else:target[key]=value
    with self.assertRaises(BoundaryError)as caught:
        with net.diagnostic_stage('device-metadata'):update.plan(snapshot)
    return net.error_summary(caught.exception),caught.exception,snapshot

 def test_dynamic_entitlement_change_not_a_fixed_expected_team(self):
    snapshot=metadata(team='B2C3D4E5F6')
    self.assertEqual(update.plan(snapshot)['team'],'B2C3D4E5F6')
    for extension in (False,True):
     text,error,_=self.capture('B2C3D4E5F6',True,extension)
     self.assertIn('team_source=TeamIdentifier',text)
     self.assertNotIn('team_expected=',text)
     self.assertIn('team_metadata=string:value=B2C3D4E5F6',text)
     self.assertEqual(error.update_reason,'team-mismatch')
    text,error,_=self.capture('B2C3D4E5F6')
    self.assertEqual(error.update_reason,'unsupported-app-id-prefix')
    self.assertNotIn('team_source=',text)

 def test_missing_and_null_entitlement_distinct_optional_presence_preserved(self):
    text,_,_=self.capture(None,missing=True)
    self.assertIn('team_entitlement=missing team_metadata=string:value='+TEST_TEAM,text)
    text,_,_=self.capture(None)
    self.assertIn('team_entitlement=null',text)
    text,_,snapshot=self.capture(None)
    del snapshot['apps'][update.SOURCE]['TeamIdentifier']
    with self.assertRaises(BoundaryError)as caught:update.plan(snapshot)
    self.assertIn('team_metadata=missing',net.error_summary(caught.exception))
    text,_,_=self.capture(None,optional=True)
    self.assertIn('team_source=TeamIdentifier',text);self.assertIn('team_metadata=null',text)

 def test_every_wrong_type_is_explicit_without_values(self):
    for optional in (False,True):
     for value,kind in [(None,'null'),([], 'list'),(['PRIVATE-TOKEN'],'list'),
                        ({'PRIVATE-TOKEN':'PRIVATE-PATH'},'dict'),(7,'int'),
                        (True,'bool'),(False,'bool'),(b'PRIVATE-TOKEN','bytes'),
                        (1.5,'float'),(object(),'other')]:
      text,error,_=self.capture(value,optional)
      self.assertIn(('team_metadata='if optional else 'team_entitlement=')+kind,text)
      self.assertNotIn('PRIVATE',text);self.assertNotIn('object at',text)
      self.assertLess(len(text),450)
      self.assertFalse(any(v is value for v in vars(error).values()))

 def test_malicious_and_secret_strings_fully_redacted_and_bounded(self):
    values=['','PRIVATE-TOKEN','/private/UDID/path','secret@example.invalid',
            '\x1b]52;c;PRIVATE-TOKEN\x07','\u202eA1B2C3D4E5','<script>alert(1)</script>',
            'A1B2C3D4E5\n','é'*10,'A1B2C3D4E5\x00','A'*1000000,'A'*1048600]
    for optional in (False,True):
     for value in values:
      text,error,_=self.capture(value,optional)
      self.assertIn('string:redacted:length='+str(min(len(value),1048576)),text)
      self.assertTrue(text.isascii());self.assertLess(len(text),450)
      self.assertNotIn('PRIVATE',text);self.assertNotIn('/private',text)
      self.assertNotIn('<script',text);self.assertNotIn('\x1b',text)
      self.assertNotIn('\n',text);self.assertNotIn('\x00',text)
      self.assertNotIn(value,repr(vars(error))) if len(value)>20 else None

 def test_valid_expected_both_and_absent_optional_keep_gate_outputs(self):
    for bundle in (update.SOURCE,update.SOURCE+'.'+TEST_TEAM):
     snapshot=metadata(bundle);expected=update.plan(snapshot)
     self.assertEqual(expected['bundle'],bundle)
     for part in (snapshot['apps'][bundle],next(iter(snapshot['apps'][bundle]['PlugIns'].values()))):
      del part['TeamIdentifier']
     self.assertEqual(update.plan(snapshot),expected)
     self.assertEqual(update.team_diagnostic(BoundaryError('PRIVATE')),'')

 def test_gate_order_not_changed_by_conflicting_fields(self):
    snapshot=metadata();main=snapshot['apps'][update.SOURCE]
    main['Entitlements'][update.TEAM_KEY]='B2C3D4E5F6';main['Entitlements']['application-identifier']='B2C3D4E5F6.'+update.SOURCE;main['TeamIdentifier']='Z9Y8X7W6V5'
    with self.assertRaises(BoundaryError)as caught:update.plan(snapshot)
    text=net.error_summary(caught.exception)
    self.assertIn('team_source='+update.TEAM_SOURCES[1],text)
    self.assertIn('team_entitlement=string:value=B2C3D4E5F6 team_metadata=string:value=Z9Y8X7W6V5',text)
    main['Entitlements'][update.TEAM_KEY]=TEST_TEAM;main['TeamIdentifier']=TEST_TEAM
    main['Entitlements']['application-identifier']='PRIVATE'
    with self.assertRaises(BoundaryError)as caught:update.plan(snapshot)
    self.assertEqual(caught.exception.update_reason,'application-identifier-mismatch')
    self.assertNotIn('team_source=',net.error_summary(caught.exception))

 def test_unreadable_or_missing_entitlements_not_falsely_labeled_different_team(self):
    for value in (None,[],True,'PRIVATE'):
     snapshot=metadata();snapshot['apps'][update.SOURCE]['Entitlements']=value
     with self.assertRaises(BoundaryError)as caught:update.plan(snapshot)
     self.assertEqual(caught.exception.update_reason,'missing-entitlements')
     self.assertNotIn('team_source=',net.error_summary(caught.exception))

 def test_forged_exception_attributes_never_reflect_arbitrary_values(self):
    _,error,_=self.capture('B2C3D4E5F6',optional=True)
    good=error.update_team_details
    for details in [None,{},list(good),('PRIVATE',good[1],good[2]),
                    (good[0], 'string:value=SECRET\n',good[2]),
                    (good[0],'string:redacted:length=9999999',good[2]),
                    (good[0],'string:redacted:length=000001',good[2]),
                    (good[0],'<script>',good[2]),(good[0],True,good[2]),
                    (good[0],good[1]+'\u202e',good[2])]:
     error.update_team_details=details;text=net.error_summary(error)
     self.assertNotIn('team_source=',text);self.assertNotIn('PRIVATE',text)
    fake=RuntimeError('PRIVATE');fake.update_reason='team-mismatch';fake.update_team_details=good
    self.assertEqual(update.team_diagnostic(fake),'')

 def test_preaccount_main_flow_stops_once_and_preserves_consumed_marker(self):
    harness=test_update_startup.StartupMetadata()
    for optional in (False,True):
     for value in ([],{},True,'PRIVATE-TOKEN'):
      _,_,snapshot=self.capture(value,optional)
      mask=os.umask(0o077)
      try:error,calls,_=harness.flow(snapshot,old_marker=True)
      finally:os.umask(mask)
      self.assertEqual(calls,['--mirsa-update-info'])
      self.assertIn('metadata=team-mismatch',net.error_summary(error))
      self.assertIn('team_source=',net.error_summary(error))
      self.assertNotIn('PRIVATE',net.error_summary(error))

if __name__=='__main__':unittest.main()
