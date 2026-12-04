"""GrandSlam SRP exchange core. NOT a finished Apple account login flow.

No network default, no password logging/persistence, no v1 anisette fallback.
A caller supplies fresh, consented anisette CPD and an Apple-only transport.
2FA, app-token derivation and anisette provisioning are deliberately not invented.
"""
import hashlib
import hmac
import json
import os
import plistlib
import sys
from dataclasses import dataclass, field
from urllib.parse import urlsplit
from .errors import BoundaryError
from .net import request, require_https, diagnostic_substage

GSA_LOOKUP = "https://gsa.apple.com/grandslam/GsService2/lookup"
APPLE_HOSTS = {"gsa.apple.com"}
CPD_KEYS = {"X-Apple-I-MD", "X-Apple-I-MD-M", "X-Apple-I-MD-LU", "X-Apple-I-MD-RINFO",
            "X-Apple-I-Client-Time", "X-Apple-I-TimeZone", "loc", "X-Mme-Device-Id",
            "X-Apple-I-SRL-NO", "X-Apple-Client-App-Name", "X-Apple-I-SRL-NO"}


@dataclass(repr=False)
class AuthExchange:
    """A verified SRP exchange may STILL require 2FA. Never equate it to login."""
    status: str
    payload: dict = field(repr=False)

    def __repr__(self):
        return "AuthExchange(<redacted>)"


class AppleTransport:
    """Opt-in network adapter. Not used by CLI while device flow is incomplete."""
    def lookup(self):
        bag = plistlib.loads(request(GSA_LOOKUP, hosts=APPLE_HOSTS))
        url = bag["urls"]["gsService"]
        require_https(url, APPLE_HOSTS)
        return url

    def exchange(self, url, envelope):
        require_https(url, APPLE_HOSTS)
        return plistlib.loads(request(url, hosts=APPLE_HOSTS,
            data=plistlib.dumps(envelope), headers={"Content-Type": "text/x-xml-plist",
            "Accept": "*/*", "User-Agent": "akd/1.0"}))


def password_key(password, salt, iterations, protocol):
    if protocol not in {"s2k", "s2k_fo"}:
        raise BoundaryError("Unsupported GrandSlam password protocol")
    if not isinstance(salt, bytes) or not 8 <= len(salt) <= 64:
        raise BoundaryError("Invalid SRP salt")
    if type(iterations) is not int or not 1000 <= iterations <= 1000000:
        raise BoundaryError("Unsafe PBKDF2 iteration count")
    digest = hashlib.sha256(password.encode("utf-8")).digest()
    if protocol == "s2k_fo":
        digest = digest.hex().encode("ascii")
    return hashlib.pbkdf2_hmac("sha256", digest, salt, iterations, 32)


def _srp():
    # Pinned MIT srp 1.0.22. Force its pure Python backend, not ctypes/libcrypto.
    # Global mode flags are configured once; this source CLI is single threaded.
    if "srp" not in sys.modules:
        # Parent initializer must not probe its optional ctypes/libcrypto backend.
        sys.modules.setdefault("srp._ctsrp", None)
    from srp import _pysrp as s
    s.rfc5054_enable()
    s.no_username_in_x()
    return s


def decrypt_payload(key, encrypted):
    """Decode only bounded verified-session data; never log decrypted contents.

    Apple may omit the XML declaration (even the outer plist element). Explicit
    XML format bypasses plistlib's header sniffing, as in the public GSA reference.
    Binary plist (including UID) and SideSign's JSON dictionary format also work.
    """
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    from cryptography.hazmat.primitives.padding import PKCS7
    from .errors import protocol_error
    with diagnostic_substage("spd-input"):
        if not isinstance(key, bytes) or len(key) != 32:
            raise protocol_error("spd-invalid-key")
        if not isinstance(encrypted, bytes) or not encrypted or len(encrypted) % 16 or len(encrypted) > 1024**2:
            raise protocol_error("spd-invalid-ciphertext")
    with diagnostic_substage("spd-key-derive"):
        aes_key = hmac.digest(key, b"extra data key:", "sha256")
        iv = hmac.digest(key, b"extra data iv:", "sha256")[:16]
    with diagnostic_substage("spd-aes-cbc"):
        d = Cipher(algorithms.AES(aes_key), modes.CBC(iv)).decryptor()
        padded = d.update(encrypted) + d.finalize()
    with diagnostic_substage("spd-padding"):
        unpad = PKCS7(128).unpadder()
        plaintext = unpad.update(padded) + unpad.finalize()
    with diagnostic_substage("spd-parse"):
        # Ciphertext limit bounds plaintext too. No data-dependent logging or
        # fallback to upstream strings. JSON non-finite numbers are not valid JSON.
        def reject_constant(_):
            raise ValueError("Invalid JSON constant")
        try:
            if plaintext.lstrip().startswith((b"{", b"[")):
                value = json.loads(plaintext, parse_constant=reject_constant)
            else:
                fmt = plistlib.FMT_BINARY if plaintext.startswith(b"bplist00") else plistlib.FMT_XML
                value = plistlib.loads(plaintext, fmt=fmt)
        except Exception as exc:
            raise BoundaryError("Invalid verified GrandSlam payload") from exc
    with diagnostic_substage("spd-type"):
        if not isinstance(value, dict):
            raise protocol_error("spd-invalid-payload-type")
    return value


