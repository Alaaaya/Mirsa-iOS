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

def metadata(bundle=update.SOURCE):
    group='group.'+bundle
    def component(b):return {'CFBundleIdentifier':b,'TeamIdentifier':update.TEAM,'SignerIdentity':'Synthetic signer','Entitlements':{'application-identifier':update.TEAM+'.'+b,'com.apple.developer.team-identifier':update.TEAM,'get-task-allow':True,'keychain-access-groups':[update.TEAM+'.'+b],update.GROUP:[group]},'GroupContainers':{group:'/private/synthetic-group-container'}}
    main=component(bundle);main['PlugIns']={'synthetic-plugin':component(bundle+'.liveactivity')}
    return {'udid':UDID,'apps':{bundle:main}}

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
 def test_helper_timeout_and_success_capture(self):
    with patch.object(run.subprocess,'run',side_effect=subprocess.TimeoutExpired('helper',510)):
     with self.assertRaises(diag.InstallError) as e:run.device_command(['helper','--install-mirsa-update','local','snapshot'])
    self.assertEqual(e.exception.local_class,'TimeoutError')
    with patch.object(run.subprocess,'run',return_value=SimpleNamespace(stdout='',stderr='')) as p:run.device_command(['helper','--mirsa-update-info','local'])
    self.assertEqual(p.call_args.kwargs['timeout'],510)

class UpdateGate(unittest.TestCase):
 def test_three_reported_identities_are_not_rewritten_or_inferred(self):
    for b in update.CANDIDATES:
     p=update.plan(metadata(b));self.assertEqual(p['bundle'],b);update.selected_team(p,update.TEAM)
     with self.assertRaises(BoundaryError):update.selected_team(p,'S72V3W2Y49')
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
    for x in cases:
     with self.assertRaises(BoundaryError):update.plan(x)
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
    key,cert=_make_key_cert();cd=cert.public_bytes(serialization.Encoding.DER);team=update.TEAM;ident=update.SOURCE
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
     raw=sign.parse_mobileprovision(_make_profile(key,cert,ident,team=update.TEAM)).plist
     raw['Entitlements']=c['entitlements'];profiles[ident]=pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(raw)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
    with tempfile.TemporaryDirectory() as t:
     t=Path(t);app=_make_app_bundle(t/'src',update.SOURCE);fw=app/'Frameworks/libssl.framework';fw.mkdir(parents=True)
     (fw/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':update.FRAMEWORK,'CFBundleExecutable':'libssl'}));m=bytearray(minimal_macho_with_empty_signature());struct.pack_into('<I',m,12,6);(fw/'libssl').write_bytes(m);(fw/'libssl').chmod(0o755)
     (app/'SC_InfoRequired.txt').write_bytes(b'required');assets=app/'Frameworks/Assets';assets.mkdir();(assets/'data.bin').write_bytes(b'required asset');ipa=t/'input.ipa';_make_ipa(app,ipa)
     with patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True):
      signed,report=sign.sign_ipa(ipa,sign.SigningIdentity(key_der,cert_der),profiles,update.TEAM,UDID,t/'signed',update_plan=p)
     self.assertTrue(report['verified']);self.assertEqual(report['bundle_id'],b)
     # Native-boundary verifier independently opens the final IPA and profiles.
     import verify_update_artifact
     snapshot=metadata();snapshot.update(artifact_sha256=hashlib.sha256(signed.read_bytes()).hexdigest(),certificate_der=cert_der)
     state=t/'state.plist';state.write_bytes(plistlib.dumps(snapshot))
     with patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True):
      self.assertTrue(verify_update_artifact.verify(signed,state)['verified'])
     snapshot['artifact_sha256']='0'*64;state.write_bytes(plistlib.dumps(snapshot))
     with self.assertRaises(BoundaryError):verify_update_artifact.verify(signed,state)
     changed=copy.deepcopy(p);changed['components'][b]['entitlements']['keychain-access-groups']=[update.TEAM+'.other']
     with self.assertRaises(BoundaryError):sign.verify_signed_ipa(signed,b,sign.SigningIdentity(key_der,cert_der),profiles,update_plan=changed)
     with zipfile.ZipFile(signed)as z:
      ids=[plistlib.loads(z.read(n))['CFBundleIdentifier']for n in z.namelist()if n.endswith(('.app/Info.plist','.appex/Info.plist','.framework/Info.plist'))];self.assertEqual(set(ids),{b,b+'.liveactivity',update.FRAMEWORK})

