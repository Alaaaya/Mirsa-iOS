#!/usr/bin/env python3
"""Report measured IPA payload and Mach-O sizes, never an estimated target."""
import hashlib
import json
import plistlib
import re
import sys
import zipfile
from pathlib import Path


def analyze(ipa, load_commands=None):
    data = ipa.read_bytes()
    with zipfile.ZipFile(ipa) as archive:
        infos = [entry for entry in archive.infolist() if not entry.is_dir()]
        manifests = [entry for entry in infos
                     if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", entry.filename)]
        if len(manifests) != 1:
            raise ValueError("Expected one top-level app")
        info = plistlib.loads(archive.read(manifests[0]))
        root = manifests[0].filename.removesuffix("Info.plist")
        executable = root + info["CFBundleExecutable"]
        if info["CFBundleIdentifier"] != "com.alaa.mirsa.setup":
            raise ValueError("Existing Setup bundle identity changed")
        groups = {name: {"uncompressed_bytes": 0, "compressed_bytes": 0, "files": 0}
                  for name in ("executable", "assets", "plists", "signature", "other")}
        for entry in infos:
            path = entry.filename
            if path == executable:
                kind = "executable"
            elif path.endswith(".car") or path.endswith(".png"):
                kind = "assets"
            elif path.endswith(".plist"):
                kind = "plists"
            elif "/_CodeSignature/" in path:
                kind = "signature"
            else:
                kind = "other"
            groups[kind]["uncompressed_bytes"] += entry.file_size
            groups[kind]["compressed_bytes"] += entry.compress_size
            groups[kind]["files"] += 1
        forbidden = ("PlugIns/", "RuntimeTranslationAssets/", "BackgroundNotificationAssets/",
                     "VideoCAML/", "Frameworks/CydiaSubstrate")
        if any(any(part in item.filename for part in forbidden) for item in infos):
            raise ValueError("Unused full Mirsa features accidentally included in Setup")
        if groups["executable"]["files"] != 1:
            raise ValueError("Missing Setup executable")
        report = {
            "artifact": ipa.name,
            "bytes": len(data),
            "sha256": hashlib.sha256(data).hexdigest(),
            "bundle_identifier": info["CFBundleIdentifier"],
            "payload": groups,
            "zip_metadata_bytes": len(data) - sum(i.compress_size for i in infos),
            "uncompressed_payload_bytes": sum(i.file_size for i in infos),
            "target_max_bytes": 2_000_000,
            "meets_2mb_target": len(data) <= 2_000_000,
            "meets_5mb_target": len(data) <= 5_000_000,
            "signing": "Ad hoc test package, not provisioned for a device",
            "not_implemented": [
                "Session reader in the downloaded full Mirsa release",
            ],
            "untested": [
                "Physical iPhone pairing and LocalDevVPN connectivity",
                "Paired-device VendContainer transfer to a development-signed Setup with FileSharing disabled",
                "Real-device Keychain secure certificate/private-key/pairing import and renewal",
                "Apple sign-in, 2FA, certificate/provisioning requests",
                "Update preserving an installed Mirsa and its data/keychain",
                "Shared session interoperability with the downloaded full Mirsa release",
            ],
        }
    segments = {}
    if load_commands and load_commands.exists():
        current = None
        for line in load_commands.read_text().splitlines():
            match = re.fullmatch(r"\s*segname (\S+)\s*", line)
            if match:
                current = match[1]
            match = re.fullmatch(r"\s*filesize (\d+)\s*", line)
            if match and current:
                segments[current] = int(match[1])
                current = None
        report["macho_segment_file_bytes"] = segments
    return report


if __name__ == "__main__":
    ipa, output = map(Path, sys.argv[1:3])
    commands = Path(sys.argv[3]) if len(sys.argv) > 3 else None
    report = analyze(ipa, commands)
    output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(report, ensure_ascii=False, indent=2))
