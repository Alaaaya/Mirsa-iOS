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
import re
from urllib.error import HTTPError
import time
import uuid
from dataclasses import dataclass, field
from urllib.parse import urlsplit

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from .auth import APPLE_HOSTS, decrypt_payload, password_key, _srp
from .errors import BoundaryError, AppleStatusError, protocol_error, apple_error_from_body
from .net import require_https, diagnostic_stage, diagnostic_substage, at_substage, annotate_http_error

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
    if not isinstance(et, (bytes, bytearray)) or not 35 <= len(et) <= 1024 * 1024 + 35:
        raise protocol_error("apptokens-invalid-ciphertext")
    if not isinstance(sk, (bytes, bytearray)) or len(sk) != 32:
        raise protocol_error("apptokens-invalid-key")
    et = bytes(et)
    if et[:3] != b"XYZ":
        raise protocol_error("apptokens-invalid-ciphertext")
    return AESGCM(bytes(sk)).decrypt(et[3:19], et[19:], b"XYZ")



def parse_app_token_dictionary(blob, maximum=1024 * 1024):
    """Bounded plist/JSON token payload. Never guess base64 or expose contents.

    Foundation accepts XML without its declaration (or outer plist wrapper).
    plistlib needs an explicit XML format for these authenticated GSA payloads.
    Binary plists keep their native date/data types. XML data is decoded once
    by plistlib, not by a speculative extra base64/decryption fallback.
    """
    if not isinstance(blob, bytes) or not blob or len(blob) > maximum:
        raise protocol_error("apptokens-invalid-payload")
    def reject_constant(_):
        raise ValueError("Invalid JSON constant")
    try:
        if blob.lstrip().startswith((b"{", b"[")):
            value = json.loads(blob, parse_constant=reject_constant)
        else:
            fmt = plistlib.FMT_BINARY if blob.startswith(b"bplist00") else plistlib.FMT_XML
            value = plistlib.loads(blob, fmt=fmt)
    except Exception as exc:
        raise protocol_error("apptokens-invalid-payload") from exc
    if not isinstance(value, dict):
        raise protocol_error("apptokens-invalid-payload-type")
    return value


def _token_time(value, date=False):
    """Optional token metadata is not an authentication condition."""
    from datetime import datetime, timezone
    if date and isinstance(value, str) and not value.isdecimal():
        try:
            value = datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            return 0
    if date and isinstance(value, datetime):
        try:
            value = value.replace(tzinfo=value.tzinfo or timezone.utc).timestamp()
        except (ValueError, OverflowError, OSError):
            return 0
    if type(value) not in (int, float, str):
        return 0
    try:
        number = int(value)
        return number if 0 <= number <= 9223372036854775807 else 0
    except (ValueError, OverflowError):
        return 0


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
                try:
                    # Keep the physically working SRP/2FA parser unchanged.
                    # Token responses additionally support Foundation-style XML.
                    if body.get("Request", {}).get("o") == "apptokens":
                        value = parse_app_token_dictionary(blob, maximum=4 * 1024 * 1024)
                    else:
                        value = plistlib.loads(blob)
                    if not isinstance(value, dict):
                        raise protocol_error("malformed-response")
                except Exception as exc:
                    raise annotate_http_error(exc, getattr(blob, "http_status", None), url)
                class Response(dict):
                    pass
                result = Response(value)
                result.http_status = getattr(blob, "http_status", None)
                result.endpoint = url
                return result
            except HTTPError as exc:
                last = exc
                if exc.code == 429 and attempt < retries:
                    time.sleep(min(2 ** attempt, 4))
                    continue
                try:
                    diagnostic = apple_error_from_body(exc.read(65537))
                except Exception:
                    diagnostic = None
                if diagnostic is not None:
                    diagnostic = annotate_http_error(diagnostic, exc.code, url)
                    diagnostic.__cause__ = exc
                    raise BoundaryError("Apple service request failed") from diagnostic
                raise BoundaryError("Apple service request failed") from exc
        raise BoundaryError("Apple service request failed") from last

    def raw_get(self, url, headers):
        """One Apple-only GET. Never retry or reflect an upstream body."""
        from .net import request
        require_https(url, APPLE_HOSTS)
        try:
            return request(url, hosts=APPLE_HOSTS, headers=headers)
        except HTTPError as exc:
            _twofactor_http_error(exc, url, exc.read(65537))
            raise

    def raw_post_json(self, url, body, headers, method="POST"):
        """One JSON request. The caller consumes HTTP errors once, bounded."""
        from .net import request
        require_https(url, APPLE_HOSTS)
        return request(url, hosts=APPLE_HOSTS, data=body, headers=headers, method=method)

    @staticmethod
    def check_response(value, recoverable=()):
        """Validate nested GSA status, retaining only safe diagnostic metadata."""
        def fail(reason):
            exc = protocol_error(reason)
            if getattr(value, "endpoint", None):
                annotate_http_error(exc, getattr(value, "http_status", None), value.endpoint)
            raise exc

        r = value.get("Response") if isinstance(value, dict) else None
        if not isinstance(r, dict) or not isinstance(r.get("Status"), dict):
            fail("malformed-response")
        status = r["Status"]
        ec = status.get("ec")
        if type(ec) is str and re.fullmatch(r"-?[0-9]{1,10}", ec):
            ec = int(ec)
        if type(ec) is not int or not -2147483648 <= ec <= 2147483647:
            fail("malformed-status")
        if ec != 0 and status.get("hsc") != 434 and ec not in recoverable:
            exc = AppleStatusError(ec, "em" in status)
            if getattr(value, "endpoint", None):
                annotate_http_error(exc, getattr(value, "http_status", None), value.endpoint)
            raise exc
        return {**r, "Status": {**status, "ec": ec}}


