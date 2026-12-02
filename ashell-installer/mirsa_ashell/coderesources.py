"""_CodeSignature/CodeResources generation (port of bundle.rs).

files[path] = SHA-1 bytes, or {"hash": sha1, "optional": true} for .lproj.
files2[path] = {"hash": sha1, "hash2": sha256} (+ "optional": true).
Omissions: files omits *.lproj/locversion.plist; files2 additionally omits
Info.plist, PkgInfo and .DS_Store (any depth) — but only for the bundle's
OWN root entries; when a child's maps merge into the parent, the child's
Info.plist/PkgInfo ARE included under the rerooted path.
"""
import hashlib
import os
import plistlib

from .errors import BoundaryError

FAIRPLAY_DIR = "SC_Info"
CODE_SIGNATURE_DIR = "_CodeSignature"
CODE_RESOURCES_FILE = "CodeResources"


def rules():
    return {
        "^.*": True,
        "^.*\\.lproj/": {"optional": True, "weight": 1000.0},
        "^.*\\.lproj/locversion.plist$": {"omit": True, "weight": 1100.0},
        "^Base\\.lproj/": {"weight": 1010.0},
        "^version.plist$": True,
    }


def rules2():
    return {
        ".*\\.dSYM($|/)": {"weight": 11.0},
        "^(.*/)?\\.DS_Store$": {"omit": True, "weight": 2000.0},
        "^.*": True,
        "^.*\\.lproj/": {"optional": True, "weight": 1000.0},
        "^.*\\.lproj/locversion.plist$": {"omit": True, "weight": 1100.0},
        "^Base\\.lproj/": {"weight": 1010.0},
        "^Info\\.plist$": {"omit": True, "weight": 20.0},
        "^PkgInfo$": {"omit": True, "weight": 20.0},
        "^embedded\\.provisionprofile$": {"weight": 20.0},
        "^version\\.plist$": {"weight": 20.0},
    }


def _omit_from_files(relative_path):
    return relative_path.endswith(".lproj/locversion.plist")


def _omit_from_files2(relative_path):
    return (_omit_from_files(relative_path)
            or relative_path == "Info.plist"
            or relative_path == "PkgInfo"
            or relative_path == ".DS_Store"
            or relative_path.endswith("/.DS_Store"))


class FileHash:
    def __init__(self, relative_path, sha1, sha256, optional):
        self.relative_path = relative_path
        self.sha1 = sha1
        self.sha256 = sha256
        self.optional = optional


class CodeResourcesMaps:
    def __init__(self):
        self.files = {}
        self.files2 = {}
        self.hashes = []

    def insert_hash(self, file_hash):
        self.hashes.append(file_hash)
        path = file_hash.relative_path
        if not _omit_from_files(path):
            if file_hash.optional:
                entry = {"hash": file_hash.sha1, "optional": True}
                self.files[path] = entry
            else:
                self.files[path] = file_hash.sha1
        if not _omit_from_files2(path):
            entry = {"hash": file_hash.sha1, "hash2": file_hash.sha256}
            if file_hash.optional:
                entry["optional"] = True
            self.files2[path] = entry

    def merge_rerooted(self, root, other):
        for h in other.hashes:
            rerooted = FileHash(
                (root + "/" + h.relative_path) if root else h.relative_path,
                h.sha1, h.sha256, h.optional)
            self.insert_hash(rerooted)


def hash_bundle_file(bundle_path, path):
    relative = os.path.relpath(path, bundle_path).replace(os.sep, "/")
    sha1 = hashlib.sha1()
    sha256 = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            sha1.update(chunk)
            sha256.update(chunk)
    return FileHash(relative, sha1.digest(), sha256.digest(),
                    ".lproj" in relative)


def _should_hash_resource(relative, executable):
    if relative == executable or relative.startswith(FAIRPLAY_DIR):
        return False
    for nested_root in ("Frameworks/", "PlugIns/"):
        if relative.startswith(nested_root):
            rest = relative[len(nested_root):]
            if "/" in rest:
                return False
    return True


def collect_bundle_files(bundle_path, executable, sub_bundles):
    """Walk the bundle (not descending into sub-bundle dirs).

    Returns (resource_files, libraries): .dylib files are BOTH (signed
    first, then hashed from their final signed bytes).
    """
    sub_bundle_set = {os.path.realpath(p) for p in sub_bundles}
    resource_files = []
    libraries = []
    for dirpath, dirnames, filenames in os.walk(bundle_path):
        # Prune sub-bundle directories.
        dirnames[:] = [d for d in dirnames
                       if os.path.realpath(os.path.join(dirpath, d)) not in sub_bundle_set]
        for name in filenames:
            path = os.path.join(dirpath, name)
            relative = os.path.relpath(path, bundle_path).replace(os.sep, "/")
            if name.endswith(".dylib"):
                libraries.append(path)
            if _should_hash_resource(relative, executable):
                resource_files.append(path)
    resource_files.sort()
    libraries.sort()
    return resource_files, libraries


def encode_code_resources(maps):
    """XML plist with sorted keys (Rust uses BTreeMap).

    plistlib appends a trailing newline; the Rust plist crate does not.
    Strip it so the bytes match the reference signer.
    """
    code_resources = {
        "files": {k: maps.files[k] for k in sorted(maps.files)},
        "files2": {k: maps.files2[k] for k in sorted(maps.files2)},
        "rules": {k: rules()[k] for k in sorted(rules())},
        "rules2": {k: rules2()[k] for k in sorted(rules2())},
    }
    data = plistlib.dumps(code_resources, fmt=plistlib.FMT_XML)
    if data.endswith(b"\n"):
        data = data[:-1]
    return data
