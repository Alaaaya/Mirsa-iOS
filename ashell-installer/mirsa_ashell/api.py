"""Loopback-only installer API for Mirsa: Apple ID login (SRP + anisette v3 + 2FA), free-team provisioning, pure-Python signing and Setup install, driven from the wizard page."""
import hmac
import json
import mimetypes
import pkgutil
import re
import secrets
import sys
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit, unquote
from . import __version__
from .errors import BoundaryError
from .net import FEED_URL, public_json
from .source import select, download
from .archive import inspect_ipa
from .runtime import BLOCKERS

# The wizard session (token + port) survives the process being killed by
# iOS in the background: it is written to disk, and a later `mirsa` run
# restores the SAME token and port, so the page (which kept the token in
# storage) reconnects to the same address. The token is loopback-only and
# expires 24h after creation; re-running mirsa after that starts fresh.
SESSION_TTL_SECONDS = 86400
_TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{40,80}$")


def _session_file():
    return Path.home() / ".mirsa-installer" / "session.json"


def _load_persisted_session():
    """Return (token, port, created) from disk, or None if absent/expired."""
    try:
        value = json.loads(_session_file().read_text())
        if not isinstance(value, dict):
            return None
        token = value.get("token", "")
        created = value.get("created", 0)
        port = value.get("port", 0)
        if not _TOKEN_RE.match(token):
            return None
        if not isinstance(created, (int, float)) or time.time() - created > SESSION_TTL_SECONDS:
            return None
        if not isinstance(port, int) or not 0 <= port <= 65535:
            port = 0
        return token, port, created
    except Exception:
        return None


def _save_persisted_session(token, port, created):
    try:
        path = _session_file()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"token": token, "port": port, "created": created}))
    except Exception:
        pass

CAPABILITIES = {"apps": [{"id": "mirsa", "name": "Mirsa", "available": True}],
    "channels": {"stable": True, "nightly": False},
    "steps": {"pairing": True, "device": True, "apple": True, "download": True,
              "sign": True, "install": True, "refresh": False},
    "pip": False, "automatic_handoff": True}
# pairing/device/install modules are implemented and unit-tested (Part 1),
# apple (Part 2: SRP + anisette v3 + 2FA), provision (Part 3), sign
# (Part 4: pure-Python signer) and install (Part 5: Setup handoff) are
# implemented and unit-tested, but NOT yet verified on a real device with
# a real Apple ID. The wizard drives them all (Part 6); pairing itself
# still happens via `mirsa pair` (interactive PIN); refresh stays
# unimplemented.
UNIMPLEMENTED = {"pairing", "refresh", "handoff"}
MESSAGE = "Device layer ready (pairing, tunnel, AFC, install) — not device-tested. Apple login, provisioning, signing and Setup install are implemented — not device-tested."
MESSAGE_AR = "طبقة الجهاز جاهزة (اقتران، نفق، رفع، تثبيت) — بس مو مجرّبة على جهاز حقيقي بعد. تسجيل دخول آبل والتجهيز والتوقيع وتثبيت Setup منفّذين — بس مو مجرّبين على جهاز حقيقي بعد."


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


# ProductType (lockdown) -> marketing name. Unknown types fall back to
# the device name lockdown reports, then to the raw ProductType.
PRODUCT_MODELS = {
    "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12",
    "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
    "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
    "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
    "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
    "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
    "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
    "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
    "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
    "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus",
    "iPhone17,5": "iPhone 16e",
}


def _device_info(udid, values):
    """Device identity for the wizard status card, from lockdown values.

    `values` maps lockdown GetValue keys (DeviceName, ProductType,
    ProductVersion) to their values; missing keys fall back gracefully
    so the card never blocks on one unreadable value.
    """
    product_type = values.get("ProductType") or ""
    name = values.get("DeviceName") or ""
    model = PRODUCT_MODELS.get(product_type) or name or product_type or "iPhone"
    return {"udid": udid, "name": name, "model": model,
            "product_type": product_type,
            "ios_version": values.get("ProductVersion") or ""}


