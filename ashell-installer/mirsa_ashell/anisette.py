"""Public server discovery and explicit consent record, not a v3 implementation."""
import datetime
from urllib.parse import urlsplit
from .errors import BoundaryError
from .net import SERVERS_URL, public_json, require_https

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
