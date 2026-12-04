"""Xcode's private developer-services API (developerservices2.apple.com).

Undocumented. Every call is a POST of an XML plist to
https://developerservices2.apple.com/services/QH65B2/{ios/}<Endpoint>.action?clientId=XABBG36SBA
with fresh anisette headers + the xcode.auth app token + the adsid.
The `ios/` path segment is present for every endpoint EXCEPT listTeams.
"""

import json
import plistlib
import re
import time
import uuid
import zlib

from .errors import BoundaryError, apple_numeric_code, protocol_error
from .net import DEV_HOSTS, require_https, diagnostic_substage, annotate_http_error

CLIENT_ID = "XABBG36SBA"
PROTOCOL_VERSION = "QH65B2"
BASE = "https://developerservices2.apple.com/services/QH65B2/"


READ_ONLY_ENDPOINTS = frozenset({"listAllDevelopmentCerts", "listDevices", "listAppIds",
                                 "listApplicationGroups", "downloadTeamProvisioningProfile"})
MAX_ATTEMPTS = 2
RETRY_BACKOFF = 2.0
RETRY_BACKOFF_CAP = 5.0


def retryable_transport_error(exc):
    """Timeouts, resets and gateway errors only. Never TLS verification,
    Apple result codes, auth (401/403) or rate limits (429)."""
    from urllib.error import HTTPError, URLError
    import ssl
    if isinstance(exc, BoundaryError):
        return False
    if isinstance(exc, HTTPError):
        return exc.code in (502, 503, 504)
    if isinstance(exc, URLError):
        exc = exc.reason
    if isinstance(exc, ssl.SSLError):
        return False
    import socket
    # Python 3.9 (iSH Alpine): socket.timeout is not yet TimeoutError.
    return isinstance(exc, (TimeoutError, socket.timeout, ConnectionError))


class DeveloperError(BoundaryError):
    """A developer-services error. `code` is Apple's resultCode."""

    def __init__(self, code, message="Apple developer request failed"):
        # Never retain upstream text, even in an internal exception or traceback.
        super().__init__("Apple developer request failed")
        self.code = apple_numeric_code(code)
        self.developer_code = self.code


MAX_RESPONSE_BYTES = 4 * 1024 * 1024


def _response_payload(blob):
    """Decode at most one gzip member, with bounded input AND output.

    urllib does not transparently decode Content-Encoding. A future transport
    may already have done so; use the wire magic, never blindly decompress
    twice just because a gzip header remains. No speculative encoding retry.
    """
    if not isinstance(blob, bytes) or not blob or len(blob) > MAX_RESPONSE_BYTES:
        raise protocol_error("developer-invalid-response")
    encoding = getattr(blob, "content_encoding", "")
    if not isinstance(encoding, str) or len(encoding) > 128:
        raise protocol_error("developer-invalid-response")
    encoding = encoding.strip().lower()
    if encoding not in {"", "identity", "gzip", "x-gzip"}:
        # Unknown and stacked/duplicate encodings are not guessed or ignored.
        raise protocol_error("developer-invalid-response")
    if not blob.startswith(b"\x1f\x8b"):
        return blob
    try:
        decoder = zlib.decompressobj(16 + zlib.MAX_WBITS)
        value = decoder.decompress(blob, MAX_RESPONSE_BYTES + 1)
        # No unbounded flush. EOF includes gzip trailer CRC and length checks.
        # Reject truncated, concatenated, nested, trailing and oversized input.
        if (len(value) > MAX_RESPONSE_BYTES or not decoder.eof
                or decoder.unconsumed_tail or decoder.unused_data
                or value.startswith(b"\x1f\x8b")):
            raise protocol_error("developer-invalid-response")
    except zlib.error:
        raise protocol_error("developer-invalid-response") from None
    if not value:
        raise protocol_error("developer-invalid-response")
    return value


def decode_response(blob):
    """Bounded byte-first plist/XML/JSON dictionary parser. Never log payloads."""
    blob = _response_payload(blob)
    # Binary plist is bytes, not UTF-8, and may contain arbitrary byte strings.
    # Do not scan binary string/data values for XML tokens.
    if blob.startswith(b"bplist00"):
        value = plistlib.loads(blob, fmt=plistlib.FMT_BINARY)
    else:
        stripped = blob.lstrip()
        if re.search(br"<!\s*ENTITY\b", blob, re.I):
            raise protocol_error("developer-invalid-response")
        if stripped.startswith(b"<"):
            value = plistlib.loads(stripped, fmt=plistlib.FMT_XML)
        else:
            def invalid_constant(_):
                raise protocol_error("developer-invalid-response")
            value = json.loads(blob, parse_constant=invalid_constant)
    if not isinstance(value, dict):
        raise protocol_error("developer-invalid-response")
    return value


def _upper_uuid():
    return str(uuid.uuid4()).upper()


