"""Free Apple ID provisioning: certificate, device, App IDs, App Group,
and per-bundle provisioning profiles.

Pure Python (cryptography 3.4.8 for RSA/CSR/X.509). The private key is
held in RAM only within one run by default (ALAA's decision pending);
it reaches Mirsa's Keychain only through the approved handoff import
(Part 5). Reuse-first: a certificate whose public key matches our key
is reused, never re-issued.

Bundle IDs registered on Apple are team-suffixed: the main App ID is
<bundle>.<teamId> and an extension is <main>.<teamId><suffix> (e.g.
com.alaa.mirsa.A1B2C3D4E5.liveactivity). Part 4 must rewrite
CFBundleIdentifier to these values before signing. The App Group id is
group.<main>.<teamId>.

ExtensionsBehavior: "reuse_main" (default, Mirsa parity — only the main
App ID is registered; the main profile + entitlements are reused for
every extension) or "register_all" (a profile per bundle, burns 2 App
IDs per install out of 10/week). The choice is explicit, never silent.
"""

import re
import base64
import uuid
from dataclasses import dataclass, field

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID

from .devsession import DeveloperError, DeveloperSession
from .errors import BoundaryError

MACHINE_NAME = "Mirsa"


# ---------------------------------------------------------------------------
# Small pure helpers
# ---------------------------------------------------------------------------

def team_suffixed_bundle_id(bundle, team_id):
    """<bundle>.<teamId> — the App ID Apple registers."""
    if not bundle or not team_id:
        raise BoundaryError("Bundle and team id required")
    return "%s.%s" % (bundle, team_id)


def extension_bundle_id(main_bundle, team_id, suffix):
    """<main>.<teamId><suffix> — e.g. com.alaa.mirsa.A1B2C3D4E5.liveactivity."""
    return "%s.%s%s" % (main_bundle, team_id, suffix)


def app_group_id(main_bundle, team_id):
    return "group.%s.%s" % (main_bundle, team_id)


def normalize_app_name(name):
    """Strip non-ASCII-alphanumeric; empty -> 'App'."""
    cleaned = re.sub(r"[^A-Za-z0-9]", "", name or "")
    return cleaned or "App"


def _upper_uuid():
    return str(uuid.uuid4()).upper()


def _cert_public_key_bytes(cert_der):
    cert = x509.load_der_x509_certificate(cert_der)
    return cert.public_key().public_bytes(
        serialization.Encoding.DER,
        serialization.PublicFormat.SubjectPublicKeyInfo)


# ---------------------------------------------------------------------------
# Data
# ---------------------------------------------------------------------------

@dataclass
class Team:
    team_id: str
    name: str
    type: str = ""
    status: str = ""


@dataclass
class DevelopmentCertificate:
    certificate_id: str
    serial_number: str
    machine_id: str
    machine_name: str
    cert_der: bytes
    expiration_date: object = None
    name: str = ""


@dataclass
class AppId:
    app_id_id: str
    identifier: str
    name: str
    features: dict = field(default_factory=dict)


@dataclass
class Profile:
    profile_id: str
    uuid: str
    name: str
    encoded_profile: bytes
    app_id_id: str
    expiration_date: object = None


# ---------------------------------------------------------------------------
# Certificate: key + CSR + retrieve
# ---------------------------------------------------------------------------

def generate_private_key():
    """RSA 2048. Serialize as unencrypted PKCS#8 DER (the HANDOFF.md
    format: base64(PKCS8_DER))."""
    return rsa.generate_private_key(public_exponent=65537, key_size=2048)


def private_key_to_der(private_key):
    return private_key.private_bytes(
        serialization.Encoding.DER,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption())


def load_private_key(der):
    try:
        key = serialization.load_der_private_key(der, password=None)
    except Exception as exc:
        raise BoundaryError("Invalid private key") from exc
    if not isinstance(key, rsa.RSAPrivateKey) or key.key_size != 2048:
        raise BoundaryError("Private key must be RSA 2048")
    return key


