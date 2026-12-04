import copy,hashlib,io,os,plistlib,struct,subprocess,tempfile,unittest,zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
import run
from mirsa_ashell import codesign,sign,integrity,update,install_diagnostics as diag,net,coderesources
from mirsa_ashell.errors import BoundaryError
from vendor.tests.test_sign import _make_key_cert,_cms_signer_for,minimal_macho_with_empty_signature,_make_profile,_make_app_bundle,_make_ipa,UDID
from cryptography.hazmat.primitives import hashes,serialization
from cryptography.hazmat.primitives.serialization import pkcs7

TEST_TEAM='A1B2C3D4E5'

def metadata(bundle=update.SOURCE,team=TEST_TEAM):
    group='group.'+bundle
    def component(b):return {'CFBundleIdentifier':b,'TeamIdentifier':team,'SignerIdentity':'Synthetic signer','Entitlements':{'application-identifier':team+'.'+b,'com.apple.developer.team-identifier':team,'get-task-allow':True,'keychain-access-groups':[team+'.'+b],update.GROUP:[group]},'GroupContainers':{group:'/private/synthetic-group-container'}}
    main=component(bundle);main['PlugIns']={'synthetic-plugin':component(bundle+'.liveactivity')}
    return {'udid':UDID,'catalog_complete':True,'apps':{bundle:main}}

def reuse_metadata(bundle=update.SOURCE,team=TEST_TEAM,setup=False):
    value=metadata(bundle,team);main=value['apps'][bundle]
    ext=next(iter(main['PlugIns'].values()))
    ext['CFBundleIdentifier']=bundle+('.setup.liveactivity' if setup else '.liveactivity')
    ext['Entitlements']=copy.deepcopy(main['Entitlements'])
    return value


class Diagnostics(unittest.TestCase):
 def test_helper_exit_exact_physical_generic_reproduced_then_safe_details(self):
    for stage,cls,code in [('afc-close','OperationError','none'),('install-status','DeviceInstallError','ApplicationVerificationFailed'),('install-status','TimeoutError','none')]:
     text='private noise token/account\nMIRSA_INSTALL_V1 substage='+stage+' class='+cls+' protocol='+code+'\n'
     with patch.object(run.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['helper'],stderr=text)):
      with self.assertRaises(diag.InstallError) as e:run.device_command(['helper','--install-mirsa-update','local','snapshot'])
     summary=net.error_summary(e.exception);self.assertIn('substage='+stage,summary);self.assertIn('protocol_error='+code,summary);self.assertNotIn('private',summary)
    old=diag.from_stderr('Signature verified. Installing standalone test app\nstage=device-install')
    self.assertEqual(old.substage,'install-helper')
 def test_arbitrary_stderr_tokens_and_forged_exception_never_reflected(self):
    for raw in ['MIRSA_INSTALL_V1 substage=private class=Secret protocol=token', 'x'*8193, 'MIRSA_INSTALL_V1 substage=afc-close class=OperationError protocol=none\n'*2, '\x1bMIRSA_INSTALL_V1 substage=afc-close class=OperationError protocol=none']:
     self.assertEqual(diag.from_stderr(raw).substage,'install-helper')
    fake=RuntimeError('secret');fake.substage='install-status';fake.local_class='DeviceInstallError';fake.protocol='ApplicationVerificationFailed';self.assertIsNone(diag.summary(fake))
 def test_native_unsupported_prefix_fixed_grammar_never_leaks_arbitrary_details(self):
    line='MIRSA_INSTALL_V1 substage=install-preflight class=UnsupportedAppIdentifierPrefix protocol=none'
    error=diag.from_stderr('PRIVATE-PREFIX-AND-ACCOUNT\n'+line+'\n')
    self.assertEqual(error.local_class,'UnsupportedAppIdentifierPrefix')
    summary=net.error_summary(error)
    self.assertIn('local_class=UnsupportedAppIdentifierPrefix',summary)
    self.assertNotIn('PRIVATE',summary)
    for forged in (line+'PRIVATE',line.replace('UnsupportedAppIdentifierPrefix','UnsupportedAppIdentifierPrefixPRIVATE'),line+'\n'+line):
     self.assertEqual(diag.from_stderr(forged).local_class,'HelperExit')

 def test_downloaded_profile_legacy_prefix_has_clear_fixed_reason(self):
    key,cert=_make_key_cert();cert_der=cert.public_bytes(serialization.Encoding.DER)
    raw=sign.parse_mobileprovision(_make_profile(key,cert,update.SOURCE,team=TEST_TEAM)).plist
    raw['Entitlements'][update.TEAM_KEY]=TEST_TEAM
    raw['Entitlements']['application-identifier']='Z9Y8X7W6V5.'+update.SOURCE
    raw['Entitlements']['keychain-access-groups']=['Z9Y8X7W6V5.'+update.SOURCE]
    profile=pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(raw)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
    with patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True),self.assertRaises(BoundaryError)as caught:
     sign.validate_profile(profile,cert_der,UDID,TEST_TEAM,update.SOURCE)
    self.assertEqual(caught.exception.update_reason,'unsupported-app-id-prefix')
    self.assertNotIn('Z9Y8X7W6V5',net.error_summary(caught.exception))

 def test_helper_timeout_and_success_capture(self):
    with patch.object(run.subprocess,'run',side_effect=subprocess.TimeoutExpired('helper',510)):
     with self.assertRaises(diag.InstallError) as e:run.device_command(['helper','--install-mirsa-update','local','snapshot'])
    self.assertEqual(e.exception.local_class,'TimeoutError')
    with patch.object(run.subprocess,'run',return_value=SimpleNamespace(stdout='',stderr='')) as p:run.device_command(['helper','--mirsa-update-info','local'])
    self.assertEqual(p.call_args.kwargs['timeout'],510)

