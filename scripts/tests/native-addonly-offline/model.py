"""Unsafe proposal simulator and boundary oracle. In-memory synthetic data ONLY."""
from dataclasses import dataclass, field
from hashlib import sha256


def digest(value):
    return sha256(value.encode('ascii')).hexdigest()


class Fault(Exception):
    pass


@dataclass
class FakeKeychain:
    items: dict = field(default_factory=dict)
    trace: list = field(default_factory=list)
    fault: tuple | None = None
    calls: int = 0
    hidden_lock: bool = False

    def call(self, op, key, value=None):
        self.calls += 1
        n = self.calls
        self.trace.append((op, key))
        mode = self.fault[1] if self.fault and self.fault[0] == n else None
        if mode in ('kill-before', 'deny-before'):
            raise Fault(mode)
        if op == 'add':
            if key in self.items:
                raise Fault('duplicate-STOP')
            self.items[key] = dict(value)
            result = 'success'
        elif op == 'read':
            result = dict(self.items[key]) if key in self.items else None
        elif op == 'delete':
            self.items.pop(key, None)
            result = 'success'
        else:
            raise ValueError('unsupported fake operation')
        if mode in ('lock-error-after', 'lock-success-after'):
            self.hidden_lock = True
        if mode in ('kill-after', 'error-after', 'lock-error-after'):
            raise Fault(mode)
        return result


def record(**kw):
    return dict(kw, accessible='AfterFirstUnlockThisDeviceOnly', sync=False)


def generations(kc):
    return [k[1] for k in kc.items if k[0] in ('cred', 'verified', 'commit', 'revoke')]


def max_revoke(kc):
    return max([0] + [k[1] for k in kc.items if k[0] == 'revoke'])


def proposed_resolve(kc):
    """Deliberately unsafe forwarded rule, NOT approved activation."""
    revoked = set()
    for k, v in kc.items.items():
        if k[0] == 'revoke':
            revoked.update(v.get('fingerprints', ()))
    for g in sorted([k[1] for k in kc.items if k[0] == 'commit'], reverse=True):
        c = kc.items.get(('cred', g))
        m = kc.items[('commit', g)]
        if (c and g > max_revoke(kc) and c.get('fingerprint') not in revoked
                and c.get('checksum') == digest(c.get('pair', '') + '|' + c.get('key', ''))
                and m.get('g') == g and m.get('hash') == digest(repr(sorted(c.items())))):
            return g
    return None


def checked_report(kc, session='session'):
    """Consistency diagnostics only. Does NOT grant use or activation authority."""
    tops = [k[1] for k in kc.items if k[0] == 'commit']
    if not tops:
        return 'UNLINKED_NO_AUTHORITY'
    g = max(tops)
    if proposed_resolve(kc) != g:
        return 'CORRUPT_OR_REVOKED_TOP_NO_FALLBACK'
    for n in range(1, g + 1):
        c, v, m = [kc.items.get((kind, n)) for kind in ('cred', 'verified', 'commit')]
        if not c or not v or not m:
            return 'LINEAGE_OR_VERIFIED_MISSING'
        h = digest(repr(sorted(c.items())))
        if v.get('hash') != h or v.get('session') != session or m.get('prev') != n - 1:
            return 'BINDING_OR_LINEAGE_INVALID'
    return 'CONSISTENT_BUT_LIFECYCLE_AUTHORITY_UNPROVEN'


def enroll(kc, session='session', now=100, lifecycle=True):
    """Forwarded proposed algorithm. Its return exposes the unsafe selection."""
    g = max([0] + generations(kc)) + 1
    c = record(pair='synthetic-pair', key='synthetic-key', fingerprint='fp',
               checksum=digest('synthetic-pair|synthetic-key'))
    h = digest(repr(sorted(c.items())))
    try:
        kc.call('add', ('cred', g), c)
        if kc.call('read', ('cred', g)) != c:
            raise Fault('readback')
        kc.call('add', ('verified', g), record(hash=h, session=session, time=now))
        if not lifecycle:
            raise Fault('observed-not-foreground')
        kc.call('add', ('commit', g), record(g=g, hash=h, prev=g-1))
    except Fault as e:
        return (g, str(e), proposed_resolve(kc))
    return (g, 'callback-success', proposed_resolve(kc))


def proposed_launch(kc, now=101):
    """Explicitly unsafe auto-commit/delete proposal; not approved recovery."""
    for kind, g in list(kc.items):
        if kind != 'verified' or ('commit', g) in kc.items:
            continue
        v, c = kc.items[(kind, g)], kc.items.get(('cred', g))
        if (c and v.get('hash') == digest(repr(sorted(c.items())))
                and not any(n > g for n in generations(kc))
                and max_revoke(kc) < g and 0 <= now - v['time'] < 900):
            kc.call('add', ('commit', g), record(g=g, hash=v['hash'], prev=g-1))
        else:
            kc.call('delete', ('verified', g))
            kc.call('delete', ('cred', g))
    return proposed_resolve(kc)


