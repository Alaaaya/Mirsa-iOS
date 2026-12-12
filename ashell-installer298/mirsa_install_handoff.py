"""Mirsa a-Shell installer -> native Mirsa one-time handoff (MirsaInstallHandoff/v1).

Producer half of ios-app/Apps/MirsaInstallHandoff.swift. Importing starts nothing.

Flow inside one installer run (pairing, sign-in, install, handoff in one go):
  1. new_binding(): random 32-byte key + 64-hex handoff ID + short expiry, bound to
     the exact target identity (bundle, team, TEAM.bundle application identifier).
  2. inject_binding(): before signing, add MirsaInstallHandoff.plist to the app root,
     so the code signature seals it. The installer never reuses a binding.
  3. after iOS confirms the install: seal() pairing + developer session with
     AES-256-GCM under HKDF-SHA256(key, salt=handoff ID), AAD = bound identity, and
     deliver() ONLY that ciphertext into Mirsa's own container over the paired
     device connection (house_arrest VendContainer). No network, URL or Documents.
  4. Mirsa consumes it once on first launch, validates the session with Apple before
     activating it, and records the handoff as consumed.

Never print or log keys, tokens, pairing bytes or the sealed envelope.
"""
import base64
import hashlib
import io
import json
import os
import plistlib
import re
import time
import zipfile

DOMAIN = "MirsaInstallHandoff/v1"
BUNDLE_FILE = "MirsaInstallHandoff.plist"
INBOX_DIR = "Library/Application Support/MirsaInstallHandoff"
INBOX_PATH = INBOX_DIR + "/inbox.json"
LIFETIME = 1800  # seconds; Swift MirsaInstallHandoff.maximumLifetime
ANISETTE_URLS = ("https://ani.sidestore.io", "https://new.ani.sidestore.io",
                 "https://mac-ani.jkcoxson.com", "https://ani.iloader.app")
HOUSE_ARREST = ("com.apple.mobile.house_arrest.shim.remote",)
_ID = re.compile(r"[A-Za-z0-9.-]{1,255}")


class HandoffError(Exception):
    """Fixed-vocabulary failure; never carries secret material."""


def _identifier(value):
    if not isinstance(value, str) or not _ID.fullmatch(value):
        raise HandoffError("invalid-identity")
    return value


def new_binding(bundle_id, team_id, now=None, lifetime=LIFETIME, rand=os.urandom):
    _identifier(bundle_id); _identifier(team_id)
    if not 60 <= lifetime <= LIFETIME:
        raise HandoffError("invalid-lifetime")
    created = int(time.time() if now is None else now)
    return {"v": 1, "handoff_id": rand(32).hex(), "key": rand(32), "created_at": created,
            "expires_at": created + lifetime, "bundle_id": bundle_id, "team_id": team_id,
            "application_identifier": team_id + "." + bundle_id}


def binding_plist(binding):
    return plistlib.dumps(binding, fmt=plistlib.FMT_XML, sort_keys=True)


def aad(binding):
    parts = [DOMAIN, binding["handoff_id"], str(binding["created_at"]), str(binding["expires_at"]),
             binding["bundle_id"], binding["team_id"], binding["application_identifier"]]
    return ("\n".join(parts) + "\n").encode("ascii")


def derive_key(binding):
    """HKDF-SHA256 (RFC 5869), identical to CryptoKit HKDF<SHA256>.deriveKey."""
    import hmac
    salt = bytes.fromhex(binding["handoff_id"])
    prk = hmac.new(salt, binding["key"], hashlib.sha256).digest()
    info = (DOMAIN + "/key").encode("ascii")
    return hmac.new(prk, info + b"\x01", hashlib.sha256).digest()


def canonical(obj):
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def session_json(email, adsid, token, duration, expiry, team_id, anisette_url, anisette_state_xml):
    """Exact TokenState shape rust-core/src/sideload/token_session.rs accepts."""
    if anisette_url not in ANISETTE_URLS:
        raise HandoffError("anisette-provider-not-supported")
    state = plistlib.loads(anisette_state_xml)
    if (set(state) != {"keychain_identifier", "adi_pb"} or len(state["keychain_identifier"]) != 16
            or not state["adi_pb"]):
        raise HandoffError("anisette-state-invalid")
    adsid = str(adsid)
    if not adsid.isdigit() or (len(adsid) > 1 and adsid.startswith("0")) or "@" not in email:
        raise HandoffError("session-invalid")
    return canonical({"schema_version": 1, "email": email, "adsid": adsid, "xcode_auth_token": token,
                      "token_duration": int(duration), "token_expiry": int(expiry), "team_id": team_id,
                      "anisette_url": anisette_url,
                      "anisette_state": base64.b64encode(anisette_state_xml).decode("ascii")})


