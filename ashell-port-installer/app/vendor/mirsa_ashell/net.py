"""HTTPS only. Redirects never carry authentication to another authority."""
import json
import io
import re
import ssl
import socket
import http.client
import time
from pathlib import Path
from contextlib import contextmanager
from contextvars import ContextVar
from functools import wraps
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener, HTTPSHandler
from .errors import BoundaryError

FEED_URL = "https://mirsa-app.github.io/apps.json"
SERVERS_URL = "https://servers.sidestore.io/servers.json"
ASSET_HOSTS = {"github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"}
PUBLIC_USER_AGENT = "Mirsa-iSH-signcheck/0.2"
_STAGE = ContextVar("signcheck_stage", default="startup")
STAGES = frozenset({"startup", "device-connection", "device-metadata", "anisette-catalog", "anisette-client-info",
    "anisette-provisioning", "apple-service-lookup", "anisette-headers", "credentials-prompt",
    "apple-account-auth", "apple-account-token", "developer-provisioning", "local-signing",
    "device-install", "session-handoff"})
SAFE_PATHS = frozenset({"/servers.json", "/v3/client_info", "/v3/get_headers",
    "/v3/provisioning_session", "/grandslam/GsService2/lookup",
    "/grandslam/GsService2", "/grandslam/GsService2/", "/grandslam/GsService2/validate", "/auth",
    "/auth/verify/trusteddevice", "/auth/verify/trusteddevice/securitycode",
    "/auth/verify/phone", "/auth/verify/phone/securitycode",
    "/grandslam/MidService/startMachineProvisioning",
    "/grandslam/MidService/finishMachineProvisioning",
    "/services/QH65B2/listTeams.action",
    "/services/QH65B2/ios/listAllDevelopmentCerts.action",
    "/services/QH65B2/ios/submitDevelopmentCSR.action",
    "/services/QH65B2/ios/listDevices.action",
    "/services/QH65B2/ios/addDevice.action",
    "/services/QH65B2/ios/listAppIds.action",
    "/services/QH65B2/ios/addAppId.action",
    "/services/QH65B2/ios/downloadTeamProvisioningProfile.action"})


def safe_endpoint(url):
    # Never reflect exception URLs, userinfo, query, fragment or arbitrary path data.
    try:
        u = urlsplit(url)
        host = u.hostname or ""
        if not re.fullmatch(r"[a-z0-9.-]{1,253}", host) or u.username or u.password:
            return "[endpoint-redacted]"
        return host + (u.path if u.path in SAFE_PATHS else "/[path-redacted]")
    except (TypeError, ValueError):
        return "[endpoint-redacted]"


@contextmanager
def diagnostic_stage(name):
    if name not in STAGES:
        raise ValueError("Unknown diagnostic stage")
    token = _STAGE.set(name)
    try:
        yield
    except (Exception, KeyboardInterrupt) as exc:
        if "_mirsa_stage" not in vars(exc):
            exc._mirsa_stage = name
        raise
    finally:
        _STAGE.reset(token)


# Fixed local-signing step labels (diagnostics only, never derived from data).
SIGNING_SUBSTAGES = frozenset({"signing-preflight", "signing-identity",
    "signing-validate-key", "signing-extract", "signing-inventory",
    "signing-encryption-check", "signing-rewrite-ids", "signing-profiles",
    "signing-entitlements", "signing-chain", "signing-bundle", "signing-dylib",
    "signing-coderesources", "signing-codedirectory", "signing-cms", "signing-zip",
    "signing-verify-inner", "signing-bundle-check", "signing-verify-outer",
    "signing-artifact-hash", "signing-verified-write", "signing-session-write"})
