"""HTTPS only. Redirects never carry authentication to another authority."""
import json
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener, HTTPSHandler
from .errors import BoundaryError

FEED_URL = "https://mirsa-app.github.io/apps.json"
SERVERS_URL = "https://servers.sidestore.io/servers.json"
ASSET_HOSTS = {"github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"}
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
    req = Request(url, data=data, headers=headers or {})
    with op.open(req, timeout=30) as r:
        blob = r.read(maximum + 1)
    if len(blob) > maximum:
        raise BoundaryError("Response exceeds size limit")
    return blob


def public_json(url):
    # Only these two trust roots. Fetching a list does not contact listed servers.
    if url not in {FEED_URL, SERVERS_URL}:
        raise BoundaryError("Unapproved public catalog")
    return json.loads(request(url, hosts={urlsplit(url).hostname}))
