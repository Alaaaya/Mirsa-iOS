"""One-shot fixed-schema installer diagnostics. No Apple/device/auth actions."""
import os
import json
import hashlib
from urllib.request import Request, HTTPRedirectHandler, HTTPSHandler, ProxyHandler, build_opener
import re
import threading
from . import install_diagnostics as native
from .net import STAGES, SUBSTAGES, LOCAL_CLASSES as _NET_CLASSES, SIGNING_CLASSES, SIGNING_ROLES
from .errors import SIGNING_REASONS

ENDPOINT = "https://stupendously-permissively-tender-binturong.kitten.space/public/installer-diagnostic"
SUCCESS_MESSAGE = "Diagnostic report delivered."
UNAVAILABLE_MESSAGE = "Diagnostic report could not be delivered automatically."
LOCAL_CLASSES = native.CLASSES | frozenset((
    "InvalidFileException", "ExpatError", "JSONDecodeError", "UnicodeDecodeError",
    "ValueError", "TypeError", "OverflowError", "UnsupportedAlgorithm",
    "RecursionError", "ModuleNotFoundError", "InvalidTag", "BoundaryError",
    "DeveloperError", "KeyError", "IndexError", "AttributeError",
    "FileNotFoundError", "PermissionError", "OSError", "HTTPError", "URLError",
    "ConnectionRefusedError", "ConnectionResetError", "SSLError",
    "SSLCertVerificationError", "gaierror", "Error")) | _NET_CLASSES | SIGNING_CLASSES
# Local-signing diagnostics (fixed vocabulary). Set False if the intake rejects
# unknown keys; stage/substage/local_class are still sent either way.
FORWARD_SIGNING_FIELDS = True
# AFC detail for device-install/session-handoff (fixed vocabulary). Set False if
# the intake rejects unknown keys; stage/substage/local_class are still sent.
FORWARD_AFC_FIELDS = True
AFC_PATH_CLASSES = {"staging-ipa", "handoff-file", "redacted"}

def afc_path_class(path):
    """Never forward the path itself, only which of our own files it was."""
    if re.fullmatch(r"PublicStaging/MirsaSigncheck-[0-9a-f]{16}\.ipa", path or ""):
        return "staging-ipa"
    if re.fullmatch(r"\.mirsa-handoff-[0-9a-f]{16}\.(?:plist|partial)", path or ""):
        return "handoff-file"
    return "redacted" if path == "redacted" else None
_LOCK = threading.Lock()
_attempted = False

