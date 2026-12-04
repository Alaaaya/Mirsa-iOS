"""Synthetic mocks ONLY. No storage APIs, credentials, real locks or authority."""
from dataclasses import dataclass, field
import json
import re


def label(value):
    if type(value) is not str or re.fullmatch(r'[A-Za-z0-9._-]{1,64}', value) is None:
        raise ValueError('invalid synthetic label')
    return value


@dataclass(frozen=True)
class Item:
    transaction: str
    value: str

    def __post_init__(self):
        label(self.transaction)
        label(self.value)


@dataclass
class MockStore:
    prior: str | None = 'old'
    namespace: dict = field(default_factory=lambda: {'old': Item('prior-tx', 'prior-bytes')})
    pointer: str | None = 'old'
    tombstone: tuple = (0, ())

    def add_immutable(self, version, item):
        label(version)
        if not isinstance(item, Item) or version in self.namespace or version == self.prior:
            return 'REJECT'
        self.namespace[version] = item
        return 'ADDED'

    def unsafe_atomic_pointer_update(self, version):
        # Counterexample primitive, NOT an approved promotion implementation.
        if version not in self.namespace:
            return 'REJECT'
        self.pointer = version
        return 'SUCCESS_CALLBACK'

    def startup_selection(self):
        return 'UNSUPPORTED'

    def quarantined_labels(self):
        return frozenset(k for k in self.namespace if k != self.prior)


@dataclass(frozen=True)
class Lease:
    domain: str
    inode: str
    owner: str
    serial: int


class MockLocks:
    """Trusted mock lock service, NOT a portable cross-container lock proof."""
    def __init__(self):
        self.current = {}
        self.serial = 0

    def acquire(self, domain, inode, owner):
        for v in (domain, inode, owner):
            label(v)
        key = (domain, inode)
        if key in self.current:
            return None
        self.serial += 1
        lease = Lease(domain, inode, owner, self.serial)
        self.current[key] = lease
        return lease

    def valid(self, lease):
        return isinstance(lease, Lease) and self.current.get((lease.domain, lease.inode)) == lease

    def release(self, lease):
        if not self.valid(lease):
            return False
        del self.current[(lease.domain, lease.inode)]
        return True


class MockEnrollment:
    def __init__(self, store, locks, lease):
        self.store, self.locks, self.lease = store, locks, lease
        self.issued = False
        self.denied = False
        self.callback_outcome = 'NONE'
        self.pending = None

    def issue(self, tx, version, value):
        for v in (tx, version, value):
            label(v)
        if (self.issued or self.denied or not self.locks.valid(self.lease)
                or version == self.store.prior or version in self.store.namespace):
            return 'STOP'
        self.issued = True
        self.pending = (version, Item(tx, value))
        return 'ISSUED'

    def complete_actual_write(self):
        # Already issued operation may finish after lease loss/denial/crash.
        if not self.issued or self.pending is None:
            return 'STOP'
        version, item = self.pending
        self.pending = None
        return self.store.add_immutable(version, item)

    def callback(self, success):
        if type(success) is not bool:
            raise ValueError('callback type')
        if self.denied:
            return 'IGNORED_DENIED'
        # No trusted lifecycle/fence/linearization evidence exists in this mock.
        self.callback_outcome = 'UNCERTAIN' if self.issued else 'IGNORED'
        return self.callback_outcome

    def deny(self):
        self.denied = True

    def promote(self):
        return 'UNSUPPORTED'


def untrusted_journal(raw):
    if type(raw) is not bytes or len(raw) > 1024:
        raise ValueError('journal size/type')

    def unique(pairs):
        result = {}
        for k, v in pairs:
            if k in result:
                raise ValueError('duplicate key')
            result[k] = v
        return result

    try:
        obj = json.loads(raw.decode('ascii'), object_pairs_hook=unique)
    except (UnicodeError, ValueError, RecursionError) as e:
        raise ValueError('invalid journal') from e
    if type(obj) is not dict or set(obj) != {'v', 'relationship', 'tx', 'prior', 'candidate', 'phase'}:
        raise ValueError('journal schema')
    if type(obj['v']) is not int or obj['v'] != 1:
        raise ValueError('journal version')
    for key in ('relationship', 'tx', 'candidate'):
        label(obj[key])
    if obj['prior'] is not None:
        label(obj['prior'])
    if obj['candidate'] == obj['prior'] or obj['phase'] not in ('PREPARED', 'ISSUED', 'UNCERTAIN', 'DENIED'):
        raise ValueError('journal phase/namespace')
    if json.dumps(obj, sort_keys=True, separators=(',', ':')).encode('ascii') != raw:
        raise ValueError('noncanonical journal')
    return obj  # untrusted data, NOT an authority object


def launch_report(raw, store):
    try:
        untrusted_journal(raw)
    except (ValueError, TypeError):
        return 'INVALID_UNTRUSTED_JOURNAL_NO_SELECTION'
    return 'REVIEW_REQUIRED_NO_SELECTION'  # no store mutation, even if forged valid


def tombstone_diagnostic(snapshot, *, synthetic_external_floor=None):
    """Reports corruption/rollback where observable; NEVER authorizes anything.

    A passed floor is a synthetic test premise, not an available trusted counter.
    """
    if (type(snapshot) is not tuple or len(snapshot) != 2
            or type(snapshot[0]) is not int or not 0 <= snapshot[0] < 2**64
            or type(snapshot[1]) is not tuple or len(snapshot[1]) > 64):
        return 'INVALID'
    try:
        for fingerprint in snapshot[1]:
            label(fingerprint)
    except ValueError:
        return 'INVALID'
    if len(set(snapshot[1])) != len(snapshot[1]):
        return 'INVALID'
    if synthetic_external_floor is not None:
        if type(synthetic_external_floor) is not int or not 0 <= synthetic_external_floor < 2**64:
            return 'INVALID'
        if snapshot[0] < synthetic_external_floor:
            return 'ROLLBACK_DETECTED_IN_MODEL'
    return 'UNSUPPORTED_NO_AUTHENTICATED_DURABLE_FENCE'


def pointer_observation_with_hidden_lock(hidden_lock):
    if type(hidden_lock) is not bool:
        raise ValueError('test parameter')
    store = MockStore()
    store.add_immutable('new', Item('tx', 'candidate'))
    # A hidden lock may occur here. No event observable by this algorithm changes.
    status = store.unsafe_atomic_pointer_update('new')
    return (tuple(sorted(store.namespace.items())), store.pointer, status, 'OBSERVED_FOREGROUND')
