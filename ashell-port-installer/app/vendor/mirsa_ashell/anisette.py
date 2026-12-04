"""Consented anisette v3 provisioning and coherent per-provider identity."""
import base64
import datetime
import hashlib
import json
import os
import plistlib
import time
import uuid
from urllib.parse import urlsplit
from .errors import BoundaryError
from .net import SERVERS_URL, public_json, require_https, request

ANISENTE_STATE_KEY = "anisette_state"
ANISENTE_MAX_AGE_SECONDS = 60


class DirectoryKV:
    """A key/value store backed by files in a private directory.

    Used to persist the anisette state plist under the wizard's private
    directory (which the StateStore already created with mode 0700).
    """

    def __init__(self, directory):
        from pathlib import Path
        self.directory = Path(directory)
        self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)

    def read(self, key):
        try:
            return (self.directory / key).read_text()
        except Exception:
            return None

    def write(self, key, value):
        (self.directory / key).write_text(value)


class AnisetteState:
    """Per-device anisette attestation (v3). Persisted as an XML plist
    with exactly two keys, under storage key "anisette_state" — the same
    kv.anisette_state = base64(XML_PLIST) format the Mirsa app uses, so
    device attestation survives the install."""

    def __init__(self, keychain_identifier=None, adi_pb=None):
        if keychain_identifier is None:
            keychain_identifier = os.urandom(16)
        if not isinstance(keychain_identifier, (bytes, bytearray)) or len(keychain_identifier) != 16:
            raise BoundaryError("Anisette keychain identifier must be 16 bytes")
        self.keychain_identifier = bytes(keychain_identifier)
        self.adi_pb = bytes(adi_pb) if adi_pb is not None else None

    def is_provisioned(self):
        return self.adi_pb is not None

    def get_md_lu(self):
        return hashlib.sha256(self.keychain_identifier).digest()

    def get_device_id(self):
        return str(uuid.UUID(bytes=self.keychain_identifier))

    def to_plist_bytes(self):
        return plistlib.dumps({"keychain_identifier": self.keychain_identifier,
                               "adi_pb": self.adi_pb if self.adi_pb is not None else b""})

    @classmethod
    def from_plist_bytes(cls, blob):
        try:
            value = plistlib.loads(blob)
        except Exception as exc:
            raise BoundaryError("Invalid anisette state") from exc
        if not isinstance(value, dict):
            raise BoundaryError("Invalid anisette state")
        identifier = value.get("keychain_identifier")
        adi = value.get("adi_pb") or None
        if not isinstance(identifier, (bytes, bytearray)) or len(identifier) != 16:
            raise BoundaryError("Anisette keychain identifier must be 16 bytes")
        if adi is not None and not isinstance(adi, (bytes, bytearray)):
            raise BoundaryError("Invalid anisette adi_pb")
        return cls(bytes(identifier), bytes(adi) if adi else None)


class AnisetteData:
    """One fresh set of anisette headers (expires after 60s)."""

    def __init__(self, headers, rinfo=None, fetched_at=None):
        self._headers = dict(headers)
        self._rinfo = rinfo
        self.fetched_at = fetched_at if fetched_at is not None else time.monotonic()

    def get_headers(self):
        return dict(self._headers)

    def get_rinfo(self):
        return self._rinfo

    def get_client_provided_data(self):
        return {"X-Mme-Device-Id": self._headers.get("X-Mme-Device-Id", ""),
                "X-Apple-I-MD": self._headers.get("X-Apple-I-MD", ""),
                "X-Apple-I-MD-M": self._headers.get("X-Apple-I-MD-M", "")}

    def needs_refresh(self):
        return (time.monotonic() - self.fetched_at) > ANISENTE_MAX_AGE_SECONDS


class NeedsProvisioning(Exception):
    pass


class IncorrectlyProvisioned(Exception):
    pass