class Session:
    def __init__(self, private_directory, web_directory=None):
        restored = _load_persisted_session()
        if restored is not None:
            self.token, self.port, self.created = restored
            self.restored = True
        else:
            self.token = secrets.token_urlsafe(32)
            self.port = 0
            self.created = time.time()
            self.restored = False
            _save_persisted_session(self.token, 0, self.created)
        self.started = time.monotonic()
        self.directory = Path(private_directory)
        self.web = resolve_web_dir(web_directory)
        self.events = deque(maxlen=100)
        self.downloaded = None
        self.download_info = None
        # Download runs in a background thread (see do_POST): the page
        # polls /api/state for the status, so a long download survives
        # the page being suspended and resumed.
        self.download_status = "idle"
        self.download_error = None
        self._download_thread = None
        # Apple ID login (Part 2): the account and its current state live
        # in RAM only, for this wizard session. The password is held only
        # until the login completes (2FA re-login) or aborts, then dropped.
        self.apple_account = None
        self.apple_state = None
        self.apple_password = None
        # Provisioning (Part 3): the result (cert + key + profiles) lives
        # in RAM only, for this wizard session, until Part 4/5 use it.
        self.provision_result = None
        self.provision_certs = None
        # Sign (Part 6): runs in a background thread; the page polls
        # /api/state for sign_status. The password arrives in the sign
        # POST body (loopback-only, token-protected) because the login
        # password was dropped when the login completed. The signed IPA
        # (handoff embedded) lives under the private directory until the
        # Install step uploads it, then it is deleted.
        self.sign_status = "idle"
        self.sign_error = None
        self.sign_result = None
        self.signed_ipa = None
        self._sign_thread = None
        # Provisioning (Part 3): the UDID the profiles were built for,
        # and the device UDID fetched from the paired device.
        self.provision_udid = None
        self.device_udid = None
        # One-button install: the working device address, remembered
        # from the auto-pair (saved port / mDNS) or the advanced panel,
        # so the Install step needs no host/port from the page.
        self.device_host = None
        self.device_port = None
        # Device identity (Part 7): lockdown values fetched with the
        # UDID, for the wizard status card (model + real iOS version).
        self.device_info = None
        # Install (Part 5): runs in a background thread; the page polls
        # /api/state for install_status. It installs the signed IPA
        # produced by the Sign step (the handoff is already embedded).
        self.install_status = "idle"
        self.install_error = None
        self.install_result = None
        self._install_thread = None
        self.record("session_started")

    def save(self, port=None):
        if port is not None:
            self.port = port
        _save_persisted_session(self.token, self.port, self.created)

    def record(self, code):
        if code not in {"session_started", "download_verified", "download_refused", "stage_unavailable"}:
            raise BoundaryError("Diagnostic event not allowlisted")
        self.events.append({"code": code, "time": int(time.monotonic() - self.started)})

    def _display_stages(self):
        """The six wizard stages for the progress card, in run order.

        Each stage is done, the first unfinished one is active, the
        rest are todo. Setup rides with the install (the handoff is
        embedded in the signed IPA), so it completes when the install
        does. Returns (stages, current_index, percent_done).
        """
        done = {
            "download": self.downloaded is not None,
            "apple": self.apple_state is not None and self.apple_state.kind == "logged_in",
            "provision": self.provision_result is not None,
            "sign": self.sign_status == "done",
            "install": self.install_status == "done",
            "setup": self.install_status == "done",
        }
        keys = ("download", "apple", "provision", "sign", "install", "setup")
        stages = [{"key": key, "status": "done" if done[key] else "todo"} for key in keys]
        current = next((i for i, s in enumerate(stages) if s["status"] == "todo"), len(keys))
        if current < len(keys):
            stages[current]["status"] = "active"
        done_count = sum(1 for s in stages if s["status"] == "done")
        return stages, current, round(done_count * 100 / len(keys))

    def state(self):
        steps = {k: "todo" for k in ("pairing", "device", "apple", "download", "sign", "install")}
        if (self.directory / "pairing.plist").is_file():
            steps["pairing"] = "done"
        if self.device_udid:
            steps["device"] = "done"
        if self.apple_state is not None and self.apple_state.kind == "logged_in":
            steps["apple"] = "done"
        if self.downloaded:
            steps["download"] = "done"
        if self.sign_status == "done":
            steps["sign"] = "done"
        if self.install_status == "done":
            steps["install"] = "done"
        stages, stage_index, progress_pct = self._display_stages()
        tunnel = "connected" if self.device_udid else "disconnected"
        # The RPPairing tunnel only runs through LocalDevVPN on the
        # device: a live tunnel means the VPN is up. There is no API
        # to query the iOS VPN switch directly from a-Shell.
        vpn = "running" if tunnel == "connected" else "stopped"
        return {"ok": True, "version": __version__, "build": read_build_info(),
                "lang": "ar", "stage": "blocked",
                "message": MESSAGE, "message_ar": MESSAGE_AR,
                "capabilities": CAPABILITIES, "steps": steps, "blockers": BLOCKERS,
                "device_verified": False, "device_udid": self.device_udid,
                "device_info": self.device_info, "tunnel": tunnel, "vpn": vpn,
                "device_host": self.device_host, "device_port": self.device_port,
                "stages": stages, "stage_index": stage_index, "progress_pct": progress_pct,
                "apple": _apple_state_json(self.apple_state) if self.apple_state is not None else {"kind": "idle"},
                "provision": _provision_summary(self.provision_result) if self.provision_result is not None else None,
                "provision_certs": self.provision_certs,
                "provision_udid": self.provision_udid,
                "download": self.download_info,
                "download_status": self.download_status,
                "download_error": self.download_error,
                "sign_status": self.sign_status,
                "sign_error": self.sign_error,
                "sign_result": self.sign_result,
                "install_status": self.install_status,
                "install_error": self.install_error,
                "install_result": self.install_result}

    def _run_download(self):
        """Background download worker: select, fetch, verify. Runs off the
        HTTP thread so /api/state stays responsive while it works."""
        try:
            release = select(public_json(FEED_URL))
            path = download(release, self.directory)
            try:
                inspect_ipa(path, release.bundle, download_only=True)
            except BaseException:
                path.unlink(missing_ok=True)
                raise
            if self.downloaded:
                self.downloaded.unlink(missing_ok=True)
            self.downloaded = path
            self.download_info = {"bundle": release.bundle, "version": release.version,
                                  "sha256": release.sha256}
            self.download_status = "done"
            self.download_error = None
            self.record("download_verified")
        except Exception as exc:
            self.download_status = "failed"
            self.download_error = type(exc).__name__
            self.record("download_refused")


    def _run_sign(self, password):
        """Background sign worker (Part 6). Runs off the HTTP thread.

        Signs the downloaded Mirsa IPA with the handoff embedded and
        keeps the signed IPA under the private directory until the
        Install step uploads it. The password is cleared when the run
        ends, success or failure.
        """
        from .device import find_pairing_file
        from .installer import sign_mirsa_ipa
        from .pairing import RpPairingFile
        try:
            pairing_path = find_pairing_file(self.directory)
            if pairing_path is None:
                raise BoundaryError(
                    "No pairing file. Pair first: mirsa pair --pairing-file %s"
                    % (self.directory / "pairing.plist"))
            pairing_file = RpPairingFile.load(pairing_path)
            if self.apple_account is None or self.provision_result is None:
                raise BoundaryError("Apple login and provisioning are required first")
            if self.downloaded is None:
                raise BoundaryError("Download the Mirsa IPA first")
            if self.provision_udid is None:
                raise BoundaryError("Provisioning UDID is missing")
            signed = sign_mirsa_ipa(
                self.apple_account, password, self.provision_result,
                self.downloaded, self.directory,
                pairing_plist=pairing_file.to_bytes(),
                udid=self.provision_udid,
                secret_bundle_approved=True)
            self.signed_ipa = signed["signed_ipa"]
            self.sign_result = {"bundle_id": signed["bundle_id"] or "com.alaa.mirsa",
                                "warnings": signed["warnings"]}
            self.sign_status = "done"
            self.sign_error = None
        except Exception as exc:
            self.sign_status = "failed"
            self.sign_error = type(exc).__name__
        finally:
            password = None

    def _run_install(self, host, pairing_port):
        """Background install worker (Part 6). Runs off the HTTP thread.

        Pairs with the saved pairing file (no interactive PIN: a fresh
        pairing must be done first via `mirsa pair`), uploads the signed
        IPA produced by the Sign step and installs it, then deletes the
        signed IPA (it embeds the handoff secrets).
        """
        from .device import DeviceSession, find_pairing_file
        from .installer import install_signed_ipa
        from .pairing import RpPairingFile
        device_session = None
        try:
            pairing_path = find_pairing_file(self.directory)
            if pairing_path is None:
                raise BoundaryError(
                    "No pairing file. Pair first: mirsa pair --pairing-port <port> --pairing-file %s"
                    % (self.directory / "pairing.plist"))
            pairing_file = RpPairingFile.load(pairing_path)
            if self.signed_ipa is None or not Path(self.signed_ipa).is_file():
                raise BoundaryError("Sign the Mirsa IPA first")
            device_session = DeviceSession(host, pairing_port, pairing_file)
            device_session.pair(lambda: (_ for _ in ()).throw(
                BoundaryError("Pairing needs a PIN; pair first via mirsa pair")))
            device_session.open_services()
            result = install_signed_ipa(device_session, self.signed_ipa)
            result = dict(result)
            # Never report a null bundle id (the page used to render it
            # as the literal word "null" under the Install button).
            bundle_id = (self.sign_result or {}).get("bundle_id") or "com.alaa.mirsa"
            result["bundle_id"] = bundle_id
            self.install_result = {"bundle_id": result.get("bundle_id") or "com.alaa.mirsa",
                                   "status": result.get("Status") or ""}
            self.install_status = "done"
            self.install_error = None
        except Exception as exc:
            self.install_status = "failed"
            self.install_error = type(exc).__name__
        finally:
            # The run is over (success or failure): the Apple password
            # leaves RAM now. A fresh run logs in again.
            self.apple_password = None
            if self.signed_ipa is not None:
                Path(self.signed_ipa).unlink(missing_ok=True)
                self.signed_ipa = None
            if device_session is not None:
                device_session.close()


