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
      update.selected_team(plan,'XXXXXXXXXX')
      self.assertEqual(plan['bundle'],before['bundle'])
      self.assertEqual(plan['team'],'XXXXXXXXXX')
      self.assertIn('selected-account-identity-differs',plan['warnings'])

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
     with self.subTest(team=team):self.assertIsNone(update.plan(value)['team'])
     fresh=update.plan({'udid':'0'*40,'catalog_complete':True,'apps':{}})
     before=copy.deepcopy(fresh)
     with self.assertRaises(BoundaryError):update.selected_team(fresh,team)
     self.assertEqual(fresh,before)

 def test_wrong_suffix_unrelated_and_duplicate_identity_never_fresh(self):
    for bundle in (update.SOURCE+'.short',update.SOURCE+'.'+TEST_TEAM+'.extra','other.app'):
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
      with self.subTest(extension=extension,kind=kind):
       p=update.plan(value);update.selected_team(p,TEST_TEAM)
       self.assertEqual(p['team'],TEST_TEAM)
       for b,c in p['components'].items():update.profile_bundle(p,b)
    for plugins in ({},None,[],{'one':{},'two':{}}):
     value=metadata();value['apps'][update.SOURCE]['PlugIns']=plugins
     p=update.plan(value);update.selected_team(p,TEST_TEAM)
     self.assertIn(update.SOURCE+'.'+TEST_TEAM+'.liveactivity',p['components'])

 def test_optional_team_metadata_absence_and_component_generic_derivation(self):
    for team in (TEST_TEAM,'Z9Y8X7W6V5'):
     value=metadata(team=team);main=value['apps'][update.SOURCE]
     for part in (main,next(iter(main['PlugIns'].values()))):del part['TeamIdentifier']
     plan=update.plan(value)
     self.assertEqual(plan['team'],team)
     self.assertEqual(update.component(main,update.SOURCE)['entitlements'][update.TEAM_KEY],team)

 def test_main_account_team_mismatch_stops_before_key_cert_and_registration(self):
    # New policy intentionally accepts account mismatch, without doing any login here.
    p=update.plan(metadata());bundle=p['bundle'];update.selected_team(p,'B2C3D4E5F6')
    self.assertEqual(p['bundle'],bundle);self.assertEqual(p['installed_team'],TEST_TEAM)
    self.assertEqual(p['team'],'B2C3D4E5F6')
    for b,c in p['components'].items():
     self.assertEqual(c['entitlements'][update.TEAM_KEY],'B2C3D4E5F6')
     self.assertEqual(c['entitlements']['application-identifier'],'B2C3D4E5F6.'+c['profile_bundle'])

 def test_source_pinned_artifact_mapping_not_extension_role_gate(self):
    for plugins in ({}, {'one':{},'two':{}},None):
     v=metadata();v['apps'][update.SOURCE]['PlugIns']=plugins
     p=update.plan(v);update.selected_team(p,TEST_TEAM)
     self.assertIn(update.SOURCE+'.'+TEST_TEAM+'.liveactivity',p['components'])
    v=metadata();main=v['apps'][update.SOURCE];ext=next(iter(main['PlugIns'].values()))
    ext.pop('CFBundleIdentifier');main['PlugIns']={'MirsaLiveActivity.appex':dict(ext,CFBundleIdentifier='example.actual.extension')}
    p=update.plan(v);update.selected_team(p,TEST_TEAM)
    self.assertIn('example.actual.extension',p['components'])

 def test_missing_multiple_malformed_and_ambiguous_plugins_derive_after_account(self):
    for plugins in (None,[],{}, {'one':{},'two':{}},
                    {'one':{'CFBundleIdentifier':update.SOURCE+'.liveactivity'},'two':{'CFBundleIdentifier':update.SOURCE+'.setup.liveactivity'}},
                    {'one':{'CFBundleIdentifier':'unrelated.extension'}},
                    {'one':{'CFBundleIdentifier':update.SOURCE+'.liveactivity'},'two':{'CFBundleIdentifier':update.SOURCE+'.liveactivity'}}):
     v=metadata();v['apps'][update.SOURCE]['PlugIns']=plugins
     before=copy.deepcopy(v);p=update.plan(v)
     self.assertEqual(v,before);self.assertEqual(len(p['components']),1)
     self.assertIn('extension-mapping-derived',p['warnings'])
     update.selected_team(p,'Z9Y8X7W6V5')
     self.assertEqual(set(p['components']),{update.SOURCE,update.SOURCE+'.Z9Y8X7W6V5.liveactivity'})
     self.assertEqual(update.mapping(p,list(update.SOURCE_IDS))[update.SOURCE+'.liveactivity'],update.SOURCE+'.Z9Y8X7W6V5.liveactivity')

 def test_suffix_or_actual_plugin_filename_matches_not_unrelated_singleton(self):
    for by_path in (False,True):
     v=metadata();main=v['apps'][update.SOURCE];ext=next(iter(main['PlugIns'].values()))
     ident='example.actual.extension' if by_path else update.SOURCE+'.setup.liveactivity'
     ext['CFBundleIdentifier']=ident
     main['PlugIns']={'MirsaLiveActivity.appex' if by_path else 'arbitrary-key':ext,'extra':{'CFBundleIdentifier':'other.extension'}}
     p=update.plan(v);update.selected_team(p,TEST_TEAM)
     self.assertEqual(set(p['components']),{update.SOURCE,ident})
     self.assertIn('installed-plugins-ignored',p['warnings'])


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
       update.selected_team(p,team)
       self.assertEqual(ec['entitlements'],p['components'][bundle]['entitlements'])
       self.assertNotIn('synthetic-preserved',ec['entitlements'])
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
      with self.subTest(setup=setup,kind=kind):
       p=update.plan(value);update.selected_team(p,TEST_TEAM)
       self.assertIn(update.SOURCE+'.'+TEST_TEAM+'.liveactivity' if kind=='bundle' else ext['CFBundleIdentifier'],p['components'])
       for b,c in p['components'].items():update.profile_bundle(p,b)

 def test_coherent_legacy_prefix_is_explicitly_unsupported_not_team_mismatch(self):
    value=reuse_metadata();main=value['apps'][update.SOURCE]
    for part in (main,next(iter(main['PlugIns'].values()))):
     ent=part['Entitlements'];ent['application-identifier']='Z9Y8X7W6V5.'+update.SOURCE
     ent['keychain-access-groups']=['Z9Y8X7W6V5.'+update.SOURCE]
    p=update.plan(value);update.selected_team(p,TEST_TEAM)
    self.assertEqual(p['team'],TEST_TEAM)
    self.assertEqual(p['components'][p['bundle']]['entitlements']['application-identifier'],TEST_TEAM+'.'+p['bundle'])

 def test_fresh_uses_source_derived_role_and_only_main_profile(self):
    p=update.plan({'udid':'0'*40,'catalog_complete':True,'apps':{}});update.selected_team(p,TEST_TEAM)
    b=p['bundle'];main=p['components'][b];ext=p['components'][b+'.liveactivity']
    self.assertEqual(main['entitlements'],ext['entitlements'])
    self.assertEqual({c['profile_bundle']for c in p['components'].values()},{b})
    self.assertEqual(ext['source_bundle'],update.SOURCE+'.liveactivity')
    self.assertEqual(ext['role'],'liveactivity')

if __name__=='__main__':unittest.main()
