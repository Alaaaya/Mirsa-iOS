"""Exact discovered bundle targets, selected-account signing, warning-only installed hints."""
import hashlib,plistlib,re,zipfile
from pathlib import Path
from .errors import BoundaryError
SOURCE='com.alaa.mirsa'
INPUT_SHA='2231f9bcfc6d2d2e7c34629dc51137071fce2cc7cc9582f0dff25d2f5c0ccf1b'
FRAMEWORK='wiki.qaq.openssl-spm.libssl'
# This catalog is verified against the exact SHA-pinned input by verify_input().
# Counts below are artifact mapping requirements, never installed identity gates.
SOURCE_COMPONENTS=(SOURCE,SOURCE+'.liveactivity')
SOURCE_IDS=SOURCE_COMPONENTS+(FRAMEWORK,)
GROUP='com.apple.security.application-groups'
# Fixed diagnostic labels, plus narrowly validated ten-character team identifiers only.
REASONS=frozenset(('incompatible-metadata','invalid-snapshot','missing-device-identifier',
    'missing-app-catalog','no-installed-app','ambiguous-installed-app','unexpected-installed-app',
    'missing-component','bundle-mismatch','missing-entitlements','team-mismatch',
    'application-identifier-mismatch','invalid-signer','missing-app-groups','invalid-app-groups',
    'missing-keychain-groups','invalid-keychain-groups','missing-group-containers',
    'incompatible-group-containers','missing-debug-entitlement','missing-extensions',
    'unexpected-extension-count','extension-groups-mismatch','incomplete-app-catalog',
    'unsupported-app-id-prefix','profile-identity-mismatch','unsupported-extension-role','unmappable-artifact-components'))
def require(ok,reason='incompatible-metadata'):
    if not ok:
        exc=BoundaryError('Mirsa artifact components cannot map safely to the discovered installed components. No uninstall.' if reason=='unmappable-artifact-components' else 'Mirsa target or signing input is unusable or ambiguous. No uninstall.')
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
    # Legacy diagnostic formatter for offline diagnostics, not an installed-identity gate.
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

def safe_bundle(value):
    return type(value) is str and len(value)<=255 and re.fullmatch(r'[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+',value) is not None

def canonical(team,bundle,profile):
    return {TEAM_KEY:team,'application-identifier':team+'.'+profile,
            'get-task-allow':True,'keychain-access-groups':[team+'.'+profile],GROUP:['group.'+bundle]}

KEYCHAIN='keychain-access-groups'
# Keychain items live in the app's keychain-access-groups (first entry is the default
# group for new items). Free-account profiles allow TEAM.*, and Setup-signed Mirsa may
# carry that wildcard. Preserve the installed value exactly so the update can read the
# saved sign-in; groups are always team-prefixed, so another team can never read them.
_KEYCHAIN_GROUP=r'[A-Za-z0-9]{10}\.(?:\*|[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*(?:\.\*)?)'
_APP_GROUP=r'group\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*'
PRESERVED_KEYS=(KEYCHAIN,GROUP)
IDENTITY_KEYS=('application-identifier',TEAM_KEY,KEYCHAIN,GROUP)
IDENTITY_STATES=frozenset(('same','differs','not-installed','not-reported','team-differs'))

def _installed_list(installed,key,team):
    v=installed.get(key) if type(installed) is dict else None
    pattern=_KEYCHAIN_GROUP if key==KEYCHAIN else _APP_GROUP
    if not(type(v) is list and 0<len(v)<=32 and len(set(v))==len(v)
           and all(type(x) is str and len(x)<=255 and re.fullmatch(pattern,x) for x in v)):
        return None
    if key==KEYCHAIN and not all(x.startswith(team+'.') for x in v):
        return None
    return list(v)  # exact installed order: the first group is the default group

def preserved(team,bundle,profile,installed):
    """Canonical entitlements with installed keychain/app groups copied exactly.

    application-identifier and team-identifier stay bound to the selected profile;
    identity_report() states plainly whether they equal the installed signature."""
    ent=canonical(team,bundle,profile)
    if type(installed) is dict and installed.get(TEAM_KEY)==team:
        for key in PRESERVED_KEYS:
            value=_installed_list(installed,key,team)
            if value is not None:
                ent[key]=value
    return ent