def _sign_action(session, body):
    """Start the Sign step: sign the downloaded Mirsa IPA with the handoff
    embedded. Body: {"approve": true} — the password comes from the
    login held in this session (the one-button run never asks for it
    twice); a password in the body still wins, for the headless path.
    approve is the explicit secret-in-IPA consent.
    """
    if not isinstance(body, dict):
        raise BoundaryError("Sign body must be a JSON object")
    password = body.get("password", "")
    if not isinstance(password, str):
        raise BoundaryError("Apple password required for signing")
    if not password:
        password = session.apple_password or ""
    if not password:
        raise BoundaryError("Apple password required for signing")
    if body.get("approve") is not True:
        raise BoundaryError("Handoff approval required")
    if session.sign_status == "signing":
        return {"ok": True, "sign_status": "signing"}
    session.sign_status = "signing"
    session.sign_error = None
    session.sign_result = None
    thread = threading.Thread(target=session._run_sign, args=(password,), daemon=True)
    session._sign_thread = thread
    thread.start()
    return {"ok": True, "sign_status": "signing"}


def _fetch_device(session, host, pairing_port, pairing_file, timeout=10.0):
    """Pair + open services + read identity from one device address.

    Returns (udid, info). Raises BoundaryError on any failure; the
    caller tries the next candidate. The session is closed either way.
    """
    from .device import DeviceSession
    device_session = DeviceSession(host, pairing_port, pairing_file, timeout=timeout)
    try:
        device_session.pair(lambda: (_ for _ in ()).throw(
            BoundaryError("Pairing needs a PIN; pair first via mirsa pair")))
        udid = device_session.open_services()
        # Real device identity for the status card (model + iOS
        # version). Each value is best-effort: one unreadable key must
        # not fail the UDID fetch.
        values = {}
        for key in ("DeviceName", "ProductType", "ProductVersion"):
            try:
                values[key] = device_session.device_value(key)
            except Exception:
                values[key] = None
        return udid, _device_info(udid, values)
    finally:
        device_session.close()


