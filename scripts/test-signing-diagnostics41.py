#!/usr/bin/env python3
"""Diagnostic-only scope and behavior guards, no fixture speed claim."""
from pathlib import Path
import subprocess, hashlib, sys, tempfile
from signing_diagnostics_review62 import bridge_baseline, lock_baseline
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
              "LiveEditSigning.verifyPacked", "PersonalInjectionProof.verifyPackedApp(finalApp, app: app, snapshot: injectionProof"]:
    assert token in swift, token
for token in ["ipa-bytes=", "free-bytes=", "source-protection=", "stage-protection=",
              "explicit-coordination=none", "source-copy=none-direct-read",
              "readSeconds", "shaSeconds", "closeSeconds", "pin-sidecar-read-or-atomic-protected-write"]:
    assert token in pin, token
# The complete original sidecar/pin policy remains literally unchanged except timing statements.
b = pin[pin.index('    @discardableResult static func pin'):pin.index('    static func verify(_ ipa')]
b = "\n".join(line for line in b.split("\n") if "sidecarStarted" not in line)
assert hashlib.sha256(b.encode()).hexdigest() == 'e5aff881065d81441fe493dd7b35804536c0fb5b0c99826021197ca6f7419efa', "original source pin policy changed"
# Exact inverse deltas preserve the old whole-file pins, not new generated hashes.
reviewed = {
    "ios-app/Apps/IPAEditorService.swift": bridge_baseline((root/"ios-app/Apps/IPAEditorService.swift").read_text()),
    "rust-core/Cargo.lock": lock_baseline((root/"rust-core/Cargo.lock").read_text()),
}
for name, digest in {'ios-app/Apps/IPAEditorService.swift': 'edfb4fb1094add4acbc8a5a5e3586956ddaeebd65fac17172dac6924bbaa1bd0', 'rust-core/Cargo.toml': '3727cc8b5733e04de55780e65ff5274578060400674a50f91cc921010f5e0cfe', 'rust-core/Cargo.lock': '5e413172e01ad6d053252e53bfbe09eb6090d1ad2dc2e7dc772f43a1387bb244'}.items():
    assert hashlib.sha256(reviewed[name].encode() if name in reviewed else (root/name).read_bytes()).hexdigest() == digest, name
# The reviewed local isideload patch changes resolution, not the dependency policy.
# Pin only its dependency manifests here, not an assumed audit of all vendor code.
for name, digest in {
    "rust-core/vendor/isideload/Cargo.toml": "576483df1f142db7cf5fc5dad20ebbe240816da94b78687503acebc43d207af2",
    "rust-core/vendor/isideload/Cargo.lock": "1118c8e60cfa2b273a5ed20f711222fb931388c9089c484874eab83b804aa6c7",
}.items():
    assert hashlib.sha256((root/name).read_bytes()).hexdigest() == digest, name
manifest = (root/"rust-core/Cargo.toml").read_text()
local_patch = '[patch.crates-io]\nisideload = { path = "vendor/isideload" }\n'
assert manifest.count(local_patch) == 1
legacy_manifest = manifest.replace(local_patch, '[patch.crates-io]\n')
assert hashlib.sha256(legacy_manifest.encode()).hexdigest() == "9746df12f3c7db99ce1f62fe05bc2c4f0bc8c2ada4f6ef7cdefc164f0cf3d67d", "unreviewed manifest delta"
# Reviewed baseline includes crc32fast for signed-entry comparison (.59).
# Retain exact lockfile guards around installation-proxy privacy filtering.
# Removing these exact additions must reproduce the original whole-file lock pin.
lock = reviewed["rust-core/Cargo.lock"]
# Restore only the registry provenance removed by the local path patch.
local_isideload = '[[package]]\nname = "isideload"\nversion = "0.5.2"\ndependencies = [\n'
registry_isideload = '''[[package]]
name = "isideload"
version = "0.5.2"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "7cab6348bffd8f32c9358b80c8723bc1da45ad97b0c1f30a1533ade22d4d9496"
dependencies = [
'''
assert lock.count(local_isideload) == 1
lock = lock.replace(local_isideload, registry_isideload)
assert hashlib.sha256(lock.encode()).hexdigest() == "058004804929b03b75b82da74c788921af5cbc00b2e0edf001e74afc6091123f", "unreviewed local dependency delta"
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
assert hashlib.sha256(legacy_lock.encode()).hexdigest() == "d94b47c0b14851438ffa4a7d869e617223a5960fd1f569dc58f7b46c1e520a16", "unreviewed lockfile delta"
# Reviewed baseline also includes explicit collision consent and bounded injected-dylib discovery.
# The archive bridge still permits only explicit paired extract/pack opt-in.
# Normalize that precise delta and retain the original build41 whole-file guard.
bridge = reviewed["ios-app/Apps/IPAEditorService.swift"]
assert bridge.count("reuseCompressedEntries: Bool = false") == 1
opt_in = '''        // Paired extract/pack opt-in. Rust owns the same-process snapshot and
        // byte-identity checks; absent stays legacy for every other caller.
        if reuseCompressedEntries && (operation == "extract" || operation == "pack") {
            request["reuse_compressed_entries"] = true
        }
'''
assert bridge.count(opt_in) == 1
legacy_bridge = bridge.replace(", reuseCompressedEntries: Bool = false", "").replace(opt_in, "")
assert hashlib.sha256(legacy_bridge.encode()).hexdigest() == "63b8f2662419dc5bb7331539adecd1b1e1fde6681a0f310ecb55d58d47c774bf", "unreviewed archive bridge delta"
if sys.platform == "darwin":
    # Typecheck the exact production Foundation/CryptoKit diagnostics and pin on the device SDK.
    body = pin[pin.index("enum RuntimeOriginalIPA {"):pin.index("/// All filesystem edits are isolated")]
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory)/"OriginalDiagnostics.swift"
        source.write_text("import Foundation\nimport CryptoKit\nenum RuntimeTranslationError: Error { case changedOriginal }\n" + body)
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-typecheck", "-target", "arm64-apple-ios18.0", "-sdk", sdk, str(source)], check=True)
    print("PASS native device SDK production diagnostics and immutable source pin typecheck")
print("PASS diagnostics41 retains source pin, dependencies and signing gates with reviewed collision controls, signed CRC comparison and archive opt-in")
