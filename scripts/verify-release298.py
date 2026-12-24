"""Exact candidate package metadata gate. Never signs, installs or publishes."""
import argparse
import hashlib
import json
import pathlib
import plistlib
import zipfile


def require(condition, message):
    # Metadata checks must remain active under python -O.
    if not condition:
        raise ValueError(message)


def verify(path, private69=False):
    expected_build = "8.544.69" if private69 else "8.544.68"
    required_main = "Payload/Mirsa.app/Info.plist"
    required_extension = "Payload/Mirsa.app/PlugIns/MirsaLiveActivity.appex/Info.plist"
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)), "duplicate archive entry")
        require(archive.testzip() is None, "corrupt archive entry")
        roots = [n for n in names if n.startswith("Payload/") and n.count("/") == 2 and n.endswith(".app/Info.plist")]
        require(len(roots) == 1, "expected one main application")
        main = plistlib.loads(archive.read(roots[0]))
        require(not any("session-reset46" in n.lower() for n in names), "QA fixture packaged")
        require(b"QASESSION46" not in archive.read(roots[0]), "QA identity in main metadata")
        require(main.get("CFBundleIdentifier") == "com.alaa.mirsa", "source identity changed")
        require(not main.get("MirsaSetupMode"), "Setup is not the main app")
        plists = [roots[0]] + [n for n in names if n.startswith(roots[0].removesuffix("Info.plist")) and n.endswith(".appex/Info.plist")]
        if private69:
            require(roots == [required_main], "unexpected private main application path")
            require(plists == [required_main, required_extension], "expected exactly the required Live Activity extension")
            extension_paths = set()
            for name in names:
                parts = pathlib.PurePosixPath(name).parts
                require(".." not in parts and not name.startswith("/"), "noncanonical archive path")
                for i, part in enumerate(parts):
                    if part.endswith(".appex"):
                        extension_paths.add("/".join(parts[:i + 1]))
            require(extension_paths == {required_extension.removesuffix("/Info.plist")}, "unexpected extension directory")
        for name in plists:
            info = plistlib.loads(archive.read(name))
            require(info.get("CFBundleShortVersionString") == "2.9.16", "wrong marketing version in " + name)
            require(info.get("CFBundleVersion") == expected_build, "wrong build version in " + name)
            if name != roots[0]:
                if private69:
                    require(info.get("CFBundleIdentifier") == "com.alaa.mirsa.liveactivity", "wrong Live Activity identity")
                else:
                    require(info.get("CFBundleIdentifier", "").startswith("com.alaa.mirsa."), "wrong extension identity")
    with path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return {"sha256": digest, "bytes": path.stat().st_size, "version": "2.9.16",
            "build": expected_build, "checkedMainAndExtensions": len(plists)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=pathlib.Path)
    parser.add_argument("--private69", action="store_true",
                        help="Require exact private .69 main and required Live Activity, not an arbitrary build")
    args = parser.parse_args()
    print(json.dumps(verify(args.ipa, private69=args.private69)))


if __name__ == "__main__":
    main()