class UpdateGate(unittest.TestCase):
 def test_three_reported_identities_are_not_rewritten_or_inferred(self):
    for b in (update.SOURCE,update.SOURCE+'.'+TEST_TEAM):
     p=update.plan(metadata(b));self.assertEqual(p['bundle'],b);update.selected_team(p,TEST_TEAM)
     update.selected_team(p,'B2C3D4E5F6');self.assertEqual(p['bundle'],b);self.assertEqual(p['team'],'B2C3D4E5F6')
 def test_missing_ambiguous_team_extension_groups_keychain_stop(self):
    base=metadata();b=update.SOURCE
    cases=[]
    x=copy.deepcopy(base);x['apps'][b+'.S72V3W2Y49']=copy.deepcopy(x['apps'][b]);cases.append(x)
    for path in [('Entitlements',),('GroupContainers',),('PlugIns',),('Entitlements','application-identifier'),('Entitlements','com.apple.developer.team-identifier'),('Entitlements','keychain-access-groups'),('Entitlements',update.GROUP)]:
     x=copy.deepcopy(base);d=x['apps'][b]
     for k in path[:-1]:d=d[k]
     del d[path[-1]];cases.append(x)
    x=copy.deepcopy(base);x['apps'][b]['Entitlements']['com.apple.developer.team-identifier']='S72V3W2Y49';cases.append(x)
    x=copy.deepcopy(base);x['apps'][b]['PlugIns']['synthetic-plugin']['CFBundleIdentifier']='wrong.extension';cases.append(x)
    x=copy.deepcopy(base);x['apps'][b]['GroupContainers']={'group.other':'private'};cases.append(x)
    for index,x in enumerate(cases):
     if index==0:
      with self.assertRaises(BoundaryError):update.plan(x)
     else:
      p=update.plan(x);update.selected_team(p,TEST_TEAM)
      self.assertEqual(p['team'],TEST_TEAM)
 def test_unapproved_profile_cannot_drop_or_migrate_entitlements(self):
    p=update.plan(metadata());b=p['bundle'];ent=p['components'][b]['entitlements'];self.assertEqual(update.requested(p,b,ent),ent)
    for k in ent:
     allowed=dict(ent);del allowed[k]
     with self.assertRaises(BoundaryError):update.requested(p,b,allowed)
 def test_input_is_exact_hash_pinned_and_nested_catalog_validated(self):
    update.verify_input(Path(__file__).with_name('mirsa-update-unsigned.ipa'))
    with tempfile.TemporaryDirectory() as t:
     p=Path(t)/'bad.ipa';p.write_bytes(b'bad')
     with self.assertRaises(BoundaryError):update.verify_input(p)
 def test_full_main_missing_metadata_stops_before_anisette_credentials_account(self):
    with tempfile.TemporaryDirectory() as t,patch.object(run,'UPDATE_MODE',True),patch.object(run.Path,'home',lambda:Path(t)),patch.object(run.sys.stdin,'isatty',lambda:True),patch.object(run,'servers',side_effect=AssertionError('no account setup')),patch.object(run,'credential_form',side_effect=AssertionError('no credentials')),patch.object(run,'device_command',lambda args:Path(args[2]).write_bytes(plistlib.dumps({'udid':UDID,'apps':{}}))),patch('builtins.print'):
     with self.assertRaises(BoundaryError):run.main()
     self.assertFalse((Path(t)/'.mirsa/signcheck/apple-login-attempted').exists())

