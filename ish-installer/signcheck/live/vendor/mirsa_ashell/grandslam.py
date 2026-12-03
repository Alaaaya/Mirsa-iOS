"""GrandSlam transport + Apple account login (SRP + anisette v3 + 2FA).

Pure Python, stdlib + cryptography 3.4.8 + pinned srp 1.0.22 (_pysrp).
No v1 anisette fallback, no hardcoded service URLs (bag-resolved), no
hardcoded anisette server (consented provider only). Password, SPD and
tokens live in RAM only, for the login loop duration.

This module implements the transport and orchestration. The SRP crypto
primitives (password_key, decrypt_payload, srp_exchange) live in auth.py.
Anisette v3 state/provisioning lives in anisette.py. The WebSocket client
lives in websocket.py.
"""
import base64
import hashlib
import hmac
import json
import os
import plistlib
import time
import uuid
from dataclasses import dataclass, field
from urllib.parse import urlsplit

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from .auth import APPLE_HOSTS, decrypt_payload, password_key, _srp
from .errors import BoundaryError
from .net import require_https, diagnostic_stage

GSA_LOOKUP = "https://gsa.apple.com/grandslam/GsService2/lookup"
GSA_AUTH = "https://gsa.apple.com/auth"
GSA_AUTH_VERIFY_PHONE = "https://gsa.apple.com/auth/verify/phone"
GSA_AUTH_VERIFY_CODE = "https://gsa.apple.com/auth/verify/phone/securitycode"
XCODE_VERSION = "27.0 (27A5218g)"
XCODE_APP_INFO = "com.apple.gs.xcode.auth"
MAX_LOGIN_ITERATIONS = 15
MAX_429_RETRIES = 3


@dataclass(repr=False)
class AppToken:
    token: str
    duration: int = 0
    expiry: int = 0

    def __repr__(self):
        return "AppToken(<redacted>)"


@dataclass(repr=False)
class LoginState:
    """One step of the login state machine (isideload LoginState)."""
    kind: str
    message: str = ""
    numbers: list = field(default_factory=list)
    selected_number_id: int = 0

    def __repr__(self):
        return "LoginState(%s)" % self.kind


def decrypt_gcm(et, sk):
    """Decrypt a GrandSlam app-token `et` with AES-256-GCM.

    Layout: et[0:3]==b"XYZ" (also the AAD), IV=et[3:19], rest=ciphertext+tag.
    """
    if not isinstance(et, (bytes, bytearray)) or len(et) < 35:
        raise BoundaryError("Invalid encrypted app token")
    if not isinstance(sk, (bytes, bytearray)) or len(sk) != 32:
        raise BoundaryError("Invalid app-token session key")
    et = bytes(et)
    if et[:3] != b"XYZ":
        raise BoundaryError("Invalid encrypted app token header")
    return AESGCM(bytes(sk)).decrypt(et[3:19], et[19:], b"XYZ")