def build_csr(private_key):
    """CSR with isideload's subject DN, byte-identical (the ORGNIZATION
    typo is intentional, for parity). No extensions. RSA-2048 SHA-256.
    Returns PEM bytes (what submitDevelopmentCSR wants as csrContent)."""
    subject = x509.Name([
        x509.NameAttribute(NameOID.COUNTRY_NAME, "US"),
        x509.NameAttribute(NameOID.STATE_OR_PROVINCE_NAME, "STATE"),
        x509.NameAttribute(NameOID.LOCALITY_NAME, "LOCAL"),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, "ORGNIZATION"),
        x509.NameAttribute(NameOID.COMMON_NAME, "CN"),
    ])
    csr = (x509.CertificateSigningRequestBuilder()
           .subject_name(subject)
           .sign(private_key, hashes.SHA256()))
    return csr.public_bytes(serialization.Encoding.PEM)


def list_teams(session):
    value = session.get("listTeams", ios=False)
    teams = []
    for t in value.get("teams") or []:
        teams.append(Team(team_id=t.get("teamId", ""), name=t.get("name", ""),
                          type=t.get("type", ""), status=t.get("status", "")))
    return teams


def list_development_certs(session, team):
    value = session.get("listAllDevelopmentCerts", {"teamId": team.team_id})
    certs = []
    for c in value.get("certificates") or []:
        content = c.get("certContent")
        # JSON carries the DER as base64; plist <data> already yields bytes.
        # Decode once, strictly. Never treat arbitrary text as a certificate.
        if isinstance(content, str):
            content = base64.b64decode(content, validate=True)
        certs.append(DevelopmentCertificate(
            certificate_id=c.get("certificateId", ""),
            serial_number=c.get("serialNumber", ""),
            machine_id=c.get("machineId", ""),
            machine_name=c.get("machineName", ""),
            cert_der=content,
            expiration_date=c.get("expirationDate"), name=c.get("name", "")))
    return certs


def submit_development_csr(session, team, csr_pem):
    value = session.get("submitDevelopmentCSR", {
        "teamId": team.team_id,
        "csrContent": csr_pem.decode("ascii"),
        "machineName": MACHINE_NAME,
        "machineId": _upper_uuid()})
    req = value.get("certRequest") or {}
    return req.get("certRequestId", "")


def revoke_development_cert(session, team, serial_number):
    session.get("revokeDevelopmentCert", {
        "teamId": team.team_id, "serialNumber": serial_number})


def retrieve_certificate(session, team, private_key, on_max_certs=None):
    """Reuse-first certificate retrieval.

    Finds a cert whose public key matches our key (and machineName
    Mirsa); else submits a CSR and fetches the issued cert. Up to 4
    attempts. On DeveloperError 7460 (max certs) the `on_max_certs`
    callback receives the list of existing certs and must return a list
    of serial numbers the user chose to revoke (never auto-revoke);
    returning an empty list fails. Returns a DevelopmentCertificate.
    """
    our_pub = private_key.public_key().public_bytes(
        serialization.Encoding.DER,
        serialization.PublicFormat.SubjectPublicKeyInfo)
    for _attempt in range(4):
        for cert in list_development_certs(session, team):
            if not cert.cert_der or cert.machine_name != MACHINE_NAME:
                continue
            if not cert.machine_id:
                continue
            try:
                if _cert_public_key_bytes(cert.cert_der) == our_pub:
                    return cert
            except Exception:
                continue
        try:
            csr_pem = build_csr(private_key)
            request_id = submit_development_csr(session, team, csr_pem)
        except DeveloperError as exc:
            if exc.code == 7460 and on_max_certs is not None:
                serials = on_max_certs(list_development_certs(session, team))
                if not serials:
                    raise BoundaryError("Certificate limit reached; nothing revoked") from exc
                for serial in serials:
                    revoke_development_cert(session, team, serial)
                continue
            raise
        # Fetch the issued cert (its certificateId == certRequestId).
        for cert in list_development_certs(session, team):
            if cert.certificate_id == request_id and cert.cert_der:
                if _cert_public_key_bytes(cert.cert_der) == our_pub:
                    return cert
                raise BoundaryError("Issued certificate does not match our key")
        # The cert may not be listed yet; retry.
    raise BoundaryError("Certificate was not issued after 4 attempts")


# ---------------------------------------------------------------------------
# Device
# ---------------------------------------------------------------------------

def list_devices(session, team):
    value = session.get("listDevices", {"teamId": team.team_id})
    return value.get("devices") or []


