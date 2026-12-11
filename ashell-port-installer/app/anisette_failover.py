"""Bounded, pre-credential failover over vetted native-Mac attestation services.

The caller owns disclosure/localization and supplies the existing no-resync and
no-login-retry factories. This module has no account, password or login API.
Catalog membership AND this allowlist are required; remote catalogs cannot add
new destinations. TLS, protocol, state and Apple failures always stop.
"""
from collections import deque
import base64
import errno
import hashlib
import socket
import ssl
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit

from mirsa_ashell.anisette import ANISENTE_STATE_KEY, AnisetteState
from mirsa_ashell.errors import BoundaryError
from mirsa_ashell.net import diagnostic_stage, attestation_transport, remaining

# Official https://servers.sidestore.io/servers.json, verified 2026-12-11.
# Independent Mac provider avoids relying entirely on SideStore aliases.
VETTED_SERVICES = (
    'https://ani.sidestore.io',
    'https://new.ani.sidestore.io',
    'https://mac-ani.jkcoxson.com',
)
MAX_ATTEMPTS = 3
MAX_INFRASTRUCTURE_RETRIES = 1
TRANSIENT_HTTP = frozenset((408, 429, 500, 502, 503, 504))
NETWORK_ERRNOS = frozenset((errno.ECONNRESET, errno.ECONNREFUSED,
                           errno.ETIMEDOUT, errno.ENETUNREACH,
                           errno.EHOSTUNREACH, errno.EPIPE))


class AnisetteUnavailable(BoundaryError):
    """Safe terminal error; failures contain only vetted URL and fixed reason."""
    def __init__(self, failures):
        self.failures = tuple(failures)
        detail = '; '.join(url + ' (' + reason + ')' for url, reason in self.failures)
        super().__init__('تعذّر تجهيز خدمة التحقق قبل تسجيل الدخول. لم يُرسل حساب Apple. '
                         'جرّب لاحقًا. ' + detail)


def candidates(choices):
    """Return catalog-ordered, unique HTTPS native Mac URLs, at most three."""
    result = []
    for entry in choices:
        if not isinstance(entry, dict) or type(entry.get('kind')) is not int or entry['kind'] != 2:
            continue
        url = entry.get('url', entry.get('address'))
        if not isinstance(url, str):
            continue
        # Only an optional trailing slash is normalized, no userinfo, port,
        # escaped authority, query, path or fragment can pass exact membership.
        url = url[:-1] if url.endswith('/') else url
        if url in VETTED_SERVICES and url not in result:
            result.append(url)
        if len(result) == MAX_ATTEMPTS:
            break
    return tuple(result)


def state_directory(private, url):
    if url not in VETTED_SERVICES:
        raise BoundaryError('Untrusted anisette destination')
    return Path(private) / 'anisette' / hashlib.sha256(url.encode('utf-8')).hexdigest()


def _validate_local_state(directory):
    # DirectoryKV.read and provider.state swallow corrupt/read failures. Check
    # first so failover never hides an unreadable or corrupt local identity.
    path = directory / ANISENTE_STATE_KEY
    try:
        raw = path.read_text()
    except FileNotFoundError:
        return
    try:
        AnisetteState.from_plist_bytes(base64.b64decode(raw, validate=True))
    except Exception as exc:
        raise BoundaryError('Invalid local anisette state; stopped without fallback') from exc


class _ProvisioningOnly:
    """Keep account operations unreachable and distinguish Apple transport faults."""
    def __init__(self, gs):
        self.gs = gs
        self.failed = False

    def get_url(self, key):
        if key not in ('midStartProvisioning', 'midFinishProvisioning'):
            raise BoundaryError('Only pre-login provisioning is allowed')
        try:
            return self.gs.get_url(key)
        except Exception:
            self.failed = True
            raise

    def plist_request(self, url, *args, **kwargs):
        parsed = urlsplit(url)
        if (parsed.scheme != 'https' or parsed.hostname != 'gsa.apple.com'
                or parsed.username is not None or parsed.password is not None
                or parsed.port not in (None, 443) or parsed.query or parsed.fragment
                or parsed.path not in ('/grandslam/MidService/startMachineProvisioning',
                                       '/grandslam/MidService/finishMachineProvisioning')):
            raise BoundaryError('Only Apple machine provisioning is allowed')
        try:
            return self.gs.plist_request(url, *args, **kwargs)
        except Exception:
            self.failed = True
            raise


