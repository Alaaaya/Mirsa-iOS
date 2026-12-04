"""Offline, read-only native upload boundary. Never account/device/network I/O."""
import hashlib,plistlib,sys,zipfile
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parent/'vendor'))
from mirsa_ashell import update,sign
from mirsa_ashell.errors import BoundaryError

def verify(ipa,snapshot):
    ipa=Path(ipa);snapshot=Path(snapshot)
    update.require(not ipa.is_symlink() and ipa.is_file() and 1024<=ipa.stat().st_size<=64*1024*1024)
    update.require(not snapshot.is_symlink() and snapshot.is_file() and snapshot.stat().st_size<=65536)
    state=plistlib.loads(snapshot.read_bytes());plan=update.plan(state)
    update.selected_team(plan,state.get('selected_team'))
    update.require(state.get('target_bundle')==plan['bundle'],'bundle-mismatch')
    digest=hashlib.sha256()
    with ipa.open('rb')as f:
        for b in iter(lambda:f.read(65536),b''):digest.update(b)
    update.require(digest.hexdigest()==state.get('artifact_sha256'))
    cert=state.get('certificate_der');update.require(isinstance(cert,bytes)and 64<len(cert)<=16384)
    profiles={}
    with zipfile.ZipFile(ipa)as z:
        info=[x for x in z.infolist()if x.filename.endswith(('.app/Info.plist','.appex/Info.plist'))]
        update.require(len(info)==len(update.source_components(plan)),'unmappable-artifact-components')
        for x in info:
            update.require(x.file_size<=65536)
            bundle=plistlib.loads(z.read(x))['CFBundleIdentifier'];update.require(bundle in plan['components'] and bundle not in profiles)
            raw=z.getinfo(x.filename.rsplit('/',1)[0]+'/embedded.mobileprovision');update.require(raw.file_size<=4*1024*1024)
            profile=z.read(raw);sign.validate_profile(profile,cert,plan['udid'],plan['team'],update.profile_bundle(plan,bundle))
            update.requested(plan,bundle,sign.parse_mobileprovision(profile).entitlements);profiles[bundle]=profile
    update.require(set(profiles)==set(plan['components']))
    return sign.verify_signed_ipa(ipa,plan['bundle'],SimpleNamespace(cert_der=cert),profiles,update_plan=plan)
if __name__=='__main__':
    try:
        if len(sys.argv)!=3:raise BoundaryError('arguments')
        verify(*sys.argv[1:])
    except Exception:
        # No arbitrary parser, path, protocol or profile content crosses stderr.
        sys.stderr.write('Mirsa artifact verification stopped\n');sys.exit(1)
