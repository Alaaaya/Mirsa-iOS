"""Read-only ZIP checks BEFORE a signer or extractor sees the input."""
import plistlib
import stat
import zipfile
from pathlib import PurePosixPath
from .errors import BoundaryError


def inspect_ipa(path, expected_bundle, *, download_only=False):
    with zipfile.ZipFile(path) as z:
        entries = z.infolist()
        if len(entries) > 30000:
            raise BoundaryError("Too many ZIP entries")
        names, folded, expanded, infos, nested = set(), set(), 0, [], []
        for e in entries:
            n = e.filename
            p = PurePosixPath(n)
            if (not n or n.startswith("/") or "\\" in n or "\x00" in n
                    or any(x in {"..", ".", ""} for x in n.rstrip("/").split("/"))
                    or ":" in p.parts[0] or e.flag_bits & 1):
                raise BoundaryError("Unsafe ZIP path or encrypted entry")
            if n in names or n.casefold() in folded:
                raise BoundaryError("Duplicate or case-colliding ZIP path")
            names.add(n)
            folded.add(n.casefold())
            mode = e.external_attr >> 16
            kind = stat.S_IFMT(mode)
            if kind not in (0, stat.S_IFREG, stat.S_IFDIR):
                raise BoundaryError("Symlinks and special files are not accepted")
            expanded += e.file_size
            if e.file_size > 1024**3 or expanded > 2 * 1024**3:
                raise BoundaryError("Unpacked ZIP size limit")
            if e.file_size > 1024**2 and e.file_size > max(e.compress_size, 1) * 300:
                raise BoundaryError("Suspicious ZIP compression ratio")
            if n.endswith(".appex/Info.plist") or n.count(".app/") > 1:
                if not download_only:
                    raise BoundaryError("Nested apps/extensions need per-bundle profiles; unsupported")
                if n.endswith("/Info.plist") and (n.endswith(".app/Info.plist") or n.endswith(".appex/Info.plist")):
                    if e.file_size > 1024**2:
                        raise BoundaryError("Nested Info.plist too large")
                    nested.append(n)
            if len(p.parts) == 3 and p.parts[0] == "Payload" and p.parts[1].endswith(".app") and p.name == "Info.plist":
                infos.append(n)
        # A file cannot also be the parent of another entry.
        file_names = {e.filename for e in entries if not e.is_dir()}
        for n in names:
            if any(str(p) in file_names for p in PurePosixPath(n).parents if str(p) != "."):
                raise BoundaryError("ZIP file/directory collision")
        if len(infos) != 1:
            raise BoundaryError("Expected exactly one top-level app")
        info_entry = z.getinfo(infos[0])
        if info_entry.file_size > 1024**2:
            raise BoundaryError("Info.plist too large")
        info = plistlib.loads(z.read(info_entry))
        if info.get("CFBundleIdentifier") != expected_bundle:
            raise BoundaryError("IPA bundle identity differs from catalog")
        executable = info.get("CFBundleExecutable")
        if not isinstance(executable, str) or "/" in executable or executable in {"", ".", ".."}:
            raise BoundaryError("Invalid app executable")
        main = infos[0].rsplit("/", 1)[0] + "/" + executable
        if main not in file_names:
            raise BoundaryError("App executable missing")
        nested_bundles = []
        for n in nested:
            item = plistlib.loads(z.read(n))
            bundle = item.get("CFBundleIdentifier") if isinstance(item, dict) else None
            if not isinstance(bundle, str) or not bundle:
                raise BoundaryError("Invalid nested bundle identity")
            nested_bundles.append({"path": n, "bundle": bundle})
        return {"bundle": expected_bundle, "executable": main, "entries": len(entries),
                "unpacked_bytes": expanded, "nested_bundles": nested_bundles,
                "signing_validated": False}