def _device_action(session, body):
    """Fetch the UDID from the paired device (Part 1), automatically.

    Body {} (or no host/port): the wizard's one-button path — the port
    is discovered, never typed. Candidates in order: the pairing port
    the advanced panel saved, the last working port (device.json), then
    the ports mDNS advertises right now. Body {"host", "pairing_port"}:
    the advanced-panel override (manual, as before). The pairing file
    is found wherever the user saved it (private dir, or the session
    dir the wizard's own instructions used to print). The working
    address is remembered for this session and for the next run.
    """
    from .device import (discover_pairing_ports, find_pairing_file,
                         load_saved_device, save_device)
    if not isinstance(body, dict):
        raise BoundaryError("Device body must be a JSON object")
    pairing_path = find_pairing_file(session.directory)
    if pairing_path is None:
        raise BoundaryError("No pairing file. Pair first: mirsa pair --pairing-file %s"
                            % (session.directory / "pairing.plist"))
    from .pairing import RpPairingFile
    pairing_file = RpPairingFile.load(pairing_path)
    host = body.get("host", "127.0.0.1")
    if not isinstance(host, str) or not host:
        raise BoundaryError("Device host required")
    pairing_port = body.get("pairing_port")
    manual = type(pairing_port) is int and 0 < pairing_port <= 65535
    if pairing_port is not None and not manual:
        raise BoundaryError("Device pairing port required")
    saved = load_saved_device(session.directory)
    if manual:
        candidates = [pairing_port]
        discovered = "manual"
    else:
        candidates = discover_pairing_ports(
            saved["pairing_port"] if saved and saved["host"] == host else None)
        discovered = "saved" if candidates and saved and candidates[0] == saved["pairing_port"] else "mdns"
    last_error = None
    for index, port in enumerate(candidates):
        try:
            udid, info = _fetch_device(session, host, port, pairing_file)
        except Exception as exc:
            last_error = exc
            continue
        session.device_udid = udid
        session.device_info = info
        session.device_host = host
        session.device_port = port
        save_device(session.directory, host, port, udid)
        return {"ok": True, "udid": udid, "device": info,
                "host": host, "pairing_port": port,
                "discovered": discovered if index == 0 else "mdns"}
    if last_error is not None and isinstance(last_error, BoundaryError):
        raise last_error
    raise BoundaryError("Device not reachable. Check LocalDevVPN and that the device is paired")