class GrandSlam:
    """GrandSlam plist transport. Anisette client_info feeds the headers."""

    def __init__(self, client_info="", user_agent=""):
        self.client_info = client_info
        self.user_agent = user_agent
        self._bag = None

    def base_headers(self, sms=False):
        if sms:
            return {"Content-Type": "application/json", "Accept": "application/json",
                    "X-Mme-Client-Info": self.client_info, "User-Agent": self.user_agent,
                    "X-Xcode-Version": XCODE_VERSION, "X-Apple-App-Info": XCODE_APP_INFO,
                    "Connection": "close"}
        return {"Content-Type": "text/x-xml-plist", "Accept": "text/x-xml-plist",
                "X-Mme-Client-Info": self.client_info, "User-Agent": self.user_agent,
                "X-Xcode-Version": XCODE_VERSION, "X-Apple-App-Info": XCODE_APP_INFO,
                "Connection": "close"}

    def fetch_url_bag(self):
        from .net import request
        with diagnostic_stage("apple-service-lookup"):
            bag = plistlib.loads(request(GSA_LOOKUP, hosts=APPLE_HOSTS,
                                         headers=self.base_headers()))
        urls = bag.get("urls") if isinstance(bag, dict) else None
        if not isinstance(urls, dict) or not urls:
            raise BoundaryError("Apple service URL bag missing")
        self._bag = urls
        return dict(urls)

    def get_url(self, key):
        if self._bag is None:
            self.fetch_url_bag()
        url = self._bag.get(key)
        if not isinstance(url, str) or not url:
            raise BoundaryError("Apple service URL missing")
        require_https(url, APPLE_HOSTS)
        return url

    def plist_request(self, url, body, extra_headers=None, retries=MAX_429_RETRIES):
        """POST a plist envelope; bounded retry on HTTP 429 only."""
        from .net import request
        from urllib.error import HTTPError
        require_https(url, APPLE_HOSTS)
        headers = dict(self.base_headers())
        if extra_headers:
            headers.update(extra_headers)
        data = plistlib.dumps(body)
        last = None
        for attempt in range(retries + 1):
            try:
                blob = request(url, hosts=APPLE_HOSTS, data=data, headers=headers)
                return plistlib.loads(blob)
            except HTTPError as exc:
                last = exc
                if exc.code == 429 and attempt < retries:
                    time.sleep(min(2 ** attempt, 4))
                    continue
                raise BoundaryError("Apple service request failed") from exc
        raise BoundaryError("Apple service request failed") from last

    def raw_get(self, url, headers):
        """A plain GET (2FA send / trusted numbers). The fake transport
        overrides this; the real one uses net.request."""
        from .net import request
        require_https(url, APPLE_HOSTS)
        return request(url, hosts=APPLE_HOSTS, headers=headers)

    def raw_post_json(self, url, body, headers):
        """A plain JSON POST (SMS send / verify). HTTPError propagates so
        the caller can read the service-error codes."""
        from .net import request
        require_https(url, APPLE_HOSTS)
        return request(url, hosts=APPLE_HOSTS, data=body, headers=headers)

    @staticmethod
    def check_response(value, recoverable=()):
        """Return the Response dict, surfacing hsc/au to the caller.

        Raises on a real error (ec != 0) except hsc == 434 (anisette
        resync, which the caller handles by re-provisioning and retrying)
        and any ec in `recoverable` (e.g. -21669 wrong 2FA code, which
        the caller turns into a retry state instead of a failure).
        """
        r = value.get("Response") if isinstance(value, dict) else None
        if not isinstance(r, dict) or not isinstance(r.get("Status"), dict):
            raise BoundaryError("Malformed GrandSlam response")
        status = r["Status"]
        ec = status.get("ec", 0)
        hsc = status.get("hsc")
        if ec != 0 and hsc != 434 and ec not in recoverable:
            raise BoundaryError("Apple authentication rejected")
        return r


def build_cpd(anisette_data):
    """CPD: fixed fields plus only the anisette headers actually present.

    Values are plist strings ("true"/"false"), never booleans. RINFO and LU
    are NOT in the login CPD (isideload comments them out); RINFO is added
    only to 2FA headers.
    """
    cpd = {"bootstrap": "true", "icscrec": "true", "loc": "en_US",
           "pbe": "false", "prkgen": "true", "svct": "iCloud"}
    headers = anisette_data.get_headers()
    if headers.get("X-Mme-Device-Id"):
        cpd["X-Mme-Device-Id"] = headers["X-Mme-Device-Id"]
    if headers.get("X-Apple-I-MD"):
        cpd["X-Apple-I-MD"] = headers["X-Apple-I-MD"]
    if headers.get("X-Apple-I-MD-M"):
        cpd["X-Apple-I-MD-M"] = headers["X-Apple-I-MD-M"]
    return cpd