class IndependentIntegrity(unittest.TestCase):
 def test_nested_dictionary_golden_and_malformed_old_tag(self):
    ent={'nested':{'k':True}};gold=bytes.fromhex('7019020101b01430120c066e6573746564b00830060c016b0101ff')
    self.assertEqual(codesign.der_entitlements(ent),gold);self.assertEqual(integrity.der_entitlements(gold),ent)
    with self.assertRaises(BoundaryError):integrity.der_entitlements(gold.replace(b'\xb0\x08',b'\x31\x08'))
    for bad in (b'BAD',b'\x70\x80\x00\x00',gold[:-1]):
     with self.assertRaises((BoundaryError,ValueError)):integrity.der_entitlements(bad)
 def test_independent_cd_cms_and_freshly_resigned_wrong_der(self):
    key,cert=_make_key_cert();cd=cert.public_bytes(serialization.Encoding.DER);team=TEST_TEAM;ident=update.SOURCE
    ent={'get-task-allow':True,'nested':{'test':True}}
    config=codesign.MachOConfig(ident,team,ent,cms_signer=_cms_signer_for(key,cert),info_plist=b'info',code_resources=b'resources')
    signed=codesign.sign_macho_data(minimal_macho_with_empty_signature(),config)
    integrity.macho(signed,ident,team,b'info',b'resources',cd)
    for args in [('wrong.id',team,b'info',b'resources'),(ident,'WRONGTEAM0',b'info',b'resources'),(ident,team,b'bad',b'resources'),(ident,team,b'info',b'bad')]:
     with self.assertRaises(BoundaryError):integrity.macho(signed,*args,cd)
    with patch.object(codesign,'der_entitlements',return_value=b'BAD'):
     bad=codesign.sign_macho_data(minimal_macho_with_empty_signature(),config)
    with self.assertRaises(BoundaryError):integrity.macho(bad,ident,team,b'info',b'resources',cd)
    bad=bytearray(signed);bad[400]^=1
    with self.assertRaises(BoundaryError):integrity.macho(bytes(bad),ident,team,b'info',b'resources',cd)
 def test_resource_prefix_and_nonbundle_framework_assets_are_sealed(self):
    with tempfile.TemporaryDirectory() as t:
     p=Path(t);(p/'Frameworks/Assets').mkdir(parents=True);(p/'SC_Info').mkdir();(p/'_CodeSignature').mkdir()
     for n in ('Info.plist','Executable','SC_InfoRequired.txt','Frameworks/Assets/data.bin','SC_Info/private','_CodeSignature/CodeResources'):(p/n).write_bytes(b'fixture')
     files,_=coderesources.collect_bundle_files(p,'Executable',[]);names={str(Path(f).relative_to(p))for f in files}
     self.assertIn('SC_InfoRequired.txt',names);self.assertIn('Frameworks/Assets/data.bin',names);self.assertNotIn('SC_Info/private',names)
     maps=coderesources.CodeResourcesMaps()
     for f in files:maps.insert_hash(coderesources.hash_bundle_file(p,f))
     resources=plistlib.loads(coderesources.encode_code_resources(maps));integrity.resource_coverage(p,'Executable',set(),resources)
     del resources['files2']['SC_InfoRequired.txt']
     with self.assertRaises(BoundaryError):integrity.resource_coverage(p,'Executable',set(),resources)
 def test_nested_mirsa_extension_framework_and_exact_identity_preserved(self):
    key,cert=_make_key_cert();key_der=key.private_bytes(serialization.Encoding.DER,serialization.PrivateFormat.PKCS8,serialization.NoEncryption());cert_der=cert.public_bytes(serialization.Encoding.DER)
    p=update.plan(metadata());b=p['bundle'];profiles={}
    for ident,c in p['components'].items():
     raw=sign.parse_mobileprovision(_make_profile(key,cert,ident,team=TEST_TEAM)).plist
     raw['Entitlements']=c['entitlements'];profiles[ident]=pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(raw)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
    with tempfile.TemporaryDirectory() as t:
     t=Path(t);app=_make_app_bundle(t/'src',update.SOURCE);fw=app/'Frameworks/libssl.framework';fw.mkdir(parents=True)
     (fw/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':update.FRAMEWORK,'CFBundleExecutable':'libssl'}));m=bytearray(minimal_macho_with_empty_signature());struct.pack_into('<I',m,12,6);(fw/'libssl').write_bytes(m);(fw/'libssl').chmod(0o755)
     (app/'SC_InfoRequired.txt').write_bytes(b'required');assets=app/'Frameworks/Assets';assets.mkdir();(assets/'data.bin').write_bytes(b'required asset');ipa=t/'input.ipa';_make_ipa(app,ipa)
     with patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True):
      signed,report=sign.sign_ipa(ipa,sign.SigningIdentity(key_der,cert_der),profiles,TEST_TEAM,UDID,t/'signed',update_plan=p)
     self.assertTrue(report['verified']);self.assertEqual(report['bundle_id'],b)
     # Native-boundary verifier independently opens the final IPA and profiles.
     import verify_update_artifact
     snapshot=metadata();snapshot.update(selected_team=TEST_TEAM,target_bundle=b,artifact_sha256=hashlib.sha256(signed.read_bytes()).hexdigest(),certificate_der=cert_der)
     state=t/'state.plist';state.write_bytes(plistlib.dumps(snapshot))
     with patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True):
      self.assertTrue(verify_update_artifact.verify(signed,state)['verified'])
     snapshot['artifact_sha256']='0'*64;state.write_bytes(plistlib.dumps(snapshot))
     with self.assertRaises(BoundaryError):verify_update_artifact.verify(signed,state)
     changed=copy.deepcopy(p);changed['components'][b]['entitlements']['keychain-access-groups']=[TEST_TEAM+'.other']
     with self.assertRaises(BoundaryError):sign.verify_signed_ipa(signed,b,sign.SigningIdentity(key_der,cert_der),profiles,update_plan=changed)
     with zipfile.ZipFile(signed)as z:
      ids=[plistlib.loads(z.read(n))['CFBundleIdentifier']for n in z.namelist()if n.endswith(('.app/Info.plist','.appex/Info.plist','.framework/Info.plist'))];self.assertEqual(set(ids),{b,b+'.liveactivity',update.FRAMEWORK})

