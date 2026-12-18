#!/usr/bin/env python3
"""Build an unpublished profile-policy payload without extracting or running input.

This stage deliberately preserves IPA URLs, digests, transport, and identities.
A later release generator must rebind and verify its exact native IPA separately.
No portal access, publication, certificate changes, or installed-file changes.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import stat
import zipfile

from patch_payload62 import patch

MAX_ARCHIVE = 16 * 1024 * 1024
MAX_MEMBER = 16 * 1024 * 1024
MAX_TOTAL = 64 * 1024 * 1024
MAX_MEMBERS = 2048


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_payload(data, expected_sha256):
    if (len(expected_sha256) != 64
            or any(c not in "0123456789abcdef" for c in expected_sha256)
            or len(data) > MAX_ARCHIVE
            or digest(data) != expected_sha256):
        raise ValueError("Payload SHA256 or size mismatch")
    files = {}
    total = 0
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        members = archive.infolist()
        if len(members) > MAX_MEMBERS:
            raise ValueError("Too many payload members")
        for member in members:
            name = member.filename
            parts = PurePosixPath(name).parts
            kind = stat.S_IFMT(member.external_attr >> 16)
            if (member.orig_filename != name or not name or name.startswith("/") or "\\" in name
                    or ":" in name or any(p in ("", ".", "..") for p in name.split("/"))
                    or not parts or member.is_dir()
                    or kind not in (0, stat.S_IFREG)
                    or name in files or member.flag_bits & 1
                    or member.file_size > MAX_MEMBER):
                raise ValueError("Unsupported payload member")
            total += member.file_size
            if total > MAX_TOTAL:
                raise ValueError("Payload expands beyond size limit")
            files[name] = archive.read(member)
    return files


def manifest_pins(files):
    manifest = json.loads(files["manifest.json"])
    pins = manifest.get("files", manifest)
    if not isinstance(pins, dict) or set(pins) != set(files) - {"manifest.json"}:
        raise ValueError("Manifest must cover exactly every payload file")
    if any(not isinstance(pin, str) or digest(files[name]) != pin
           for name, pin in pins.items()):
        raise ValueError("Payload manifest digest mismatch")
    return pins


def build(data, expected_sha256):
    files = read_payload(data, expected_sha256)
    manifest_pins(files)
    before = dict(files)
    patch(files)
    manifest_pins(files)
    changed = {name for name in set(before) | set(files)
               if before.get(name) != files.get(name)}
    allowed = {
        "manifest.json", "app/vendor/mirsa_ashell/provision_resume.py",
        "app/vendor/mirsa_ashell/profile_refresh62.py",
    }
    if changed != allowed:
        raise ValueError("Unexpected profile payload delta")
    result = io.BytesIO()
    with zipfile.ZipFile(result, "w", zipfile.ZIP_DEFLATED) as archive:
        for name in sorted(files):
            info = zipfile.ZipInfo(name, date_time=(2026, 12, 17, 0, 0, 0))
            info.external_attr = (stat.S_IFREG | 0o600) << 16
            archive.writestr(info, files[name], compress_type=zipfile.ZIP_DEFLATED)
    encoded = result.getvalue()
    roundtrip = read_payload(encoded, digest(encoded))
    manifest_pins(roundtrip)
    if roundtrip != files:
        raise ValueError("Payload roundtrip mismatch")
    return encoded


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--payload", required=True, type=Path)
    parser.add_argument("--source-sha256", required=True)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    if args.payload.stat().st_size > MAX_ARCHIVE:
        raise ValueError("Payload exceeds archive limit")
    encoded = build(args.payload.read_bytes(), args.source_sha256)
    # Exclusive creation protects existing releases, including .61.
    with args.output.open("xb") as output:
        output.write(encoded)
    print(json.dumps({
        "scope": "unpublished profile-policy stage, not a release or live portal proof",
        "source_sha256": args.source_sha256, "sha256": digest(encoded),
        "bytes": len(encoded), "output": str(args.output),
    }, sort_keys=True))


if __name__ == "__main__":
    main()