def _install_action(session, body):
    """Validate an install request and start the background worker.

    Body: {"approve": true} — host/pairing_port come from the
    auto-pair remembered in this session (the one-button run never
    types them); the advanced panel may still override them in the
    body. Installs the signed IPA produced by the Sign step (the
    handoff is already embedded in it); approve is the explicit
    secret-in-IPA consent, collected once on the main screen.
    """
    if not isinstance(body, dict):
        raise BoundaryError("Install body must be a JSON object")
    if body.get("approve") is not True:
        raise BoundaryError("Handoff approval required")
    host = body.get("host") or session.device_host or "127.0.0.1"
    if not isinstance(host, str) or not host:
        raise BoundaryError("Device host required")
    pairing_port = body.get("pairing_port")
    if pairing_port is None:
        pairing_port = session.device_port
    if type(pairing_port) is not int or not 0 < pairing_port <= 65535:
        raise BoundaryError("Device pairing port required")
    if session.sign_status != "done" or session.signed_ipa is None:
        raise BoundaryError("Sign the Mirsa IPA first")
    if session.install_status == "installing":
        return {"ok": True, "install_status": "installing"}
    session.install_status = "installing"
    session.install_error = None
    session.install_result = None
    thread = threading.Thread(target=session._run_install,
                              args=(host, pairing_port), daemon=True)
    session._install_thread = thread
    thread.start()
    return {"ok": True, "install_status": "installing"}


def _provision_summary(result):
    """The provisioning result for the wizard frontend: team, certificate
    and profiles. Never includes the private key."""
    return {"team": {"teamId": result.team.team_id, "name": result.team.name},
            "certificateId": result.certificate.certificate_id,
            "serialNumber": result.certificate.serial_number,
            "appGroup": result.app_group,
            "profiles": [{"identifier": identifier, "uuid": p.uuid, "name": p.name}
                         for identifier, p in result.profiles.items()]}


def _apple_state_json(state):
    """The login state for the wizard frontend. Never includes the
    password, SPD, tokens or full phone numbers."""
    out = {"kind": state.kind, "message": state.message}
    if state.numbers:
        out["numbers"] = [{"id": n.get("id"),
                           "numberWithDialCode": n.get("numberWithDialCode"),
                           "lastTwoDigits": n.get("lastTwoDigits")}
                          for n in state.numbers]
    if state.selected_number_id:
        out["selected_number_id"] = state.selected_number_id
    return out


