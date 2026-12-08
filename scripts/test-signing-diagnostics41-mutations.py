#!/usr/bin/env python3
"""Exercise diagnostics41 dependency guards without editing the real worktree."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
files = [
    "scripts/test-signing-diagnostics41.py",
    "rust-core/src/ipa_editor.rs",
    "ios-app/Apps/PersonalCertificateView.swift",
    "ios-app/Apps/RuntimeArabicTranslation.swift",
    "ios-app/Apps/IPAEditorService.swift",
    "rust-core/Cargo.toml",
    "rust-core/Cargo.lock",
    "rust-core/vendor/isideload/Cargo.toml",
    "rust-core/vendor/isideload/Cargo.lock",
]
cases = [
    ("local patch escape", "rust-core/Cargo.toml",
     'path = "vendor/isideload"', 'path = "../isideload"'),
    ("unrelated manifest change", "rust-core/Cargo.toml",
     'rsa = "0.9.9"', 'rsa = "0.9.8"'),
    ("local package version", "rust-core/Cargo.lock",
     'name = "isideload"\nversion = "0.5.2"', 'name = "isideload"\nversion = "0.5.3"'),
    ("unexpected registry fallback", "rust-core/Cargo.lock",
     'name = "isideload"\nversion = "0.5.2"\n',
     'name = "isideload"\nversion = "0.5.2"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\n'),
    ("unrelated lock package", "rust-core/Cargo.lock",
     'name = "aho-corasick"', 'name = "aho-corasicx"'),
    ("prior regex version guard", "rust-core/Cargo.lock",
     'name = "regex"\nversion = "1.13.1"', 'name = "regex"\nversion = "1.13.2"'),
    ("prior regex dependency guard", "rust-core/Cargo.lock",
     ' "regex",\n', ''),
    ("vendored manifest", "rust-core/vendor/isideload/Cargo.toml",
     'version = "0.5.2"', 'version = "0.5.3"'),
    ("vendored lock", "rust-core/vendor/isideload/Cargo.lock",
     'name = "adler2"', 'name = "adler3"'),
]
with tempfile.TemporaryDirectory() as directory:
    target = Path(directory)
    for name in files:
        destination = target/name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(root/name, destination)
    command = [sys.executable, "-B", str(target/files[0])]
    subprocess.run(command, check=True)
    for label, name, before, after in cases:
        path = target/name
        original = path.read_bytes()
        assert before.encode() in original, label
        try:
            path.write_bytes(original.replace(before.encode(), after.encode(), 1))
            result = subprocess.run(command, capture_output=True, text=True)
            assert result.returncode != 0, "accepted mutation: " + label
            assert "AssertionError" in result.stderr, result.stderr
            print("PASS rejects " + label)
        finally:
            path.write_bytes(original)
    subprocess.run(command, check=True)
print("PASS diagnostics41 dependency mutation coverage")