SIGNING_ROLES = frozenset({"main", "extension", "framework", "bundle"})
SUBSTAGES = frozenset({"update-input", "device-snapshot-read", "device-identifier",
    "update-snapshot", "update-main-identity", "update-extension-identity", "dependency-preflight", "srp-setup", "cpd", "srp-init",
    "srp-init-parse", "srp-password-key", "srp-client-proof", "srp-complete",
    "srp-server-proof", "spd-decrypt", "spd-input", "spd-key-derive", "spd-aes-cbc",
    "spd-padding", "spd-parse", "spd-type", "auth-status", "twofactor-numbers", "twofactor-request",
    "twofactor-verify", "apptokens", "apptokens-response", "apptokens-decrypt",
    "apptokens-parse", "apptokens-fields",
    "developer-session", "developer-list-teams", "developer-select-team",
    "developer-bundle", "developer-key", "developer-certificate",
    "developer-list-certificates", "developer-submit-csr", "developer-revoke-certificate", "developer-device",
    "developer-list-devices", "developer-add-device", "developer-appids",
    "developer-list-appids", "developer-add-appid", "developer-profile",
    "developer-list-app-groups", "developer-add-app-group",
    "developer-enable-app-group", "developer-assign-app-group",
    "developer-download-profile", "developer-request", "developer-request-body",
    "developer-headers", "developer-response-parse", "developer-response-status"}) | SIGNING_SUBSTAGES
_SUBSTAGE = ContextVar("signcheck_substage", default=None)


@contextmanager
def diagnostic_substage(name):
    if name not in SUBSTAGES:
        raise ValueError("Unknown diagnostic substage")
    token = _SUBSTAGE.set(name)
    try:
        yield
    except (Exception, KeyboardInterrupt) as exc:
        if vars(exc).get("_mirsa_substage") not in SUBSTAGES:
            exc._mirsa_substage = name
        raise
    finally:
        _SUBSTAGE.reset(token)


_SIGNING_BUNDLE = ContextVar("signcheck_signing_bundle", default=None)


def _valid_signing_bundle(value):
    return (type(value) is tuple and len(value) == 3 and type(value[0]) is int
            and type(value[1]) is int and 1 <= value[0] <= value[1] <= 9999
            and value[2] in SIGNING_ROLES)


@contextmanager
def signing_bundle(index, total, role):
    """Tag a failure with which bundle (index/total, fixed role) was being handled."""
    value = (index, total, role if role in SIGNING_ROLES else "bundle")
    token = _SIGNING_BUNDLE.set(value if _valid_signing_bundle(value) else None)
    try:
        yield
    except (Exception, KeyboardInterrupt) as exc:
        if not _valid_signing_bundle(vars(exc).get("_mirsa_signing_bundle")) and _valid_signing_bundle(_SIGNING_BUNDLE.get()):
            exc._mirsa_signing_bundle = _SIGNING_BUNDLE.get()
        raise
    finally:
        _SIGNING_BUNDLE.reset(token)


# Fixed class names safe to print for local signing (never module paths or messages).
SIGNING_CLASSES = frozenset({"MemoryError", "BadZipFile", "LargeZipFile", "StopIteration",
    "InvalidSignature", "FileExistsError", "IsADirectoryError", "NotADirectoryError",
    "RuntimeError", "AssertionError", "UnicodeEncodeError", "EOFError",
    "KeyboardInterrupt", "AppleStatusError", "unlisted"})
LOCAL_CLASSES = frozenset({"InvalidFileException", "ExpatError",
    "JSONDecodeError", "UnicodeDecodeError", "ValueError",
    "TypeError", "OverflowError", "UnsupportedAlgorithm",
    "RecursionError", "ModuleNotFoundError", "InvalidTag",
    "BoundaryError", "DeveloperError", "KeyError", "IndexError",
    "AttributeError", "FileNotFoundError", "PermissionError", "OSError",
    "HTTPError", "URLError", "TimeoutError", "ConnectionError",
    "ConnectionRefusedError", "ConnectionResetError", "SSLError",
    "SSLCertVerificationError", "gaierror", "Error"})


