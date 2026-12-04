"""Reuse validated local signing material. No login, CSR, revocation or retries.

Portal download is the existing downloadTeamProvisioningProfile operation,
never a profile deletion or blind create. Every cached or downloaded profile
passes the production CMS, expiry, team, device and certificate verifier.
"""
import hashlib
import os
from pathlib import Path
import stat
import tempfile
from . import provisioning as p, sign
from .errors import BoundaryError
from .security import no_symlink_path

MAX_PROFILE = 4 * 1024 * 1024

def read_private(path, limit):
    no_symlink_path(path)
    try:
        fd = os.open(str(path), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(f.fileno())
        if (not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid()
                or st.st_mode & 0o077 or st.st_size > limit):
            raise BoundaryError("Unsafe signing resume storage")
        data = f.read(limit + 1)
        if len(data) > limit:
            raise BoundaryError("Signing resume data too large")
        return data

def write_private(path, data):
    # Caller holds the original StateStore lock. Atomic replace makes a killed
    # write harmless; the prior complete state remains available until replace.
    no_symlink_path(path)
    if path.exists():
        read_private(path, MAX_PROFILE)
    fd, name = tempfile.mkstemp(prefix=".resume-", dir=str(path.parent))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(name, str(path))
    finally:
        try:
            os.unlink(name)
        except FileNotFoundError:
            pass

def preserve_key(private, key):
    # Never overwrite/delete the existing signing-key.der, including when a
    # matching recovered key is selected from another approved local directory.
    digest = hashlib.sha256(key.public_key().public_bytes(p.serialization.Encoding.DER,
                                     p.serialization.PublicFormat.SubjectPublicKeyInfo)).hexdigest()
    path = Path(private) / ("resume-key-" + digest + ".der")
    encoded = p.private_key_to_der(key)
    old = read_private(path, 32768)
    if old is not None:
        if p.private_key_to_der(p.load_private_key(old)) != encoded:
            raise BoundaryError("Conflicting signing resume key")
    else:
        write_private(path, encoded)

def emit(text):
    p.emit(text)


def profile_for(private, session, team, app_id, cert, udid, bundle):
    # Full context binds selection; validation is still mandatory on every use.
    context = "\0".join((team.team_id, app_id.app_id_id, udid, bundle,
                          hashlib.sha256(cert.cert_der).hexdigest()))
    path = Path(private) / ("resume-profile-" + hashlib.sha256(context.encode()).hexdigest() + ".mobileprovision")
    old = read_private(path, MAX_PROFILE)
    if old is not None:
        try:
            sign.validate_profile(old, cert.cert_der, udid, team.team_id, bundle)
        except (BoundaryError, ValueError, TypeError):
            # Expired/incompatible cache is preserved until a verified replacement
            # exists. Never use an invalid profile and never revoke anything.
            pass
        else:
            emit("Profile: reusing validated cached profile.")
            return old
        emit("Profile: cached profile no longer valid. Downloading a fresh one.")
    else:
        emit("Profile: no cached profile. Downloading.")
    encoded = p.download_team_provisioning_profile(session, team, app_id).encoded_profile
    if not isinstance(encoded, bytes) or len(encoded) > MAX_PROFILE:
        raise BoundaryError("Invalid downloaded signing profile")
    sign.validate_profile(encoded, cert.cert_der, udid, team.team_id, bundle)
    write_private(path, encoded)
    return encoded
