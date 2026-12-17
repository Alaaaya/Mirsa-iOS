"""Fresh installer profiles without certificate revocation or profile deletion."""
import base64
from datetime import datetime, timezone, timedelta
import hashlib
from . import provisioning as p, sign
from .errors import BoundaryError

MAX_PROFILE = 4 * 1024 * 1024
FRESH_WINDOW = timedelta(days=7, minutes=-10)

def utc(value):
    if not isinstance(value, datetime):
        raise BoundaryError("Profile has no valid embedded expiry")
    return value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)

def fresh(parsed, now):
    return utc(parsed.plist.get("ExpirationDate")) - now >= FRESH_WINDOW

def decode(record):
    value = record.get("encodedProfile") if isinstance(record, dict) else None
    if isinstance(value, str):
        if len(value) > MAX_PROFILE * 2:
            raise BoundaryError("Downloaded profile too large")
        try:
            value = base64.b64decode(value, validate=True)
        except ValueError as exc:
            raise BoundaryError("Invalid profile encoding") from exc
    if not isinstance(value, bytes) or not value or len(value) > MAX_PROFILE:
        raise BoundaryError("Invalid downloaded profile")
    return value

def certificate_set(parsed):
    values = parsed.plist.get("DeveloperCertificates")
    if not isinstance(values, list) or not values or any(not isinstance(v, bytes) for v in values):
        raise BoundaryError("Invalid profile certificate membership")
    return {hashlib.sha256(v).digest() for v in values}

def device_set(parsed):
    values = parsed.plist.get("ProvisionedDevices")
    if not isinstance(values, list) or not values or any(not isinstance(v, str) or not v for v in values):
        raise BoundaryError("Invalid profile device membership")
    return set(values)

def download_fresh(session, team, app_id, cert, udid, bundle, *, now=None):
    now = utc(now or datetime.now(timezone.utc))
    response = session.get("downloadTeamProvisioningProfile", {
        "teamId": team.team_id, "appIdId": app_id.app_id_id})
    record = response.get("provisioningProfile") if isinstance(response, dict) else None
    encoded = decode(record)
    parsed = sign.validate_profile(encoded, cert.cert_der, udid, team.team_id, bundle)
    if fresh(parsed, now):
        return encoded
    profile_id = record.get("provisioningProfileId")
    name = record.get("name")
    if not isinstance(profile_id, str) or not profile_id or not isinstance(name, str) or not name:
        raise BoundaryError("Cannot refresh profile without verified portal identity")
    expected_certs = certificate_set(parsed)
    expected_devices = device_set(parsed)
    cert_ids = {}
    for candidate in p.list_development_certs(session, team):
        if isinstance(candidate.cert_der, bytes):
            digest = hashlib.sha256(candidate.cert_der).digest()
            if digest in expected_certs and candidate.certificate_id:
                cert_ids[digest] = candidate.certificate_id
    device_ids = {}
    for device in p.list_devices(session, team):
        if not isinstance(device, dict):
            raise BoundaryError("Invalid portal device list")
        number, identity = device.get("deviceNumber"), device.get("deviceId")
        if number in expected_devices and isinstance(identity, str) and identity:
            device_ids[number] = identity
    if set(cert_ids) != expected_certs or set(device_ids) != expected_devices:
        raise BoundaryError("Profile refresh cannot preserve every existing certificate and device")
    # Regenerate this exact profile with identical membership. Never remove
    # devices, revoke certificates, delete a profile, or create an unrelated ID.
    response = session.get("regenProvisioningProfile", {
        "teamId": team.team_id, "provisioningProfileId": profile_id,
        "provisioningProfileName": name, "appIdId": app_id.app_id_id,
        "distributionType": "limited",
        "certificateIds": sorted(cert_ids.values()),
        "deviceIds": sorted(device_ids.values())})
    record = response.get("provisioningProfile") if isinstance(response, dict) else None
    renewed = decode(record)
    checked = sign.validate_profile(renewed, cert.cert_der, udid, team.team_id, bundle)
    if (certificate_set(checked) != expected_certs or device_set(checked) != expected_devices
            or checked.plist.get("Entitlements") != parsed.plist.get("Entitlements")):
        raise BoundaryError("Refreshed profile changed signing membership or entitlements")
    if not fresh(checked, now):
        raise BoundaryError("Apple returned an older profile, not a fresh seven-day profile")
    return renewed