def signing_reason(chain):
    """One fixed reason code for a local-signing failure."""
    import errno
    import zipfile
    import zlib
    from .errors import SIGNING_REASONS
    from .update import REASONS as update_reasons
    for e in reversed(chain):
        if isinstance(e, MemoryError):
            return "memory"
    for e in reversed(chain):
        if vars(e).get("signing_reason") in SIGNING_REASONS:
            return e.signing_reason
    for e in reversed(chain):
        if isinstance(e, KeyboardInterrupt):
            return "interrupted"
        if type(e) is BoundaryError and vars(e).get("update_reason") in update_reasons:
            return "metadata"
        if isinstance(e, (zipfile.BadZipFile, zipfile.LargeZipFile, zlib.error)):
            return "zip"
        if isinstance(e, OSError) and e.errno in (errno.ENOSPC, getattr(errno, "EDQUOT", errno.ENOSPC)):
            return "disk-full"
    substage = next((vars(e).get("_mirsa_substage") for e in reversed(chain)
                     if vars(e).get("_mirsa_substage") in SUBSTAGES), None)
    if substage == "signing-session-write" and any(isinstance(e, FileExistsError) for e in chain):
        return "session-exists"
    if any(isinstance(e, BoundaryError) for e in chain):
        if substage in {"signing-verify-inner", "signing-verify-outer"}:
            return "verify-mismatch"
        return "refused"
    return "unexpected"


def at_substage(name):
    def decorate(fn):
        @wraps(fn)
        def call(*args, **kwargs):
            with diagnostic_substage(name):
                return fn(*args, **kwargs)
        return call
    return decorate


def annotate_http_error(exc, status, url):
    if type(status) is int and 100 <= status <= 599:
        exc._mirsa_http_status = status
    exc._mirsa_endpoint = safe_endpoint(url)
    if _SUBSTAGE.get() in SUBSTAGES and vars(exc).get("_mirsa_substage") not in SUBSTAGES:
        exc._mirsa_substage = _SUBSTAGE.get()
    return exc


def exception_chain(exc):
    pending, chain, seen = [exc], [], set()
    while pending:
        current = pending.pop()
        if not isinstance(current, BaseException) or id(current) in seen:
            continue
        seen.add(id(current)); chain.append(current)
        pending.extend([current.__context__, current.__cause__])
        if isinstance(current, URLError):
            pending.append(current.reason)
    return chain