def _apple_action(session, body):
    """Drive the Apple login state machine one POST at a time.

    Actions: start {email, password, server, consent}, code {code},
    devices, sms {id}, resend, abort, status. Returns a dict for the
    response. Raises BoundaryError on a bad request or a rejected login.
    The account (and password, in RAM only) is dropped on completion
    or abort.
    """
    from .anisette import (consent_record, DirectoryKV,
                          RemoteV3AnisetteProvider, NeedsProvisioning,
                          IncorrectlyProvisioned)
    from .grandslam import GrandSlam, AppleAccount
    if not isinstance(body, dict):
        raise BoundaryError("Apple action must be a JSON object")
    action = body.get("action")
    if action == "status":
        if session.apple_state is None:
            return {"ok": True, "apple": {"kind": "idle"}}
        return {"ok": True, "apple": _apple_state_json(session.apple_state)}
    if action == "abort":
        if session.apple_account is not None:
            session.apple_account.drop()
        session.apple_account = None
        session.apple_state = None
        session.apple_password = None
        return {"ok": True, "apple": {"kind": "idle"}}
    if action == "start":
        email = body.get("email", "")
        password = body.get("password", "")
        server = body.get("server", "")
        consent = body.get("consent", "")
        if not isinstance(email, str) or not email or len(email) > 256:
            raise BoundaryError("Invalid Apple ID")
        if not isinstance(password, str) or not password:
            raise BoundaryError("Apple password required")
        if not isinstance(server, str) or not server:
            raise BoundaryError("Anisette server required")
        consent_record(server, consent, language="ar" if consent == "موافق" else "en")
        provider = RemoteV3AnisetteProvider(server, DirectoryKV(session.directory))
        info = provider.get_client_info()
        gs = GrandSlam(client_info=info["client_info"], user_agent=info["user_agent"])
        for _ in range(3):
            try:
                provider.get_anisette_data()
                break
            except NeedsProvisioning:
                provider.provision(gs)
            except IncorrectlyProvisioned:
                provider.provision(gs, force_reset=True)
        else:
            raise BoundaryError("Anisette provisioning did not complete")
        account = AppleAccount(email, provider, grandslam=gs)
        session.apple_account = account
        session.apple_password = password
        state = account.login_inner(password)
        if state.kind == "needs_sms_2fa":
            state.numbers = account.get_trusted_numbers()
        if state.kind == "logged_in":
            first, last = account.get_name()
            session.apple_state = state
            return {"ok": True, "apple": _apple_state_json(state),
                    "name": {"first": first, "last": last}}
        session.apple_state = state
        return {"ok": True, "apple": _apple_state_json(state)}
    # Continuation actions need a live account.
    account = session.apple_account
    state = session.apple_state
    if account is None or state is None:
        raise BoundaryError("No Apple login in progress")
    password = session.apple_password or ""
    if action == "devices":
        if state.kind != "needs_device_2fa":
            raise BoundaryError("Trusted-device 2FA is not the current step")
        state = account.send_trusted_device_2fa()
    elif action == "sms":
        if state.kind != "needs_sms_2fa":
            raise BoundaryError("SMS 2FA is not the current step")
        number_id = body.get("id")
        if type(number_id) is not int:
            raise BoundaryError("Invalid SMS number id")
        state = account.send_sms_2fa(number_id)
    elif action == "code":
        code = body.get("code", "")
        if not isinstance(code, str):
            raise BoundaryError("Invalid verification code")
        if state.kind == "needs_device_2fa_verification":
            state = account.verify_trusted_device_2fa(code)
        elif state.kind == "needs_sms_2fa_verification":
            state = account.verify_sms_2fa(code, state.selected_number_id)
        else:
            raise BoundaryError("No verification code is expected now")
    elif action == "resend":
        if state.kind == "needs_device_2fa_verification":
            state = account.send_trusted_device_2fa()
        elif state.kind == "needs_sms_2fa_verification":
            state = account.send_sms_2fa(state.selected_number_id)
        else:
            raise BoundaryError("Nothing to resend now")
    else:
        raise BoundaryError("Unknown Apple action")
    # After a code verifies, Apple wants a full re-login (same password).
    if state.kind == "needs_login":
        state = account.login_inner(password)
        if state.kind == "needs_sms_2fa":
            state.numbers = account.get_trusted_numbers()
    session.apple_state = state
    if state.kind == "logged_in":
        first, last = account.get_name()
        # Keep the account (and its app token, for Part 3) AND the
        # password: the one-button run signs with it next, and the page
        # must not ask for it again. It lives in RAM only, for this
        # wizard session, and is cleared when the install run ends (see
        # _run_install) or on abort.
        return {"ok": True, "apple": _apple_state_json(state),
                "name": {"first": first, "last": last}}
    return {"ok": True, "apple": _apple_state_json(state)}


