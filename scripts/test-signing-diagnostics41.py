#!/usr/bin/env python3
"""Diagnostic-only scope and behavior guards, no fixture speed claim."""
from pathlib import Path
import subprocess, hashlib, sys, tempfile
root = Path(__file__).resolve().parents[1]
rust = (root/"rust-core/src/ipa_editor.rs").read_text()
swift = (root/"ios-app/Apps/PersonalCertificateView.swift").read_text()
pin = (root/"ios-app/Apps/RuntimeArabicTranslation.swift").read_text()
for token in ["raw_copy_file", "capture_original", "REPACK_RECEIPTS", "fclonefileat"]:
    assert token not in rust, token
for token in ['"source-read"', '"output-write"', '"output-flush"', '"output-close"',
              '"directory-create"', '"permissions"', '"enumeration"', '"validation"',
              '"stream-crc-or-compress"', '"finalize"', "counters=nested-not-additive"]:
    assert token in rust, token
# Existing algorithm and proof calls are required, not replaced by fixture logic.
for token in ["let stored = level == 0 || is_stored_media", "reader.by_ref().take(size + 1)",
              "out.flush().map_err(err)?;", "if copied != size", "zip.finish()",
              "io::BufWriter::with_capacity(1 << 20, out)",
              "io::BufReader::with_capacity(1 << 20, DiagnosticFile::new(file, false))"]:
    assert token in rust, token
for token in ["sync_all(", "sync_data(", "set_len("]:
    assert token not in rust[:rust.index("/// Debian ar envelope only.")], token
for token in ["RuntimeOriginalIPA.pin(ipa)", "PersonalInjectionProof.verifyPacked",
              "PersonalInjectionProof.record", "SigningAddons.verifyPacked",
              "LiveEditSigning.verifyPacked", "PersonalInjectionProof.verify(injectionProof"]:
    assert token in swift, token
for token in ["ipa-bytes=", "free-bytes=", "source-protection=", "stage-protection=",
              "explicit-coordination=none", "source-copy=none-direct-read",
              "readSeconds", "shaSeconds", "closeSeconds", "pin-sidecar-read-or-atomic-protected-write"]:
    assert token in pin, token
# The complete original sidecar/pin policy remains literally unchanged except timing statements.
b = pin[pin.index('    @discardableResult static func pin'):pin.index('    static func verify(_ ipa')]
b = "\n".join(line for line in b.split("\n") if "sidecarStarted" not in line)
assert hashlib.sha256(b.encode()).hexdigest() == 'e5aff881065d81441fe493dd7b35804536c0fb5b0c99826021197ca6f7419efa', "original source pin policy changed"
for name, digest in {'ios-app/Apps/IPAEditorService.swift': 'df792df5b71128cacdcc1f68b99f627a05a0521fea05c2d1f0fbd3de59ab561e', 'rust-core/Cargo.toml': '9746df12f3c7db99ce1f62fe05bc2c4f0bc8c2ada4f6ef7cdefc164f0cf3d67d', 'rust-core/Cargo.lock': '0d29fccce620d887512d8e7831993c686daa3be5eaf636aef8a3b821d5bc5e53'}.items():
    assert hashlib.sha256((root/name).read_bytes()).hexdigest() == digest, name
# Permit only the reviewed installation-proxy privacy filter dependency delta.
# Removing these exact additions must reproduce the original whole-file lock pin.
lock = (root/"rust-core/Cargo.lock").read_text()
idevice = lock[lock.index('[[package]]\nname = "idevice"\n'):lock.index('[[package]]\nname = "idevice-ffi"\n')]
assert idevice.count(' "regex",\n') == 1
regex_package = '''[[package]]
name = "regex"
version = "1.13.1"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "f020237b6c8eed93db2e2cb53c00c60a8e1bc73da7d073199a1180401450218d"
dependencies = [
 "aho-corasick",
 "memchr",
 "regex-automata",
 "regex-syntax",
]

'''
assert lock.count(regex_package) == 1
legacy_lock = lock.replace(idevice, idevice.replace(' "regex",\n', '')).replace(regex_package, '')
assert hashlib.sha256(legacy_lock.encode()).hexdigest() == "58aefd86be4b23fda647186de9f9b874ebea494a0fc964b58fa9cfb5ddedaf38", "unreviewed lockfile delta"
# Build43 permits only the reviewed paired extract/pack opt-in in this bridge.
# Normalize that precise delta and retain the original build41 whole-file guard.
bridge = (root/"ios-app/Apps/IPAEditorService.swift").read_text()
assert bridge.count("reuseCompressedEntries: Bool = false") == 1
opt_in = '''        // Paired extract/pack opt-in. Rust owns the same-process snapshot and
        // byte-identity checks; absent stays legacy for every other caller.
        if reuseCompressedEntries && (operation == "extract" || operation == "pack") {
            request["reuse_compressed_entries"] = true
        }
'''
assert bridge.count(opt_in) == 1
legacy_bridge = bridge.replace(", reuseCompressedEntries: Bool = false", "").replace(opt_in, "")
assert hashlib.sha256(legacy_bridge.encode()).hexdigest() == "fd5e3dc11a70c5115e5cad14205b0fa3b0a8c85b03b3c86837243a57e15d97ea", "unreviewed archive bridge delta"
if sys.platform == "darwin":
    # Typecheck the exact production Foundation/CryptoKit diagnostics and pin on the device SDK.
    body = pin[pin.index("enum RuntimeOriginalIPA {"):pin.index("/// All filesystem edits are isolated")]
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory)/"OriginalDiagnostics.swift"
        source.write_text("import Foundation\nimport CryptoKit\nenum RuntimeTranslationError: Error { case changedOriginal }\n" + body)
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-typecheck", "-target", "arm64-apple-ios18.0", "-sdk", sdk, str(source)], check=True)
    print("PASS native device SDK production diagnostics and immutable source pin typecheck")
print("PASS diagnostics41 retains source pin, dependencies and signing gates with reviewed build43 opt-in only")