def error_summary(exc):
    # Never stringify exceptions, TLS messages, URLs with queries, bodies or headers.
    # Python 3.9 HTTPError forwards missing attrs into its closed tempfile.
    # Read our own exception metadata without invoking that forwarding hook.
    chain = exception_chain(exc)
    from .install_diagnostics import summary as install_summary
    native = next((install_summary(e) for e in reversed(chain) if install_summary(e) is not None), None)
    if native is not None:
        return native
    stage = next((vars(e).get("_mirsa_stage") for e in reversed(chain)
                  if vars(e).get("_mirsa_stage", None) in STAGES), "startup")
    detail = next((e for e in reversed(chain) if "_mirsa_endpoint" in vars(e)), None)
    status = next((e.code for e in reversed(chain) if isinstance(e, HTTPError)
                   and type(e.code) is int and 100 <= e.code <= 599), None)
    result = "stage=" + stage
    substage = next((vars(e).get("_mirsa_substage", None) for e in reversed(chain)
                     if vars(e).get("_mirsa_substage", None) in SUBSTAGES), None)
    if substage:
        result += " substage=" + substage
    if status is None:
        status = next((vars(e).get("_mirsa_http_status", None) for e in reversed(chain)
                       if type(vars(e).get("_mirsa_http_status", None)) is int
                       and 100 <= e._mirsa_http_status <= 599), None)
    apple = next((e for e in reversed(chain) if type(vars(e).get("apple_ec", None)) is int
                  and -2147483648 <= e.apple_ec <= 2147483647), None)
    developer = next((e for e in reversed(chain)
                      if type(vars(e).get("developer_code")) is int
                      and -2147483648 <= e.developer_code <= 2147483647), None)
    if developer is not None:
        result += " developer_code=" + str(developer.developer_code)
    operation = next((vars(e).get("_mirsa_developer_operation") for e in reversed(chain)
                      if vars(e).get("_mirsa_developer_operation") in SUBSTAGES), None)
    if operation is not None:
        result += " operation=" + operation
    if apple is not None:
        result += " ec=" + str(apple.apple_ec)
        result += " em=" + ("[redacted]" if vars(apple).get("apple_em_present", False) else "[absent]")
    missing = next((e for e in reversed(chain) if isinstance(e, ModuleNotFoundError)
                    and e.name in {"srp", "srp._pysrp", "six", "cryptography"}), None)
    if missing is not None:
        result += " local=missing-dependency module=" + missing.name
    protocol = next((e for e in reversed(chain) if vars(e).get("safe_reason", None) in
                     {"malformed-status", "missing-init-fields", "unsupported-protocol",
                      "invalid-server-proof", "malformed-response", "twofactor-request-size",
                      "twofactor-request-type", "twofactor-request-status", "twofactor-security-limit", "spd-invalid-key",
                      "spd-invalid-ciphertext", "spd-invalid-payload-type",
                      "apptokens-invalid-payload", "apptokens-invalid-payload-type",
                      "apptokens-invalid-ciphertext", "apptokens-invalid-key",
                      "apptokens-rejected-status", "apptokens-missing-token",
                      "developer-invalid-header", "developer-invalid-response",
                      "developer-missing-result-code", "developer-rejected-response"}), None)
    if protocol is not None:
        result += " local=" + protocol.safe_reason
    from .update import REASONS as update_reasons
    metadata = next((vars(e).get('update_reason') for e in reversed(chain)
                     if type(e) is BoundaryError and vars(e).get('update_reason') in update_reasons), None)
    if metadata is not None:
        result += ' metadata=' + metadata
        if metadata == 'team-mismatch':
            from .update import team_diagnostic
            team_error = next((e for e in reversed(chain) if type(e) is BoundaryError
                               and vars(e).get('update_reason') == metadata), None)
            if team_error is not None:
                result += team_diagnostic(team_error)
    if stage == "local-signing":
        # Always name the failing class here (fixed names only, else "unlisted"),
        # plus one fixed reason code and which bundle was being handled.
        local_class = next((type(e).__name__ for e in reversed(chain)
                            if type(e).__name__ in LOCAL_CLASSES | SIGNING_CLASSES), "unlisted")
        result += " local_class=" + local_class + " reason=" + signing_reason(chain)
        bundle = next((vars(e).get("_mirsa_signing_bundle") for e in reversed(chain)
                       if _valid_signing_bundle(vars(e).get("_mirsa_signing_bundle"))), None)
        if bundle is not None:
            result += " bundle=%d/%d role=%s" % bundle
    elif substage:
        # Fixed built-in/library class names only, never exception messages or
        # arbitrary class/module names from upstream or response data.
        local_class = next((type(e).__name__ for e in reversed(chain)
                            if type(e).__name__ in LOCAL_CLASSES), None)
        if local_class:
            result += " local_class=" + local_class
    if status is not None:
        result += " HTTP=" + str(status)
    transport = next((e for e in reversed(chain) if isinstance(e, (ssl.SSLError,
                     TimeoutError, socket.gaierror, ConnectionError, URLError))), None)
    if status is None and transport is not None:
        result += " HTTP=unavailable"
        if isinstance(transport, ssl.SSLCertVerificationError):
            result += " transport=tls-certificate-verification"
            code = getattr(transport, "verify_code", None)
            if type(code) is int and 0 <= code <= 999:
                result += " verify_code=" + str(code)
        elif isinstance(transport, ssl.SSLError):
            result += " transport=tls-handshake"
        elif isinstance(transport, TimeoutError):
            result += " transport=timeout"
        elif isinstance(transport, socket.gaierror):
            result += " transport=dns"
        elif isinstance(transport, ConnectionError):
            result += " transport=connection"
        else:
            result += " transport=url-transport"
    if detail is not None:
        result += " endpoint=" + detail._mirsa_endpoint
    return result


def tls_context(host):
    context = ssl.create_default_context()
    if host == "gsa.apple.com":
        # Apple uses its own non-WebPKI root here, absent from Linux CA bundles.
        # Official Apple PKI root, pinned by vendor-pins.json. Never learn trust
        # from a server's presented chain or disable hostname/cert verification.
        context.load_verify_locations(cafile=str(Path(__file__).with_name("apple-root-ca.pem")))
    return context


