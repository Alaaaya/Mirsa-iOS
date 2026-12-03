"""Conservative, exact-identity update policy. Missing metadata is not permission."""
import hashlib,plistlib,re,zipfile
from pathlib import Path
from .errors import BoundaryError
SOURCE='com.alaa.mirsa'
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
    'unexpected-extension-count','extension-groups-mismatch','incomplete-app-catalog',
    'unsupported-app-id-prefix','profile-identity-mismatch','unsupported-extension-role'))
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
    return (' team_source='+source+' team_entitlement='+ent+' team_metadata='+meta)

def strings(v,reason='incompatible-metadata'):
    require(isinstance(v,list) and 0<len(v)<=32 and all(isinstance(x,str) and re.fullmatch(r'[A-Za-z0-9_.-]{1,255}',x) for x in v) and len(set(v))==len(v),reason)
    return sorted(v)
def valid_team(value):
    return type(value) is str and re.fullmatch(r'[A-Za-z0-9]{10}',value) is not None

def candidate(bundle):
    # Exact source identity or the Setup library's single selected-team segment.
    return type(bundle) is str and (bundle==SOURCE or
        bundle.startswith(SOURCE+'.') and valid_team(bundle[len(SOURCE)+1:]))

def component(meta,bundle,team=None,main_bundle=None,main=None):
    require(type(meta) is dict,'missing-component')
    require(meta.get('CFBundleIdentifier')==bundle,'bundle-mismatch')
    ent=meta.get('Entitlements');require(type(ent) is dict,'missing-entitlements')
    actual=ent.get(TEAM_KEY)
    team_require(valid_team(actual) and (team is None or actual==team),TEAM_SOURCES[0],ent,meta)
    team=actual
    profile=bundle
    role='main'
    if main_bundle is not None:
        require(main is not None,'missing-component')
        require(bundle in (main_bundle+'.liveactivity',main_bundle+'.setup.liveactivity'),'unsupported-extension-role')
        role='setup-liveactivity' if bundle==main_bundle+'.setup.liveactivity' else 'liveactivity'
        # Setup ReuseMain clones the complete main profile entitlement dictionary.
        if ent==main['entitlements']:profile=main_bundle
    appid=ent.get('application-identifier')
    expected=team+'.'+profile
    if appid!=expected:
        suffix='.'+profile
        if type(appid) is str and appid.endswith(suffix):
            prefix=appid[:-len(suffix)]
            require(not(valid_team(prefix) and prefix!=team),'unsupported-app-id-prefix')
        require(False,'application-identifier-mismatch')
    if 'TeamIdentifier' in meta:team_require(type(meta['TeamIdentifier']) is str and meta['TeamIdentifier']==team,TEAM_SOURCES[1],ent,meta)
    if 'SignerIdentity' in meta:require(type(meta['SignerIdentity']) is str and bool(meta['SignerIdentity']),'invalid-signer')
    require(GROUP in ent,'missing-app-groups')
    groups=strings(ent[GROUP],'invalid-app-groups')
    require(groups==['group.'+(main_bundle or bundle)],'invalid-app-groups')
    require('keychain-access-groups' in ent,'missing-keychain-groups')
    keys=strings(ent['keychain-access-groups'],'invalid-keychain-groups')
    require(keys==[team+'.'+profile],'invalid-keychain-groups')
    containers=meta.get('GroupContainers');require(type(containers) is dict,'missing-group-containers')
    require(set(containers)==set(groups) and all(type(v) is str and v for v in containers.values()),'incompatible-group-containers')
    require(type(ent.get('get-task-allow')) is bool,'missing-debug-entitlement')
    return {'bundle':bundle,'entitlements':dict(ent),'groups':groups,'keychain':keys,
            'profile_bundle':profile,'source_bundle':SOURCE if role=='main' else SOURCE+'.liveactivity','role':role}