def proposed_revoke(kc, t, fingerprints=('fp',)):
    try:
        kc.call('add', ('revoke', t), record(fingerprints=tuple(fingerprints)))
    except Fault:
        # Report incomplete even if persistence may have occurred. No retry.
        return 'REVOKE_NOT_CONFIRMED'
    for k in list(kc.items):
        if k[0] == 'cred' and k[1] <= t:
            try:
                kc.call('delete', k)
            except Fault:
                return 'REVOKE_CLEANUP_UNCERTAIN'
    return 'UNLINKED' if proposed_resolve(kc) is None else 'REVOKE_NOT_DONE'


def proposed_cleanup(kc, g, first_successful_use=False):
    if not first_successful_use:
        return
    for n in sorted({k[1] for k in kc.items if k[1] < g-1}):
        for kind in ('commit', 'verified', 'cred'):
            kc.call('delete', (kind, n))


@dataclass
class BoundaryView:
    old: int | None = 1
    active: int | None = 1
    quarantined: set = field(default_factory=set)

    def uncertain(self, candidate):
        self.active = self.old
        self.quarantined.add(candidate)

    def launch(self, kc):
        return self.active  # Read-only, no automatic deletion or promotion.

    def normal_proven_success(self, candidate, *, externally_proven=False):
        # A test premise, NOT an implemented evidence-producing mechanism.
        if not externally_proven:
            return 'UNSUPPORTED'
        self.active = candidate
        return 'ACCEPTED_WITHOUT_SECOND_TAP'


# Revised policy simulator. All authority/fence inputs below are explicit fake
# premises, not evidence manufactured by hashes, callbacks, or this module.
def bound_commit(kc, g, session):
    if type(g) is not int or g < 1:
        return False
    for n in range(1, g + 1):
        c, v, m = [kc.items.get((kind, n)) for kind in ('cred', 'verified', 'commit')]
        if not all(type(x) is dict for x in (c, v, m)):
            return False
        if any(x.get('accessible') != 'AfterFirstUnlockThisDeviceOnly'
               or x.get('sync') is not False for x in (c, v, m)):
            return False
        if not all(type(c.get(k)) is str for k in ('pair', 'key', 'checksum', 'fingerprint')):
            return False
        h = digest(repr(sorted(c.items())))
        if (c['checksum'] != digest(c['pair'] + '|' + c['key'])
                or v.get('hash') != h or v.get('session') != session
                or type(v.get('time')) is not int or not 0 <= v['time'] < 2**64
                or type(m.get('g')) is not int or m['g'] != n
                or type(m.get('prev')) is not int or m['prev'] != n-1
                or m.get('hash') != h):
            return False
    return True


def approved_selection(kc, old, candidate, session='session', *,
                       authenticated=False, durable_fence=False,
                       exclusive_owner=False, use_fenced=False):
    """Offline revised-policy oracle. No implementation of these proof premises."""
    if not all((authenticated, durable_fence, exclusive_owner, use_fenced)):
        return 'UNSUPPORTED_NO_AUTHORITY'
    # Unknown namespace entries make max ordering ambiguous, never downgrade.
    if any(type(k) is not tuple or len(k) != 2 or
           k[0] not in ('cred', 'verified', 'commit', 'revoke') or
           type(k[1]) is not int or k[1] < 1 for k in kc.items):
        return 'AMBIGUOUS_NAMESPACE'
    if any(k[0] == 'commit' and k[1] > candidate for k in kc.items):
        return 'AMBIGUOUS_HIGHER_COMMIT'
    revoked = set()
    for k, v in kc.items.items():
        if k[0] == 'revoke':
            if (type(v) is not dict or type(v.get('fingerprints')) is not tuple
                    or not all(type(x) is str for x in v['fingerprints'])):
                return 'AMBIGUOUS_REVOKE'
            revoked.update(v['fingerprints'])
    def allowed(g):
        return (bound_commit(kc, g, session) and g > max_revoke(kc)
                and kc.items[('cred', g)]['fingerprint'] not in revoked)
    # Last observed lock, callback status, and process survival are deliberately
    # absent. Fully valid committed outcome wins under the changed policy.
    if allowed(candidate):
        return candidate
    # Only an explicitly established prior generation, not arbitrary max fallback.
    return old if old is not None and allowed(old) else None


def discard_uncommitted_pending(kc, g):
    """Approved nonactivating cleanup simulation. Never adds a commit.

    Existing commit, even malformed, is retained for diagnosis, not auto-repair.
    Fault may leave partial pending data. Caller must not auto-retry/activate it.
    """
    if ('commit', g) in kc.items:
        return 'COMMITTED_OR_INVALID_RETAIN_FOR_RESOLUTION'
    for kind in ('verified', 'cred'):
        try:
            kc.call('delete', (kind, g))
        except Fault:
            return 'DISCARD_INCOMPLETE_NO_ACTIVATION'
    return 'DISCARDED_NO_ACTIVATION'
