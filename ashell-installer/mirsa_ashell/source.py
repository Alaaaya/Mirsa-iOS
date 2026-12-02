"""Select only the Mirsa identity and require an IPA digest, not sourceSHA256."""
import hashlib
import os
import re
import tempfile
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import Request, HTTPSHandler, build_opener
from .errors import BoundaryError
from .net import ASSET_HOSTS, RestrictedRedirect, require_https

BUNDLES = {"mirsa": "com.alaa.mirsa"}


@dataclass(frozen=True)
class Release:
    bundle: str
    version: str
    url: str
    sha256: str
    size: int


def select(feed, app="mirsa", expected_sha256=None):
    if app not in BUNDLES:
        raise BoundaryError("Unknown Mirsa app")
    matches = [a for a in feed.get("apps", []) if a.get("bundleIdentifier") == BUNDLES[app]]
    if len(matches) != 1:
        raise BoundaryError("Missing or ambiguous Mirsa catalog identity")
    a = matches[0]
    v = a.get("versions", [a])[0]
    digest = v.get("sha256")
    if expected_sha256 is not None:
        if digest and digest.lower() != expected_sha256.lower():
            raise BoundaryError("Expected SHA256 disagrees with catalog")
        digest = expected_sha256
    if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", digest):
        raise BoundaryError("No IPA SHA256. sourceSHA256 is NOT an IPA digest")
    url = v.get("downloadURL", a.get("downloadURL", ""))
    require_https(url, {"github.com"})
    u = urlsplit(url)
    if not re.fullmatch(r"/(Alaaaya|Mirsa-App)/(Mirsa|Mirsa-iOS)/releases/download/[^/]+/[^/]+\.ipa", u.path):
        raise BoundaryError("Asset is outside approved Mirsa repositories")
    size = v.get("size", a.get("size"))
    if type(size) is not int or not 0 < size <= 1024**3:
        raise BoundaryError("Invalid IPA size")
    return Release(a["bundleIdentifier"], str(v["version"]), url, digest.lower(), size)


def download(release, private_directory):
    """No public destination, overwrite, unbounded download, or unverified result."""
    directory = Path(private_directory)
    if directory.is_symlink() or directory.stat().st_mode & 0o077:
        raise BoundaryError("Download needs a private directory")
    fd, name = tempfile.mkstemp(prefix="download-", suffix=".ipa", dir=directory)
    digest, count = hashlib.sha256(), 0
    try:
        op = build_opener(HTTPSHandler(), RestrictedRedirect(ASSET_HOSTS, allow=True))
        require_https(release.url, {"github.com"})
        with os.fdopen(fd, "wb") as f:
            with op.open(Request(release.url), timeout=60) as response:
                while True:
                    chunk = response.read(128 * 1024)
                    if not chunk:
                        break
                    count += len(chunk)
                    if count > release.size:
                        raise BoundaryError("IPA exceeds catalog size")
                    digest.update(chunk)
                    f.write(chunk)
            f.flush()
            os.fsync(f.fileno())
        if count != release.size or digest.hexdigest() != release.sha256:
            raise BoundaryError("IPA SHA256 or size mismatch")
        return Path(name)
    except BaseException:
        # fd may already have been closed by fdopen.
        try:
            os.close(fd)
        except OSError:
            pass
        Path(name).unlink(missing_ok=True)
        raise
