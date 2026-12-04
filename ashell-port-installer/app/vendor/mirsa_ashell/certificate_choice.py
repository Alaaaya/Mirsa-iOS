"""Explicit named certificate recovery, reached only inside an approved attempt.

No automatic revocation. Metadata is untrusted terminal input. Private keys
are read locally, never uploaded or printed. Existing auth code stays untouched.
"""
from collections import Counter
from datetime import datetime, timezone
import os
from pathlib import Path
import re
import stat
import unicodedata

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
    # Preserve visible user names, including Arabic. Never emit terminal controls,
    # explicit bidi formatting, format/invisible characters or variation selectors.
    invisible = {0x034F, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x2800, 0x3164, 0xFFA0}
    def visible(c):
        n = ord(c)
        return (c.isprintable() and not unicodedata.category(c).startswith("C")
                and n not in invisible and not 0xFE00 <= n <= 0xFE0F
                and not 0xE0100 <= n <= 0xE01EF)
    value = "".join(c if visible(c) else "?" for c in value[:160])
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
    # Show portal creation when available, with explicit X.509 fallback.
    created = getattr(cert, "creation_date", None)
    if isinstance(created, datetime):
        created = created.isoformat()
    if not isinstance(created, str) or not created:
        created = ("X509 " + parsed.not_valid_before.isoformat() + "Z") if parsed else ""
    expiry = parsed.not_valid_after.isoformat() + "Z" if parsed else ""
    return ("الاسم " + safe_text(name) + " | الإنشاء (X509 = بداية الصلاحية) " + safe_text(created)
            + " | الجهاز " + safe_text(getattr(cert, "machine_name", ""))
            + " | الرقم التسلسلي " + safe_text(getattr(cert, "serial_number", ""))
            + " | الانتهاء " + safe_text(expiry))


def serial_identity(cert):
    serial = cert.serial_number
    # Send the exact server serial only; canonical form is for collision checks.
    if not isinstance(serial, str) or not re.fullmatch(r"[0-9A-Fa-f]{1,64}", serial):
        return None
    return serial.lstrip("0").upper() or "0"


def local_keys(home):
    """Fixed relevant dirs only, no recursive scan, symlinks or broad home reads."""
    root = Path(home) if home is not None else None
    if root is None:
        return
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
    for dirname in ("signing", "keys", "identities"):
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


def eligible(cert, team):
    """Mutation requires a real DER identity, exact serial and one matching OU."""
    team_id = getattr(team, "team_id", None)
    if not isinstance(team_id, str) or not re.fullmatch(r"[A-Z0-9]{10}", team_id):
        return False
    parsed = parsed_certificate(cert)
    serial = serial_identity(cert)
    if parsed is None or serial is None or int(serial, 16) != parsed.serial_number:
        return False
    ous = parsed.subject.get_attributes_for_oid(NameOID.ORGANIZATIONAL_UNIT_NAME)
    return len(ous) == 1 and ous[0].value == team_id