def _response(value):
    # Runtime import avoids the module dependency cycle. One status policy for
    # both injectable SRP and the shipped account flow.
    from .grandslam import GrandSlam
    return GrandSlam.check_response(value)


def srp_exchange(email, password, cpd, transport, *, consent=False, secret=None):
    """Run init/complete only. Caller MUST finish returned auth status separately.

    The injectable transport exists for offline fixtures. Actual network requires
    an explicit AppleTransport instance and fresh consented anisette data. This
    method never stores password, session key or decrypted payload to disk.
    Python strings cannot be guaranteed to be securely erased from process RAM.
    """
    if not consent:
        raise BoundaryError("Explicit third-party anisette consent required")
    if not isinstance(cpd, dict) or set(cpd) - CPD_KEYS:
        raise BoundaryError("Unexpected anisette CPD fields")
    if not {"X-Apple-I-MD", "X-Apple-I-MD-M"} <= set(cpd):
        raise BoundaryError("Fresh v3 anisette data missing")
    if any(not isinstance(v, str) or len(v) > 32768 or "\r" in v or "\n" in v for v in cpd.values()):
        raise BoundaryError("Invalid anisette data")
    s = _srp()
    private = secret if secret is not None else os.urandom(256)
    user = s.User(email, b"", hash_alg=s.SHA256, ng_type=s.NG_2048, bytes_a=private)
    _, public = user.start_authentication()
    url = transport.lookup()
    require_https(url, APPLE_HOSTS)  # Also guard an injected/untrusted URL bag.
    cp = {**cpd, "bootstrap": True, "icscrec": True, "pbe": False, "prkgen": True, "svct": "iCloud"}
    def exchange(r):
        return _response(transport.exchange(url, {"Header": {"Version": "1.0.1"}, "Request": r}))
    challenge = exchange({"A2k": public, "cpd": cp, "o": "init", "ps": ["s2k", "s2k_fo"], "u": email})
    salt, server = challenge.get("s"), challenge.get("B")
    if not isinstance(server, bytes) or not 1 <= len(server) <= 256:
        raise BoundaryError("Invalid SRP server public value")
    derived = password_key(password, salt, challenge.get("i"), challenge.get("sp"))
    user = s.User(email, derived, hash_alg=s.SHA256, ng_type=s.NG_2048, bytes_a=private)
    proof = user.process_challenge(salt, server)
    if proof is None:
        raise BoundaryError("SRP public value safety check failed")
    done = exchange({"M1": proof, "c": challenge.get("c"), "cpd": cp, "o": "complete", "u": email})
    m2 = done.get("M2")
    # srp 1.0.22 uses equality internally. Do a constant-time check ourselves.
    if not isinstance(m2, bytes) or not hmac.compare_digest(user.H_AMK, m2):
        raise BoundaryError("Apple SRP server proof invalid")
    user.verify_session(m2)
    key = user.get_session_key()
    if key is None:
        raise BoundaryError("SRP session not authenticated")
    payload = decrypt_payload(key, done.get("spd"))
    status = done["Status"].get("au", "")
    if status not in {"", "trustedDeviceSecondaryAuth", "secondaryAuth", "repair"}:
        raise BoundaryError("Unknown Apple follow-up authentication requirement")
    return AuthExchange("srp_verified" if not status else status, payload)