def ensure_device_registered(session, team, name, udid):
    """Register the device if needed. Error 35 (already registered) is
    success. UDID is 40-hex, verbatim."""
    for device in list_devices(session, team):
        if device.get("deviceNumber") == udid:
            return device
    try:
        value = session.get("addDevice", {
            "teamId": team.team_id, "name": name, "deviceNumber": udid,
            "DTDK_Platform": "ios"})
    except DeveloperError as exc:
        if exc.code == 35:
            return {"deviceNumber": udid, "name": name}
        raise
    return value.get("device") or {"deviceNumber": udid, "name": name}


# ---------------------------------------------------------------------------
# App IDs + App Group
# ---------------------------------------------------------------------------

def list_app_ids(session, team):
    value = session.get("listAppIds", {"teamId": team.team_id})
    ids = []
    for a in value.get("appIds") or []:
        ids.append(AppId(app_id_id=a.get("appIdId", ""),
                         identifier=a.get("identifier", ""),
                         name=a.get("name", ""),
                         features=a.get("features") or {}))
    return ids, value.get("maxQuantity"), value.get("availableQuantity")


def add_app_id(session, team, identifier, name):
    value = session.get("addAppId", {
        "teamId": team.team_id, "identifier": identifier, "name": name})
    a = value.get("appId") or {}
    return AppId(app_id_id=a.get("appIdId", ""), identifier=a.get("identifier", ""),
                 name=a.get("name", ""), features=a.get("features") or {})


def _quiet(_text):
    pass


# run.py installs its plain-terminal progress printer here. Fixed English
# labels only; never identifiers, serials, paths or response values.
progress_sink = _quiet
# Optional: identifier -> "main app"/"extension" label (set by run.py).
role_label = None


def emit(text):
    try:
        progress_sink(text)
    except Exception:
        pass


TRANSPORT_ERRORS = (TimeoutError, ConnectionError, OSError)


def register_app_ids(session, team, identifiers):
    """Register the missing App IDs. `identifiers` maps registered
    (team-suffixed) identifier -> display name. Returns {identifier: AppId}.
    Checks availableQuantity first (App IDs stay burnt even if deleted).
    Existing App IDs are reused as-is (name/capabilities are not rewritten).
    An add whose response was lost is never blindly resubmitted: the list
    is re-read and an App ID that now exists is reused."""
    label = role_label or (lambda _identifier: "app")
    emit("App IDs: listing existing App IDs.")
    existing, _max_q, available = list_app_ids(session, team)
    by_identifier = {a.identifier: a for a in existing}
    for identifier in identifiers:
        if identifier in by_identifier:
            emit("App ID (" + label(identifier) + "): reusing existing App ID.")
    missing = [i for i in identifiers if i not in by_identifier]
    if missing:
        if available is not None and len(missing) > available:
            raise BoundaryError("Not enough App IDs left this week")
        for identifier in missing:
            emit("App ID (" + label(identifier) + "): registering new App ID.")
            try:
                add_app_id(session, team, identifier, identifiers[identifier])
            except DeveloperError:
                raise
            except TRANSPORT_ERRORS:
                emit("App ID (" + label(identifier) + "): response lost. Re-reading the list once, no resubmit.")
                again, _, _ = list_app_ids(session, team)
                if not any(a.identifier == identifier for a in again):
                    raise
        existing, _, _ = list_app_ids(session, team)
        by_identifier = {a.identifier: a for a in existing}
    out = {}
    for identifier in identifiers:
        app_id = by_identifier.get(identifier)
        if app_id is None:
            raise BoundaryError("App ID was not registered")
        out[identifier] = app_id
    return out


def list_application_groups(session, team):
    value = session.get("listApplicationGroups", {"teamId": team.team_id})
    return value.get("applicationGroupList") or []


def add_application_group(session, team, name, identifier):
    value = session.get("addApplicationGroup", {
        "teamId": team.team_id, "name": name, "identifier": identifier})
    return value.get("applicationGroup") or {}


def ensure_app_group(session, team, name, identifier):
    for group in list_application_groups(session, team):
        if group.get("identifier") == identifier:
            emit("App group: reusing existing group.")
            return group
    emit("App group: registering new group.")
    try:
        return add_application_group(session, team, name, identifier)
    except DeveloperError:
        raise
    except TRANSPORT_ERRORS:
        # Never blindly re-add; reuse it if the lost add did create it.
        emit("App group: response lost. Re-reading the list once, no resubmit.")
        for group in list_application_groups(session, team):
            if group.get("identifier") == identifier:
                return group
        raise


