"""Reproducible source-only package. Never includes keys, IPA or native programs."""
import argparse
import ast
import hashlib
import json
from pathlib import Path
import stat
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DENIED = {".git", "__pycache__", ".pytest_cache", "tests", "downloads", "runtime"}
ALLOWED_SUFFIXES = {".py", ".md", ".txt", ".pem", ".der", ".json", ".crt", ".cfg", ".ini"}
ALLOWED_NAMES = {"LICENSE", "LICENSE.BariStore", "LICENSE.Mirsa", "METADATA", "WHEEL", "py.typed"}


def source_files(root=ROOT):
    files = {}
    for subtree in ("app", "device_transport"):
        for path in sorted((root / subtree).rglob("*")):
            rel = path.relative_to(root)
            if any(p in DENIED for p in rel.parts):
                continue
            if path.is_symlink():
                raise ValueError("Symlink rejected from source package")
            if not path.is_file():
                continue
            if path.suffix not in ALLOWED_SUFFIXES and path.name not in ALLOWED_NAMES and not path.name.endswith("-LICENSE"):
                raise ValueError("Unexpected file type in source package")
            blob = path.read_bytes()
            if path.suffix == ".py":
                ast.parse(blob, filename=rel.as_posix())
            files[rel.as_posix()] = blob
    for required in ("app/run.py", "device_transport/__init__.py", "device_transport/LICENSE.BariStore",
                     "app/vendor/six.py", "app/vendor/six-LICENSE",
                     "device_transport/keepalive.py", "device_transport/local_network.py"):
        if required not in files:
            raise ValueError("Required source missing")
    if any(b"PRIVATE KEY-----" in blob for name, blob in files.items()
           if name.endswith((".pem", ".der", ".crt"))):
        raise ValueError("Private material rejected")
    return files


def build(target, root=ROOT):
    files = source_files(root)
    manifest = {"files": {name: hashlib.sha256(blob).hexdigest() for name, blob in sorted(files.items())}}
    files["manifest.json"] = (json.dumps(manifest, sort_keys=True, indent=2) + "\n").encode()
    target = Path(target)
    target.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for name, content in sorted(files.items()):
            info = zipfile.ZipInfo(name, (2026, 12, 4, 0, 0, 0))
            info.create_system = 3
            info.external_attr = (stat.S_IFREG | 0o600) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, content, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    digest = hashlib.sha256(target.read_bytes()).hexdigest()
    return manifest, digest


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, default=ROOT / "payload" / "Mirsa-aShell-port.zip")
    args = parser.parse_args()
    manifest, digest = build(args.output)
    print(json.dumps({"sha256": digest, "bytes": args.output.stat().st_size, "files": len(manifest["files"])}))
