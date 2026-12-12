#!/usr/bin/env python3
"""Rebuild the pinned a-Shell payload with the 2.9.8 receiver handoff + cleanup fixes.

Inputs are the CURRENTLY PINNED upstream artifacts (verified by SHA256 before use):
  --package  Mirsa-aShell-port.zip     sha256 26a8591929709d0438fc62fe047c17e89b97bc6d81f2a4b1fa74a4b07544328f
  --bootstrap bootstrap.py             sha256 f81d28f9b33234474ccada66f827f63abc451937075bec558951419ea47859f9
Applies patches/run.py.patch, patches/adapter.py.patch, patches/bootstrap.py.patch, adds
mirsa_install_handoff.py as app/mirsa_install_handoff.py, regenerates manifest.json and
writes OUT/Mirsa-aShell-port.zip, OUT/bootstrap.py and OUT/release-template.json with
fresh SHA256 values. Publishing (commit + raw URLs) is the owner's step; nothing is uploaded.
"""
import argparse, hashlib, json, pathlib, shutil, subprocess, sys, tempfile, zipfile

PINNED_PACKAGE = "26a8591929709d0438fc62fe047c17e89b97bc6d81f2a4b1fa74a4b07544328f"
PINNED_BOOTSTRAP = "f81d28f9b33234474ccada66f827f63abc451937075bec558951419ea47859f9"
HERE = pathlib.Path(__file__).resolve().parent


def sha(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def patch(target_dir, patch_file):
    subprocess.run(["patch", "-p1", "--forward", "--no-backup-if-mismatch", "-d", str(target_dir), "-i", str(patch_file)],
                   check=True, stdout=subprocess.DEVNULL)


def build(package, bootstrap, out, ipa_url="REPLACE_WITH_IMMUTABLE_URL/mirsa-update-unsigned-8.544.46.ipa",
          ipa_sha256="REPLACE_WITH_SHA256_OF_UNSIGNED_8.544.46_IPA"):
    raise SystemExit("Legacy bundle-secret handoff is disabled. Use reviewed native-first layout2.")
    if sha(package) != PINNED_PACKAGE or sha(bootstrap) != PINNED_BOOTSTRAP:
        raise SystemExit("Pinned upstream input hash mismatch; refusing to patch unknown bytes.")
    out = pathlib.Path(out); out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp) / "pkg"
        with zipfile.ZipFile(package) as z:
            z.extractall(root)
        # Patches are written against app/run.py and device_transport/adapter.py.
        stage = pathlib.Path(tmp) / "stage"; stage.mkdir()
        for name, rel in (("run.py", "app/run.py"), ("adapter.py", "device_transport/adapter.py")):
            shutil.copy(root / rel, stage / name)
        patch(stage, HERE / "patches/run.py.patch")
        patch(stage, HERE / "patches/adapter.py.patch")
        shutil.copy(stage / "run.py", root / "app/run.py")
        shutil.copy(stage / "adapter.py", root / "device_transport/adapter.py")
        shutil.copy(HERE / "mirsa_install_handoff.py", root / "app/mirsa_install_handoff.py")
        files = {}
        for p in sorted(root.rglob("*")):
            rel = p.relative_to(root).as_posix()
            if p.is_file() and rel != "manifest.json" and "__pycache__" not in p.parts:
                files[rel] = sha(p)
        (root / "manifest.json").write_text(json.dumps({"files": files}, indent=2, sort_keys=True) + "\n")
        zpath = out / "Mirsa-aShell-port.zip"
        with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
            for p in sorted(root.rglob("*")):
                if p.is_file():
                    info = zipfile.ZipInfo(p.relative_to(root).as_posix(), date_time=(2026, 12, 12, 0, 0, 0))
                    info.external_attr = 0o100600 << 16
                    z.writestr(info, p.read_bytes(), zipfile.ZIP_DEFLATED)
        bstage = pathlib.Path(tmp) / "boot"; bstage.mkdir()
        shutil.copy(bootstrap, bstage / "bootstrap.py")
        patch(bstage, HERE / "patches/bootstrap.py.patch")
        shutil.copy(bstage / "bootstrap.py", out / "bootstrap.py")
    release = {"schema": 1, "source_commit": "REPLACE_WITH_SOURCE_COMMIT_40HEX",
               "package_url": "REPLACE_WITH_IMMUTABLE_RAW_URL/Mirsa-aShell-port.zip",
               "package_sha256": sha(zpath), "ipa_url": ipa_url, "ipa_sha256": ipa_sha256}
    (out / "release-template.json").write_text(json.dumps(release, indent=2) + "\n")
    print(json.dumps({"package_sha256": sha(zpath), "bootstrap_sha256": sha(out / "bootstrap.py"),
                      "files": len(files)}, indent=1))


if __name__ == "__main__":
    a = argparse.ArgumentParser()
    a.add_argument("--package", required=True); a.add_argument("--bootstrap", required=True)
    a.add_argument("--out", required=True)
    args = a.parse_args()
    build(args.package, args.bootstrap, args.out)