def profile_bundle(plan,bundle):
    require(type(plan) is dict and valid_team(plan.get('team')))
    main=plan.get('bundle');require(candidate(main))
    components=plan.get('components');require(type(components) is dict and len(components)==2)
    c=components.get(bundle);require(type(c) is dict and c.get('bundle')==bundle,'missing-component')
    role='main' if bundle==main else ('liveactivity' if bundle==main+'.liveactivity' else ('setup-liveactivity' if bundle==main+'.setup.liveactivity' else None))
    require(role is not None and c.get('role')==role,'unsupported-extension-role')
    require(c.get('source_bundle')==(SOURCE if role=='main' else SOURCE+'.liveactivity'),'bundle-mismatch')
    pb=c.get('profile_bundle');require(pb in ({main} if role=='main' else {main,bundle}),'profile-identity-mismatch')
    ent=c.get('entitlements');require(type(ent) is dict,'missing-entitlements')
    require(ent.get(TEAM_KEY)==plan['team'],'team-mismatch')
    require(ent.get('application-identifier')==plan['team']+'.'+pb,'application-identifier-mismatch')
    require(ent.get(GROUP)==['group.'+main],'invalid-app-groups')
    require(ent.get('keychain-access-groups')==[plan['team']+'.'+pb],'invalid-keychain-groups')
    if role!='main' and pb==main:
        mc=components.get(main);require(type(mc) is dict and ent==mc.get('entitlements'),'profile-identity-mismatch')
    return pb

def mapping(plan,source_ids):
    require(type(source_ids) is list and len(source_ids)==3 and set(source_ids)=={SOURCE,SOURCE+'.liveactivity',FRAMEWORK},'bundle-mismatch')
    result={FRAMEWORK:FRAMEWORK}
    for bundle,c in plan['components'].items():
        profile_bundle(plan,bundle)
        source=c['source_bundle'];require(source not in result,'bundle-mismatch');result[source]=bundle
    require(set(result)==set(source_ids),'bundle-mismatch')
    return result

def plan(snapshot):
    from .net import diagnostic_substage
    with diagnostic_substage('update-snapshot'):
        require(type(snapshot) is dict,'invalid-snapshot')
        udid=snapshot.get('udid')
        require(type(udid) is str and re.fullmatch(r'[A-Fa-f0-9-]{20,64}',udid) is not None,'missing-device-identifier')
        apps=snapshot.get('apps');require(type(apps) is dict,'missing-app-catalog')
        require(snapshot.get('catalog_complete') is True,'incomplete-app-catalog')
        require(len(apps)<=1,'ambiguous-installed-app')
        if not apps:return {'mode':'fresh','team':None,'bundle':None,'udid':udid,'components':{}}
        bundle=next(iter(apps));require(candidate(bundle),'unexpected-installed-app')
        meta=apps[bundle]
    with diagnostic_substage('update-main-identity'):
        main=component(meta,bundle)
        team=main['entitlements'][TEAM_KEY]
        require(bundle==SOURCE or bundle==SOURCE+'.'+team,'bundle-mismatch')
    with diagnostic_substage('update-extension-identity'):
        plugins=meta.get('PlugIns');require(type(plugins) is dict,'missing-extensions')
        require(len(plugins)==1,'unexpected-extension-count')
        ext_meta=next(iter(plugins.values()));require(type(ext_meta) is dict,'missing-component')
        ext_id=ext_meta.get('CFBundleIdentifier');require(type(ext_id) is str,'bundle-mismatch')
        ext=component(ext_meta,ext_id,team,bundle,main)
        require(ext['groups']==main['groups'],'extension-groups-mismatch')
    return {'mode':'update','team':team,'bundle':bundle,'udid':udid,'components':{bundle:main,ext['bundle']:ext}}

def selected_team(plan,team):
    require(valid_team(team),'team-mismatch')
    require(type(plan) is dict and plan.get('mode') in ('fresh','update'))
    if plan['mode']=='update':
        require(team==plan.get('team'),'team-mismatch')
        for b in plan.get('components',{}):profile_bundle(plan,b)
        return
    # Fresh identities are computed only after an authenticated, validated selection.
    require(plan.get('team') in (None,team),'team-mismatch')
    bundle=SOURCE+'.'+team
    require(plan.get('bundle') in (None,bundle),'bundle-mismatch')
    group='group.'+bundle
    components={}
    ent={TEAM_KEY:team,'application-identifier':team+'.'+bundle,
         'get-task-allow':True,'keychain-access-groups':[team+'.'+bundle],GROUP:[group]}
    for b in (bundle,bundle+'.liveactivity'):
        role='main' if b==bundle else 'liveactivity'
        components[b]={'bundle':b,'entitlements':dict(ent),'groups':[group],'keychain':[team+'.'+bundle],
                       'profile_bundle':bundle,'source_bundle':SOURCE if role=='main' else SOURCE+'.liveactivity','role':role}
    require(plan.get('components') in ({},components),'profile-identity-mismatch')
    plan.update(team=team,bundle=bundle,components=components)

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
    team=plan.get('team');require(valid_team(team),'team-mismatch')
    pb=profile_bundle(plan,bundle)
    require(allowed.get('application-identifier')==team+'.'+pb and allowed.get(TEAM_KEY)==team)
    return dict(ent)
