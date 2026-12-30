#!/usr/bin/env python3
"""Compare before/after UI screenshots and write a coverage report.

This tool never invents images. It only compares PNG/JPEG files that already
exist, typically exported from an iOS Simulator XCTest run.

Usage:
  python3 scripts/ui-visual-check.py --before DIR --after DIR --out DIR
  python3 scripts/ui-visual-check.py --self-test
"""
from __future__ import annotations

import argparse
import json
import struct
import sys
import zlib
from pathlib import Path


def _png_size(data: bytes) -> tuple[int, int] | None:
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    width, height = struct.unpack(">II", data[16:24])
    return width, height


def _read(path: Path) -> bytes:
    return path.read_bytes()


def _images(folder: Path) -> dict[str, Path]:
    found: dict[str, Path] = {}
    if not folder.is_dir():
        return found
    for path in sorted(folder.rglob("*")):
        if path.suffix.lower() in {".png", ".jpg", ".jpeg"}:
            found[path.name] = path
    return found


def compare_pair(before: Path, after: Path) -> dict:
    a = _read(before)
    b = _read(after)
    size_a = _png_size(a)
    size_b = _png_size(b)
    same_bytes = a == b
    return {
        "before": str(before),
        "after": str(after),
        "beforeBytes": len(a),
        "afterBytes": len(b),
        "beforeSize": size_a,
        "afterSize": size_b,
        "identical": same_bytes,
        "sizeChanged": size_a != size_b,
    }


def coverage_from_names(names: list[str]) -> dict:
    languages, themes, pages, devices = set(), set(), set(), set()
    for name in names:
        stem = Path(name).stem
        parts = stem.split("-")
        if parts and parts[0] in {"ar", "en"}:
            languages.add(parts[0])
        if "-ar-" in f"-{stem}-":
            languages.add("ar")
        if "-en-" in f"-{stem}-":
            languages.add("en")
        for theme in ("liquid", "classic", "porcelainGold", "arcticGlass", "obsidianInk", "sagePaper", "warmCopper"):
            if theme in stem:
                themes.add(theme)
        for page in ("apps", "sources", "tools", "encrypted", "more", "settings", "setup", "login", "discovery", "certificates"):
            if f"-{page}-" in f"-{stem}-" or stem.endswith(f"-{page}"):
                pages.add(page)
        if "iPad" in name or "ipad" in name:
            devices.add("iPad")
        if "iPhone" in name or "iphone" in name:
            devices.add("iPhone")
    return {
        "languages": sorted(languages),
        "themes": sorted(themes),
        "pages": sorted(pages),
        "devices": sorted(devices),
        "count": len(names),
    }


def run_compare(before_dir: Path, after_dir: Path, out_dir: Path) -> int:
    before = _images(before_dir)
    after = _images(after_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    names = sorted(set(before) | set(after))
    rows = []
    missing_before = []
    missing_after = []
    changed = []
    for name in names:
        if name not in before:
            missing_before.append(name)
            continue
        if name not in after:
            missing_after.append(name)
            continue
        row = compare_pair(before[name], after[name])
        row["name"] = name
        rows.append(row)
        if not row["identical"]:
            changed.append(name)
    report = {
        "beforeDir": str(before_dir),
        "afterDir": str(after_dir),
        "paired": len(rows),
        "changed": changed,
        "missingBefore": missing_before,
        "missingAfter": missing_after,
        "beforeCoverage": coverage_from_names(list(before)),
        "afterCoverage": coverage_from_names(list(after)),
        "pairs": rows,
        "note": "Byte identity is a coarse check. Review changed screenshots visually; identical files mean that capture did not change.",
    }
    (out_dir / "visual-compare.json").write_text(json.dumps(report, indent=2) + "\n")
    lines = [
        f"Paired screenshots: {len(rows)}",
        f"Changed: {len(changed)}",
        f"Missing before: {len(missing_before)}",
        f"Missing after: {len(missing_after)}",
        "Before coverage: " + json.dumps(report["beforeCoverage"]),
        "After coverage: " + json.dumps(report["afterCoverage"]),
    ]
    (out_dir / "visual-compare.txt").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))
    return 0 if rows or (before and after) else 1


def _minimal_png(width: int, height: int, rgb: tuple[int, int, int]) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )


def self_test() -> int:
    import tempfile

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        before = root / "before"
        after = root / "after"
        out = root / "out"
        before.mkdir()
        after.mkdir()
        (before / "ar-liquid-apps-main.png").write_bytes(_minimal_png(4, 4, (10, 10, 10)))
        (after / "ar-liquid-apps-main.png").write_bytes(_minimal_png(4, 4, (200, 200, 200)))
        (before / "en-porcelainGold-settings-theme.png").write_bytes(_minimal_png(4, 4, (1, 2, 3)))
        (after / "en-porcelainGold-settings-theme.png").write_bytes(_minimal_png(4, 4, (1, 2, 3)))
        code = run_compare(before, after, out)
        report = json.loads((out / "visual-compare.json").read_text())
        assert code == 0
        assert report["paired"] == 2
        assert report["changed"] == ["ar-liquid-apps-main.png"]
        assert "ar" in report["beforeCoverage"]["languages"]
        assert "porcelainGold" in report["afterCoverage"]["themes"]
    print("SELF-TEST PASS")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before", type=Path)
    parser.add_argument("--after", type=Path)
    parser.add_argument("--out", type=Path, default=Path("build/ui-visual-check"))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.before or not args.after:
        parser.error("--before and --after are required unless --self-test is set")
    return run_compare(args.before, args.after, args.out)


if __name__ == "__main__":
    sys.exit(main())