class ActualCIInputOfflineSigning(unittest.TestCase):
 def test_actual_pinned_crashfix_ipa_resigns_all_components_and_independently_verifies(self):
    self.actual_input(False)
 def test_actual_pinned_fresh_ipa_and_native_snapshot_verifier(self):
    self.actual_input(True)
 def test_actual_ci_arbitrary_extension_selected_account_mismatch(self):
    self.actual_input(False,arbitrary=True)
 def test_actual_pinned_missing_plugins_derived_after_account_signs_and_verifies(self):
    self.actual_input(False,missing=True)
 def actual_input(self,fresh,arbitrary=False,missing=False):
    # Fresh synthetic key/cert and locally issued profiles, never Apple/device calls.
    key,cert=_make_key_cert();key_der=key.private_bytes(serialization.Encoding.DER,serialization.PrivateFormat.PKCS8,serialization.NoEncryption());cert_der=cert.public_bytes(serialization.Encoding.DER)
    snapshot={'udid':UDID,'catalog_complete':True,'apps':{}} if fresh else metadata()
    if arbitrary:
     main=snapshot['apps'][update.SOURCE];ext=next(iter(main['PlugIns'].values()))
     ext['CFBundleIdentifier']='example.synthetic.actual-extension'
     main['PlugIns']={'MirsaLiveActivity.appex':ext}
     ext['Entitlements']=copy.deepcopy(main['Entitlements'])
    if missing:snapshot['apps'][update.SOURCE].pop('PlugIns')
    signing_team='B2C3D4E5F6' if arbitrary or missing else TEST_TEAM
    plan=update.plan(snapshot);update.selected_team(plan,signing_team);profiles={}
    for ident,c in plan['components'].items():
     if c.get('profile_bundle',ident)!=ident:continue
     raw=sign.parse_mobileprovision(_make_profile(key,cert,ident,team=signing_team)).plist;raw['Entitlements']=c['entitlements']
     profiles[ident]=pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(raw)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
    for ident,c in plan['components'].items():profiles[ident]=profiles[c.get('profile_bundle',ident)]
    source=Path(__file__).with_name('mirsa-update-unsigned.ipa');update.verify_input(source)
    with tempfile.TemporaryDirectory()as t,patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True):
     signed,report=sign.sign_ipa(source,sign.SigningIdentity(key_der,cert_der),profiles,signing_team,UDID,Path(t)/'signed',update_plan=plan)
     self.assertTrue(report['verified']);self.assertEqual(report['bundle_id'],plan['bundle'])
     import verify_update_artifact
     snapshot.update(selected_team=signing_team,target_bundle=plan['bundle'],artifact_sha256=hashlib.sha256(signed.read_bytes()).hexdigest(),certificate_der=cert_der)
     state=Path(t)/'verified.plist';state.write_bytes(plistlib.dumps(snapshot))
     self.assertTrue(verify_update_artifact.verify(signed,state)['verified'])
     for field in ('selected_team','target_bundle'):
      bad=copy.deepcopy(snapshot);del bad[field];state.write_bytes(plistlib.dumps(bad))
      with self.assertRaises(BoundaryError):verify_update_artifact.verify(signed,state)
     state.write_bytes(plistlib.dumps(snapshot))
     self.assertLess(signed.stat().st_size,64*1024*1024)
     with zipfile.ZipFile(signed) as z:self.assertTrue(all(i.compress_type==zipfile.ZIP_DEFLATED for i in z.infolist() if not i.is_dir()))

