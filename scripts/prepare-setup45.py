#!/usr/bin/env python3
"""Prepare an UNSIGNED TEST Setup from an independently verified full Mirsa IPA.
Offline only. Never signs, installs, contacts accounts, or publishes.
"""
import argparse
import copy
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import stat
import tempfile
import zipfile

MAX_BYTES = 512 * 1024 * 1024
MAIN = "com.alaa.mirsa"
SETUP = MAIN + ".setup"

def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()

def prepare(source, output, expected_sha256, build, revision):
    source, output = Path(source), Path(output)
    if source.resolve() == output.resolve() or output.exists():
        raise ValueError("Output must be a new file, never replace input or existing artifacts")
    if not re.fullmatch(r"[0-9a-f]{64}", expected_sha256):
        raise ValueError("Full independently verified SHA256 required")
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("Full independently verified CI source revision required")
    if build != "8.544.45":
        raise ValueError("This TEST route is restricted to verified build 8.544.45")
    if source.stat().st_size > MAX_BYTES or sha(source) != expected_sha256:
        raise ValueError("Input size or SHA256 mismatch")
    with zipfile.ZipFile(source) as z:
        entries = z.infolist()
        names = [i.filename for i in entries]
        if len(names) != len(set(names)) or len(names) > 10000:
            raise ValueError("Duplicate or excessive archive entries")
        if sum(i.file_size for i in entries) > MAX_BYTES:
            raise ValueError("Excessive expanded archive")
        for i in entries:
            p = PurePosixPath(i.filename)
            if (p.is_absolute() or ".." in p.parts or "\\" in i.filename or
                stat.S_ISLNK(i.external_attr >> 16) or i.flag_bits & 1):
                raise ValueError("Unsafe archive entry")
            if not i.filename.startswith("Payload/"):
                raise ValueError("Unexpected non-Payload entry")
        roots = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(roots) != 1:
            raise ValueError("Expected exactly one main app")
        info_path = roots[0]
        root = info_path[:-len("Info.plist")]
        info = plistlib.loads(z.read(info_path))
        if (info.get("CFBundleIdentifier") != MAIN or info.get("CFBundleVersion") != build or
            info.get("MirsaSetupMode") or not info.get("CFBundleExecutable")):
            raise ValueError("Not the expected full Mirsa build")
        executable = root + info["CFBundleExecutable"]
        if executable not in names:
            raise ValueError("Missing main executable")
        replacements = {}
        # Rebase all nested app/extension identities, without team assumptions.
        bundle_infos = [n for n in names if n == info_path or
                        re.search(r"\.(app|appex)/Info\.plist$", n)]
        mapping = {}
        originals = {}
        for n in bundle_infos:
            d = plistlib.loads(z.read(n))
            old = d.get("CFBundleIdentifier", "")
            if not (old == MAIN or old.startswith(MAIN + ".")) or old in mapping:
                raise ValueError("Unrelated or duplicate nested bundle identity")
            if d.get("CFBundleVersion") != build:
                raise ValueError("Nested build differs from verified main build")
            mapping[old] = SETUP + old[len(MAIN):]
            originals[n] = d
        keys = {"CFBundleIdentifier", "WKCompanionAppBundleIdentifier",
                "WKAppBundleIdentifier", "NSExtensionContainingAppBundleIdentifier"}
        def rewrite(v):
            if isinstance(v, dict):
                return {k: mapping.get(x, x) if k in keys and isinstance(x, str)
                        else rewrite(x) for k, x in v.items()}
            if isinstance(v, list):
                return [rewrite(x) for x in v]
            return v
        for n, d in originals.items():
            d = rewrite(copy.deepcopy(d))
            if n == info_path:
                d["MirsaSetupMode"] = True
                d["CFBundleDisplayName"] = d["CFBundleName"] = "Mirsa Setup"
                # Do not steal main-app links, including mixed URL-type entries.
                types = []
                for t in d.get("CFBundleURLTypes", []):
                    t = dict(t)
                    t["CFBundleURLSchemes"] = [s for s in t.get("CFBundleURLSchemes", [])
                                               if s != "mirsa-container"]
                    if t["CFBundleURLSchemes"]:
                        types.append(t)
                d["CFBundleURLTypes"] = types
            replacements[n] = plistlib.dumps(d, fmt=plistlib.FMT_BINARY)
        fd, tmp = tempfile.mkstemp(prefix=".setup45-", dir=output.parent)
        os.close(fd)
        try:
            with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_DEFLATED) as out:
                for entry in entries:
                    parts = PurePosixPath(entry.filename).parts
                    if "_CodeSignature" in parts or parts[-1] == "embedded.mobileprovision":
                        continue
                    out.writestr(copy.copy(entry), replacements.get(entry.filename, z.read(entry)))
            with zipfile.ZipFile(tmp) as check:
                if check.testzip() is not None or check.read(executable) != z.read(executable):
                    raise ValueError("Output integrity or executable preservation failed")
            # Exclusive destination creation also prevents races from overwriting artifacts.
            with open(output, "xb") as dest, open(tmp, "rb") as src:
                for chunk in iter(lambda: src.read(1024 * 1024), b""):
                    dest.write(chunk)
        finally:
            Path(tmp).unlink(missing_ok=True)
    return {"kind": "unsigned-test-setup", "inputSHA256": expected_sha256,
            "outputSHA256": sha(output), "sourceRevisionSuppliedByVerifier": revision,
            "build": build, "bundleIdentifier": SETUP,
            "requiresExternalSigning": True, "published": False,
            "deviceTested": False, "note": "Does not attest CI success or installed-device identity"}

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("ipa", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--sha256", required=True)
    p.add_argument("--build", required=True)
    p.add_argument("--source-revision", required=True)
    a = p.parse_args()
    print(json.dumps(prepare(a.ipa, a.output, a.sha256, a.build, a.source_revision), indent=2))

if __name__ == "__main__":
    main()
