"""Original loopback-only preparation API. No Apple auth or fake install."""
import hmac
import json
import mimetypes
import pkgutil
import secrets
import sys
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import urlsplit, unquote
from . import __version__
from .errors import BoundaryError
from .net import FEED_URL, public_json
from .source import select, download
from .archive import inspect_ipa
from .runtime import BLOCKERS

CAPABILITIES = {"apps": [{"id": "mirsa", "name": "Mirsa", "available": True}],
    "channels": {"stable": True, "nightly": False},
    "steps": {"pairing": True, "device": True, "apple": False, "download": True,
              "sign": False, "install": True, "refresh": False},
    "pip": False, "automatic_handoff": False}
# pairing/device/install modules are implemented and unit-tested (Part 1),
# but the wizard POST endpoints are not wired yet and nothing is
# device-verified. apple/sign/refresh/handoff stay unimplemented.
UNIMPLEMENTED = {"pairing", "device", "apple", "sign", "install", "refresh", "handoff"}
MESSAGE = "Device layer ready (pairing, tunnel, AFC, install) — not device-tested. Apple account and signing are not implemented."
MESSAGE_AR = "طبقة الجهاز جاهزة (اقتران، نفق، رفع، تثبيت) — بس مو مجرّبة على جهاز حقيقي بعد. تسجيل دخول آبل والتوقيع مو منفّذين بعد."


WEB_ASSETS = ("index.html", "wizard.css", "api.js", "wizard.js")


def _html_escape(text):
    return (str(text).replace("&", "&amp;").replace("<", "&lt;")
            .replace(">", "&gt;").replace('"', "&quot;"))


def read_build_info():
    """Build identity install.sh recorded (head + payload hash), if any.

    install.sh writes $HOME/.mirsa-installer/BUILD after a successful
    install (head=<payload commit>, payload=<payload sha256>), so the
    running wizard can show exactly which build it is.
    """
    info = {}
    try:
        build_path = Path.home() / ".mirsa-installer" / "BUILD"
        for line in build_path.read_text().splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                info[k.strip()] = v.strip()
    except Exception:
        pass
    return info


def read_web_asset(name, searched=None):
    """Read a wizard web asset, siboot-style: from the loaded package first.

    Primary: pkgutil.get_data("mirsa_ashell", "web/" + name). This reads
    the file through the package's own loader, so it works whether the
    package lives in an extracted directory or inside the payload zip,
    and no filesystem path has to be guessed (the iOS home can pass
    through symlinks that resolve differently per lookup). Fallback: the
    filesystem web/ dir next to the package. `searched` (a list) is
    filled with every location tried, for the diagnostic error page.
    Returns (bytes, source-description) or (None, None).
    """
    if searched is not None:
        searched.append("package mirsa_ashell, resource web/" + name)
    try:
        data = pkgutil.get_data("mirsa_ashell", "web/" + name)
    except Exception:
        data = None
    if data is not None:
        return data, "package mirsa_ashell, resource web/" + name
    for candidate in (Path(__file__).parent / "web",
                      Path(sys.path[0]) / "mirsa_ashell" / "web" if sys.path and sys.path[0] else None,
                      Path(__file__).parent.parent / "web"):
        if candidate is None:
            continue
        if searched is not None:
            searched.append(str(candidate / name))
        try:
            p = candidate / name
            if p.is_file() and not p.is_symlink():
                return p.read_bytes(), str(p)
        except Exception:
            continue
    return None, None


def resolve_web_dir(web_directory=None):
    """Filesystem web/ dir, for doctor() and the fallback path.

    Prefers the web/ dir inside the loaded mirsa_ashell package; falls
    back to the old sibling web/ dir. Returns the first that holds
    index.html, else the package one (resolved).
    """
    candidates = []
    if web_directory:
        candidates.append(Path(web_directory))
    candidates.append(Path(__file__).parent / "web")
    if sys.path and sys.path[0]:
        candidates.append(Path(sys.path[0]) / "mirsa_ashell" / "web")
    candidates.append(Path(__file__).parent.parent / "web")
    for candidate in candidates:
        try:
            resolved = candidate.resolve()
        except Exception:
            continue
        if resolved.is_dir() and (resolved / "index.html").is_file():
            return resolved
    return (Path(__file__).parent / "web").resolve()