def _twofactor_http_error(exc, url, blob):
    annotate_http_error(exc, exc.code, url)
    diagnostic = apple_error_from_body(blob)
    if diagnostic is not None:
        exc.apple_ec = diagnostic.apple_ec
        exc.apple_em_present = diagnostic.apple_em_present


def _twofactor_json(blob, url, empty=False):
    """Reject malformed or application-error responses even with HTTP 200."""
    try:
        if not isinstance(blob, bytes) or len(blob) > 65536:
            raise ValueError()
        value = json.loads(blob) if blob else ({} if empty else None)
        if not isinstance(value, dict):
            raise ValueError()
    except (ValueError, TypeError):
        raise annotate_http_error(protocol_error("malformed-response"), getattr(blob, "http_status", None), url) from None
    diagnostic = apple_error_from_body(blob)
    if diagnostic is not None:
        raise annotate_http_error(diagnostic, getattr(blob, "http_status", None), url)
    _check_challenge_limits(value, url, getattr(blob, "http_status", None))
    # Unknown, malformed service errors must not count as a successful code.
    if value.get("serviceErrors"):
        raise annotate_http_error(protocol_error("malformed-status"), getattr(blob, "http_status", None), url)
    if "ec" in value and value["ec"] not in (0, "0"):
        raise annotate_http_error(protocol_error("malformed-status"), getattr(blob, "http_status", None), url)
    return value


def _check_challenge_limits(value, url, http_status=None):
    # Explicit lock/cooldown/rate flags are security failures, not delivery
    # acceptance. Never echo provider strings or offer an automatic retry.
    if not isinstance(value, dict):
        return
    code = value.get("securityCode")
    for section in (value, code if isinstance(code, dict) else {}):
        if any(section.get(k) is True for k in ("tooManyCodesSent", "tooManyCodesValidated", "securityCodeLocked", "securityCodeCooldown")):
            raise annotate_http_error(protocol_error("twofactor-security-limit"), http_status, url)


def _phone_id(value):
    if type(value) is not int or not 0 < value <= 4294967295:
        raise BoundaryError("Invalid trusted phone identifier")
    return value