class RemoteV3AnisetteProvider:
    """Anisette v3 over a consented remote server. Never sends the Apple
    password, account token or 2FA code — only device attestation
    (identifier, adi_pb, spim, ptm, tk)."""

    def __init__(self, url, storage, serial_number="0"):
        host = urlsplit(url).hostname
        require_https(url, {host} if host else set())
        self.url = url.rstrip("/")
        self.storage = storage
        self.serial_number = serial_number
        self._state = None
        self._data = None
        self._client_info = None

    @property
    def state(self):
        if self._state is None:
            raw = self.storage.read(ANISENTE_STATE_KEY) if hasattr(self.storage, "read") else None
            if raw:
                try:
                    self._state = AnisetteState.from_plist_bytes(base64.b64decode(raw))
                except Exception:
                    self._state = AnisetteState()
            else:
                self._state = AnisetteState()
        return self._state

    def _save_state(self):
        blob = base64.b64encode(self.state.to_plist_bytes()).decode("ascii")
        if hasattr(self.storage, "write"):
            self.storage.write(ANISENTE_STATE_KEY, blob)

    def get_client_info(self):
        if self._client_info is not None:
            return dict(self._client_info)
        blob = request(self.url + "/v3/client_info", hosts={urlsplit(self.url).hostname})
        value = json.loads(blob)
        info = {"client_info": value.get("client_info", ""), "user_agent": value.get("user_agent", "")}
        if not info["client_info"] or not info["user_agent"]:
            raise BoundaryError("Anisette server client info missing")
        self._client_info = info
        return dict(info)

    def fetch_headers(self, sim=None):
        """POST /v3/get_headers. With sim, this is a resync."""
        state = self.state
        body = {"identifier": base64.b64encode(state.keychain_identifier).decode("ascii"),
                "adi_pb": base64.b64encode(state.adi_pb).decode("ascii") if state.adi_pb else ""}
        if sim is not None:
            body["sim"] = sim
            body["device_id"] = state.get_device_id()
            body["md_lu"] = state.get_md_lu().hex()
        blob = request(self.url + "/v3/get_headers", hosts={urlsplit(self.url).hostname},
                       data=json.dumps(body).encode("utf-8"),
                       headers={"Content-Type": "application/json", "Accept": "application/json"})
        value = json.loads(blob)
        if isinstance(value, dict) and value.get("result") == "error":
            message = str(value.get("message", ""))
            if "-45061" in message:
                raise IncorrectlyProvisioned("Anisette state incorrectly provisioned")
            raise BoundaryError("Anisette server refused headers")
        # v3 providers return attestation only. Identity belongs to our seed,
        # never to a shared server (even if a server supplies these fields).
        headers = {k: value[k] for k in ("X-Apple-I-MD", "X-Apple-I-MD-M", "X-Apple-I-MD-RINFO") if k in value}
        headers.update(self.provisioning_headers())
        if not headers.get("X-Apple-I-MD") or not headers.get("X-Apple-I-MD-M"):
            raise BoundaryError("Anisette server headers incomplete")
        self._data = AnisetteData(headers, rinfo=value.get("X-Apple-I-MD-RINFO"))
        return self._data

    def get_anisette_data(self):
        if self._data is not None and not self._data.needs_refresh():
            return self._data
        if not self.state.is_provisioned():
            raise NeedsProvisioning("Anisette not provisioned")
        try:
            return self.fetch_headers()
        except IncorrectlyProvisioned:
            raise
        except Exception as exc:
            raise BoundaryError("Anisette headers unavailable") from exc

    def resync(self, sim):
        self._data = None
        return self.fetch_headers(sim=sim)

    def provisioning_headers(self):
        state = self.state
        return {"X-Apple-I-MD-LU": state.get_md_lu().hex(),
                "X-Mme-Device-Id": state.get_device_id(),
                "X-Apple-I-Client-Time": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "X-Apple-I-TimeZone": "UTC", "X-Apple-Locale": "en_US"}

    def provision(self, grandslam, force_reset=False):
        """Run the v3 provisioning dialogue. Needs the GrandSlam bag for
        midStart/midFinishProvisioning URLs."""
        from .websocket import WebSocketClient
        if force_reset:
            self._state = AnisetteState()
            self._save_state()
        state = self.state
        start_url = grandslam.get_url("midStartProvisioning")
        finish_url = grandslam.get_url("midFinishProvisioning")
        ws_url = self.url.replace("https://", "wss://", 1).replace("http://", "ws://", 1)
        ws = WebSocketClient().connect(ws_url + "/v3/provisioning_session")
        phase = "GiveIdentifier"
        transitions = {"GiveIdentifier": "GiveStartProvisioningData",
                       "GiveStartProvisioningData": "GiveEndProvisioningData",
                       "GiveEndProvisioningData": "ProvisioningSuccess"}
        try:
            while True:
                message = ws.recv_text()
                if message is None:
                    raise BoundaryError("Anisette provisioning closed")
                value = json.loads(message)
                result = value.get("result")
                if result in transitions or result == "ProvisioningSuccess":
                    if result != phase:
                        raise BoundaryError("Anisette provisioning out of order")
                    phase = transitions.get(result)
                if result == "GiveIdentifier":
                    ws.send_text(json.dumps({"identifier": base64.b64encode(state.keychain_identifier).decode("ascii")}))
                elif result == "GiveStartProvisioningData":
                    headers = self.provisioning_headers()
                    resp = grandslam.plist_request(start_url, {"Header": {}, "Request": {}},
                                                   extra_headers=headers)
                    spim = resp.get("Response", {}).get("spim") if isinstance(resp, dict) else None
                    if not spim:
                        raise BoundaryError("Anisette start provisioning failed")
                    ws.send_text(json.dumps({"spim": spim}))
                elif result == "GiveEndProvisioningData":
                    cpim = value.get("cpim")
                    if not cpim:
                        raise BoundaryError("Anisette end provisioning data missing")
                    headers = self.provisioning_headers()
                    resp = grandslam.plist_request(finish_url, {"Header": {}, "Request": {"cpim": cpim}},
                                                   extra_headers=headers)
                    r = resp.get("Response", {}) if isinstance(resp, dict) else {}
                    ptm, tk = r.get("ptm"), r.get("tk")
                    if not ptm or not tk:
                        raise BoundaryError("Anisette finish provisioning failed")
                    ws.send_text(json.dumps({"ptm": ptm, "tk": tk}))
                elif result == "ProvisioningSuccess":
                    adi = value.get("adi_pb")
                    if not adi:
                        raise BoundaryError("Anisette provisioning returned no adi_pb")
                    decoded = base64.b64decode(adi, validate=True)
                    if not decoded:
                        raise BoundaryError("Anisette provisioning returned empty adi_pb")
                    state.adi_pb = decoded
                    self._save_state()
                    self._data = None
                    return self.get_anisette_data()
                elif result in ("Timeout", "InvalidIdentifier"):
                    raise BoundaryError("Anisette provisioning rejected")
                elif result in ("StartProvisioningError", "EndProvisioningError"):
                    raise BoundaryError("Anisette provisioning failed")
                else:
                    raise BoundaryError("Anisette provisioning unexpected reply")
        finally:
            ws.close()


