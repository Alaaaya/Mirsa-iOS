"""Bounded certificate recovery, reached only inside an approved attempt.

No automatic revocation. Metadata is untrusted terminal input. Private keys
are read locally, never uploaded or printed. Existing auth code stays untouched.
"""
from collections import Counter
from datetime import datetime, timezone
import os
from pathlib import Path
import re
import stat

from cryptography import x509
from cryptography.hazmat.primitives import serialization
from cryptography.x509.oid import NameOID
from . import provisioning as p
from .devsession import DeveloperError
from .errors import BoundaryError

MAX_CERTS = 100
MAX_KEY_FILES = 64
MAX_KEY_BYTES = 32768


def safe_text(value):
    if not isinstance(value, str):
        return "(unavailable)"
    # ASCII only prevents CSI/OSC/newlines, bidi, invisible and confusable labels.
    value = "".join(c if 32 <= ord(c) <= 126 else "?" for c in value[:160])
    return value or "(unavailable)"


def parsed_certificate(cert):
    try:
        return x509.load_der_x509_certificate(cert.cert_der)
    except (ValueError, TypeError):
        return None


def public_key(key):
    return key.public_key().public_bytes(serialization.Encoding.DER,
                                         serialization.PublicFormat.SubjectPublicKeyInfo)


def valid_match(cert, key):
    parsed = parsed_certificate(cert)
    if parsed is None:
        return False
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    if not parsed.not_valid_before <= now < parsed.not_valid_after:
        return False
    return parsed.public_key().public_bytes(
        serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo) == public_key(key)


def metadata(cert):
    parsed = parsed_certificate(cert)
    name = getattr(cert, "name", "")
    if not name and parsed is not None:
        attrs = parsed.subject.get_attributes_for_oid(NameOID.COMMON_NAME)
        name = attrs[0].value if attrs else ""
    expiry = cert.expiration_date
    if parsed is not None:
        expiry = parsed.not_valid_after.isoformat() + "Z"
    elif isinstance(expiry, datetime):
        expiry = expiry.isoformat()
    return ("Name " + safe_text(name) + " | Machine " + safe_text(cert.machine_name)
            + " | Serial " + safe_text(cert.serial_number) + " | Expiry " + safe_text(expiry))


def serial_identity(cert):
    serial = cert.serial_number
    # Send the exact server serial only; canonical form is for collision checks.
    if not isinstance(serial, str) or not re.fullmatch(r"[0-9A-Fa-f]{1,64}", serial):
        return None
    return serial.lstrip("0").upper() or "0"