class UpdateMainBoundary(unittest.TestCase):
 def test_synthetic_full_update_sign_then_native_failure_uses_new_private_verified_snapshot(self):
    self.main_flow(False)
 def test_fresh_full_main_sets_groups_before_profiles_and_verifies_native_snapshot(self):
    self.main_flow(True)
 def test_fresh_invalid_server_group_id_stops_before_profiles_or_assignment(self):
    for group_id in (None,True,[],{},'', 'bad group','bad/group','é'*10,'A'*257):
     with self.subTest(group_id=group_id):self.main_flow(True,group_id)
 def test_setup_reusemain_full_flow_preserves_full_snapshot_for_native_proof(self):
    self.main_flow(False,setup_layout=True)
 def test_different_account_team_full_flow_signs_and_installs_once(self):
    self.main_flow(False,account_team='B2C3D4E5F6')
 def test_missing_plugins_full_flow_reaches_mock_account_signs_and_installs_once(self):
    self.main_flow(False,missing_plugins=True,account_team='B2C3D4E5F6')
 def test_setup_route_fresh_mock_flow(self):self.main_flow(True,setup_route=True)
 def test_setup_route_update_mock_flow(self):self.main_flow(False,setup_route=True)
 def main_flow(self,fresh,server_group='SyntheticGroup001',setup_layout=False,account_team=TEST_TEAM,missing_plugins=False,setup_route=False):
    import verify_update_artifact
    key,cert=_make_key_cert();cert_der=cert.public_bytes(serialization.Encoding.DER)
    snapshot={'udid':UDID,'catalog_complete':True,'apps':{}} if fresh else (reuse_metadata(update.SOURCE+'.'+TEST_TEAM,TEST_TEAM,True) if setup_layout else metadata())
    if missing_plugins:snapshot['apps'][update.SOURCE].pop('PlugIns')
    if setup_route:
     if not fresh:snapshot=metadata(update.SETUP_SOURCE+'.'+TEST_TEAM,TEST_TEAM)
     snapshot['target_kind']='setup'
    plan=update.plan(snapshot);update.selected_team(plan,account_team);profiles={}
    for ident,c in plan['components'].items():
     if c.get('profile_bundle',ident)!=ident:continue
     raw=sign.parse_mobileprovision(_make_profile(key,cert,ident,team=account_team)).plist;raw['Entitlements']=c['entitlements']
     profiles[ident]=pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(raw)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
    for ident,c in plan['components'].items():profiles[ident]=profiles[c.get('profile_bundle',ident)]
    provisioned={c.get('profile_bundle',ident)for ident,c in plan['components'].items()}
    calls=[];issued=[];setup=[]
    class Provider:
     state=SimpleNamespace(is_provisioned=lambda:True)
     def __init__(self,*a):pass
     def get_client_info(self):return {'client_info':'fixture','user_agent':'fixture'}
     def get_anisette_data(self):return {}
    class Account:
     spd={'adsid':'synthetic','GsIdmsToken':'synthetic','sk':b'synthetic','c':b'synthetic'}
     def __init__(self,*a):pass
     def get_app_token(self):return SimpleNamespace(token='synthetic')
     def drop(self):self.spd=None
    def device(args):
     calls.append(args[1]);path=Path(args[2])
     if args[1]==('--mirsa-setup-info' if setup_route else '--mirsa-update-info'):path.write_bytes(plistlib.dumps(snapshot));return
     self.assertEqual(args[1],'--install-mirsa-setup' if setup_route else '--install-mirsa-update')
     if setup_route:
      session_file=Path(args[4]);handoff=plistlib.loads(session_file.read_bytes())
      self.assertEqual(handoff['recipient_bundle'],plan['bundle'])
      self.assertEqual(handoff['expires_at']-handoff['created_at'],3600)
      self.assertNotIn('password',repr(handoff))
      self.assertEqual(session_file.stat().st_mode&0o777,0o600)
     state=Path(args[3]);self.assertEqual(state.name,'verified-update.plist')
     self.assertEqual(state.stat().st_mode&0o077,0);self.assertTrue(verify_update_artifact.verify(path,state)['verified'])
     raise diag.InstallError('install-status','DeviceInstallError','ApplicationVerificationFailed')
    def register(session,team,ids):
     self.assertEqual(set(ids),provisioned);setup.append(('register',));return {i:run.p.AppId(i,i,'Fixture') for i in ids}
    def ensure_group(session,team,name,group):
     self.assertEqual(group,'group.'+plan['bundle']);setup.append(('group',group));return dict(identifier=group,**({'applicationGroup':server_group} if server_group is not None else {}))
    def feature(session,team,ident):
     self.assertIn(ident.identifier,plan['components']);setup.append(('feature',ident.identifier))
    def assign(session,team,ident,groups):
     self.assertEqual(groups,'SyntheticGroup001');self.assertIs(type(groups),str);setup.append(('assign',ident.identifier))
    def profile(session,team,ident):
     setup.append(('profile',ident.identifier));return SimpleNamespace(encoded_profile=profiles[ident.identifier])
    with tempfile.TemporaryDirectory() as t:
     home=Path(t)
     patches=[patch.object(run,'SETUP_MODE',setup_route),patch.object(run,'UPDATE_MODE',True),patch.object(run.Path,'home',lambda:home),patch.object(run.sys.stdin,'isatty',lambda:True),patch.object(run,'servers',lambda:[{'kind':2,'url':'https://synthetic.invalid'}]),patch.object(run,'NoResyncProvider',Provider),patch.object(run,'NoRetryGrandSlam',lambda **kw:object()),patch.object(run,'credential_form',lambda:('synthetic@example.invalid','synthetic-password')),patch.object(run,'AppleAccount',Account),patch.object(run,'login_once',lambda *a:issued.append(1)),patch.object(run,'DeveloperSession',lambda *a:SimpleNamespace()),patch.object(run,'device_command',device),patch.object(run.p,'list_teams',lambda *a:[SimpleNamespace(team_id=account_team)]),patch.object(run.p,'generate_private_key',lambda:key),patch('mirsa_ashell.certificate_choice.retrieve',lambda session,team,k,*a:(SimpleNamespace(cert_der=cert_der),k)),patch.object(run.p,'ensure_device_registered',lambda *a:None),patch.object(run.p,'register_app_ids',register),patch.object(run.p,'ensure_app_group',ensure_group),patch.object(run.p,'enable_app_group_feature',feature),patch.object(run.p,'assign_app_group',assign),patch.object(run.p,'download_team_provisioning_profile',profile),patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True),patch('builtins.print')]
     import contextlib
     with contextlib.ExitStack()as stack:
      for p in patches:stack.enter_context(p)
      if fresh and server_group!='SyntheticGroup001':
       with self.assertRaises(BoundaryError):run.main()
       self.assertEqual(setup,[('register',),('group','group.'+plan['bundle'])])
       self.assertEqual(calls,['--mirsa-update-info'])
       return
      with self.assertRaises(diag.InstallError)as e:run.main()
      self.assertEqual(e.exception.protocol,'ApplicationVerificationFailed');self.assertEqual(calls,['--mirsa-setup-info','--install-mirsa-setup'] if setup_route else ['--mirsa-update-info','--install-mirsa-update']);self.assertEqual(issued,[1])
      expected=[('register',)]
      expected.append(('group','group.'+plan['bundle']))
      for ident in sorted(provisioned):expected.extend([('feature',ident),('assign',ident)])
      expected.extend(('profile',ident)for ident in sorted(provisioned))
      self.assertEqual(setup,expected)
      marker=home/'.mirsa/signcheck/apple-login-attempted';self.assertTrue(marker.exists());before=marker.read_bytes()
      with self.assertRaises(BoundaryError):run.main()
      self.assertEqual(issued,[1]);self.assertEqual(marker.read_bytes(),before)