DISCLOSURE = {
    "en": "An external anisette service receives your IP address and per-device attestation material. "
          "Never send it your Apple password, account token or verification code. Consent is optional; "
          "installation cannot continue without a compatible service. No server will be contacted here.",
    "ar": "خدمة أنيسيت الخارجية بتشوف عنوان الإنترنت وبيانات إثبات خاصة بالجهاز. "
          "كلمة سر آبل والتوكن ورمز التحقق ما لازم يروحوا إلها. الموافقة اختيارية. "
          "التثبيت بحاجة خدمة متوافقة. هالأمر ما بيتصل بأي سيرفر من القائمة.",
}


def servers():
    data = public_json(SERVERS_URL)
    out = []
    for s in data.get("servers", []):
        a = s.get("address", "")
        url = a if a.startswith("https://") else "https://" + a
        parsed = urlsplit(url)
        if not parsed.hostname or parsed.path not in ("", "/") or parsed.query:
            continue
        try:
            require_https(url, {parsed.hostname})
        except (BoundaryError, ValueError):
            continue
        # kind is metadata, not a runtime guarantee of any anisette protocol.
        out.append({"name": str(s.get("name", "")), "url": url.rstrip("/"), "kind": s.get("kind")})
    return out


def consent_record(server, answer, language="en"):
    """Pure validation, no I/O. Never silently rotate to an unconsented server."""
    expected = "موافق" if language == "ar" else "I AGREE"
    if answer != expected:
        raise BoundaryError("Third-party consent was not granted")
    host = urlsplit(server).hostname
    require_https(server, {host} if host else set())
    return {"server": server, "consented_at": datetime.datetime.now(datetime.timezone.utc).isoformat()}