APP_GROUP_FEATURE = "APG3427HIY"


def app_group_feature_enabled(app_id):
    features = getattr(app_id, "features", None)
    return type(features) is dict and features.get(APP_GROUP_FEATURE) is True


def enable_app_group_feature(session, team, app_id):
    session.get("updateAppId", {
        "teamId": team.team_id, "appIdId": app_id.app_id_id,
        "APG3427HIY": True})


def assign_app_group(session, team, app_id, groups):
    session.get("assignApplicationGroupToAppId", {
        "teamId": team.team_id, "appIdId": app_id.app_id_id,
        "applicationGroups": groups})


def download_team_provisioning_profile(session, team, app_id):
    value = session.get("downloadTeamProvisioningProfile", {
        "teamId": team.team_id, "appIdId": app_id.app_id_id})
    p = value.get("provisioningProfile") or {}
    encoded = p.get("encodedProfile")
    if isinstance(encoded, str):
        import base64
        encoded = base64.b64decode(encoded)
    return Profile(profile_id=p.get("provisioningProfileId", ""),
                   uuid=p.get("UUID", ""),
                   name=p.get("name", ""),
                   encoded_profile=encoded or b"",
                   app_id_id=app_id.app_id_id,
                   expiration_date=p.get("dateExpire"))


# ---------------------------------------------------------------------------
# Orchestration
# ---------------------------------------------------------------------------

@dataclass
class ProvisionResult:
    team: Team
    certificate: DevelopmentCertificate
    private_key_der: bytes
    profiles: dict  # registered identifier -> Profile
    app_ids: dict   # registered identifier -> AppId
    app_group: str  # the App Group identifier


def provision_all(session, *, device_udid, device_name, main_bundle,
                  extension_suffixes=(), app_name="Mirsa",
                  extensions_behavior="reuse_main", private_key=None,
                  on_max_certs=None):
    """Full Part 3 run. Returns a ProvisionResult.

    - Picks the first team (free accounts have one).
    - Certificate: reuse-first, else CSR (4 attempts; 7460 -> the
      on_max_certs callback, which must return user-chosen serials).
    - Device: register UDID first (profiles embed devices registered
      at that moment).
    - App IDs: main always; extensions too only for "register_all".
    - App Group: ensure + enable the feature on every App ID + assign.
    - Profiles: download one per registered App ID.
    The private key is returned as PKCS#8 DER (RAM only); the caller
    hands it to Part 4/5. Nothing is persisted here.
    """
    if extensions_behavior not in ("reuse_main", "register_all"):
        raise BoundaryError("Unknown extensions behavior")
    teams = list_teams(session)
    if not teams:
        raise BoundaryError("No developer team found")
    team = teams[0]
    key = private_key if private_key is not None else generate_private_key()
    cert = retrieve_certificate(session, team, key, on_max_certs=on_max_certs)
    ensure_device_registered(session, team, device_name, device_udid)
    main_registered = team_suffixed_bundle_id(main_bundle, team.team_id)
    identifiers = {main_registered: normalize_app_name(app_name)}
    if extensions_behavior == "register_all":
        for suffix in extension_suffixes:
            registered = extension_bundle_id(main_bundle, team.team_id, suffix)
            identifiers[registered] = normalize_app_name(app_name + suffix.strip("."))
    app_ids = register_app_ids(session, team, identifiers)
    group = app_group_id(main_bundle, team.team_id)
    group_obj = ensure_app_group(session, team, normalize_app_name(app_name), group)
    group_id = group_obj.get("identifier", group)
    for app_id in app_ids.values():
        enable_app_group_feature(session, team, app_id)
        assign_app_group(session, team, app_id, [group_id])
    profiles = {}
    for identifier, app_id in app_ids.items():
        profiles[identifier] = download_team_provisioning_profile(session, team, app_id)
    return ProvisionResult(team=team, certificate=cert,
                           private_key_der=private_key_to_der(key),
                           profiles=profiles, app_ids=app_ids,
                           app_group=group_id)