def coherent(ent,team,bundle,profile,installed):
    base=canonical(team,bundle,profile)
    if type(ent) is not dict or set(ent)!=set(base):return False
    for key,value in base.items():
        if ent[key]==value:continue
        if (key in PRESERVED_KEYS and type(installed) is dict and installed.get(TEAM_KEY)==team
                and ent[key]==_installed_list(installed,key,team)):continue
        return False
    return True

def identity_report(plan):
    """Fixed (role, key, state) rows: signed entitlements vs the installed signature."""
    rows=[]
    for b,c in plan.get('components',{}).items():
        installed=c.get('installed_entitlements') or {}
        ent=c.get('entitlements') or {}
        role=c.get('role','main')
        for key in IDENTITY_KEYS:
            if not installed:state='not-installed'
            elif installed.get(TEAM_KEY)!=plan.get('team'):state='team-differs'
            elif key not in installed:state='not-reported'  # the shipped helper omits groups
            else:state='same' if ent.get(key)==installed.get(key) else 'differs'
            rows.append((role,key,state))
    return rows

def component(meta,bundle,team=None,main_bundle=None,main=None):
    require(type(meta) is dict,'missing-component')
    require(safe_bundle(bundle),'bundle-mismatch')
    ent=meta.get('Entitlements');ent=ent if type(ent) is dict else {}
    main_bundle=main_bundle or bundle
    actual=ent.get(TEAM_KEY)
    hint=actual if valid_team(actual) else (bundle[len(SOURCE)+1:] if candidate(bundle) and bundle!=SOURCE else team)
    role='main' if main is None else ('setup-liveactivity' if bundle==main_bundle+'.setup.liveactivity' else ('liveactivity' if bundle==main_bundle+'.liveactivity' else 'extension'))
    equality=meta.get('_mirsa_entitlements_equal_main')
    same_entitlements=equality if type(equality) is bool else (not ent or ent==main.get('installed_entitlements')) if main is not None else False
    shared=main is not None and (same_entitlements or ent.get('application-identifier')==main.get('installed_entitlements',{}).get('application-identifier') and ent.get('application-identifier') is not None)
    profile=main_bundle if main is None or shared else bundle
    return {'bundle':bundle,'entitlements':canonical(hint,main_bundle,profile) if valid_team(hint) else {},
            'groups':['group.'+main_bundle],'keychain':[hint+'.'+profile] if valid_team(hint) else [],
            'profile_bundle':profile,'source_bundle':SOURCE if main is None else SOURCE+'.liveactivity','role':role,
            'installed_entitlements':dict(ent)}

def profile_bundle(plan,bundle):
    require(type(plan) is dict and valid_team(plan.get('team')))
    main=plan.get('bundle');require(candidate(main))
    components=plan.get('components');require(type(components) is dict and len(components)==len(SOURCE_COMPONENTS),'unmappable-artifact-components')
    c=components.get(bundle);require(type(c) is dict and c.get('bundle')==bundle and safe_bundle(bundle),'missing-component')
    require(c.get('source_bundle')==(SOURCE if bundle==main else SOURCE+'.liveactivity'),'bundle-mismatch')
    pb=c.get('profile_bundle');require(pb in ({main} if bundle==main else {main,bundle}),'profile-identity-mismatch')
    require(coherent(c.get('entitlements'),plan['team'],main,pb,c.get('installed_entitlements')),'profile-identity-mismatch')
    return pb

