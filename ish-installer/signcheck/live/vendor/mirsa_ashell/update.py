"""Conservative, exact-identity update policy. Missing metadata is not permission."""
import hashlib,plistlib,re,zipfile
from pathlib import Path
from .errors import BoundaryError
TEAM='U4Q689E4A3'
SOURCE='com.alaa.mirsa'
CANDIDATES=(SOURCE,SOURCE+'.S72V3W2Y49',SOURCE+'.'+TEAM)
INPUT_SHA='2231f9bcfc6d2d2e7c34629dc51137071fce2cc7cc9582f0dff25d2f5c0ccf1b'
FRAMEWORK='wiki.qaq.openssl-spm.libssl'
GROUP='com.apple.security.application-groups'
def require(ok):
    if not ok:raise BoundaryError('Mirsa update stopped. Installed identity, team, extensions or data-group metadata is missing, ambiguous or incompatible. Nothing was uploaded or installed.')
def strings(v):
    require(isinstance(v,list) and 0<len(v)<=32 and all(isinstance(x,str) and re.fullmatch(r'[A-Za-z0-9_.-]{1,255}',x) for x in v) and len(set(v))==len(v));return sorted(v)
def component(meta,bundle):
    require(isinstance(meta,dict) and meta.get('CFBundleIdentifier')==bundle)
    ent=meta.get('Entitlements');require(isinstance(ent,dict))
    require(ent.get('com.apple.developer.team-identifier')==TEAM and ent.get('application-identifier')==TEAM+'.'+bundle)
    if 'TeamIdentifier' in meta:require(meta['TeamIdentifier']==TEAM)
    if 'SignerIdentity' in meta:require(isinstance(meta['SignerIdentity'],str) and bool(meta['SignerIdentity']))
    groups=strings(ent.get(GROUP));require(len(groups)==1 and groups[0].startswith('group.com.alaa.mirsa'))
    keys=strings(ent.get('keychain-access-groups'));require(all(k.startswith(TEAM+'.') for k in keys))
    containers=meta.get('GroupContainers');require(isinstance(containers,dict) and set(containers)==set(groups) and all(isinstance(v,str) and v for v in containers.values()))
    require(type(ent.get('get-task-allow')) is bool)
    return {'bundle':bundle,'entitlements':dict(ent),'groups':groups,'keychain':keys}
def plan(snapshot):
    require(isinstance(snapshot,dict) and isinstance(snapshot.get('udid'),str))
    apps=snapshot.get('apps');require(isinstance(apps,dict) and len(apps)==1)
    bundle=next(iter(apps));require(bundle in CANDIDATES)
    meta=apps[bundle];main=component(meta,bundle)
    plugins=meta.get('PlugIns');require(isinstance(plugins,dict) and len(plugins)==1)
    extmeta=next(iter(plugins.values()));ext=component(extmeta,bundle+'.liveactivity')
    require(ext['groups']==main['groups'])
    return {'bundle':bundle,'udid':snapshot['udid'],'components':{bundle:main,ext['bundle']:ext}}
def selected_team(plan,team):require(team==TEAM)
def verify_input(path):
    p=Path(path);require(p.is_file() and not p.is_symlink() and p.stat().st_size==33228879)
    h=hashlib.sha256()
    with p.open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''):h.update(b)
    require(h.hexdigest()==INPUT_SHA)
    from .archive import inspect_ipa
    inspect_ipa(p,SOURCE,download_only=True)
    with zipfile.ZipFile(p) as z:
        ids=[]
        for i in z.infolist():
            if i.filename.endswith(('.app/Info.plist','.appex/Info.plist','.framework/Info.plist')):
                require(i.file_size<=1024*1024);ids.append(plistlib.loads(z.read(i))['CFBundleIdentifier'])
        require(sorted(ids)==sorted((SOURCE,SOURCE+'.liveactivity',FRAMEWORK)))
def requested(plan,bundle,allowed):
    from .sign import _authorized
    ent=plan['components'][bundle]['entitlements']
    require(all(k in allowed and _authorized(v,allowed[k]) for k,v in ent.items()))
    require(allowed.get('application-identifier')==TEAM+'.'+bundle and allowed.get('com.apple.developer.team-identifier')==TEAM)
    return dict(ent)
