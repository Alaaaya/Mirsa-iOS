"""Independent native-side OFFLINE schema prototype, not an application adapter.
Public context bytes provide comparison fixtures only, NEVER authority. No I/O,
Keychain, signer, journal factory, install or runtime enrollment interface exists.
"""
import hashlib
import struct
from dataclasses import dataclass

MAX_U64 = (1 << 64) - 1
DOMAIN = b'MirsaNativeRefresh/v4/'

def u(n):
    if type(n) is not int or not 0 <= n <= MAX_U64:
        raise ValueError('integer')
    return struct.pack('>Q', n)

def f(*fields):
    if any(type(v) is not bytes or len(v) > 0xffffffff for v in fields):
        raise ValueError('field')
    return b''.join(struct.pack('>I', len(v)) + v for v in fields)

def h(v):
    return hashlib.sha256(v).digest()

def parse(raw, count, bound):
    if type(raw) is not bytes or len(raw) > bound:
        raise ValueError('bound')
    fields, offset = [], 0
    for _ in range(count):
        if len(raw) - offset < 4:
            raise ValueError('header')
        n = int.from_bytes(raw[offset:offset+4], 'big')
        offset += 4
        if n > len(raw) - offset:
            raise ValueError('body')
        fields.append(raw[offset:offset+n])
        offset += n
    if offset != len(raw):
        raise ValueError('trailing')
    return tuple(fields)

def integer(v):
    if len(v) != 8:
        raise ValueError('integer width')
    return int.from_bytes(v, 'big')

def nonzero(v):
    if len(v) != 32 or not any(v):
        raise ValueError('nonzero32')

def identifier(v, team=False):
    allowed = b'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
    if not team:
        allowed += b'.-'
    if not 1 <= len(v) <= (32 if team else 255) or any(x not in allowed for x in v):
        raise ValueError('identifier')
    if not team and any(not part for part in v.split(b'.')):
        raise ValueError('component')

def lifetime(created, expires):
    if created > MAX_U64 - 600 or not created < expires <= created + 600:
        raise ValueError('lifetime')

def wall(created, expires, now):
    u(now)
    if created > min(MAX_U64, now + 30) or now >= expires:
        raise ValueError('clock')

@dataclass(frozen=True)
class Bootstrap:
    """Decoded untrusted bytes, not an installed target or completed journal."""
    raw: bytes
    fields: tuple
    created: int
    expires: int

    @classmethod
    def decode(cls, raw):
        x = parse(raw, 13, 4096)
        if x[0] != DOMAIN + b'install-bootstrap' or integer(x[1]) != 4:
            raise ValueError('domain/version')
        for value in x[2:9]:
            nonzero(value)
        identifier(x[9]); identifier(x[10], team=True)
        a, b = integer(x[11]), integer(x[12])
        lifetime(a, b)
        return cls(raw, x, a, b)

    @property
    def digest(self):
        return h(self.raw)

    @property
    def challenge(self):
        return h(f(DOMAIN+b'install-bootstrap-binding', self.fields[3], self.digest))

    def compare_public_context(self, expected_fields):
        """Synthetic byte equality only. Does NOT verify journal/session authority."""
        if self.fields != tuple(expected_fields):
            raise ValueError('context')


def session_label(process_nonce, auth_nonce, authority):
    for x in (process_nonce, auth_nonce, authority):
        nonzero(x)
    return h(f(DOMAIN+b'install-session', u(4), process_nonce, auth_nonce, authority))


def request(raw):
    x = parse(raw, 10, 4096)
    if x[0] != DOMAIN+b'request' or integer(x[1]) != 4 or integer(x[3]) == 0:
        raise ValueError('request')
    for i in (2, 4, 5, 8, 9):
        nonzero(x[i])  # Length/nonzero is NOT curve validation.
    lifetime(integer(x[6]), integer(x[7]))
    return x


def response(raw, bootstrap, exact_retained_request):
    x = parse(raw, 4, 8192)
    if x[0] != DOMAIN+b'install-bootstrap-response' or integer(x[1]) != 4:
        raise ValueError('response')
    if x[2] != bootstrap.digest or x[3] != exact_retained_request:
        raise ValueError('retained context')
    r = request(x[3])
    if r[4] != bootstrap.challenge or r[8] != bootstrap.fields[6] or r[9] != bootstrap.fields[5]:
        raise ValueError('binding')
    if integer(r[6]) < bootstrap.created or integer(r[7]) > bootstrap.expires:
        raise ValueError('nested lifetime')
    return r


def validate_offline_response(raw_bootstrap, raw_response, exact_retained_request,
                              expected_public_fields, *, utc_now):
    """Complete WALL-TIME composition of the structural decoders, OFFLINE ONLY.

    Both the enclosing bootstrap AND embedded request must be live at utc_now.
    Context is a PUBLIC SYNTHETIC equality context, not an authority interface.
    Does NOT implement fixed monotonic deadlines, replay/session continuity,
    authenticated origin, journal completion, curve exchange or runtime consent.
    Those still need separate reviewed gates before any integration.
    """
    bootstrap = Bootstrap.decode(raw_bootstrap)
    bootstrap.compare_public_context(expected_public_fields)
    wall(bootstrap.created, bootstrap.expires, utc_now)
    r = response(raw_response, bootstrap, exact_retained_request)
    wall(integer(r[6]), integer(r[7]), utc_now)
    return bootstrap, r