def local_keys(home):
    """Fixed relevant dirs only, no recursive scan, symlinks or broad home reads."""
    root = Path(home) / ".mirsa"
    def secure_dir(path):
        try:
            st = path.lstat()
            return stat.S_ISDIR(st.st_mode) and st.st_uid == os.getuid() and not st.st_mode & 0o077
        except OSError:
            return False
    if not secure_dir(root):
        return
    seen = 0
    # No archives, arbitrary sessions, tokens or credentials are parsed as keys.
    for dirname in ("signcheck", "keys", "signing", "identities"):
        directory = root / dirname
        if not secure_dir(directory):
            continue
        with os.scandir(directory) as entries:
            for entry in entries:
                seen += 1
                if seen > MAX_KEY_FILES:
                    return
                if not (entry.name.endswith((".der", ".pem", ".key"))
                        and ("key" in entry.name.lower() or dirname in ("keys", "identities"))):
                    continue
                fd = None
                try:
                    fd = os.open(entry.path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                    st = os.fstat(fd)
                    if (not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid()
                            or st.st_mode & 0o077 or st.st_size > MAX_KEY_BYTES):
                        continue
                    with os.fdopen(fd, "rb") as f:
                        fd = None
                        data = f.read(MAX_KEY_BYTES + 1)
                    if len(data) > MAX_KEY_BYTES:
                        continue
                    if data.startswith(b"-----BEGIN"):
                        key = serialization.load_pem_private_key(data, password=None)
                        # Apply the same RSA-2048 policy as the DER loader.
                        key = p.load_private_key(p.private_key_to_der(key))
                    else:
                        key = p.load_private_key(data)
                    yield key
                except (OSError, ValueError, TypeError, BoundaryError):
                    continue
                finally:
                    if fd is not None:
                        os.close(fd)


def certificates(session, team):
    certs = p.list_development_certs(session, team)
    if len(certs) > MAX_CERTS:
        raise BoundaryError("Too many certificate entries; nothing selected")
    team_id = getattr(team, "team_id", None)
    if team_id:
        for cert in certs:
            parsed = parsed_certificate(cert)
            ous = parsed.subject.get_attributes_for_oid(NameOID.ORGANIZATIONAL_UNIT_NAME) if parsed else []
            if ous and any(a.value != team_id for a in ous):
                raise BoundaryError("Certificate team does not match selected team")
    return certs


def matching_key(certs, key, home):
    for candidate in (key,):
        for cert in certs:
            if valid_match(cert, candidate):
                return cert, candidate
    for candidate in local_keys(home):
        for cert in certs:
            if valid_match(cert, candidate):
                return cert, candidate
    return None


def emit(text):
    p.emit(text)


def choose_one(certs, choose):
    from mirsa_tui import Prompt
    # Plain scrollback line first, so the reason stays visible even if the
    # full-screen choice is not drawn. Unanswered screens cancel, never revoke.
    emit("Certificate limit reached. A choice screen opens now. Default and timeout: cancel, nothing revoked.")
    counts = Counter(serial_identity(c) for c in certs)
    options = [("Cancel without revoking", "")]
    available = {}
    lines = ["Certificate limit reached. Revoking a Mirsa or SideStore certificate",
             "may stop those apps and any other apps signed with it.",
             "Choose exactly ONE by name and full serial, or cancel."]
    for i, cert in enumerate(certs):
        label = metadata(cert)
        lines.append(label)
        identity = serial_identity(cert)
        if identity is not None and counts[identity] == 1:
            token = "certificate-" + str(i)
            options.append((label, token))
            available[token] = cert
    selection = choose(Prompt("\n".join(lines), kind="choice", options=tuple(options)))
    selected = available.get(selection) if isinstance(selection, str) else None
    if selected is None:
        raise BoundaryError("Certificate limit reached; nothing revoked")
    confirm = choose(Prompt(
        "FINAL CONFIRMATION\n" + metadata(selected) +
        "\nRevoking this certificate may stop Mirsa, SideStore and other signed apps."
        "\nRevoke exactly this ONE certificate?",
        kind="choice", options=(("No, keep certificate", ""), ("Yes, revoke this one certificate", "revoke-one"))))
    if confirm != "revoke-one":
        raise BoundaryError("Certificate revocation declined; nothing revoked")
    return selected


def retrieve(session, team, key, home, choose):
    emit("Certificate: listing existing development certificates.")
    certs = certificates(session, team)
    found = matching_key(certs, key, home)
    if found is not None:
        emit("Certificate: reusing a valid existing certificate with a local key.")
        return found
    if certs:
        # A certificate whose private key is not on this device cannot sign.
        # Never revoke it implicitly; request an additional one instead.
        emit("Certificate: %d existing certificate(s), none matches a private key on this device. "
             "Requesting a new certificate; nothing is revoked." % min(len(certs), MAX_CERTS))
    else:
        emit("Certificate: none found. Requesting a new certificate.")
    csr = p.build_csr(key)
    try:
        request_id = p.submit_development_csr(session, team, csr)
    except DeveloperError as exc:
        if exc.code != 7460:
            raise
        # Refresh after the limit, then recheck locally before offering revocation.
        certs = certificates(session, team)
        found = matching_key(certs, key, home)
        if found is not None:
            return found
        selected = choose_one(certs, choose)
        # Exactly one destructive request. Errors stop immediately, no fallback.
        p.revoke_development_cert(session, team, selected.serial_number)
        request_id = p.submit_development_csr(session, team, csr)
    emit("Certificate: requested. Reading it back.")
    for cert in certificates(session, team):
        if cert.certificate_id == request_id and valid_match(cert, key):
            emit("Certificate: new certificate ready.")
            return cert, key
    raise BoundaryError("New certificate not available; stopped without another CSR")