def seal(binding, pairing_xml=None, session=None, nonce=None):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    if pairing_xml is None and session is None:
        raise HandoffError("nothing-to-hand-over")
    payload = {"v": 1}
    if pairing_xml is not None:
        payload["pairing"] = base64.b64encode(pairing_xml).decode("ascii")
    if session is not None:
        payload["session"] = session
    nonce = os.urandom(12) if nonce is None else nonce
    sealed = AESGCM(derive_key(binding)).encrypt(nonce, canonical(payload).encode("ascii"), aad(binding))
    return canonical({"v": 1, "handoff_id": binding["handoff_id"],
                      "nonce": base64.b64encode(nonce).decode("ascii"),
                      "ciphertext": base64.b64encode(sealed[:-16]).decode("ascii"),
                      "tag": base64.b64encode(sealed[-16:]).decode("ascii")}).encode("ascii")


def open_inbox(inbox, binding, now):
    """Reference receiver (mirrors MirsaInstallHandoff.open). Used by tests only."""
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    if not (binding["created_at"] - 30 <= now < binding["expires_at"]):
        raise HandoffError("expired")
    o = json.loads(inbox)
    if set(o) != {"v", "handoff_id", "nonce", "ciphertext", "tag"} or o["v"] != 1 or o["handoff_id"] != binding["handoff_id"]:
        raise HandoffError("invalid")
    nonce, ct, tag = (base64.b64decode(o[k]) for k in ("nonce", "ciphertext", "tag"))
    if len(nonce) != 12 or len(tag) != 16:
        raise HandoffError("invalid")
    plain = AESGCM(derive_key(binding)).decrypt(nonce, ct + tag, aad(binding))
    return json.loads(plain)


def inject_binding(src_ipa, dst_ipa, binding):
    """Copy the IPA adding <App>.app/MirsaInstallHandoff.plist BEFORE signing."""
    with zipfile.ZipFile(src_ipa) as zin:
        roots = sorted({n.split("/")[1] for n in zin.namelist()
                        if n.startswith("Payload/") and n.count("/") >= 2 and n.split("/")[1].endswith(".app")})
        if len(roots) != 1:
            raise HandoffError("ipa-layout")
        target = "Payload/%s/%s" % (roots[0], BUNDLE_FILE)
        if target in zin.namelist():
            raise HandoffError("ipa-already-has-handoff")
        with zipfile.ZipFile(dst_ipa, "w", zipfile.ZIP_DEFLATED) as zout:
            for info in zin.infolist():
                zout.writestr(info, zin.read(info))
            entry = zipfile.ZipInfo(target, date_time=time.gmtime(binding["created_at"])[:6])
            entry.external_attr = 0o100644 << 16
            zout.writestr(entry, binding_plist(binding))
    return target


def deliver(session, bundle_id, inbox, timeout=60):
    """Write ONLY the ciphertext into Mirsa's own container (house_arrest VendContainer)."""
    from device_transport.device.services import Afc, AfcError, ServiceConn
    conn = ServiceConn.open(session, HOUSE_ARREST, timeout=timeout)
    try:
        reply = conn.request({"Command": "VendContainer", "Identifier": _identifier(bundle_id)}, timeout=timeout)
        if reply.get("Status") != "Complete" or "Error" in reply:
            raise HandoffError("container-unavailable")
        afc = Afc(conn)
        try:
            afc.mkdir(INBOX_DIR, timeout=timeout)
        except AfcError as error:
            if error.code != 16:  # ObjectExists
                raise
        afc.write_file(INBOX_PATH, io.BytesIO(inbox), len(inbox), timeout=timeout)
        back = afc.read_file(INBOX_PATH, len(inbox) + 1, timeout=timeout)
        if back != inbox:
            raise HandoffError("container-write-mismatch")
    finally:
        try:
            conn.close()
        except Exception:
            pass