def mapping(plan,source_ids):
    require(type(source_ids) is list and set(source_ids)==set(SOURCE_IDS) and len(source_ids)==len(SOURCE_IDS),'unmappable-artifact-components')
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
        team=main['entitlements'].get(TEAM_KEY)

    with diagnostic_substage('update-extension-identity'):
        # The installed catalog is a hint, not the SHA-pinned artifact catalog.
        plugins=meta.get('PlugIns');plugins=plugins if type(plugins) is dict else {}
        matches={}
        for key,value in plugins.items():
            if type(value) is not dict:continue
            ident=value.get('CFBundleIdentifier')
            if not safe_bundle(ident):ident=key
            if not safe_bundle(ident) or ident==bundle:continue
            suffix=ident[len(bundle):] if ident.startswith(bundle+'.') else ''
            # Setup may insert .setup before the actual source suffix.
            suffix_match=suffix in ('.liveactivity','.setup.liveactivity')
            paths=[key,value.get('Path'),value.get('BundlePath'),value.get('CFBundleExecutable')]
            filename_match=any(type(v) is str and v.rstrip('/').rsplit('/',1)[-1] in ('MirsaLiveActivity.appex','MirsaLiveActivity') for v in paths)
            if suffix_match or filename_match:
                matches.setdefault(ident,[]).append(value)
        warnings=['installed-identity-unverified']
        components={bundle:main}
        if len(matches)==1 and len(next(iter(matches.values())))==1:
            ext_id=next(iter(matches));ext=component(matches[ext_id][0],ext_id,team,bundle,main)
            components[ext_id]=ext
        else:
            warnings.append('extension-mapping-derived')
        if len(plugins)!=len(components)-1:warnings.append('installed-plugins-ignored')
    return {'mode':'update','team':team,'installed_team':team,'bundle':bundle,'udid':udid,'warnings':warnings,'components':components}

def selected_team(plan,team):
    require(valid_team(team),'team-mismatch')
    require(type(plan) is dict and plan.get('mode') in ('fresh','update'))
    if plan['mode']=='fresh':
        bundle=SOURCE+'.'+team
        ent=canonical(team,bundle,bundle)
        components={}
        for b in (bundle,bundle+'.liveactivity'):
            components[b]={'bundle':b,'entitlements':dict(ent),'groups':['group.'+bundle],
                'keychain':[team+'.'+bundle],'profile_bundle':bundle,
                'source_bundle':SOURCE if b==bundle else SOURCE+'.liveactivity',
                'role':'main' if b==bundle else 'liveactivity'}
        plan.update(bundle=bundle,components=components)
    else:
        require(candidate(plan.get('bundle')),'bundle-mismatch')
        require(type(plan.get('components')) is dict and plan['bundle'] in plan['components'],'missing-component')
        if len(plan['components'])==1:
            # Resolve only after account selection. Never invent an installed identity.
            main=plan['bundle'];derived=SOURCE+'.'+team+'.liveactivity'
            require(safe_bundle(derived) and derived!=main,'bundle-mismatch')
            c=component({},derived,team,main,plan['components'][main])
            c['profile_bundle']=main
            plan['components'][derived]=c
        if plan.get('installed_team')!=team:
            plan['warnings']=list(dict.fromkeys(plan.get('warnings',[])+['selected-account-identity-differs']))
    plan['team']=team
    for b,c in plan['components'].items():
        pb=c['profile_bundle']
        ent=preserved(team,plan['bundle'],pb,c.get('installed_entitlements'))
        c.update(entitlements=ent,groups=list(ent[GROUP]),keychain=list(ent[KEYCHAIN]))
        profile_bundle(plan,b)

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
        require(sorted(ids)==sorted(SOURCE_IDS),'unmappable-artifact-components')
        require([n for n in z.namelist() if n.endswith('.appex/Info.plist')]==['Payload/Mirsa.app/PlugIns/MirsaLiveActivity.appex/Info.plist'],'unmappable-artifact-components')
def requested(plan,bundle,allowed):
    from .sign import _authorized
    c=plan['components'][bundle]
    ent=c['entitlements']
    # A preserved installed group the selected profile does not allow falls back to
    # the canonical value (noted, never fatal); the profile is the authority.
    for key in PRESERVED_KEYS:
        base=canonical(plan.get('team'),plan.get('bundle'),c.get('profile_bundle'))[key]
        if key in ent and ent[key]!=base and not(key in allowed and _authorized(ent[key],allowed[key])):
            ent[key]=base
            c.setdefault('identity_notes',[])
            if key not in c['identity_notes']:c['identity_notes'].append(key)
    require(all(k in allowed and _authorized(v,allowed[k]) for k,v in ent.items()))
    team=plan.get('team');require(valid_team(team),'team-mismatch')
    pb=profile_bundle(plan,bundle)
    require(allowed.get('application-identifier')==team+'.'+pb and allowed.get(TEAM_KEY)==team)
    return dict(ent)