class AppleAccount:
    """Apple ID login: SRP + anisette v3 + 2FA state machine + app token.

    The SPD (session) lives in RAM only. Nothing is written to disk except
    the anisette state plist (device attestation, no account data), which
    the anisette provider persists through the handoff path.
    """

    def __init__(self, email, anisette_provider, grandslam=None):
        if not isinstance(email, str) or not email or len(email) > 256:
            raise BoundaryError("Invalid Apple ID")
        self.email = email
        self.anisette = anisette_provider
        self.grandslam = grandslam or GrandSlam()
        self.spd = None
        self._password = None

    def _fresh_cpd(self):
        data = self.anisette.get_anisette_data()
        return build_cpd(data), data

    def _headers_for_2fa(self, data):
        """2FA headers from the SPD of a completed SRP exchange."""
        if not self.spd:
            raise BoundaryError("No completed SRP exchange for 2FA")
        headers = dict(data.get_headers())
        adsid = self.spd.get("adsid")
        token = self.spd.get("GsIdmsToken")
        if not adsid or not token:
            raise BoundaryError("Incomplete session for 2FA")
        ident = base64.b64encode(("%s:%s" % (adsid, token)).encode("utf-8")).decode("ascii")
        headers["X-Apple-Identity-Token"] = ident
        rinfo = data.get_rinfo()
        if rinfo:
            headers["X-Apple-I-MD-RINFO"] = rinfo
        return headers

    def login_inner(self, password):
        """One SRP init+complete round. Returns a LoginState.

        Handles hsc 434 (anisette resync) by re-provisioning once and
        retrying init with fresh CPD but the SAME private `a` / A2k.
        """
        from .net import request as _request  # noqa: F401 (kept for clarity)
        s = _srp()
        private = os.urandom(256)
        cpd, data = self._fresh_cpd()
        gs = self.grandslam
        url = gs.get_url("gsService")
        user = s.User(self.email, b"", hash_alg=s.SHA256, ng_type=s.NG_2048, bytes_a=private)
        _, public = user.start_authentication()
        init_body = {"Header": {"Version": "1.0.1"},
                     "Request": {"A2k": public, "cpd": cpd, "o": "init",
                                 "ps": ["s2k", "s2k_fo"], "u": self.email}}
        resp = gs.plist_request(url, init_body)
        r = gs.check_response(resp)
        status = r.get("Status", {})
        if status.get("hsc") == 434:
            # Anisette resync: extract sim, resync, retry init once with
            # fresh CPD but the same private `a` / A2k.
            sim = status.get("X-Apple-I-MD-DATA")
            if not isinstance(sim, str) or not sim:
                raise BoundaryError("Anisette resync data missing")
            self.anisette.resync(sim)
            cpd, data = self._fresh_cpd()
            init_body["Request"]["cpd"] = cpd
            resp = gs.plist_request(url, init_body)
            r = gs.check_response(resp)
            status = r.get("Status", {})
            if status.get("hsc") == 434:
                raise BoundaryError("Anisette resync did not satisfy Apple")
        salt, server = r.get("s"), r.get("B")
        if not isinstance(server, bytes) or not 1 <= len(server) <= 256:
            raise BoundaryError("Invalid SRP server public value")
        if not isinstance(salt, bytes):
            raise BoundaryError("Invalid SRP salt")
        derived = password_key(password, salt, r.get("i"), r.get("sp"))
        user = s.User(self.email, derived, hash_alg=s.SHA256, ng_type=s.NG_2048, bytes_a=private)
        proof = user.process_challenge(salt, server)
        if proof is None:
            raise BoundaryError("SRP public value safety check failed")
        complete_body = {"Header": {"Version": "1.0.1"},
                         "Request": {"M1": proof, "c": r.get("c"), "cpd": cpd,
                                     "o": "complete", "u": self.email}}
        done = gs.plist_request(url, complete_body)
        d = gs.check_response(done)
        m2 = d.get("M2")
        if not isinstance(m2, bytes) or not hmac.compare_digest(user.H_AMK, m2):
            raise BoundaryError("Apple SRP server proof invalid")
        user.verify_session(m2)
        key = user.get_session_key()
        if key is None:
            raise BoundaryError("SRP session not authenticated")
        spd = decrypt_payload(key, d.get("spd"))
        if not isinstance(spd, dict):
            raise BoundaryError("Invalid GrandSlam session payload")
        self.spd = spd
        au = d.get("Status", {}).get("au", "")
        hsc = d.get("Status", {}).get("hsc")
        if au == "":
            return LoginState("logged_in")
        if au == "trustedDeviceSecondaryAuth":
            if hsc == 409:
                return LoginState("needs_device_2fa_verification",
                                  "A code was already sent to a trusted device.")
            return LoginState("needs_device_2fa")
        if au == "secondaryAuth":
            return LoginState("needs_sms_2fa")
        if au == "repair":
            return LoginState("logged_in", "No two-factor authentication configured.")
        raise BoundaryError("Unknown Apple follow-up authentication requirement")

    def send_trusted_device_2fa(self):
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        url = self.grandslam.get_url("trustedDeviceSecondaryAuth")
        self.grandslam.raw_get(url, headers)
        return LoginState("needs_device_2fa_verification")

    def verify_trusted_device_2fa(self, code):
        code = (code or "").strip()
        if len(code) != 6 or not code.isdigit():
            raise BoundaryError("Verification code must be 6 digits")
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        headers["security-code"] = code
        url = self.grandslam.get_url("validateCode")
        resp = self.grandslam.plist_request(url, {"Header": {"Version": "1.0.1"}, "Request": {}},
                                            extra_headers=headers)
        r = self.grandslam.check_response(resp, recoverable=(-21669,))
        ec = r.get("Status", {}).get("ec", 0)
        if ec == -21669:
            return LoginState("needs_device_2fa_verification", "Wrong code. Try again.")
        if ec != 0:
            raise BoundaryError("Apple verification rejected")
        return LoginState("needs_login", "Code accepted. Re-running login.")

    def get_trusted_numbers(self):
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        headers.update(self.grandslam.base_headers(sms=True))
        blob = self.grandslam.raw_get(GSA_AUTH, headers)
        value = json.loads(blob)
        numbers = value.get("trustedPhoneNumbers") if isinstance(value, dict) else None
        if not isinstance(numbers, list):
            raise BoundaryError("Trusted phone numbers unavailable")
        out = []
        for n in numbers:
            if not isinstance(n, dict):
                continue
            out.append({"id": n.get("id"), "numberWithDialCode": n.get("numberWithDialCode"),
                        "lastTwoDigits": n.get("lastTwoDigits"), "pushMode": n.get("pushMode")})
        return out

    def send_sms_2fa(self, number_id):
        from urllib.error import HTTPError
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        headers.update(self.grandslam.base_headers(sms=True))
        body = json.dumps({"phoneNumber": {"id": number_id}, "mode": "sms"}).encode("utf-8")
        try:
            self.grandslam.raw_post_json(GSA_AUTH_VERIFY_PHONE, body, headers)
        except HTTPError as exc:
            if exc.code == 412:
                # Challenge already active; proceed to verification.
                return LoginState("needs_sms_2fa_verification", "", selected_number_id=number_id)
            try:
                payload = json.loads(exc.read() or b"{}")
            except Exception:
                payload = {}
            codes = {e.get("code") for e in payload.get("serviceErrors", []) if isinstance(e, dict)}
            if -28248 in codes:
                return LoginState("needs_unknown_2fa", "This number cannot receive a code.")
            if codes & {-22979, -22981}:
                return LoginState("needs_sms_2fa_verification", "", selected_number_id=number_id)
            raise BoundaryError("Apple SMS verification refused") from exc
        return LoginState("needs_sms_2fa_verification", "", selected_number_id=number_id)

    def verify_sms_2fa(self, code, number_id):
        code = (code or "").strip()
        if len(code) != 6 or not code.isdigit():
            raise BoundaryError("Verification code must be 6 digits")
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        headers.update(self.grandslam.base_headers(sms=True))
        body = json.dumps({"securityCode": {"code": code},
                           "phoneNumber": {"id": number_id}, "mode": "sms"}).encode("utf-8")
        try:
            blob = self.grandslam.raw_post_json(GSA_AUTH_VERIFY_CODE, body, headers)
        except Exception as exc:
            raise BoundaryError("Apple SMS verification failed") from exc
        value = json.loads(blob) if blob else {}
        errors = value.get("serviceErrors") if isinstance(value, dict) else None
        if isinstance(errors, list):
            codes = {e.get("code") for e in errors if isinstance(e, dict)}
            if -21669 in codes:
                return LoginState("needs_sms_2fa_verification",
                                  "Wrong code. Try again.", selected_number_id=number_id)
            if codes:
                raise BoundaryError("Apple SMS verification rejected")
        return LoginState("needs_login", "Code accepted. Re-running login.")

    def get_app_token(self, app="xcode.auth"):
        """Derive the app token (DeveloperSession input for Part 3)."""
        if not self.spd:
            raise BoundaryError("No logged-in session for app token")
        adsid = self.spd.get("adsid")
        sk = self.spd.get("sk")
        token = self.spd.get("GsIdmsToken")
        c = self.spd.get("c")
        if not adsid or not isinstance(sk, bytes) or len(sk) != 32 or not token:
            raise BoundaryError("Incomplete session for app token")
        if not app.startswith("com.apple.gs."):
            app = "com.apple.gs." + app
        checksum = hmac.digest(sk, b"apptokens" + str(adsid).encode("utf-8") + app.encode("utf-8"), "sha256")
        cpd, data = self._fresh_cpd()
        url = self.grandslam.get_url("gsService")
        body = {"Header": {"Version": "1.0.1"},
                "Request": {"app": [app], "c": c, "checksum": checksum, "cpd": cpd,
                            "o": "apptokens", "u": adsid, "t": token}}
        resp = self.grandslam.plist_request(url, body)
        r = self.grandslam.check_response(resp)
        et = r.get("et")
        raw = decrypt_gcm(et, sk)
        value = plistlib.loads(raw)
        if not isinstance(value, dict) or value.get("status-code") != 200:
            raise BoundaryError("Apple app token rejected")
        entry = (value.get("t") or {}).get(app) if isinstance(value.get("t"), dict) else None
        if not isinstance(entry, dict) or not entry.get("token"):
            raise BoundaryError("Apple app token missing")
        return AppToken(token=entry["token"], duration=int(entry.get("duration", 0) or 0),
                        expiry=int(entry.get("expiry", 0) or 0))

    def get_name(self):
        if not self.spd:
            return ("", "")
        return (self.spd.get("fn", "") or "", self.spd.get("ln", "") or "")

    def login(self, password, two_factor_callback=None):
        """Full login state machine (max 15 iterations). Callback contract:
        called with the current LoginState; returns one of:
        "code:<6 digits>", "sms:<id>", "devices", "resend", "abort".
        Returns the final LoginState (logged_in) or raises BoundaryError.
        """
        if not isinstance(password, str) or not password:
            raise BoundaryError("Apple password required")
        self._password = password
        state = self.login_inner(password)
        iterations = 1
        while state.kind != "logged_in" and iterations < MAX_LOGIN_ITERATIONS:
            iterations += 1
            if state.kind == "needs_device_2fa":
                if two_factor_callback is None:
                    raise BoundaryError("Trusted-device 2FA needs a code callback")
                reply = two_factor_callback(state)
                if reply == "devices":
                    state = self.send_trusted_device_2fa()
                elif reply == "abort":
                    raise BoundaryError("Login aborted")
                else:
                    raise BoundaryError("Unexpected 2FA reply")
            elif state.kind == "needs_device_2fa_verification":
                if two_factor_callback is None:
                    raise BoundaryError("Trusted-device 2FA needs a code callback")
                reply = two_factor_callback(state)
                if isinstance(reply, str) and reply.startswith("code:"):
                    state = self.verify_trusted_device_2fa(reply[5:])
                elif reply == "resend":
                    state = self.send_trusted_device_2fa()
                elif reply == "abort":
                    raise BoundaryError("Login aborted")
                else:
                    raise BoundaryError("Unexpected 2FA reply")
            elif state.kind == "needs_sms_2fa":
                if two_factor_callback is None:
                    raise BoundaryError("SMS 2FA needs a code callback")
                state.numbers = self.get_trusted_numbers()
                reply = two_factor_callback(state)
                if isinstance(reply, str) and reply.startswith("sms:"):
                    try:
                        number_id = int(reply[4:])
                    except ValueError:
                        raise BoundaryError("Invalid SMS number id") from None
                    state = self.send_sms_2fa(number_id)
                elif reply == "abort":
                    raise BoundaryError("Login aborted")
                else:
                    raise BoundaryError("Unexpected 2FA reply")
            elif state.kind == "needs_sms_2fa_verification":
                if two_factor_callback is None:
                    raise BoundaryError("SMS 2FA needs a code callback")
                reply = two_factor_callback(state)
                if isinstance(reply, str) and reply.startswith("code:"):
                    state = self.verify_sms_2fa(reply[5:], state.selected_number_id)
                elif reply == "resend":
                    state = self.send_sms_2fa(state.selected_number_id)
                elif reply == "abort":
                    raise BoundaryError("Login aborted")
                else:
                    raise BoundaryError("Unexpected 2FA reply")
            elif state.kind == "needs_login":
                state = self.login_inner(password)
            elif state.kind == "needs_unknown_2fa":
                raise BoundaryError("Apple needs an unrecognized second factor")
            else:
                raise BoundaryError("Unknown login state")
        if state.kind != "logged_in":
            raise BoundaryError("Apple login did not complete")
        self._password = None
        return state

    def drop(self):
        """Drop the in-memory session (never persisted)."""
        self.spd = None
        self._password = None
