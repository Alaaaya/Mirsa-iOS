"""Exact candidate package metadata gate. Never signs, installs or publishes."""
import hashlib
import json
import pathlib
import plistlib
import sys
import zipfile

path = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(path) as archive:
    roots = [n for n in archive.namelist() if n.startswith("Payload/") and n.count("/") == 2 and n.endswith(".app/Info.plist")]
    assert len(roots) == 1, "expected one main application"
    main = plistlib.loads(archive.read(roots[0]))
    assert not any("session-reset46" in n.lower() for n in archive.namelist()), "QA fixture packaged"
    assert b"QASESSION46" not in archive.read(roots[0]), "QA identity in main metadata"
    assert main.get("CFBundleIdentifier") == "com.alaa.mirsa", "source identity changed"
    assert not main.get("MirsaSetupMode"), "Setup is not the main app"
    plists = [roots[0]] + [n for n in archive.namelist() if n.startswith(roots[0].removesuffix("Info.plist")) and n.endswith(".appex/Info.plist")]
    for name in plists:
        info = plistlib.loads(archive.read(name))
        assert info.get("CFBundleShortVersionString") == "2.9.12", name
        assert info.get("CFBundleVersion") == "8.544.54", name
        if name != roots[0]:
            assert info.get("CFBundleIdentifier", "").startswith("com.alaa.mirsa."), name
print(json.dumps({"sha256": hashlib.file_digest(path.open("rb"), "sha256").hexdigest(), "bytes": path.stat().st_size, "version": "2.9.12", "build": "8.544.54", "checkedMainAndExtensions": len(plists)}))