DEV_HOSTS = frozenset({"developerservices2.apple.com"})


def require_https(url, hosts):
    try:
        u = urlsplit(url)
        port = u.port
    except (TypeError, ValueError):
        raise BoundaryError("Malformed HTTPS endpoint") from None
    if (u.scheme != "https" or u.hostname not in hosts or u.username is not None or u.password is not None
            or port not in (None, 443) or u.fragment or any(c in url for c in "\r\n\t")):
        raise BoundaryError("Untrusted HTTPS endpoint")
    return url


class RestrictedRedirect(HTTPRedirectHandler):
    def __init__(self, hosts, allow=False):
        self.hosts, self.allow = hosts, allow

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        require_https(newurl, self.hosts)
        if not self.allow or req.data or req.get_method() != "GET":
            raise BoundaryError("Authenticated or unexpected redirect refused")
        # Construct a NEW request. Never forward cookies or tokens.
        return Request(newurl, headers={"User-Agent": "Mirsa-aShell-source/0.1"})


class ResponseBytes(bytes):
    pass

REQUEST_BUDGET = 60.0

_TRANSPORT_TIMEOUT = ContextVar("attestation_transport_timeout", default=None)


def request_timeout():
    """Default consumers stay at 30s; only the pre-login scope uses 45s."""
    configured = _TRANSPORT_TIMEOUT.get()
    return 30.0 if configured is None else configured


def transport_remaining():
    budget = remaining()
    configured = _TRANSPORT_TIMEOUT.get()
    return budget if configured is None else min(budget, configured)


@contextmanager
def attestation_transport(timeout=45.0, total=120.0):
    """Synchronous, context-local pre-credential budget. No worker or retry.

    Native DNS cannot be interrupted; deadline is checked before sending after
    DNS returns. Never use this scope around credential entry or account auth.
    """
    if not 0 < timeout <= 45 or not 0 < total <= 120:
        raise ValueError("Invalid attestation transport budget")
    token = _TRANSPORT_TIMEOUT.set(float(timeout))
    try:
        with request_deadline(float(total)):
            yield
    finally:
        _TRANSPORT_TIMEOUT.reset(token)


_DEADLINE = ContextVar("request_deadline", default=None)

def remaining():
    end = _DEADLINE.get()
    budget = REQUEST_BUDGET if end is None else end - time.monotonic()
    if budget <= 0:
        raise TimeoutError("Request total budget exceeded")
    return budget

@contextmanager
def request_deadline(seconds):
    """Synchronous socket budget. No signal timers, workers or retries.
    Native DNS is not interruptible here; check immediately after it returns,
    before connecting/sending. TLS and each socket I/O use remaining budget.
    """
    outer = _DEADLINE.get()
    end = time.monotonic() + seconds
    token = _DEADLINE.set(min(outer, end) if outer is not None else end)
    try:
        yield
        remaining()
    finally:
        _DEADLINE.reset(token)

class _DeadlineReader(io.RawIOBase):
    def __init__(self, sock):
        self.sock = sock
        self.stream = sock.makefile("rb", buffering=0)
    def close(self):
        try:
            self.stream.close()
        finally:
            super().close()
    def readable(self):
        return True
    def readinto(self, buffer):
        self.sock.settimeout(transport_remaining())
        count = self.stream.readinto(buffer)
        remaining()
        return count

class _DeadlineSocket:
    def __init__(self, sock):
        self.sock = sock
    def __getattr__(self, name):
        return getattr(self.sock, name)
    def sendall(self, data, *args):
        self.sock.settimeout(transport_remaining())
        self.sock.sendall(data, *args)
        remaining()
    def makefile(self, mode, buffering=None):
        if mode != "rb":
            raise BoundaryError("Unexpected HTTP socket stream")
        return io.BufferedReader(_DeadlineReader(self.sock))