class ActualCIInputOfflineSigning(unittest.TestCase):
 def test_actual_pinned_crashfix_ipa_resigns_all_components_and_independently_verifies(self):
    # Fresh synthetic key/cert and locally issued profiles, never Apple/device calls.
    key,cert=_make_key_cert();key_der=key.private_bytes(serialization.Encoding.DER,serialization.PrivateFormat.PKCS8,serialization.NoEncryption());cert_der=cert.public_bytes(serialization.Encoding.DER)
    plan=update.plan(metadata());profiles={}
    for ident,c in plan['components'].items():
     raw=sign.parse_mobileprovision(_make_profile(key,cert,ident,team=update.TEAM)).plist;raw['Entitlements']=c['entitlements']
     profiles[ident]=pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(raw)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
    source=Path(__file__).with_name('mirsa-update-unsigned.ipa');update.verify_input(source)
    with tempfile.TemporaryDirectory()as t,patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True):
     signed,report=sign.sign_ipa(source,sign.SigningIdentity(key_der,cert_der),profiles,update.TEAM,UDID,Path(t)/'signed',update_plan=plan)
     self.assertTrue(report['verified']);self.assertEqual(report['bundle_id'],update.SOURCE)
     self.assertLess(signed.stat().st_size,64*1024*1024)
     with zipfile.ZipFile(signed) as z:self.assertTrue(all(i.compress_type==zipfile.ZIP_DEFLATED for i in z.infolist() if not i.is_dir()))

class UpdateMainBoundary(unittest.TestCase):
 def test_synthetic_full_update_sign_then_native_failure_uses_new_private_verified_snapshot(self):
    import verify_update_artifact
    key,cert=_make_key_cert();cert_der=cert.public_bytes(serialization.Encoding.DER);plan=update.plan(metadata());profiles={}
    for ident,c in plan['components'].items():
     raw=sign.parse_mobileprovision(_make_profile(key,cert,ident,team=update.TEAM)).plist;raw['Entitlements']=c['entitlements']
     profiles[ident]=pkcs7.PKCS7SignatureBuilder().set_data(plistlib.dumps(raw)).add_signer(cert,key,hashes.SHA256()).sign(serialization.Encoding.DER,[pkcs7.PKCS7Options.Binary])
    calls=[];issued=[]
    class Provider:
     state=SimpleNamespace(is_provisioned=lambda:True)
     def __init__(self,*a):pass
     def get_client_info(self):return {'client_info':'fixture','user_agent':'fixture'}
     def get_anisette_data(self):return {}
    class Account:
     spd={'adsid':'synthetic'}
     def __init__(self,*a):pass
     def get_app_token(self):return SimpleNamespace(token='synthetic')
     def drop(self):self.spd=None
    def device(args):
     calls.append(args[1]);path=Path(args[2])
     if args[1]=='--mirsa-update-info':path.write_bytes(plistlib.dumps(metadata()));return
     self.assertEqual(args[1],'--install-mirsa-update');state=Path(args[3]);self.assertEqual(state.name,'verified-update.plist')
     self.assertEqual(state.stat().st_mode&0o077,0);self.assertTrue(verify_update_artifact.verify(path,state)['verified'])
     raise diag.InstallError('install-status','DeviceInstallError','ApplicationVerificationFailed')
    with tempfile.TemporaryDirectory() as t:
     home=Path(t)
     patches=[patch.object(run,'UPDATE_MODE',True),patch.object(run.Path,'home',lambda:home),patch.object(run.sys.stdin,'isatty',lambda:True),patch.object(run,'servers',lambda:[{'kind':2,'url':'https://synthetic.invalid'}]),patch.object(run,'NoResyncProvider',Provider),patch.object(run,'NoRetryGrandSlam',lambda **kw:object()),patch.object(run,'credential_form',lambda:('synthetic@example.invalid','synthetic-password')),patch.object(run,'AppleAccount',Account),patch.object(run,'login_once',lambda *a:issued.append(1)),patch.object(run,'DeveloperSession',lambda *a:SimpleNamespace()),patch.object(run,'device_command',device),patch.object(run.p,'list_teams',lambda *a:[SimpleNamespace(team_id=update.TEAM)]),patch.object(run.p,'generate_private_key',lambda:key),patch('mirsa_ashell.certificate_choice.retrieve',lambda session,team,k,*a:(SimpleNamespace(cert_der=cert_der),k)),patch.object(run.p,'ensure_device_registered',lambda *a:None),patch.object(run.p,'register_app_ids',lambda session,team,ids:{i:i for i in ids}),patch.object(run.p,'download_team_provisioning_profile',lambda session,team,ident:SimpleNamespace(encoded_profile=profiles[ident])),patch('mirsa_ashell.mobileprovision._chain_builds_to_pinned',return_value=True),patch('builtins.print')]
     import contextlib
     with contextlib.ExitStack()as stack:
      for p in patches:stack.enter_context(p)
      with self.assertRaises(diag.InstallError)as e:run.main()
      self.assertEqual(e.exception.protocol,'ApplicationVerificationFailed');self.assertEqual(calls,['--mirsa-update-info','--install-mirsa-update']);self.assertEqual(issued,[1])
      marker=home/'.mirsa/signcheck/apple-login-attempted';self.assertTrue(marker.exists());before=marker.read_bytes()
      with self.assertRaises(BoundaryError):run.main()
      self.assertEqual(issued,[1]);self.assertEqual(marker.read_bytes(),before)