def _active_sms_challenge(value, number_id):
    """Only the exact unlocked 412 challenge for this server-selected number."""
    if not isinstance(value, dict):
        return False
    code = value.get("securityCode")
    selected = value.get("trustedPhoneNumber")
    numbers = value.get("trustedPhoneNumbers")
    return (value.get("mode") == "sms" and value.get("type") == "verification"
            and value.get("authenticationType") == "hsa2"
            and isinstance(selected, dict) and type(selected.get("id")) is int and selected["id"] == number_id
            and isinstance(numbers, list) and any(isinstance(n, dict) and type(n.get("id")) is int and n["id"] == number_id for n in numbers)
            and isinstance(code, dict) and type(code.get("length")) is int and code["length"] == 6
            and all(code.get(k) is False for k in ("tooManyCodesSent", "tooManyCodesValidated", "securityCodeLocked", "securityCodeCooldown")))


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
        # raw_get does not merge base headers, unlike plist_request.
        # Preserve coherent client metadata as well as fresh anisette identity.
        headers = dict(self.grandslam.base_headers())
        headers.update(data.get_headers())
        headers["Accept-Language"] = "en-us"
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
        with diagnostic_substage("srp-setup"):
            s = _srp()
        private = os.urandom(256)
        with diagnostic_substage("cpd"):
            cpd, data = self._fresh_cpd()
        gs = self.grandslam
        url = gs.get_url("gsService")
        user = s.User(self.email, b"", hash_alg=s.SHA256, ng_type=s.NG_2048, bytes_a=private)
        _, public = user.start_authentication()
        init_body = {"Header": {"Version": "1.0.1"},
                     "Request": {"A2k": public, "cpd": cpd, "o": "init",
                                 "ps": ["s2k", "s2k_fo"], "u": self.email}}
        with diagnostic_substage("srp-init"):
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
        with diagnostic_substage("srp-init-parse"):
            salt, server = r.get("s"), r.get("B")
            if not isinstance(r.get("c"), str) or not r["c"]:
                raise protocol_error("missing-init-fields")
            if r.get("sp") not in {"s2k", "s2k_fo"}:
                raise protocol_error("unsupported-protocol")
            if not isinstance(server, bytes) or not 1 <= len(server) <= 256:
                raise BoundaryError("Invalid SRP server public value")
            if not isinstance(salt, bytes):
                raise BoundaryError("Invalid SRP salt")
        with diagnostic_substage("srp-password-key"):
            derived = password_key(password, salt, r.get("i"), r.get("sp"))
        user = s.User(self.email, derived, hash_alg=s.SHA256, ng_type=s.NG_2048, bytes_a=private)
        with diagnostic_substage("srp-client-proof"):
            proof = user.process_challenge(salt, server)
            if proof is None:
                raise BoundaryError("SRP public value safety check failed")
        complete_body = {"Header": {"Version": "1.0.1"},
                         "Request": {"M1": proof, "c": r.get("c"), "cpd": cpd,
                                     "o": "complete", "u": self.email}}
        with diagnostic_substage("srp-complete"):
            done = gs.plist_request(url, complete_body)
            d = gs.check_response(done)
        with diagnostic_substage("srp-server-proof"):
            m2 = d.get("M2")
            if not isinstance(m2, bytes) or not hmac.compare_digest(user.H_AMK, m2):
                raise protocol_error("invalid-server-proof")
            user.verify_session(m2)
            key = user.get_session_key()
            if key is None:
                raise BoundaryError("SRP session not authenticated")
        with diagnostic_substage("spd-decrypt"):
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
                                  "Apple reports an active code challenge; delivery is not confirmed.")
            return LoginState("needs_device_2fa")
        if au == "secondaryAuth":
            return LoginState("needs_sms_2fa")
        if au == "repair":
            return LoginState("logged_in", "No two-factor authentication configured.")
        raise BoundaryError("Unknown Apple follow-up authentication requirement")

    @at_substage("twofactor-request")
    def send_trusted_device_2fa(self):
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        url = self.grandslam.get_url("trustedDeviceSecondaryAuth")
        blob = self.grandslam.raw_get(url, headers)
        try:
            # This endpoint returns opaque presentation bodies, not a validateCode
            # result. Every 2xx is transport acceptance, never delivery proof.
            # XMLUI alerts/pin views/empty bodies are not account error schemas.
            if not 200 <= getattr(blob, "http_status", 200) < 300:
                raise protocol_error("twofactor-request-status")
            # The HTTPS transport already bounds response bodies at 4 MiB.
            # A push response is opaque presentation, not a 64 KiB code result.
            # The old extra 64 KiB check aborted AFTER a successful push.
            if not isinstance(blob, bytes):
                raise protocol_error("twofactor-request-type")
            # Preserve explicit structured Apple account/session errors. Do not
            # parse arbitrary XMLUI or require a plist ec on a push response.
            error = apple_error_from_body(blob, maximum=4 * 1024 * 1024)
            if error is not None:
                raise error
        except Exception as exc:
            raise annotate_http_error(exc, getattr(blob, "http_status", None), url)
        return LoginState("needs_device_2fa_verification")

    @at_substage("twofactor-verify")
    def verify_trusted_device_2fa(self, code):
        if not isinstance(code, str) or not re.fullmatch(r"[0-9]{6}", code):
            raise BoundaryError("Verification code must be 6 ASCII digits")
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        headers["security-code"] = code
        url = self.grandslam.get_url("validateCode")
        blob = self.grandslam.raw_get(url, headers)
        try:
            value = plistlib.loads(blob)
            # validateCode returns a top-level ec/em plist, not a GSA POST envelope.
            # Accept nested status too for compatible Apple bag responses.
            if isinstance(value, dict) and "Response" not in value:
                value = {"Response": {"Status": value.get("Status", value)}}
            self.grandslam.check_response(value)
        except Exception as exc:
            raise annotate_http_error(exc, getattr(blob, "http_status", None), url)
        return LoginState("needs_login")

    @at_substage("twofactor-numbers")
    def get_trusted_numbers(self):
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        headers.update(self.grandslam.base_headers(sms=True))
        blob = self.grandslam.raw_get(GSA_AUTH, headers)
        value = _twofactor_json(blob, GSA_AUTH)
        numbers = value.get("trustedPhoneNumbers", value.get("phoneNumbers"))
        if numbers is None:
            single = value.get("trustedPhoneNumber", value.get("phoneNumber"))
            if isinstance(single, dict):
                numbers = [single]
        if not isinstance(numbers, list) or not 1 <= len(numbers) <= 32:
            raise BoundaryError("Trusted phone numbers unavailable")
        out, ids = [], set()
        for n in numbers:
            if not isinstance(n, dict):
                raise BoundaryError("Invalid trusted phone response")
            number_id = _phone_id(n.get("id"))
            if number_id in ids:
                raise BoundaryError("Ambiguous trusted phone response")
            ids.add(number_id)
            last = n.get("lastTwoDigits")
            if not isinstance(last, str) or not re.fullmatch(r"[0-9]{2}", last):
                # Apple may provide only numberWithDialCode. Retain just its
                # final two digits; never print or return the full number.
                raw = n.get("numberWithDialCode", n.get("obfuscatedNumber"))
                digits = re.sub(r"[^0-9]", "", raw) if isinstance(raw, str) else ""
                last = digits[-2:] if len(digits) >= 2 else "??"
            out.append({"id": number_id, "masked_number": "•••• " + last})
        return out

    @at_substage("twofactor-request")
    def send_sms_2fa(self, number_id):
        _phone_id(number_id)
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        headers.update(self.grandslam.base_headers(sms=True))
        body = json.dumps({"phoneNumber": {"id": number_id}, "mode": "sms"}).encode("utf-8")
        try:
            blob = self.grandslam.raw_post_json(GSA_AUTH_VERIFY_PHONE, body, headers, method="PUT")
        except HTTPError as exc:
            error_blob = exc.read(65537)
            _twofactor_http_error(exc, GSA_AUTH_VERIFY_PHONE, error_blob)
            # Never suppress auth errors or throttling, even with an active-code ec.
            if exc.code not in (400, 409, 412):
                raise
            try:
                error_value = json.loads(error_blob)
            except (ValueError, TypeError):
                error_value = None
            _check_challenge_limits(error_value, GSA_AUTH_VERIFY_PHONE, exc.code)
            diagnostic = apple_error_from_body(error_blob)
            if diagnostic is not None and diagnostic.apple_ec in (-22979, -22981):
                return LoginState("needs_sms_2fa_verification", selected_number_id=number_id)
            if exc.code == 412 and diagnostic is None:
                value = _twofactor_json(error_blob, GSA_AUTH_VERIFY_PHONE)
                if _active_sms_challenge(value, number_id):
                    return LoginState("needs_sms_2fa_verification", selected_number_id=number_id)
            raise
        _twofactor_json(blob, GSA_AUTH_VERIFY_PHONE, empty=True)
        return LoginState("needs_sms_2fa_verification", selected_number_id=number_id)

    @at_substage("twofactor-verify")
    def verify_sms_2fa(self, code, number_id):
        if not isinstance(code, str) or not re.fullmatch(r"[0-9]{6}", code):
            raise BoundaryError("Verification code must be 6 ASCII digits")
        _phone_id(number_id)
        cpd, data = self._fresh_cpd()
        headers = self._headers_for_2fa(data)
        headers.update(self.grandslam.base_headers(sms=True))
        body = json.dumps({"securityCode": {"code": code},
                           "phoneNumber": {"id": number_id}, "mode": "sms"}).encode("utf-8")
        try:
            blob = self.grandslam.raw_post_json(GSA_AUTH_VERIFY_CODE, body, headers)
        except HTTPError as exc:
            _twofactor_http_error(exc, GSA_AUTH_VERIFY_CODE, exc.read(65537))
            raise
        _twofactor_json(blob, GSA_AUTH_VERIFY_CODE, empty=True)
        return LoginState("needs_login")

    @at_substage("apptokens")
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
        with diagnostic_substage("apptokens-response"):
            resp = self.grandslam.plist_request(url, body)
            r = self.grandslam.check_response(resp)
        with diagnostic_substage("apptokens-decrypt"):
            raw = decrypt_gcm(r.get("et"), sk)
        with diagnostic_substage("apptokens-parse"):
            value = parse_app_token_dictionary(raw)
        with diagnostic_substage("apptokens-fields"):
            # Current AltSign/SideSign require t/<app>/token, not a mandatory
            # status-code field. Still reject any explicit non-success status.
            if "status-code" in value and (type(value["status-code"]) is not int or value["status-code"] != 200):
                raise protocol_error("apptokens-rejected-status")
            entry = value.get("t", {}).get(app) if isinstance(value.get("t"), dict) else None
            token = entry.get("token") if isinstance(entry, dict) else None
            if not isinstance(token, str) or not token or len(token) > 65536 or any(ord(c) < 32 or ord(c) == 127 for c in token):
                raise protocol_error("apptokens-missing-token")
            return AppToken(token=token, duration=_token_time(entry.get("duration", entry.get("ttl", 0))),
                            expiry=_token_time(entry.get("expiry", entry.get("expiry-date", 0)), date=True))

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