def choose_one(certs, choose, team):
    from mirsa_tui import Prompt
    if not callable(choose):
        raise BoundaryError("لم يتم التأكيد. لم تُلغَ أي شهادة.")
    emit("خطأ أبل 7460: وصلت لحد شهادات التطوير. لا يتم إلغاء أي شهادة تلقائياً.")
    counts = Counter(serial_identity(c) for c in certs)
    options = [("إلغاء العملية بدون إلغاء شهادات", "")]
    available = {}
    lines = ["اختر شهادة واحدة بالاسم والجهاز والرقم التسلسلي الكامل.",
             "تحذير: التطبيقات الموقعة بالشهادة المختارة قد تتوقف، ومنها مرسى أو SideStore.",
             "عدم الاختيار أو انتهاء المهلة يلغي العملية بدون إلغاء أي شهادة."]
    for i, cert in enumerate(certs):
        label = metadata(cert)
        identity = serial_identity(cert)
        allowed = eligible(cert, team) and counts[identity] == 1
        lines.append(label + ("" if allowed else " | غير قابلة للاختيار: هوية غير مؤكدة"))
        if allowed:
            token = "certificate-" + str(i)
            options.append((str(i + 1) + ") " + label, token))
            available[token] = cert
    selection = choose(Prompt("\n".join(lines), kind="choice", options=tuple(options)))
    selected = available.get(selection) if isinstance(selection, str) else None
    if selected is None:
        raise BoundaryError("لم يتم الاختيار. لم تُلغَ أي شهادة.")
    # A distinct second choice screen. Cancel is the initial focused action.
    confirm = choose(Prompt(
        "تأكيد إلغاء هذه الشهادة فقط\n" + metadata(selected)
        + "\nتحذير: كل تطبيق يستخدم هالشهادة ممكن يتوقف، ومنها مرسى أو SideStore."
        + "\nإذا مو متأكد، اختار إلغاء العملية. ما رح نلغي غير هالشهادة.",
        kind="choice", options=(("إلغاء العملية بدون إلغاء شهادات", ""),
                                ("إلغاء هالشهادة", "revoke-selected-certificate"))))
    if confirm != "revoke-selected-certificate":
        raise BoundaryError("لم يتم تأكيد الإلغاء. لم تُلغَ أي شهادة.")
    return selected


def revalidate_selected(session, team, selected):
    certs = certificates(session, team)
    identity = serial_identity(selected)
    matches = [cert for cert in certs if serial_identity(cert) == identity]
    if (len(matches) != 1 or not eligible(matches[0], team)
            or matches[0].serial_number != selected.serial_number
            or matches[0].cert_der != selected.cert_der
            or matches[0].certificate_id != selected.certificate_id
            or metadata(matches[0]) != metadata(selected)):
        raise BoundaryError("تغيرت الشهادة المختارة أو اختفت. توقفت العملية بدون إلغاء.")
    return matches[0]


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
    quota_context = None
    try:
        request_id = p.submit_development_csr(session, team, csr)
    except DeveloperError as quota:
        if quota.code != 7460:
            raise
        quota_context = quota
        emit("خطأ أبل 7460: لا يوجد مكان لشهادة جديدة. لن نلغي شيئاً بدون اختيارك وتأكيدك.")
        # Refresh quota state and try existing-key reuse again before any prompt.
        certs = certificates(session, team)
        found = matching_key(certs, key, home)
        if found is not None:
            return found
        selected = choose_one(certs, choose, team)
        current = revalidate_selected(session, team, selected)
        emit("سيتم إلغاء الشهادة التي أكّدتها فقط. لا توجد إعادة تلقائية.")
        # A failed/uncertain mutation stops here. Never choose another certificate.
        p.revoke_development_cert(session, team, current.serial_number,
                                  selected=current, confirmed=True)
        # A success response alone is not sufficient for a new CSR.
        remaining = certificates(session, team)
        if any(not eligible(cert, team) for cert in remaining):
            raise BoundaryError("تعذر التحقق من قائمة الشهادات بعد الإلغاء. لا يوجد طلب جديد.")
        if any(serial_identity(cert) == serial_identity(current)
               or cert.cert_der == current.cert_der
               or (current.certificate_id and cert.certificate_id == current.certificate_id)
               for cert in remaining):
            raise BoundaryError("لم يتأكد اختفاء الشهادة الملغاة. لا يوجد طلب جديد أو إعادة.")
        emit("تم التأكد من إلغاء الشهادة المختارة. طلب شهادة جديدة مرة واحدة فقط.")
        # Exactly one post-confirmation CSR. Any error propagates with quota context.
        request_id = p.submit_development_csr(session, team, csr)
    emit("Certificate: requested. Reading it back.")
    try:
        for cert in certificates(session, team):
            if cert.certificate_id == request_id and valid_match(cert, key):
                emit("Certificate: new certificate ready.")
                return cert, key
        raise BoundaryError("New certificate not available; stopped without another CSR")
    except (Exception, KeyboardInterrupt) as exc:
        # Recovery may have left the 7460 handler before readback fails.
        if quota_context is not None:
            raise exc from quota_context
        raise