class SetupReuseMainActualCI(unittest.TestCase):
 def test_actual_ci_setup_role_main_cms_shared_and_native_verifier(self):
    key,cert=_make_key_cert();key_der=key.private_bytes(serialization.Encoding.DER,serialization.PrivateFormat.PKCS8,serialization.NoEncryption());cert_der=cert.public_bytes(serialization.Encoding.DER)
    snapshot=reuse_metadata(update.SOURCE+'.'+TEST_TEAM,setup=True);plan=update.plan(snapshot);b=plan['bundle'];ext=b+'.setup.liveactivity'
    raw=sign.parse_mobileprovision(_make_profile(key,cert,b,team=TEST_TEAM)).plist;raw['Entitlements']=plan['components'][b]['entitlements']
    def cms(data):return pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(data)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
    main_profile=cms(raw);profiles={b:main_profile,ext:main_profile};identity=sign.SigningIdentity(key_der,cert_der)
    with tempfile.TemporaryDirectory()as t,patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True):
     t=Path(t);source=Path(__file__).with_name('mirsa-update-unsigned.ipa');update.verify_input(source)
     signed,report=sign.sign_ipa(source,identity,profiles,TEST_TEAM,UDID,t/'signed',update_plan=plan)
     self.assertTrue(report['verified'])
     import verify_update_artifact
     snapshot.update(selected_team=TEST_TEAM,target_bundle=b,artifact_sha256=hashlib.sha256(signed.read_bytes()).hexdigest(),certificate_der=cert_der)
     state=t/'state.plist';state.write_bytes(plistlib.dumps(snapshot));self.assertTrue(verify_update_artifact.verify(signed,state)['verified'])
     with zipfile.ZipFile(signed)as z:
      embedded=[z.read(n)for n in z.namelist()if n.endswith('/embedded.mobileprovision')]
      self.assertEqual(len(embedded),2);self.assertEqual(embedded,[main_profile,main_profile])
      ids=[plistlib.loads(z.read(n))['CFBundleIdentifier']for n in z.namelist()if n.endswith(('.app/Info.plist','.appex/Info.plist'))]
      self.assertEqual(set(ids),{b,ext})
     # A separately CMS-issued, otherwise compatible profile cannot masquerade as exact shared main bytes.
     altered=copy.deepcopy(raw);altered['Name']='different compatible synthetic profile';wrong=cms(altered)
     self.assertNotEqual(wrong,main_profile)
     with self.assertRaises(BoundaryError):sign.sign_ipa(source,identity,{b:main_profile,ext:wrong},TEST_TEAM,UDID,t/'wrong',update_plan=plan)
     tampered=t/'tampered.ipa'
     with zipfile.ZipFile(signed)as src,zipfile.ZipFile(tampered,'w',zipfile.ZIP_DEFLATED)as dst:
      for member in src.infolist():dst.writestr(member,wrong if member.filename.endswith('.appex/embedded.mobileprovision')else src.read(member))
     snapshot['artifact_sha256']=hashlib.sha256(tampered.read_bytes()).hexdigest();state.write_bytes(plistlib.dumps(snapshot))
     with self.assertRaises(BoundaryError):verify_update_artifact.verify(tampered,state)
     self.assertTrue(sign.verify_signed_ipa(signed,b,identity,profiles,update_plan=plan)['verified'])

