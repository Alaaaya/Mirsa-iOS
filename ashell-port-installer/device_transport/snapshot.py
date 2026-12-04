"""Read-only Lookup validation and compact metadata, matching mirsa_update.rs.

No catalog error is evidence that Mirsa is absent. Optional metadata is a
signing hint only; its absence or disagreement is not an identity gate.
"""
import plistlib
import re

BASE = 'com.alaa.mirsa'
TEAM_KEY = 'com.apple.developer.team-identifier'
GROUP_KEYS = ('keychain-access-groups', 'com.apple.security.application-groups')


class SnapshotError(Exception):
    def __init__(self, reason):
        self.reason = reason
        self.substage = 'install-preflight'
        self.local_class = 'ValidationError'
        self.protocol_error = 'none'
        super().__init__('Mirsa snapshot validation stopped (' + reason + ').')


def team_valid(value):
    return type(value) is str and re.fullmatch(r'[A-Za-z0-9]{10}', value) is not None


def candidate(value):
    return type(value) is str and (value == BASE or
        value.startswith(BASE + '.') and team_valid(value[len(BASE) + 1:]))


def known_namespace_exclusion(value):
    setup = BASE + '.setup'
    signcheck = BASE + '.signcheck.'
    return (value == setup or value.startswith(setup + '.') and team_valid(value[len(setup) + 1:])
            or value.startswith(signcheck) and re.fullmatch(r'[A-Z0-9]{10}', value[len(signcheck):]) is not None)


def safe_bundle(value):
    return (type(value) is str and len(value) <= 255 and
            re.fullmatch(r'[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+', value) is not None)


def validate(apps):
    if type(apps) is not dict or len(apps) != 1:
        raise SnapshotError('candidate-count')
    bundle = next(iter(apps))
    if not candidate(bundle) or not safe_bundle(bundle):
        raise SnapshotError('candidate-identity')
    if type(apps[bundle]) is not dict:
        raise SnapshotError('metadata-dictionary')
    return bundle


def catalog_response(reply):
    if type(reply) is not dict:
        raise SnapshotError('lookup-malformed')
    if 'Error' in reply or 'ErrorDescription' in reply:
        raise SnapshotError('lookup-failed')
    if (('Status' in reply and reply['Status'] != 'Complete') or
            any(k in reply for k in ('CurrentList', 'CurrentIndex', 'CurrentAmount', 'Total'))):
        raise SnapshotError('lookup-malformed')
    apps = reply.get('LookupResult')
    if type(apps) is not dict:
        raise SnapshotError('lookup-malformed')
    if len(apps) > 8192:
        raise SnapshotError('lookup-limit')
    chosen, unknown = {}, False
    for bundle, meta in apps.items():
        if (type(bundle) is not str or re.fullmatch(r'[A-Za-z0-9._-]{1,255}', bundle) is None
                or type(meta) is not dict):
            raise SnapshotError('lookup-malformed')
        if not candidate(bundle) and meta.get('CFBundleIdentifier') != bundle:
            raise SnapshotError('lookup-malformed')
        if candidate(bundle):
            chosen[bundle] = meta
        elif bundle.startswith(BASE + '.') and not known_namespace_exclusion(bundle):
            unknown = True
    if unknown and not chosen:
        raise SnapshotError('unknown-namespace')
    if chosen:
        validate(chosen)
    return chosen


def _bounded_string(value, maximum):
    try:
        return type(value) is str and len(value.encode('utf-8')) <= maximum
    except UnicodeEncodeError:
        return False


def compact_component(meta):
    out = {}
    for key in ('CFBundleIdentifier', 'Path', 'BundlePath', 'CFBundleExecutable'):
        value = meta.get(key)
        if _bounded_string(value, 4096):
            out[key] = value
    ent = meta.get('Entitlements')
    if type(ent) is dict:
        compact = {}
        for key in ('application-identifier', TEAM_KEY):
            value = ent.get(key)
            if _bounded_string(value, 4096):
                compact[key] = value
        for key in GROUP_KEYS:
            value = ent.get(key)
            if (type(value) is list and 0 < len(value) <= 32 and
                    all(_bounded_string(x, 255) and x for x in value)):
                compact[key] = list(value)  # order and TEAM.* must survive exactly
        out['Entitlements'] = compact
    return out


def snapshot_bytes(apps, udid):
    if type(udid) is not str or not udid or len(udid) > 128:
        raise SnapshotError('device-binding')
    if type(apps) is not dict:
        raise SnapshotError('lookup-malformed')
    compact = {}
    if apps:
        bundle = validate(apps)
        main = apps[bundle]
        meta = compact_component(main)
        plugins = main.get('PlugIns')
        if type(plugins) is dict:
            hints = {}
            for key, ext in plugins.items():
                if not _bounded_string(key, 4096) or type(ext) is not dict:
                    continue
                hint = compact_component(ext)
                ent = ext.get('Entitlements')
                ent = ent if type(ent) is dict else None
                main_ent = main.get('Entitlements')
                main_ent = main_ent if type(main_ent) is dict else None
                hint['_mirsa_entitlements_equal_main'] = not ent or ent == main_ent
                hints[key] = hint
            meta['PlugIns'] = hints
        compact[bundle] = meta
    result = {'udid': udid, 'apps': compact, 'catalog_complete': True}
    try:
        data = plistlib.dumps(result, fmt=plistlib.FMT_XML, sort_keys=False)
    except Exception:
        raise SnapshotError('snapshot-serialization') from None
    if len(data) > 65536:
        raise SnapshotError('snapshot-size')
    return data


def compact_snapshot(apps, udid):
    return plistlib.loads(snapshot_bytes(apps, udid))


def select_target(expected, apps):
    if apps:
        return validate(apps)
    if expected.get('catalog_complete') is not True:
        raise SnapshotError('catalog-incomplete')
    selected = expected.get('selected_team')
    if not team_valid(selected):
        raise SnapshotError('selected-team')
    return BASE + '.' + selected


def installed_team(apps):
    bundle = validate(apps)
    ent = apps[bundle].get('Entitlements')
    team = ent.get(TEAM_KEY) if type(ent) is dict else None
    if team_valid(team):
        return team
    return bundle[len(BASE) + 1:] if bundle != BASE else ''
