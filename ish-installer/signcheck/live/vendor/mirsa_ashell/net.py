"""HTTPS only. Redirects never carry authentication to another authority."""
import json
import re
from contextlib import contextmanager
from contextvars import ContextVar
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener, HTTPSHandler
from .errors import BoundaryError

FEED_URL = "https://mirsa-app.github.io/apps.json"
SERVERS_URL = "https://servers.sidestore.io/servers.json"
ASSET_HOSTS = {"github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"}
PUBLIC_USER_AGENT = "Mirsa-iSH-signcheck/0.2"
_STAGE = ContextVar("signcheck_stage", default="startup")
STAGES = frozenset({"startup", "device-connection", "anisette-catalog", "anisette-client-info",
    "anisette-provisioning", "apple-service-lookup", "anisette-headers", "credentials-prompt",
    "apple-account-auth", "apple-account-token", "developer-provisioning", "local-signing",
    "device-install"})
SAFE_PATHS = frozenset({"/servers.json", "/v3/client_info", "/v3/get_headers",
    "/v3/provisioning_session", "/grandslam/GsService2/lookup",
    "/grandslam/GsService2", "/grandslam/GsService2/", "/auth",
    "/auth/verify/trusteddevice", "/auth/verify/trusteddevice/securitycode",
    "/auth/verify/phone", "/auth/verify/phone/securitycode",
    "/grandslam/MidService/startMachineProvisioning",
    "/grandslam/MidService/finishMachineProvisioning"})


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
        if not hasattr(exc, "_mirsa_stage"):
            exc._mirsa_stage = name
        raise
    finally:
        _STAGE.reset(token)


def error_summary(exc):
    # Only internally captured scalar fields. Never str(exc), body or headers.
    chain, seen = [], set()
    while exc is not None and id(exc) not in seen:
        seen.add(id(exc)); chain.append(exc)
        exc = exc.__cause__ or exc.__context__
    stage = next((getattr(e, "_mirsa_stage") for e in reversed(chain)
                  if getattr(e, "_mirsa_stage", None) in STAGES), "startup")
    detail = next((e for e in reversed(chain) if hasattr(e, "_mirsa_endpoint")), None)
    result = "stage=" + stage
    if detail is not None:
        status = getattr(detail, "_mirsa_http_status", None)
        if isinstance(status, int) and 100 <= status <= 599:
            result += " HTTP=" + str(status)
        result += " endpoint=" + detail._mirsa_endpoint
    return result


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


def request(url, *, hosts, data=None, headers=None, maximum=4 * 1024 * 1024):
    require_https(url, hosts)
    op = build_opener(HTTPSHandler(), RestrictedRedirect(hosts))
    # The public catalog blocks Python-urllib's default UA with HTTP 403.
    # Do not override Apple's client-supplied User-Agent or retry failures.
    request_headers = {"User-Agent": PUBLIC_USER_AGENT}
    request_headers.update(headers or {})
    req = Request(url, data=data, headers=request_headers)
    try:
        with op.open(req, timeout=30) as r:
            blob = r.read(maximum + 1)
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
