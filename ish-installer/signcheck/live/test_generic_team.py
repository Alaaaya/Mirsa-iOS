"""Generic identity fixtures. Synthetic teams only, no network/device/auth."""
import contextlib,copy,os,tempfile,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
import run
from mirsa_ashell import update
from mirsa_ashell.errors import BoundaryError
from test_install_integrity import metadata,reuse_metadata,TEST_TEAM

class GenericTeam(unittest.TestCase):
 def test_arbitrary_team_base_and_suffixed_preserve_exact_installed_identity(self):
    for team in (TEST_TEAM,'B2C3D4E5F6','Z9Y8X7W6V5','abcdefghij','0123456789'):
     for bundle in (update.SOURCE,update.SOURCE+'.'+team):
      value=metadata(bundle,team);original=copy.deepcopy(value);plan=update.plan(value)
      self.assertEqual(value,original)
      self.assertEqual((plan['mode'],plan['team'],plan['bundle']),('update',team,bundle))
      update.selected_team(plan,team)
      self.assertEqual(set(plan['components']),{bundle,bundle+'.liveactivity'})
      for ident,c in plan['components'].items():
       self.assertEqual(c['entitlements']['application-identifier'],team+'.'+ident)
       self.assertEqual(c['entitlements'][update.GROUP],['group.'+bundle])
       self.assertEqual(c['entitlements']['keychain-access-groups'],[team+'.'+ident])
      before=copy.deepcopy(plan)
      with self.assertRaises(BoundaryError):update.selected_team(plan,'XXXXXXXXXX')
      self.assertEqual(plan,before)

 def test_complete_empty_catalog_only_fresh_selected_team_materializes_exact_components(self):
    for team in (TEST_TEAM,'B2C3D4E5F6','Z9Y8X7W6V5'):
     snapshot={'udid':'0'*40,'catalog_complete':True,'apps':{}}
     p=update.plan(snapshot)
     self.assertEqual((p['mode'],p['team'],p['bundle'],p['components']),('fresh',None,None,{}))
     update.selected_team(p,team);bundle=update.SOURCE+'.'+team
     self.assertEqual((p['team'],p['bundle']),(team,bundle))
     self.assertEqual(set(p['components']),{bundle,bundle+'.liveactivity'})
     for ident,c in p['components'].items():
      self.assertEqual(c['entitlements'],{
       update.TEAM_KEY:team,'application-identifier':team+'.'+bundle,
       update.GROUP:['group.'+bundle],'keychain-access-groups':[team+'.'+bundle],
       'get-task-allow':True})

 def test_incomplete_missing_malformed_catalog_never_becomes_fresh(self):
    cases=[None,[],{}, {'udid':'0'*40}, {'udid':'0'*40,'apps':{}}]
    for flag in (False,None,0,1,'true',[],{}):
     cases.append({'udid':'0'*40,'apps':{},'catalog_complete':flag})
    for apps in (None,[],False,'PRIVATE'):
     cases.append({'udid':'0'*40,'apps':apps,'catalog_complete':True})
    for value in cases:
     with self.subTest(value=value),self.assertRaises(BoundaryError):update.plan(value)

 def test_invalid_team_types_and_strings_stop_update_and_fresh(self):
    for team in (None,True,1,[],{},b'A1B2C3D4E5','','short','A'*11,'é'*10,'A1B2C3D4E5\n'):
     value=metadata();main=value['apps'][update.SOURCE]
     main['Entitlements'][update.TEAM_KEY]=team
     with self.subTest(team=team),self.assertRaises(BoundaryError):update.plan(value)
     fresh=update.plan({'udid':'0'*40,'catalog_complete':True,'apps':{}})
     before=copy.deepcopy(fresh)
     with self.assertRaises(BoundaryError):update.selected_team(fresh,team)
     self.assertEqual(fresh,before)

 def test_wrong_suffix_unrelated_and_duplicate_identity_never_fresh(self):
    for bundle in (update.SOURCE+'.B2C3D4E5F6',update.SOURCE+'.short',update.SOURCE+'.'+TEST_TEAM+'.extra','other.app'):
     with self.subTest(bundle=bundle),self.assertRaises(BoundaryError):update.plan(metadata(bundle))
    value=metadata();value['apps'].update(metadata(update.SOURCE+'.'+TEST_TEAM)['apps'])
    with self.assertRaises(BoundaryError):update.plan(value)

 def test_exact_group_keychain_extension_and_identity_boundaries(self):
    for extension in (False,True):
     for kind in ('group-prefix','group-extra','keychain-other','keychain-extra','appid','bundle','team-conflict','container'):
      value=metadata(update.SOURCE+'.'+TEST_TEAM);bundle=next(iter(value['apps']))
      main=value['apps'][bundle];part=next(iter(main['PlugIns'].values())) if extension else main
      ent=part['Entitlements'];ident=part['CFBundleIdentifier']
      if kind=='group-prefix':
       ent[update.GROUP]=['group.'+bundle+'.other'];part['GroupContainers']={ent[update.GROUP][0]:'/private/synthetic'}
      if kind=='group-extra':ent[update.GROUP].append('group.other')
      if kind=='keychain-other':ent['keychain-access-groups']=[TEST_TEAM+'.other']
      if kind=='keychain-extra':ent['keychain-access-groups'].append(TEST_TEAM+'.other')
      if kind=='appid':ent['application-identifier']='B2C3D4E5F6.'+ident
      if kind=='bundle':part['CFBundleIdentifier']=ident+'.other'
      if kind=='team-conflict':part['TeamIdentifier']='B2C3D4E5F6'
      if kind=='container':part['GroupContainers']={'group.other':'/private/synthetic'}
      with self.subTest(extension=extension,kind=kind),self.assertRaises(BoundaryError):update.plan(value)
    for plugins in ({},None,[],{'one':{},'two':{}}):
     value=metadata();value['apps'][update.SOURCE]['PlugIns']=plugins
     with self.assertRaises(BoundaryError):update.plan(value)

 def test_optional_team_metadata_absence_and_component_generic_derivation(self):
    for team in (TEST_TEAM,'Z9Y8X7W6V5'):
     value=metadata(team=team);main=value['apps'][update.SOURCE]
     for part in (main,next(iter(main['PlugIns'].values()))):del part['TeamIdentifier']
     plan=update.plan(value)
     self.assertEqual(plan['team'],team)
     self.assertEqual(update.component(main,update.SOURCE)['entitlements'][update.TEAM_KEY],team)

 def test_main_account_team_mismatch_stops_before_key_cert_and_registration(self):
    import plistlib
    calls=[]
    class Provider:
     state=SimpleNamespace(is_provisioned=lambda:True)
     def __init__(self,*a):pass
     def get_client_info(self):return {'client_info':'synthetic','user_agent':'synthetic'}
     def get_anisette_data(self):return {}
    class Account:
     spd={'adsid':'synthetic'}
     def __init__(self,*a):pass
     def get_app_token(self):return SimpleNamespace(token='synthetic')
     def drop(self):pass
    def forbidden(*a,**k):raise AssertionError('key/certificate/provisioning must not start')
    def device(args):
     calls.append(args[1]);self.assertEqual(args[1],'--mirsa-update-info')
     Path(args[2]).write_bytes(plistlib.dumps(metadata()))
    with tempfile.TemporaryDirectory()as tmp,contextlib.ExitStack()as stack:
     patches=[patch.object(run,'UPDATE_MODE',True),patch.object(run.Path,'home',lambda:Path(tmp)),patch.object(run.sys.stdin,'isatty',lambda:True),patch.object(run,'servers',lambda:[{'kind':2,'url':'https://synthetic.invalid'}]),patch.object(run,'NoResyncProvider',Provider),patch.object(run,'NoRetryGrandSlam',lambda **kw:object()),patch.object(run,'credential_form',lambda:('synthetic@example.invalid','synthetic')),patch.object(run,'AppleAccount',Account),patch.object(run,'login_once',lambda *a:calls.append('synthetic-login')),patch.object(run,'DeveloperSession',lambda *a:SimpleNamespace()),patch.object(run,'device_command',device),patch.object(run.p,'list_teams',lambda *a:(calls.append('synthetic-list-teams') or [SimpleNamespace(team_id='B2C3D4E5F6')])),patch.object(run.p,'generate_private_key',forbidden),patch('mirsa_ashell.certificate_choice.retrieve',forbidden),patch.object(run.p,'ensure_device_registered',forbidden),patch.object(run.p,'register_app_ids',forbidden),patch('builtins.print')]
     for item in patches:stack.enter_context(item)
     with self.assertRaises(BoundaryError):run.main()
    self.assertEqual(calls,['--mirsa-update-info','synthetic-login','synthetic-list-teams'])

