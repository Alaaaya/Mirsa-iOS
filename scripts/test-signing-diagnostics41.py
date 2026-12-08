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
for name, digest in {'ios-app/Apps/IPAEditorService.swift': 'b7fe5c12234e036512accf4133da8cb9568689a5e51416cc8ed0cbfc5e344da6', 'rust-core/Cargo.toml': '9746df12f3c7db99ce1f62fe05bc2c4f0bc8c2ada4f6ef7cdefc164f0cf3d67d', 'rust-core/Cargo.lock': '58aefd86be4b23fda647186de9f9b874ebea494a0fc964b58fa9cfb5ddedaf38'}.items():
    assert hashlib.sha256((root/name).read_bytes()).hexdigest() == digest, name
if sys.platform == "darwin":
    # Typecheck the exact production Foundation/CryptoKit diagnostics and pin on the device SDK.
    body = pin[pin.index("enum RuntimeOriginalIPA {"):pin.index("/// All filesystem edits are isolated")]
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory)/"OriginalDiagnostics.swift"
        source.write_text("import Foundation\nimport CryptoKit\nenum RuntimeTranslationError: Error { case changedOriginal }\n" + body)
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-typecheck", "-target", "arm64-apple-ios18.0", "-sdk", sdk, str(source)], check=True)
    print("PASS native device SDK production diagnostics and immutable source pin typecheck")
print("PASS diagnostics41 retains exact40 archive settings, source pin, dependency policy and signing gates")
