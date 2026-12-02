"""Xcode's private developer-services API (developerservices2.apple.com).

Undocumented. Every call is a POST of an XML plist to
https://developerservices2.apple.com/services/QH65B2/{ios/}<Endpoint>.action?clientId=XABBG36SBA
with fresh anisette headers + the xcode.auth app token + the adsid.
The `ios/` path segment is present for every endpoint EXCEPT listTeams.
"""

import json
import plistlib
import uuid

from .errors import BoundaryError
from .net import DEV_HOSTS, require_https

CLIENT_ID = "XABBG36SBA"
PROTOCOL_VERSION = "QH65B2"
BASE = "https://developerservices2.apple.com/services/QH65B2/"


class DeveloperError(BoundaryError):
    """A developer-services error. `code` is Apple's resultCode."""

    def __init__(self, code, message="Apple developer request failed"):
        super().__init__(message)
        self.code = code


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

    def headers(self, extra=None):
        from datetime import datetime, timezone
        data = self._anisette_data()
        h = data.get_headers()
        rinfo = data.get_rinfo()
        now = datetime.now(timezone.utc)
        headers = {
            "X-Apple-I-MD": h.get("X-Apple-I-MD", ""),
            "X-Apple-I-MD-M": h.get("X-Apple-I-MD-M", ""),
            "X-Apple-I-MD-LU": h.get("X-Apple-I-MD-LU", ""),
            "X-Apple-I-MD-RINFO": rinfo or h.get("X-Apple-I-MD-RINFO", ""),
            "X-Apple-I-Client-Time": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "X-Apple-I-TimeZone": "GMT",
            "loc": "en_US",
            "X-Mme-Device-Id": h.get("X-Mme-Device-Id", ""),
            "X-Apple-I-SRL-NO": h.get("X-Apple-I-SRL-NO", "0"),
            "X-Apple-Client-App-Name": "Xcode",
            "X-Apple-GS-Token": self.app_token,
            "X-Apple-I-Identity-Id": self.adsid,
        }
        if extra:
            headers.update(extra)
        return headers

    def request(self, endpoint, body=None, ios=True):
        """POST an XML plist; return the response dict.

        Raises DeveloperError on resultCode != 0. The body is the
        endpoint's keys; the envelope (clientId, protocolVersion,
        requestId, userLocale) is added here.
        """
        from .net import request as net_request
        path = ("ios/" if ios else "") + endpoint + ".action"
        url = BASE + path + "?clientId=" + CLIENT_ID
        require_https(url, DEV_HOSTS)
        envelope = {"clientId": CLIENT_ID, "protocolVersion": PROTOCOL_VERSION,
                    "requestId": _upper_uuid(), "userLocale": ["en_US"]}
        if body:
            envelope.update(body)
        blob = plistlib.dumps(envelope)
        resp = net_request(url, hosts=DEV_HOSTS, data=blob,
                           headers=self.headers({"Content-Type": "text/x-xml-plist"}))
        try:
            value = plistlib.loads(resp)
        except Exception as exc:
            raise DeveloperError(-1, "Developer response is not a plist") from exc
        code = value.get("resultCode", -1)
        if code != 0:
            raise DeveloperError(code, value.get("userString")
                                 or value.get("resultString")
                                 or "Apple developer request failed")
        return value

    def get(self, endpoint, body=None, ios=True):
        return self.request(endpoint, body, ios=ios)
