"""Pinned Setup payload validation. No signing, publishing or account access."""
import hashlib
import io
from pathlib import PurePosixPath
import plistlib
import re
import stat
import zipfile

SHA256 = "f7c9dca7610e02940b4f8dc2773528df97e54e1db966a45c57276babbfcf3efe"
URL = "https://immensely-southerly-tangible-emperor.kitten.space/Mirsa-2.9.8-8.544.46-test.ipa"
VERSION = "2.9.8"
BUILD = "8.544.46"
RESOURCE = "MirsaEmbedded46.ipa"

def verify_payload(data, expected_sha=SHA256):
    if len(data) > 128 * 1024 * 1024 or hashlib.sha256(data).hexdigest() != expected_sha:
        raise ValueError("Pinned embedded IPA SHA256 or size mismatch")
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        entries = z.infolist()
        names = [i.filename for i in entries]
        if len(names) != len(set(names)) or len(names) > 15000:
            raise ValueError("Duplicate or excessive entries")
        if sum(i.file_size for i in entries) > 512 * 1024 * 1024:
            raise ValueError("Expanded payload too large")
        for entry in entries:
            path = PurePosixPath(entry.filename)
            if path.is_absolute() or ".." in path.parts or "\\" in entry.filename or entry.flag_bits & 1:
                raise ValueError("Unsafe archive path")
            # Existing signed framework aliases can be links. App/appex nodes must not be.
            if stat.S_ISLNK(entry.external_attr >> 16) and any(p.endswith((".app", ".appex")) for p in path.parts[-1:]):
                raise ValueError("Symbolic application node")
            if path.name == RESOURCE:
                raise ValueError("Recursive embedded resource")
        infos = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(infos) != 1:
            raise ValueError("Expected one main app")
        root = infos[0][:-len("Info.plist")]
        main = plistlib.loads(z.read(infos[0]))
        if main.get("CFBundleIdentifier") != "com.alaa.mirsa" or main.get("MirsaSetupMode"):
            raise ValueError("Not a full Mirsa application")
        bundles = [n for n in names if n == infos[0] or
                   (n.startswith(root) and re.search(r"\.(app|appex)/Info\.plist$", n))]
        for n in bundles:
            info = plistlib.loads(z.read(n))
            if info.get("CFBundleVersion") != BUILD or info.get("CFBundleShortVersionString") != VERSION:
                raise ValueError("Wrong main or nested version")
        executable = main.get("CFBundleExecutable")
        if not isinstance(executable, str) or "/" in executable or root + executable not in names:
            raise ValueError("Missing main executable")
        if z.testzip() is not None:
            raise ValueError("Corrupt archive")
        return dict(sha256=expected_sha, version=VERSION, build=BUILD,
                    bundleIdentifier=main["CFBundleIdentifier"], size=len(data), nestedBundles=len(bundles))