def _provision_action(session, body):
    """Run Part 3 provisioning from the wizard Session's logged-in
    AppleAccount. Returns a summary dict. Raises BoundaryError.

    Body: {udid (40 hex), device_name, bundle, extensions_behavior,
    extension_suffixes, revoke: [serials]}. The UDID comes from the
    device (Part 1) or is entered by the user. On 7460 (max certs) the
    first call fails with the cert list in session.provision_certs; the
    user re-POSTs with revoke=[serials] (never auto-revoke).
    """
    from .devsession import DeveloperSession
    from .mobileprovision import parse_mobileprovision, verify_mobileprovision
    from . import provisioning as prov
    if not isinstance(body, dict):
        raise BoundaryError("Provision action must be a JSON object")
    account = session.apple_account
    if account is None or session.apple_state is None or session.apple_state.kind != "logged_in":
        raise BoundaryError("Apple ID is not logged in")
    udid = body.get("udid", "")
    if not isinstance(udid, str) or len(udid) != 40 or not all(
            c in "0123456789abcdefABCDEF" for c in udid):
        raise BoundaryError("A 40-hex UDID is required")
    bundle = body.get("bundle", "com.alaa.mirsa")
    if not isinstance(bundle, str) or not bundle or len(bundle) > 256:
        raise BoundaryError("Invalid bundle id")
    behavior = body.get("extensions_behavior", "reuse_main")
    if behavior not in ("reuse_main", "register_all"):
        raise BoundaryError("Unknown extensions behavior")
    suffixes = body.get("extension_suffixes") or []
    if not isinstance(suffixes, list) or not all(isinstance(s, str) for s in suffixes):
        raise BoundaryError("Invalid extension suffixes")
    suffixes = [s if s.startswith(".") else "." + s for s in suffixes]
    revoke = body.get("revoke") or []
    if not isinstance(revoke, list) or not all(isinstance(s, str) for s in revoke):
        raise BoundaryError("Invalid revoke list")
    token = account.get_app_token()
    dev = DeveloperSession(lambda: account.anisette.get_anisette_data(),
                           token.token, account.adsid)

    def on_max(certs):
        if revoke:
            return revoke
        # First call: remember the certs so the frontend can ask the
        # user; fail so the user re-POSTs with revoke=[serials].
        session.provision_certs = [
            {"certificateId": c.certificate_id, "machineName": c.machine_name,
             "serialNumber": c.serial_number} for c in certs]
        return []

    result = prov.provision_all(dev, device_udid=udid,
        device_name=body.get("device_name") or "iPhone",
        main_bundle=bundle, extension_suffixes=suffixes,
        app_name=body.get("app_name") or "Mirsa",
        extensions_behavior=behavior, on_max_certs=on_max)
    # Verify every downloaded profile before accepting it.
    for identifier, profile in result.profiles.items():
        parsed = parse_mobileprovision(profile.encoded_profile)
        verify_mobileprovision(parsed, team_id=result.team.team_id,
            bundle_id=identifier, udid=udid,
            our_cert_der=result.certificate.cert_der,
            expected_app_groups=[result.app_group])
    session.provision_result = result
    session.provision_certs = None
    session.provision_udid = udid
    return {"ok": True, "provision": _provision_summary(result)}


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
            if time.time() - session.created > SESSION_TTL_SECONDS:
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
            raw_path = self.path
            query = raw_path.split("?", 1)[1] if "?" in raw_path else ""
            path = raw_path.split("?", 1)[0].split("#", 1)[0]
            # The navigator may percent-encode '#' as %23, turning the
            # fragment into a path (/%23token=...). Treat it as the home
            # page; the token is read by the page script from the URL.
            if path.startswith("/%23") or path.startswith("/#"):
                path = "/"
            # A token in an /api/ query string is never accepted: the
            # token travels in the Authorization header only, so a query
            # token is a smuggling attempt (and would leak into logs).
            if path.startswith("/api/") and "token=" in query:
                self._refuse(400, "invalid_request", "token_in_query")
                return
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
            if action == "apple":
                # Apple ID login (Part 2). Body is JSON (<=16 KiB); the
                # password lives in RAM only, for this wizard session.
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
                    self.respond(200, _apple_action(session, body))
                except BoundaryError:
                    # Fixed diagnostic only; never reflect server text.
                    self.error(400, "apple_rejected")
                except Exception:
                    self.error(502, "apple_failed", "Apple login failed", "فشل تسجيل دخول آبل")
                return
            if action == "provision":
                # Free-team provisioning (Part 3). Body is JSON (<=16 KiB).
                # Needs a logged-in AppleAccount in this Session.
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
                    self.respond(200, _provision_action(session, body))
                except BoundaryError:
                    # 7460 (max certs): the cert list is in
                    # session.provision_certs so the frontend can ask the
                    # user which serials to revoke.
                    if session.provision_certs:
                        self.respond(409, {"ok": False, "error": {
                            "code": "max_certs",
                            "message": "Certificate limit reached",
                            "message_ar": "وصلت للحد الأقصى للشهادات",
                            "certificates": session.provision_certs}})
                    else:
                        self.error(400, "provision_rejected")
                except Exception:
                    self.error(502, "provision_failed", "Provisioning failed", "فشل التجهيز")
                return
            if action == "install":
                # Setup install (Part 5). Body is JSON (<=16 KiB); the
                # password is for this install run only (the handoff).
                # Runs in a background thread; the page polls /api/state.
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
                    self.respond(202, _install_action(session, body))
                except BoundaryError:
                    self.error(400, "install_rejected")
                except Exception:
                    self.error(502, "install_failed", "Install failed", "فشل التثبيت")
                return
            if action == "sign":
                # Sign the downloaded IPA with the handoff embedded
                # (Part 6). Body is JSON (<=16 KiB); the password is for
                # this sign run only (the handoff). Runs in a background
                # thread; the page polls /api/state.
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
                    self.respond(202, _sign_action(session, body))
                except BoundaryError:
                    self.error(400, "sign_rejected")
                except Exception:
                    self.error(502, "sign_failed", "Signing failed", "فشل التوقيع")
                return
            if action == "device":
                # Fetch the UDID from the paired device (Part 1). Body is
                # JSON (<=16 KiB); pairs with the saved pairing file.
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
                    self.respond(200, _device_action(session, body))
                except BoundaryError:
                    self.error(400, "device_rejected")
                except Exception:
                    self.error(502, "device_failed", "Device lookup failed", "فشل الاتصال بالجهاز")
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
                # Async: the download runs in a background thread and the
                # page polls /api/state for download_status, so the HTTP
                # server stays responsive and a suspended page resumes the
                # download state instead of losing it.
                if session.download_status == "downloading":
                    self.respond(202, {"ok": True, "download_status": "downloading"})
                    return
                session.download_status = "downloading"
                session.download_error = None
                thread = threading.Thread(target=session._run_download, daemon=True)
                session._download_thread = thread
                thread.start()
                self.respond(202, {"ok": True, "download_status": "downloading"})
            except (ValueError, TypeError, KeyError, BoundaryError):
                session.download_status = "failed"
                session.record("download_refused")
                self.error(400, "download_refused", "Catalog, digest, identity or archive rejected", "المصدر أو بصمة الملف أو هوية التطبيق مو مطابقة")
            except Exception:
                session.download_status = "failed"
                session.record("download_refused")
                self.error(502, "download_failed", "Public download failed", "فشل تنزيل الملف العام")

    try:
        server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    except OSError:
        # Preferred port (restored session) is taken by a still-running
        # wizard: fall back to a fresh port and let the caller persist it.
        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    return server