def _retry_reason(exc, url):
    # Unwrap only explicit causes, never arbitrary context from unrelated work.
    seen = set()
    while id(exc) not in seen:
        seen.add(id(exc))
        if isinstance(exc, ssl.SSLError):
            return None
        if isinstance(exc, HTTPError):
            p = urlsplit(exc.url)
            if (p.scheme == 'https' and p.hostname == urlsplit(url).hostname
                    and p.port in (None, 443) and p.username is None and p.password is None
                    and p.path in ('/v3/client_info', '/v3/get_headers', '/v3/provisioning_session')
                    and not p.query and not p.fragment and exc.code in TRANSIENT_HTTP):
                return 'HTTP ' + str(exc.code)
            return None
        if isinstance(exc, URLError):
            exc = exc.reason
            continue
        if isinstance(exc, (TimeoutError, socket.timeout)):
            return 'network timeout'
        if isinstance(exc, socket.gaierror):
            return 'DNS unavailable'
        if isinstance(exc, OSError) and exc.errno in NETWORK_ERRNOS:
            return 'network unavailable'
        if isinstance(exc, BoundaryError) and exc.__cause__ is not None:
            exc = exc.__cause__
            continue
        return None
    return None


def prepare_provider(choices, private, *, provider_factory, storage_factory,
                     grandslam_factory, disclose):
    """Return (provider, grandslam) before the caller asks for credentials.

    disclose(url, attempt, total) must visibly disclose each service before I/O.
    No retries occur after this function returns. At most three vetted servers
    plus ONE infrastructure retry total, before credentials. Context-local HTTP
    and WebSocket I/O use 45s, with a shared 120s pipeline deadline (native DNS
    cannot be interrupted but no request is sent after an expired DNS lookup).
    """
    with attestation_transport(timeout=45.0, total=120.0):
        return _prepare(choices, private, provider_factory=provider_factory,
                        storage_factory=storage_factory, grandslam_factory=grandslam_factory,
                        disclose=disclose)


def _prepare(choices, private, *, provider_factory, storage_factory,
             grandslam_factory, disclose):
    urls = candidates(choices)
    if not urls:
        raise AnisetteUnavailable(())
    failures = []
    pending = deque(urls)
    retry_used = False
    index = 0
    while pending:
        try:
            remaining()
        except TimeoutError:
            failures.append((pending[0], 'pipeline budget exhausted'))
            raise AnisetteUnavailable(failures) from None
        url = pending.popleft()
        index += 1
        directory = state_directory(private, url)
        _validate_local_state(directory)
        # Local construction/disclosure failures are never retried.
        storage = storage_factory(directory)
        provider = provider_factory(url, storage)
        needs_provisioning = not provider.state.is_provisioned()
        disclose(url, index, len(urls) + MAX_INFRASTRUCTURE_RETRIES)
        guard = None
        remote_operation = True
        try:
            with diagnostic_stage('anisette-client-info'):
                info = provider.get_client_info()
            remote_operation = False
            gs = grandslam_factory(client_info=info['client_info'], user_agent=info['user_agent'])
            guard = _ProvisioningOnly(gs)
            remote_operation = True
            if needs_provisioning:
                with diagnostic_stage('anisette-provisioning'):
                    provider.provision(guard)
            with diagnostic_stage('anisette-headers'):
                provider.get_anisette_data()
            return provider, gs
        except Exception as exc:
            if not remote_operation or (guard is not None and guard.failed):
                raise
            reason = _retry_reason(exc, url)
            if reason is None:
                raise
            failures.append((url, reason))
            if not retry_used:
                retry_used = True
                pending.appendleft(url)
    raise AnisetteUnavailable(failures)
