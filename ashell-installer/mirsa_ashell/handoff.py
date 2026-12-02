"""Compatible with Mirsa's EXISTING Setup importer, no new route.

Serializers do not perform login or claim a working account/session/device.
The explicit secret-in-IPA approval applies only to a private transient install
workspace. Never use these bytes in release packages, HTTP responses or logs.
"""
import base64
import hashlib
import json
import os
import plistlib
import shutil
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass, field
from pathlib import Path
from .errors import BoundaryError
from .security import no_symlink_path

HANDOFF_NAME = "MirsaHandoff.json"
PAIRING_NAME = "MirsaHandoff-pairing.plist"


@dataclass(repr=False)
class Handoff:
    keychain_json: bytes = field(repr=False)
    pairing_plist: bytes = field(repr=False)
    includes_saved_password: bool = False

    def __repr__(self):
        return "Handoff(<private material>)"


def serialize(email, private_key_der, certificate_der, pairing_plist, *,
              password=None, keychain_identifier=None, adi_pb=None):
    """Return original Setup dict[str,str] schema using exact, case-sensitive email.

    Password optional for key+pairing partial handoff, REQUIRED by the unchanged
    receiver's ensureSession() on a cold launch. No Python token schema is used.
    Password is never saved in installer state. Files may only be created through
    transient_workspace(), and MUST NOT be uploaded/published/shared.
    """
    from cryptography import x509
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    if not isinstance(email, str) or not email or "@" not in email or len(email) > 320:
        raise BoundaryError("Invalid Apple account identifier")
    if not isinstance(pairing_plist, bytes) or not 0 < len(pairing_plist) <= 1024**2:
        raise BoundaryError("Invalid pairing document")
    try:
        pairing = plistlib.loads(pairing_plist)
        if not isinstance(pairing, dict) or not pairing:
            raise ValueError()
        key = serialization.load_der_private_key(private_key_der, None)
        cert = x509.load_der_x509_certificate(certificate_der)
    except (ValueError, TypeError, plistlib.InvalidFileException) as exc:
        raise BoundaryError("Invalid identity or pairing material") from exc
    if not isinstance(key, rsa.RSAPrivateKey) or key.key_size < 2048:
        raise BoundaryError("Current Mirsa Rust identity requires RSA 2048 or stronger")
    pub = lambda k: k.public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
    if pub(key.public_key()) != pub(cert.public_key()):
        raise BoundaryError("Certificate does not match private signing key")
    # Canonical unencrypted PKCS#8 DER as rsa::pkcs8::DecodePrivateKey requires.
    pkcs8 = key.private_bytes(serialization.Encoding.DER, serialization.PrivateFormat.PKCS8,
                             serialization.NoEncryption())
    storage_key = "kv." + hashlib.sha256(email.encode("utf-8")).hexdigest() + "/key"
    mapping = {"appleid.email": email, storage_key: base64.b64encode(pkcs8).decode("ascii")}
    if password is not None:
        if not isinstance(password, str) or not password or len(password) > 4096:
            raise BoundaryError("Invalid account password")
        mapping["appleid.password"] = password
    if (keychain_identifier is None) != (adi_pb is None):
        raise BoundaryError("Complete provisioned anisette state required")
    if keychain_identifier is not None:
        if not isinstance(keychain_identifier, bytes) or len(keychain_identifier) != 16:
            raise BoundaryError("Anisette keychain_identifier must be 16 bytes")
        if not isinstance(adi_pb, bytes) or not 0 < len(adi_pb) <= 1024**2:
            raise BoundaryError("Invalid provisioned anisette blob")
        anisette_xml = plistlib.dumps({"keychain_identifier": keychain_identifier, "adi_pb": adi_pb}, fmt=plistlib.FMT_XML)
        mapping["kv.anisette_state"] = base64.b64encode(anisette_xml).decode("ascii")
    # No certificate/session/profile key is invented: current receiver stores only
    # private key and anisette, logs in again and finds matching cert at Apple.
    return Handoff(json.dumps(mapping, ensure_ascii=False, separators=(",", ":")).encode(),
                   pairing_plist, password is not None)


def _private_write(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())


@contextmanager
def transient_workspace(private_directory, source_app, material, *, secret_bundle_approved=False):
    """Copy app, embed exact legacy payload BEFORE signing, cleanup in finally.

    Signer and installer must execute INSIDE this context. Any signed IPA must be
    written under the yielded workspace, not elsewhere. No overwrite of source
    or persisted identity. Exceptions/cancellation clean up copied app, plaintext
    handoff and signed IPA. SIGKILL/power loss cannot execute finally, so callers
    must explicitly clean orphaned workspaces on next launch before any login.
    unlink/rmtree is NOT forensic erase on APFS and installed bundle retains its
    legacy plaintext until Mirsa updates itself. Approval does not remove risk.
    """
    if not secret_bundle_approved:
        raise BoundaryError("Explicit private secret-in-IPA handoff approval required")
    if not isinstance(material, Handoff):
        raise BoundaryError("Invalid handoff material")
    parent = no_symlink_path(private_directory)
    if parent.stat().st_mode & 0o077 or parent.stat().st_uid != os.getuid():
        raise BoundaryError("Handoff workspace must be private")
    source = no_symlink_path(source_app)
    if source.suffix != ".app" or not source.is_dir():
        raise BoundaryError("Expected a private extracted app")
    info = plistlib.loads((source / "Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != "com.alaa.mirsa" or info.get("MirsaSetupMode"):
        raise BoundaryError("Handoff may only target Mirsa directly, not Setup")
    # Refuse symlinks rather than following an app bundle outside its root.
    if any(p.is_symlink() for p in source.rglob("*")):
        raise BoundaryError("Handoff source contains symlinks")
    work = Path(tempfile.mkdtemp(prefix="handoff-transient-", dir=parent))
    try:
        app = work / "Mirsa.app"
        shutil.copytree(source, app)
        # Remove stale handoff only in our disposable copy, never original state.
        for filename in (HANDOFF_NAME, PAIRING_NAME):
            (app / filename).unlink(missing_ok=True)
        _private_write(app / HANDOFF_NAME, material.keychain_json)
        _private_write(app / PAIRING_NAME, material.pairing_plist)
        yield {"workspace": work, "app": app, "signed_ipa": work / "Mirsa-private.ipa"}
    finally:
        shutil.rmtree(work)  # Let cleanup failures surface; never silently claim erased.


def remove_orphaned_workspaces(private_directory):
    """Only own narrowly-named temporary dirs. Caller must hold StateStore lock."""
    parent = no_symlink_path(private_directory)
    removed = 0
    for p in parent.glob("handoff-transient-*"):
        if p.is_symlink() or not p.is_dir() or p.stat().st_uid != os.getuid() or p.stat().st_mode & 0o077:
            raise BoundaryError("Unexpected orphan workspace ownership or permissions")
        shutil.rmtree(p)
        removed += 1
    return removed
