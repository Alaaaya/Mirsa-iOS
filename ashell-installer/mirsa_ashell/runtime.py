"""Offline capability report. Import success does NOT prove device pairing."""
import importlib
import importlib.metadata
import platform
import sys
from .errors import BoundaryError

BLOCKERS = [
    "Anisette v3 per-device provisioning/resync and consent UI are not implemented.",
    "Trusted-device/SMS 2FA and Apple developer token derivation are not implemented.",
    "Free-team certificate, UDID, bundle ID and per-bundle profile provisioning are not implemented.",
    "Authenticated RPPairing, RemoteXPC tunnel, AFC upload and installation_proxy Complete are not implemented.",
    "No audited native-compatible Python IPA signer adapter is implemented. ipasign 1.0 needs cryptography>=50.0.1 and per-extension profile/entitlement verification.",
    "Current public Mirsa 2.9.6 includes com.alaa.mirsa.liveactivity, which needs its own valid provisioning profile and signing path.",
    "a-Shell bundled cryptography version and native compatibility require real-device verification.",
]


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
    return {"python": platform.python_version(), "system": sys.platform,
            "machine": platform.machine(), "modules": modules,
            "installation_supported": False, "device_tested": False, "blockers": BLOCKERS}


def require_installer():
    # Intentionally unconditional until the entire device path is implemented and verified.
    # Installing a module, opening a socket or receiving an HTTP 200 is NOT completion.
    raise BoundaryError("No install/refresh attempted. " + " ".join(BLOCKERS))
