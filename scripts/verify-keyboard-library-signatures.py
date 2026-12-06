#!/usr/bin/env python3
"""Inspect exact rebuilt keyboard/list libraries and verify their packaged signed bytes."""
import argparse, hashlib, json, pathlib, platform, struct, subprocess, tempfile, zipfile
ROOT = pathlib.Path(__file__).resolve().parents[1]
NAMES = ("MirsaKeyboardBar.dylib", "MirsaListMotion.dylib")
def verify(path):
    data = path.read_bytes()
    assert len(data) >= 32, "truncated Mach-O"
    magic, cpu, _, kind, count, size, _, _ = struct.unpack_from("<8I", data)
    assert (magic, cpu, kind) == (0xfeedfacf, 0x100000c, 6), "expected arm64 dylib"
    assert 32 + size <= len(data)
    offset = 32; signatures = []
    for _ in range(count):
        command, length = struct.unpack_from("<II", data, offset)
        assert length >= 8 and offset + length <= 32 + size
        if command == 0x1d:
            assert length == 16
            signatures.append(struct.unpack_from("<II", data, offset + 8))
        offset += length
    assert offset == 32 + size and len(signatures) == 1, "missing or duplicate LC_CODE_SIGNATURE"
    start, length = signatures[0]
    assert start >= offset and length >= 12 and start + length <= len(data), "signature bounds"
    magic, superlength, slots = struct.unpack_from(">III", data, start)
    assert magic == 0xfade0cc0 and 12 + slots * 8 <= superlength <= length, "invalid embedded signature"
    directories = []
    for i in range(slots):
        slot, relative = struct.unpack_from(">II", data, start + 12 + i * 8)
        assert 12 + slots * 8 <= relative <= superlength - 8
        blobmagic, bloblength = struct.unpack_from(">II", data, start + relative)
        assert bloblength >= 8 and relative + bloblength <= superlength
        if blobmagic == 0xfade0c02:
            directories.append(slot)
    assert directories, "missing CodeDirectory"
    if platform.system() == "Darwin":
        subprocess.run(["codesign", "--verify", "--strict", "--verbose=2", str(path)], check=True)
    return {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data),
            "signatureOffset": start, "signatureBytes": length,
            "strictCodesignVerified": platform.system() == "Darwin"}
def main():
    parser = argparse.ArgumentParser(); parser.add_argument("--ipa", type=pathlib.Path)
    args = parser.parse_args()
    proof = {}
    for name in NAMES:
        source = ROOT / "ios-app/AddonAssets" / name
        proof[name] = verify(source)
        if args.ipa:
            with zipfile.ZipFile(args.ipa) as archive:
                assert archive.testzip() is None
                paths = [p for p in archive.namelist() if p.startswith("Payload/") and p.endswith(".app/AddonAssets/" + name)]
                assert len(paths) == 1
                packaged = archive.read(paths[0])
            assert packaged == source.read_bytes(), "packaged exact-byte mismatch: " + name
            with tempfile.TemporaryDirectory() as directory:
                extracted = pathlib.Path(directory) / name
                extracted.write_bytes(packaged)
                assert verify(extracted) == proof[name]
            proof[name]["packagedExactBytes"] = True
    target = ROOT / "build/keyboard-library-signatures.json"
    target.parent.mkdir(exist_ok=True)
    target.write_text(json.dumps(proof, indent=2) + "\n")
    print(json.dumps(proof, indent=2))
if __name__ == "__main__":
    main()