class Session:
    def __init__(self, private_directory, web_directory=None):
        self.token = secrets.token_urlsafe(32)
        self.started = time.monotonic()
        self.directory = Path(private_directory)
        self.web = resolve_web_dir(web_directory)
        self.events = deque(maxlen=100)
        self.downloaded = None
        self.download_info = None
        self.record("session_started")

    def record(self, code):
        if code not in {"session_started", "download_verified", "download_refused", "stage_unavailable"}:
            raise BoundaryError("Diagnostic event not allowlisted")
        self.events.append({"code": code, "time": int(time.monotonic() - self.started)})

    def state(self):
        steps = {k: "todo" for k in ("pairing", "device", "apple", "download", "sign", "install")}
        if self.downloaded:
            steps["download"] = "done"
        return {"ok": True, "version": __version__, "build": read_build_info(),
                "lang": "ar", "stage": "blocked",
                "message": MESSAGE, "message_ar": MESSAGE_AR,
                "capabilities": CAPABILITIES, "steps": steps, "blockers": BLOCKERS,
                "device_verified": False, "download": self.download_info}


def make_server(session, port=0):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.0"
        server_version = "MirsaLocal"
        sys_version = ""

        def setup(self):
            super().setup()
            self.connection.settimeout(15)

        def log_message(self, *_args):
            pass  # Never log path, auth, token, pairing code, IP or request body.

        def send_security_headers(self):
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")

        def respond(self, status, value, content_type="application/json; charset=utf-8"):
            blob = json.dumps(value, ensure_ascii=False).encode() if isinstance(value, dict) else value
            self.send_response(status)
            self.send_security_headers()
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(blob)))
            self.end_headers()
            self.wfile.write(blob)

        def error(self, status, code, message="Request refused", message_ar="الطلب مرفوض"):
            self.respond(status, {"ok": False, "error": {"code": code, "message": message, "message_ar": message_ar}})

        def _loopback_hosts(self):
            # siboot-style: the loopback, by either name. a-Shell's navigator
            # may open the page as localhost instead of 127.0.0.1 (or the
            # reverse), and a strict single-name check refuses it.
            port = str(self.server.server_port)
            return ("127.0.0.1:" + port, "localhost:" + port)

        def _refuse(self, status, code, reason):
            # Every refused request, printed to the terminal with the reason,
            # Host, Origin and path, so a refusal on the device is
            # diagnosable at a glance. Never prints auth headers, tokens
            # or bodies.
            host = self.headers.get("Host", "")
            origin = self.headers.get("Origin", "")
            print("[refused] %s host=%s origin=%s path=%s" % (reason, host, origin, self.path))
            self.error(status, code)

        def authorize(self, post=False):
            # Full protection, /api/ only. Static assets use the loopback
            # check alone (see do_GET).
            hosts = self._loopback_hosts()
            # WKWebView (a-Shell navigator) sends Origin: null, or no Origin
            # at all. Accept empty/null/loopback and rely on the Bearer
            # token + loopback Host for protection.
            origin_ok = tuple(["http://" + h for h in hosts] + [None, "", "null"])
            if len(self.headers.get_all("Host", [])) != 1 or self.headers.get("Host") not in hosts:
                self._refuse(403, "host_rejected", "host_rejected")
                return False
            if self.headers.get("Origin") not in origin_ok:
                self._refuse(403, "origin_rejected", "origin_rejected")
                return False
            if time.monotonic() - session.started > 1800:
                self._refuse(401, "session_expired", "session_expired")
                return False
            if self.path.startswith("/api/"):
                auth = self.headers.get("Authorization", "")
                if len(self.headers.get_all("Authorization", [])) != 1 or not hmac.compare_digest(auth.encode("utf-8"), ("Bearer " + session.token).encode("ascii")):
                    self._refuse(401, "unauthorized", "unauthorized")
                    return False
            return True

        def do_GET(self):
            # Static page and assets: loopback Host only, no token, no
            # Origin, no query/fragment rejection (the navigator may add
            # one). Strict protection lives on /api/ only, like siboot.
            # The fragment (#token=...) never reaches the server.
            path = self.path.split("?", 1)[0].split("#", 1)[0]
            # The navigator may percent-encode '#' as %23, turning the
            # fragment into a path (/%23token=...). Treat it as the home
            # page; the token is read by the page script from the URL.
            if path.startswith("/%23") or path.startswith("/#"):
                path = "/"
            routes = {"/api/state": session.state,
                      "/api/capabilities": lambda: {"ok": True, "capabilities": CAPABILITIES},
                      "/api/logs": lambda: {"ok": True, "events": list(session.events)},
                      "/api/progress": lambda: {"ok": True, "step": None, "progress": None, "message": MESSAGE, "message_ar": MESSAGE_AR},
                      "/api/pairing-code": lambda: {"ok": True, "available": False, "code": None}}
            if path.startswith("/api/"):
                if not self.authorize():
                    return
                if path in routes:
                    self.respond(200, routes[path]())
                    return
                self._refuse(404, "not_found", "api_not_found")
                return
            # Static assets: loopback only.
            if len(self.headers.get_all("Host", [])) != 1 or self.headers.get("Host") not in self._loopback_hosts():
                self._refuse(403, "host_rejected", "host_rejected")
                return
            # Serve a fixed asset allowlist only. No Documents/state downloads.
            # The file is read from the loaded package (siboot-style), so no
            # filesystem path has to be guessed on the device.
            asset = {"/": "index.html", "/index.html": "index.html", "/wizard.css": "wizard.css",
                     "/api.js": "api.js", "/wizard.js": "wizard.js"}.get(path)
            if not asset:
                self._refuse(404, "not_found", "asset_not_found")
                return
            searched = []
            data, source = read_web_asset(asset, searched)
            if data is None:
                # Show the failure as a readable page (with the searched
                # locations), not a truncated JSON line in the navigator.
                lines = "".join("<li>%s</li>" % _html_escape(s) for s in searched)
                page = ("<!doctype html><html lang=\"ar\" dir=\"rtl\"><head><meta charset=\"utf-8\">"
                        "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
                        "<title>Mirsa — page missing</title></head><body style=\"font:17px -apple-system,system-ui,sans-serif;margin:0;padding:32px 20px\">"
                        "<h1>صفحة الواجهة مو موجودة</h1>"
                        "<p>Wizard page not found. Run <b>mirsa doctor</b> in a-Shell and reinstall the package.</p>"
                        "<p>دوّرت هون:</p><ul>" + lines + "</ul>"
                        "<p>Package: mirsa_ashell, resource: web/" + _html_escape(asset) + "</p>"
                        "</body></html>")
                self.respond(404, page.encode("utf-8"), "text/html; charset=utf-8")
                return
            self.respond(200, data, mimetypes.guess_type(asset)[0] or "application/octet-stream")

        def do_POST(self):
            if not self.path.startswith("/api/"):
                self._refuse(404, "not_found", "api_not_found")
                return
            if not self.authorize(post=True):
                return
            action = self.path.removeprefix("/api/")
            if action in UNIMPLEMENTED:
                session.record("stage_unavailable")
                # Body not parsed/consumed, connection closes. Never ask for secrets.
                self.error(501, "not_implemented", MESSAGE, MESSAGE_AR)
                return
            if action != "download":
                self.error(404, "not_found")
                return
            if self.headers.get("Transfer-Encoding") or len(self.headers.get_all("Content-Length", [])) != 1:
                self.error(400, "invalid_body_length")
                return
            if self.headers.get_content_type() != "application/json":
                self.error(415, "json_required")
                return
            try:
                length = int(self.headers.get("Content-Length", "-1"))
                if not 0 <= length <= 16384:
                    self.error(413, "body_too_large")
                    return
                body = json.loads(self.rfile.read(length))
                if body != {"app": "mirsa", "channel": "stable"}:
                    raise BoundaryError("Only stable Mirsa is supported")
                release = select(public_json(FEED_URL))
                path = download(release, session.directory)
                try:
                    inspect_ipa(path, release.bundle, download_only=True)
                except BaseException:
                    path.unlink(missing_ok=True)
                    raise
                if session.downloaded:
                    session.downloaded.unlink(missing_ok=True)
                session.downloaded = path
                session.download_info = {"bundle": release.bundle, "version": release.version, "sha256": release.sha256}
                session.record("download_verified")
                self.respond(200, {"ok": True, "verified_download": True, **session.download_info})
            except (ValueError, TypeError, KeyError, BoundaryError):
                session.record("download_refused")
                self.error(400, "download_refused", "Catalog, digest, identity or archive rejected", "المصدر أو بصمة الملف أو هوية التطبيق مو مطابقة")
            except Exception:
                session.record("download_refused")
                self.error(502, "download_failed", "Public download failed", "فشل تنزيل الملف العام")

    server = HTTPServer(("127.0.0.1", port), Handler)
    return server