def build_payload(safe_summary, installer_commit=None):
    """Pick fixed vocabulary only; never forward a summary or exception verbatim."""
    if type(safe_summary) is not str or len(safe_summary) > 4096:
        return None
    commit = (os.environ.get("MIRSA_INSTALLER_COMMIT", "")
              if installer_commit is None else installer_commit)
    if type(commit) is not str or re.fullmatch(r"[0-9a-f]{40}", commit) is None:
        return None
    # Duplicated selected fields are ambiguous and must not reach a server.
    fields = {}
    keys = {"stage", "substage", "local_class", "protocol_error",
            "team_source", "team_entitlement", "team_metadata",
            "preflight_reason", "preflight_component", "preflight_team",
            "reason", "bundle", "role", "afc_code", "afc_name", "afc_path"}
    for token in safe_summary.split():
        key, sep, value = token.partition("=")
        if sep and key in keys:
            if key in fields:
                return None
            fields[key] = value
    if fields.get("stage") not in STAGES | {"launcher"}:
        return None
    if fields.get("substage") in {"developer-list-app-groups", "developer-add-app-group",
                                   "developer-enable-app-group", "developer-assign-app-group"}:
        fields["substage"] = "developer-request"
    result = {"installer_commit": commit, "stage": fields["stage"]}
    allowed = {"substage": SUBSTAGES | native.SUBSTAGES | {"payload-download", "payload-extraction"},
               "local_class": LOCAL_CLASSES,
               "protocol_error": native.PROTOCOL,
               "preflight_reason": native.PREFLIGHT_REASONS,
               "preflight_component": native.PREFLIGHT_COMPONENTS,
               "preflight_team": native.PREFLIGHT_TEAMS}
    for key, choices in allowed.items():
        if key in fields:
            if fields[key] not in choices:
                return None
            result[key] = fields[key]
    preflight = {"preflight_reason", "preflight_component", "preflight_team"}
    if preflight & result.keys():
        if not preflight <= result.keys():
            return None
        if result.get("substage") != "install-preflight" or result.get("local_class") not in {"IsolationError", "UnsupportedAppIdentifierPrefix"}:
            return None
    signing = {key: fields[key] for key in ("reason", "bundle", "role") if key in fields}
    if signing:
        if result["stage"] != "local-signing":
            signing = {}
        elif (signing.get("reason", "unexpected") not in SIGNING_REASONS
              or signing.get("role", "main") not in SIGNING_ROLES
              or ("bundle" in signing) != ("role" in signing)
              or ("bundle" in signing and re.fullmatch(r"[1-9][0-9]{0,3}/[1-9][0-9]{0,3}", signing["bundle"]) is None)):
            return None
    if FORWARD_SIGNING_FIELDS:
        if "reason" in signing:
            result["signing_reason"] = signing["reason"]
        if "bundle" in signing:
            result["signing_bundle"] = signing["bundle"]
            result["signing_role"] = signing["role"]
    afc = {key: fields[key] for key in ("afc_code", "afc_name", "afc_path") if key in fields}
    if afc and FORWARD_AFC_FIELDS and result["stage"] in {"device-install", "session-handoff"}:
        code = afc.get("afc_code")
        if code == "unreported" and set(afc) == {"afc_code"}:
            result["afc_code"] = "unreported"
        elif (set(afc) == {"afc_code", "afc_name", "afc_path"} and code is not None
              and re.fullmatch(r"-?[0-9]{1,3}", code) and -1 <= int(code) <= 255
              and afc["afc_name"] in native.AFC_NAMES and afc_path_class(afc["afc_path"]) is not None):
            result["afc_code"] = str(int(code))
            result["afc_name"] = afc["afc_name"]
            result["afc_path"] = afc_path_class(afc["afc_path"])
        else:
            return None
    protocol = result.get("protocol_error")
    if result.get("local_class") == "DeviceInstallError" and protocol in native.IOS_MESSAGES:
        result["ios_message"] = native.IOS_MESSAGES[protocol]
    # Even valid ten-character team IDs are never included. Only type/state.
    for key in ("team_entitlement", "team_metadata"):
        value = fields.get(key)
        if value is None:
            continue
        if value in {"missing", "null", "list", "dict", "int", "bool", "bytes", "float", "other"}:
            result[key] = value
        elif re.fullmatch(r"string:value=[A-Za-z0-9]{10}", value):
            result[key] = "string:redacted"
        elif re.fullmatch(r"string:redacted:length=[0-9]{1,7}", value):
            result[key] = "string:redacted"
        else:
            return None
    if "team_source" in fields:
        if fields["team_source"] not in {"Entitlements.com.apple.developer.team-identifier", "TeamIdentifier"}:
            return None
        result["team_source"] = fields["team_source"]
    return result

class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _post(body):
    """One HTTPS POST, no redirects, cookies, proxy credentials, or retry."""
    request = Request(ENDPOINT, data=body, method="POST", headers={
        "Content-Type": "application/json", "User-Agent": "Mirsa-Installer-Diagnostic/1"})
    opener = build_opener(ProxyHandler({}), _NoRedirect(), HTTPSHandler())
    with opener.open(request, timeout=5) as response:
        if response.status != 202:
            return False
        if response.headers.get_content_type() != "application/json":
            return False
        raw = response.read(4097)
        if len(raw) > 4096:
            return False
        ack = json.loads(raw.decode("utf-8"))
    expected = "ins_" + hashlib.sha256(body).hexdigest()
    return (type(ack) is dict and set(ack) == {"accepted", "eventId", "replayed"}
            and ack["accepted"] is True and type(ack["replayed"]) is bool
            and type(ack["eventId"]) is str and ack["eventId"] == expected)


def report_once(summary, commit=None, emit=print):
    """Call only after a failure summary is printed. At most one POST, no retry."""
    global _attempted
    with _LOCK:
        if _attempted:
            return False
        _attempted = True
    accepted = False
    try:
        payload = build_payload(summary, commit)
        if ENDPOINT and payload is not None:
            body = json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("ascii")
            if len(body) <= 4096:
                accepted = _post(body) is True
    except (Exception, KeyboardInterrupt):
        pass
    try:
        emit(SUCCESS_MESSAGE if accepted else UNAVAILABLE_MESSAGE)
    except (Exception, KeyboardInterrupt):
        pass
    return accepted


def report_failure_once(safe_summary, installer_commit=None, emit=print):
    """Compatibility entry point; same process-wide guard as report_once."""
    return report_once(safe_summary, installer_commit, emit=emit)


def reporting_status():
    """Machine-readable configuration, not a delivery claim."""
    return {"enabled": bool(ENDPOINT), "endpoint_configured": bool(ENDPOINT),
            "reason": "public-diagnostic-intake" if ENDPOINT else "no-authorized-public-installer-ingest"}
