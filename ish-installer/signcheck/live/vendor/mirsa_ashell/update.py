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
# Fixed diagnostic labels, plus narrowly validated ten-character team identifiers only.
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

TEAM_KEY='com.apple.developer.team-identifier'
TEAM_SOURCES=('Entitlements.'+TEAM_KEY,'TeamIdentifier')
def team_description(mapping,key):
    """Never retain arbitrary metadata values in exceptions or output."""
    if key not in mapping:return 'missing'
    value=mapping[key]
    if value is None:return 'null'
    kind={str:'string',list:'list',dict:'dict',int:'int',bool:'bool',
          bytes:'bytes',float:'float'}.get(type(value),'other')
    if kind!='string':return kind
    if re.fullmatch(r'[A-Za-z0-9]{10}',value):return 'string:value='+value
    # Even printable non-team strings may be secrets. No excerpts or repr.
    return 'string:redacted:length='+str(min(len(value),1048576))
def team_require(ok,source,ent,meta):
    # Keep the original comparison and gate ordering, enrich failures only.
    if not ok:
        try:require(False,'team-mismatch')
        except BoundaryError as exc:
            exc.update_team_details=(source,team_description(ent,TEAM_KEY),
                                     team_description(meta,'TeamIdentifier'))
            raise
def team_diagnostic(exc):
    """Validate again at the output boundary, including forged attributes."""
    if type(exc) is not BoundaryError or vars(exc).get('update_reason')!='team-mismatch':return ''
    details=vars(exc).get('update_team_details')
    if type(details) is not tuple or len(details)!=3:return ''
    source,ent,meta=details
    if type(source) is not str or source not in TEAM_SOURCES:return ''
    pattern=r'(?:missing|null|list|dict|int|bool|bytes|float|other|string:value=[A-Za-z0-9]{10}|string:redacted:length=[0-9]{1,7})'
    # The length counter is bounded; accept only canonical generated descriptors.
    def valid(value):
        if type(value) is not str or len(value)>64:return False
        if re.fullmatch(pattern,value) is None:return False
        if value.startswith('string:redacted:length='):
            n=value.rsplit('=',1)[1]
            return str(int(n))==n and int(n)<=1048576
        return True
    if not valid(ent) or not valid(meta):return ''
    return (' team_source='+source+' team_expected='+TEAM+
            ' team_entitlement='+ent+' team_metadata='+meta)

def strings(v,reason='incompatible-metadata'):
    require(isinstance(v,list) and 0<len(v)<=32 and all(isinstance(x,str) and re.fullmatch(r'[A-Za-z0-9_.-]{1,255}',x) for x in v) and len(set(v))==len(v),reason)
    return sorted(v)
def component(meta,bundle):
    require(isinstance(meta,dict),'missing-component')
    require(meta.get('CFBundleIdentifier')==bundle,'bundle-mismatch')
    ent=meta.get('Entitlements');require(isinstance(ent,dict),'missing-entitlements')
    team_require(ent.get('com.apple.developer.team-identifier')==TEAM,TEAM_SOURCES[0],ent,meta)
    require(ent.get('application-identifier')==TEAM+'.'+bundle,'application-identifier-mismatch')
    if 'TeamIdentifier' in meta:team_require(meta['TeamIdentifier']==TEAM,TEAM_SOURCES[1],ent,meta)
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
