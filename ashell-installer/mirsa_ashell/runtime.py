"""Offline capability report. Import success does NOT prove device pairing."""
import importlib
import importlib.metadata
import platform
import sys
from pathlib import Path
from .errors import BoundaryError

BLOCKERS = [
    "Anisette v3 per-device provisioning/resync and consent UI are not implemented.",
    "Trusted-device/SMS 2FA and Apple developer token derivation are not implemented.",
    "Free-team certificate, UDID, bundle ID and per-bundle profile provisioning are not implemented.",
    "No audited native-compatible Python IPA signer adapter is implemented. ipasign 1.0 needs cryptography>=50.0.1 and per-extension profile/entitlement verification.",
    "Current public Mirsa 2.9.6 includes com.alaa.mirsa.liveactivity, which needs its own valid provisioning profile and signing path.",
    "a-Shell bundled cryptography version and native compatibility require real-device verification.",
    "Device layer (RPPairing, RemoteXPC tunnel, AFC upload, installation_proxy) is implemented and unit-tested, but NOT yet verified on a real device.",
]


def device_modules_available():
    """True when the Part 1 device layer imports cleanly."""
    try:
        from . import afc, device, http2, install, lockdown, pairing, pliststream, remotexpc, rsd, xpc  # noqa: F401
        return True
    except Exception:
        return False


def web_status():
    """Report the wizard web/ dir (same candidates as api.resolve_web_dir).

    Kept inline here (no api import) so runtime stays importable on its
    own. Returns the resolved dir and which of the four assets exist.
    """
    candidates = [Path(__file__).parent.parent / "web"]
    if sys.path and sys.path[0]:
        candidates.append(Path(sys.path[0]) / "web")
    found = None
    for candidate in candidates:
        try:
            resolved = candidate.resolve()
        except Exception:
            continue
        if resolved.is_dir() and (resolved / "index.html").is_file():
            found = resolved
            break
    web = found or (Path(__file__).parent.parent / "web").resolve()
    assets = {}
    for name in ("index.html", "wizard.css", "api.js", "wizard.js"):
        assets[name] = (web / name).is_file()
    return {"dir": str(web), "index": assets["index.html"], "assets": assets}


def doctor():
    modules = {}
    for name in ("ssl", "ctypes", "cryptography", "cryptography.hazmat.primitives.ciphers",
                 "cryptography.hazmat.primitives.serialization.pkcs12", "srp._pysrp", "asn1crypto", "ipasign"):
        try:
            if name == "srp._pysrp":
                from .auth import _srp
                m = _srp()
            else:
                m = importlib.import_module(name)
            modules[name] = {"importable": True, "version": getattr(m, "__version__", None)}
        except Exception as exc:
            modules[name] = {"importable": False, "error_type": type(exc).__name__}
    device_ok = device_modules_available()
    return {"python": platform.python_version(), "system": sys.platform,
            "machine": platform.machine(), "modules": modules,
            "installation_supported": False, "device_tested": False,
            "device_layer": device_ok, "web": web_status(), "blockers": BLOCKERS}


def require_installer():
    # The device layer is implemented (Part 1) but Apple auth + signing
    # are still missing, so a full install cannot run yet. Installing a
    # module, opening a socket or receiving an HTTP 200 is NOT completion.
    if not device_modules_available():
        raise BoundaryError("Device layer is not importable. " + " ".join(BLOCKERS))
    raise BoundaryError("No install/refresh attempted. Apple account and signing are still missing. " + " ".join(BLOCKERS))