class DeveloperSession:
    """A logged-in developer session (Part 2 account + app token).

    `anisette_data` is a callable returning fresh AnisetteData (never
    cached: a fresh CPD per request). `app_token` is the xcode.auth token
    from Part 2; `adsid` is the account id from the SPD.
    """

    def __init__(self, anisette_data, app_token, adsid):
        if not callable(anisette_data):
            raise BoundaryError("anisette_data must be callable")
        if not app_token or not adsid:
            raise BoundaryError("Developer session needs a token and adsid")
        self._anisette_data = anisette_data
        self.app_token = app_token
        self.adsid = adsid
        self.client_info = ""

    def headers(self, extra=None):
        from datetime import datetime, timezone
        from .grandslam import XCODE_VERSION, XCODE_APP_INFO
        data = self._anisette_data()
        h = data.get_headers()
        rinfo = data.get_rinfo()
        now = datetime.now(timezone.utc)
        locale = h.get("X-Apple-Locale") or "en_US"
        headers = {
            "User-Agent": "Xcode",
            "Accept": "text/x-xml-plist",
            "Accept-Language": "en-us",
            "X-Apple-App-Info": XCODE_APP_INFO,
            "X-Xcode-Version": XCODE_VERSION,
            "X-MMe-Client-Info": self.client_info,
            "X-Apple-Locale": locale,
            "X-Apple-I-Locale": locale,
            "X-Apple-I-MD": h.get("X-Apple-I-MD", ""),
            "X-Apple-I-MD-M": h.get("X-Apple-I-MD-M", ""),
            "X-Apple-I-MD-LU": h.get("X-Apple-I-MD-LU", ""),
            "X-Apple-I-MD-RINFO": rinfo or h.get("X-Apple-I-MD-RINFO", ""),
            "X-Apple-I-Client-Time": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "X-Apple-I-TimeZone": h.get("X-Apple-I-TimeZone") or "UTC",
            "loc": "en_US",
            "X-Mme-Device-Id": h.get("X-Mme-Device-Id", ""),
            "X-Apple-I-SRL-NO": h.get("X-Apple-I-SRL-NO", "0"),
            "X-Apple-Client-App-Name": "Xcode",
            "X-Apple-GS-Token": self.app_token,
            "X-Apple-I-Identity-Id": self.adsid,
        }
        if extra:
            headers.update(extra)
        # Providers may return routing info as a JSON integer. Normalize just
        # known numeric fields. Never serialize arbitrary objects or reflect
        # their repr in diagnostics, and reject header injection locally.
        for name, value in headers.items():
            if name in {"X-Apple-I-MD-RINFO", "X-Apple-I-Identity-Id"} and type(value) is int and value >= 0:
                value = str(value)
            if not isinstance(value, str) or any(c in value for c in "\r\n\0"):
                raise protocol_error("developer-invalid-header")
            headers[name] = value
        return headers

    def request(self, endpoint, body=None, ios=True):
        """POST an XML plist; return the response dict.

        Raises DeveloperError on resultCode != 0. The body is the
        endpoint's keys; the envelope (clientId, protocolVersion,
        requestId, userLocale) is added here.
        """
        substages = {
            "listTeams": "developer-list-teams",
            "listAllDevelopmentCerts": "developer-list-certificates",
            "submitDevelopmentCSR": "developer-submit-csr",
            "revokeDevelopmentCert": "developer-revoke-certificate",
            "listDevices": "developer-list-devices",
            "addDevice": "developer-add-device",
            "listAppIds": "developer-list-appids",
            "addAppId": "developer-add-appid",
            "listApplicationGroups": "developer-list-app-groups",
            "addApplicationGroup": "developer-add-app-group",
            "updateAppId": "developer-enable-app-group",
            "assignApplicationGroupToAppId": "developer-assign-app-group",
            "downloadTeamProvisioningProfile": "developer-download-profile",
        }
        operation = substages.get(endpoint, "developer-request")
        attempt = 1
        while True:
            with diagnostic_substage(operation):
                try:
                    return self._request(endpoint, body, ios)
                except Exception as exc:
                    exc._mirsa_developer_operation = operation
                    if not (endpoint in READ_ONLY_ENDPOINTS and attempt < MAX_ATTEMPTS
                            and retryable_transport_error(exc)):
                        raise
            # Bounded: read-only lookups only, one extra attempt, capped
            # backoff. Account-changing requests (CSR, add/revoke, update,
            # assign) are never resent.
            delay = min(RETRY_BACKOFF * attempt, RETRY_BACKOFF_CAP)
            print("Network problem during " + operation + ". Retrying this read-only request once in %ds." % delay, flush=True)
            time.sleep(delay)
            attempt += 1

    def _request(self, endpoint, body, ios):
        from .net import request as net_request
        path = ("ios/" if ios else "") + endpoint + ".action"
        url = BASE + path + "?clientId=" + CLIENT_ID
        require_https(url, DEV_HOSTS)
        envelope = {"clientId": CLIENT_ID, "protocolVersion": PROTOCOL_VERSION,
                    "requestId": _upper_uuid(), "userLocale": ["en_US"]}
        if body:
            envelope.update(body)
        with diagnostic_substage("developer-request-body"):
            blob = plistlib.dumps(envelope)
        with diagnostic_substage("developer-headers"):
            headers = self.headers({"Content-Type": "text/x-xml-plist"})
        resp = net_request(url, hosts=DEV_HOSTS, data=blob, headers=headers)
        try:
            # Explicit format is necessary for headerless XML dictionaries.
            # Both current reference clients accept plist and JSON responses.
            with diagnostic_substage("developer-response-parse"):
                value = decode_response(resp)
            with diagnostic_substage("developer-response-status"):
                code = apple_numeric_code(value.get("resultCode"))
                if code is None:
                    raise protocol_error("developer-missing-result-code")
                if code != 0:
                    raise DeveloperError(code)
                if value.get("errors"):
                    raise protocol_error("developer-rejected-response")
            return value
        except Exception as exc:
            annotate_http_error(exc, getattr(resp, "http_status", None), url)
            raise

    def get(self, endpoint, body=None, ios=True):
        return self.request(endpoint, body, ios=ios)