class _DeadlineHTTPSConnection(http.client.HTTPSConnection):
    def connect(self):
        # Do not retry another address after any failure. Native DNS may exceed
        # the budget but cannot leave a live mutation worker behind.
        def connect_once(address, timeout=None, source_address=None):
            host, port = address
            addresses = socket.getaddrinfo(host, port, 0, socket.SOCK_STREAM)
            remaining()
            if not addresses:
                raise OSError("No address")
            # Nothing is sent before a connection exists, so trying the next
            # resolved address (e.g. IPv4 after an unroutable IPv6 address on
            # iSH Wi-Fi) is not a request retry. Each try uses the remaining
            # budget; the shared deadline still bounds the whole sequence.
            last = None
            for af, kind, proto, _, target in addresses[:8]:
                remaining()
                sock = socket.socket(af, kind, proto)
                try:
                    sock.settimeout(transport_remaining())
                    if source_address:
                        sock.bind(source_address)
                    sock.connect(target)
                    sock.settimeout(transport_remaining())
                    return sock
                except (TimeoutError, socket.timeout):
                    sock.close()
                    raise
                except OSError as exc:
                    sock.close()
                    last = exc
                except BaseException:
                    sock.close()
                    raise
            raise last
        self._create_connection = connect_once
        try:
            super().connect()
            remaining()
            self.sock = _DeadlineSocket(self.sock)
        except BaseException:
            self.close()
            raise

class _DeadlineHTTPSHandler(HTTPSHandler):
    def https_open(self, req):
        return self.do_open(_DeadlineHTTPSConnection, req, context=self._context)


def request(url, *, hosts, data=None, headers=None, maximum=4 * 1024 * 1024, method=None):
    require_https(url, hosts)
    # The public catalog blocks Python-urllib's default UA with HTTP 403.
    # Do not override Apple's client-supplied User-Agent or retry failures.
    request_headers = {"User-Agent": PUBLIC_USER_AGENT}
    request_headers.update(headers or {})
    req = Request(url, data=data, headers=request_headers, method=method)
    if _STAGE.get() == "developer-provisioning":
        operation = _SUBSTAGE.get()
        if operation in SUBSTAGES:
            print("Signing request " + operation + " (socket budget 60s; native DNS may take longer).", flush=True)
    try:
        op = build_opener(_DeadlineHTTPSHandler(context=tls_context(urlsplit(url).hostname)), RestrictedRedirect(hosts))
        with request_deadline(REQUEST_BUDGET if _TRANSPORT_TIMEOUT.get() is None else request_timeout()):
            try:
                response = op.open(req, timeout=request_timeout())
            except HTTPError as error:
                try:
                    error_body = error.read(min(maximum, 65536) + 1)
                finally:
                    error.close()
                # Reconstruct because tempfile caches bound methods on 3.12.
                raise HTTPError(error.url, error.code, error.msg, error.headers,
                                io.BytesIO(error_body)) from None
            with response as r:
                blob = ResponseBytes(r.read(maximum + 1))
                blob.http_status = getattr(r, "status", None)
                # Preserve only encoding metadata. Decoding is developer-only;
                # working SRP/2FA/app-token/public response bytes stay unchanged.
                response_headers = getattr(r, "headers", None)
                if response_headers is None:
                    blob.content_encoding = ""
                elif hasattr(response_headers, "get_all"):
                    blob.content_encoding = ",".join(response_headers.get_all("Content-Encoding", []))
                else:
                    blob.content_encoding = response_headers.get("Content-Encoding", "")
    except Exception as exc:
        exc._mirsa_stage = _STAGE.get()
        exc._mirsa_endpoint = safe_endpoint(url)
        if isinstance(exc, HTTPError):
            exc._mirsa_http_status = exc.code
        raise
    if len(blob) > maximum:
        raise BoundaryError("Response exceeds size limit")
    return blob


def public_json(url):
    # Only these two trust roots. Fetching a list does not contact listed servers.
    if url not in {FEED_URL, SERVERS_URL}:
        raise BoundaryError("Unapproved public catalog")
    return json.loads(request(url, hosts={urlsplit(url).hostname}))
