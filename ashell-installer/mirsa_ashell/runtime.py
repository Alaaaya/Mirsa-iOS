"""Offline capability report. Import success does NOT prove device pairing."""
import importlib
import importlib.metadata
import platform
import sys
from pathlib import Path
from .errors import BoundaryError

BLOCKERS = [
    "Current public Mirsa 2.9.6 includes com.alaa.mirsa.liveactivity, which needs its own valid provisioning profile and signing path.",
    "a-Shell bundled cryptography version and native compatibility require real-device verification.",
    "Device layer (RPPairing, RemoteXPC tunnel, AFC upload, installation_proxy) is implemented and unit-tested, but NOT yet verified on a real device.",
    "Apple ID login (SRP + anisette v3 + 2FA) is implemented and unit-tested, but NOT yet verified on a real device with a real Apple ID.",
    "Free-team certificate, device, App IDs, App Group and provisioning profiles are implemented and unit-tested, but NOT yet verified on a real device with a real Apple ID.",
    "Pure-Python IPA signer (Part 4) is implemented and unit-tested, but NOT yet verified on a real device with a real Apple ID and a real install.",
    "Setup install (Part 5: handoff + sign + install) is implemented and unit-tested, but NOT yet verified on a real device with a real Apple ID and a real install.",
]


def signer_modules_available():
    """True when the Part 4 signer imports cleanly (der/cms/codesign/
    coderesources/sign + archive extract/repack)."""
    try:
        from . import (archive, cms, coderesources, codesign, der, sign)  # noqa: F401
        return True
    except Exception:
        return False


def signer_probe():
    """Probe the Part 4 signer prerequisites on this Python.

    zlib/mmap are assumed by a-Shell's CPython but must be confirmed on
    the real device; cryptography must be >=3.2 (PKCS7 builder exists)
    but the signer only uses APIs present since 1.2-3.4, so 3.4.8 works.
    """
    result = {}
    for name in ("zlib", "mmap"):
        try:
            importlib.import_module(name)
            result[name] = {"importable": True}
        except Exception as exc:
            result[name] = {"importable": False, "error_type": type(exc).__name__}
    try:
        import cryptography
        result["cryptography"] = {"importable": True,
                                  "version": cryptography.__version__}
    except Exception as exc:
        result["cryptography"] = {"importable": False,
                                  "error_type": type(exc).__name__}
    result["signer_modules"] = {"importable": signer_modules_available()}
    return result


def device_modules_available():
    """True when the Part 1 device layer imports cleanly."""
    try:
        from . import afc, device, http2, install, lockdown, pairing, pliststream, remotexpc, rsd, xpc  # noqa: F401
        return True
    except Exception:
        return False


def web_status():
    """Report the wizard web assets (siboot-style: package resource first).

    Tries pkgutil.get_data("mirsa_ashell", "web/<name>") for each asset,
    then the filesystem web/ dir next to the package. Returns which
    source served each asset, so a missing page is diagnosable on device.
    """
    try:
        from .api import read_web_asset
    except Exception:
        read_web_asset = None
    assets = {}
    sources = {}
    for name in ("index.html", "wizard.css", "api.js", "wizard.js"):
        data, source = (None, None)
        if read_web_asset is not None:
            try:
                data, source = read_web_asset(name)
            except Exception:
                data, source = None, None
        assets[name] = data is not None
        sources[name] = source
    web = None
    try:
        from .api import resolve_web_dir
        web = str(resolve_web_dir())
    except Exception:
        web = None
    return {"dir": web, "index": assets["index.html"], "assets": assets, "sources": sources}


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
            "device_layer": device_ok, "signer": signer_probe(),
            "web": web_status(), "blockers": BLOCKERS}


def require_installer():
    # Only `refresh` still routes here: `install` is implemented (Part 5).
    # Installing a module, opening a socket or receiving an HTTP 200 is
    # NOT completion.
    if not device_modules_available():
        raise BoundaryError("Device layer is not importable. " + " ".join(BLOCKERS))
    raise BoundaryError("Refresh is not implemented yet. " + " ".join(BLOCKERS))
