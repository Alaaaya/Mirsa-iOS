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
# Fixed diagnostic labels only. No identifier, entitlement value or container path.
REASONS=frozenset(('incompatible-metadata','invalid-snapshot','missing-device-identifier',
    'missing-app-catalog','no-installed-app','ambiguous-installed-app','unexpected-installed-app',
    'missing-component','bundle-mismatch','missing-entitlements','team-mismatch',
    'application-identifier-mismatch','invalid-signer','missing-app-groups','invalid-app-groups',
    'missing-keychain-groups','invalid-keychain-groups','missing-group-containers',
    'incompatible-group-containers','missing-debug-entitlement','missing-extensions',
    'unexpected-extension-count','extension-groups-mismatch'))
def require(ok,reason='incompatible-metadata'):
    if not ok:
        exc=BoundaryError('Mirsa update stopped before upload. Installed identity, team, extensions or data-group metadata is missing, ambiguous or incompatible. No uninstall.')
        exc.update_reason=reason if reason in REASONS else 'incompatible-metadata'
        raise exc

def strings(v,reason='incompatible-metadata'):
    require(isinstance(v,list) and 0<len(v)<=32 and all(isinstance(x,str) and re.fullmatch(r'[A-Za-z0-9_.-]{1,255}',x) for x in v) and len(set(v))==len(v),reason)
    return sorted(v)
def component(meta,bundle):
    require(isinstance(meta,dict),'missing-component')
    require(meta.get('CFBundleIdentifier')==bundle,'bundle-mismatch')
    ent=meta.get('Entitlements');require(isinstance(ent,dict),'missing-entitlements')
    require(ent.get('com.apple.developer.team-identifier')==TEAM,'team-mismatch')
    require(ent.get('application-identifier')==TEAM+'.'+bundle,'application-identifier-mismatch')
    if 'TeamIdentifier' in meta:require(meta['TeamIdentifier']==TEAM,'team-mismatch')
    if 'SignerIdentity' in meta:require(isinstance(meta['SignerIdentity'],str) and bool(meta['SignerIdentity']),'invalid-signer')
    require(GROUP in ent,'missing-app-groups')
    groups=strings(ent[GROUP],'invalid-app-groups');require(len(groups)==1 and groups[0].startswith('group.com.alaa.mirsa'),'invalid-app-groups')
    require('keychain-access-groups' in ent,'missing-keychain-groups')
    keys=strings(ent['keychain-access-groups'],'invalid-keychain-groups');require(all(k.startswith(TEAM+'.') for k in keys),'invalid-keychain-groups')
    containers=meta.get('GroupContainers');require(isinstance(containers,dict),'missing-group-containers')
    require(set(containers)==set(groups) and all(isinstance(v,str) and v for v in containers.values()),'incompatible-group-containers')
    require(type(ent.get('get-task-allow')) is bool,'missing-debug-entitlement')
    return {'bundle':bundle,'entitlements':dict(ent),'groups':groups,'keychain':keys}
def plan(snapshot):
    from .net import diagnostic_substage
    with diagnostic_substage('update-snapshot'):
        require(isinstance(snapshot,dict),'invalid-snapshot')
        require(isinstance(snapshot.get('udid'),str),'missing-device-identifier')
        apps=snapshot.get('apps');require(isinstance(apps,dict),'missing-app-catalog')
        require(len(apps)>0,'no-installed-app');require(len(apps)==1,'ambiguous-installed-app')
        bundle=next(iter(apps));require(bundle in CANDIDATES,'unexpected-installed-app')
        meta=apps[bundle]
    with diagnostic_substage('update-main-identity'):
        main=component(meta,bundle)
    with diagnostic_substage('update-extension-identity'):
        plugins=meta.get('PlugIns');require(isinstance(plugins,dict),'missing-extensions')
        require(len(plugins)==1,'unexpected-extension-count')
        extmeta=next(iter(plugins.values()));ext=component(extmeta,bundle+'.liveactivity')
        require(ext['groups']==main['groups'],'extension-groups-mismatch')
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