class Wifi18CompactActualCI(unittest.TestCase):
 def test_compact_actual_ci_setup_shared_profile_artifact_verification(self):
    original=reuse_metadata
    def compact(*args,**kwargs):
     value=original(*args,**kwargs);main=next(iter(value['apps'].values()));main['irrelevant']=b'x'*65536
     before=update.plan(value)
     main.pop('irrelevant')
     def project(m):
      out={k:v for k,v in m.items() if k in ('CFBundleIdentifier','Path','BundlePath','CFBundleExecutable')}
      out['Entitlements']={k:v for k,v in m.get('Entitlements',{}).items() if k in ('application-identifier','com.apple.developer.team-identifier')}
      return out
     out=project(main);out['PlugIns']={}
     for key,ext in main['PlugIns'].items():
      e=project(ext);e['_mirsa_entitlements_equal_main']=ext.get('Entitlements')==main.get('Entitlements');out['PlugIns'][key]=e
     value['apps'][next(iter(value['apps']))]=out
     after=update.plan(value)
     for ident,c in before['components'].items():
      self.assertEqual(c['profile_bundle'],after['components'][ident]['profile_bundle'])
      self.assertEqual(c['entitlements'],after['components'][ident]['entitlements'])
     return value
    with patch.dict(globals(),reuse_metadata=compact):
     SetupReuseMainActualCI('test_actual_ci_setup_role_main_cms_shared_and_native_verifier').test_actual_ci_setup_role_main_cms_shared_and_native_verifier()