class SetupReuseMain(unittest.TestCase):
 def test_setup_main_and_standard_roles_preserve_exact_entire_dictionary(self):
    for team in (TEST_TEAM,'Z9Y8X7W6V5'):
     for setup in (False,True):
      for bundle in (update.SOURCE,update.SOURCE+'.'+team):
       value=reuse_metadata(bundle,team,setup);before=copy.deepcopy(value)
       main=value['apps'][bundle];main['Entitlements']['synthetic-preserved']={'flag':True}
       ext=next(iter(main['PlugIns'].values()));ext['Entitlements']=copy.deepcopy(main['Entitlements'])
       p=update.plan(value);self.assertEqual(p['team'],team)
       ec=p['components'][ext['CFBundleIdentifier']]
       self.assertEqual(ec['profile_bundle'],bundle)
       self.assertEqual(ec['role'],'setup-liveactivity' if setup else 'liveactivity')
       self.assertEqual(ec['source_bundle'],update.SOURCE+'.liveactivity')
       self.assertEqual(ec['entitlements'],main['Entitlements'])
       self.assertEqual(p['components'][bundle]['role'],'main')
       self.assertEqual(p['components'][bundle]['profile_bundle'],bundle)

 def test_standard_own_extension_profile_remains_accepted(self):
    p=update.plan(metadata());b=p['bundle'];e=p['components'][b+'.liveactivity']
    self.assertEqual(e['profile_bundle'],b+'.liveactivity')
    self.assertEqual(e['entitlements']['application-identifier'],TEST_TEAM+'.'+b+'.liveactivity')

 def test_shared_extension_conflicts_and_unknown_roles_stop(self):
    for setup in (False,True):
     for kind in ('bundle','appid','team','groups','keychain','debug','extra','missing-entitlements','missing-groups','missing-container','missing-debug'):
      value=reuse_metadata(setup=setup);main=value['apps'][update.SOURCE];ext=next(iter(main['PlugIns'].values()));ent=ext['Entitlements']
      if kind=='bundle':ext['CFBundleIdentifier']=update.SOURCE+'.arbitrary.liveactivity'
      if kind=='appid':ent['application-identifier']=TEST_TEAM+'.arbitrary'
      if kind=='team':ent[update.TEAM_KEY]='Z9Y8X7W6V5'
      if kind=='groups':ent[update.GROUP]=['group.other'];ext['GroupContainers']={'group.other':'/synthetic'}
      if kind=='keychain':ent['keychain-access-groups']=[TEST_TEAM+'.other']
      if kind=='debug':ent['get-task-allow']=False
      if kind=='extra':ent['synthetic-extension-only']=True
      if kind=='missing-entitlements':del ext['Entitlements']
      if kind=='missing-groups':del ent[update.GROUP]
      if kind=='missing-container':del ext['GroupContainers']
      if kind=='missing-debug':del ent['get-task-allow']
      with self.subTest(setup=setup,kind=kind),self.assertRaises(BoundaryError):update.plan(value)

 def test_coherent_legacy_prefix_is_explicitly_unsupported_not_team_mismatch(self):
    value=reuse_metadata();main=value['apps'][update.SOURCE]
    for part in (main,next(iter(main['PlugIns'].values()))):
     ent=part['Entitlements'];ent['application-identifier']='Z9Y8X7W6V5.'+update.SOURCE
     ent['keychain-access-groups']=['Z9Y8X7W6V5.'+update.SOURCE]
    with self.assertRaises(BoundaryError)as e:update.plan(value)
    self.assertEqual(e.exception.update_reason,'unsupported-app-id-prefix')

 def test_fresh_uses_source_derived_role_and_only_main_profile(self):
    p=update.plan({'udid':'0'*40,'catalog_complete':True,'apps':{}});update.selected_team(p,TEST_TEAM)
    b=p['bundle'];main=p['components'][b];ext=p['components'][b+'.liveactivity']
    self.assertEqual(main['entitlements'],ext['entitlements'])
    self.assertEqual({c['profile_bundle']for c in p['components'].values()},{b})
    self.assertEqual(ext['source_bundle'],update.SOURCE+'.liveactivity')
    self.assertEqual(ext['role'],'liveactivity')

if __name__=='__main__':unittest.main()
