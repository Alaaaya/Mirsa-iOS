#!/usr/bin/env python3
"""Execute production Rust reasons through the real Swift presentation/privacy code."""
from pathlib import Path
import argparse
import json
import re
import subprocess
import tempfile
import shutil

def swift_strings(values):
    # JSON's ASCII-only \uXXXX form is not Swift's \u{XXXX} syntax.
    # Preserve printable Unicode, while JSON still quotes backslashes/newlines.
    return json.dumps(values, ensure_ascii=False)

probe = ["●", "╰", "line\nnext", 'quote"', "back\\slash"]
assert json.loads(swift_strings(probe)) == probe
assert "●" in swift_strings(probe) and "╰" in swift_strings(probe)
assert "\\u25cf" not in swift_strings(probe) and "\\u2570" not in swift_strings(probe)

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--rust-only", action="store_true",
                    help="Compile and check Rust fixtures only; NOT a Swift privacy pass")
args = parser.parse_args()
planner = (root / "rust-core/src/install_identity_plan.rs").read_text()
snapshot = (root / "rust-core/src/install_signing_snapshot.rs").read_text()
assert ".map_err(|e| e.update_signing_message().to_owned())" in snapshot
assert "{e:?}" not in snapshot
# Compile the actual production enum + exhaustive mapping, not a duplicate.
start = planner.index("#[derive", planner.index("pub(super) enum Intent"))
end = planner.index("/// This is intentionally NOT Deserialize.")
production = planner[start:end].replace("pub(super)", "pub")
cases = re.findall(r"^    ([A-Z][A-Za-z]+),$", production, re.M)
assert len(cases) == 5
rust = production + "\nfn main() {\n"
for case in cases:
    rust += f'println!("{{}}", PlanError::{case}.update_signing_message());\n'
rust += "}\n"
with tempfile.TemporaryDirectory(prefix="update-reasons44-") as tmp:
    tmp = Path(tmp)
    (tmp / "reasons.rs").write_text(rust)
    subprocess.run(["rustc", "--edition=2021", "-D", "warnings",
                    str(tmp / "reasons.rs"), "-o", str(tmp / "reasons")], check=True)
    reasons = subprocess.check_output([str(tmp / "reasons")], text=True).splitlines()
    assert len(set(reasons)) == 5
    for case, reason in zip(cases, reasons):
        assert "Nothing was uninstalled." in reason
        assert case not in reason
        assert not re.search(r"[A-Za-z0-9_+/=-]{24,}", reason)
    print("PASS: five distinct production Rust reasons compiled and executed", flush=True)
    # Execute the current native report formatter too, not only a fabricated envelope.
    native = (root / "rust-core/src/sideload.rs").read_text()
    assert '.map_err(|e| rootcause::report!("{e}"))' in native
    assert '.map_err(|e| format!("Signing failed: {e}"))' in native
    (tmp / "Cargo.toml").write_text('[package]\nname="reasons-envelope46"\nversion="0.1.0"\nedition="2021"\n[dependencies]\nrootcause="0.12"\n')
    shutil.copyfile(root / "rust-core/Cargo.lock", tmp / "Cargo.lock")
    (tmp / "src").mkdir()
    envelope = production + '\nfn main() {\n'
    for case in cases:
        envelope += ('let e = PlanError::' + case + '.update_signing_message().to_owned();\n'
                     'let e = rootcause::report!("{e}");\n'
                     'let out = format!("Signing failed: {e}");\n'
                     'println!("\\u{001e}{out}");\n')
    envelope += '}\n'
    (tmp / "src/main.rs").write_text(envelope)
    subprocess.run(["cargo", "build", "--manifest-path", str(tmp / "Cargo.toml")], check=True, timeout=180)
    emitted = subprocess.check_output([str(tmp / "target/debug/reasons-envelope46")], text=True)
    envelopes = [item.strip() for item in emitted.split("\x1e") if item.strip()]
    assert len(envelopes) == 5
    assert all(reason in wrapped for reason, wrapped in zip(reasons, envelopes))
    print("PASS: production native rootcause envelope preserves all five fixed reasons", flush=True)
    if args.rust_only:
        print("Swift privacy boundary NOT executed (--rust-only)", flush=True)
    else:
        source = (root / "ios-app/MirsaDiagnosticPrivacy.swift").read_text()
        source += "\n" + (root / "ios-app/Apps/InstallErrorText.swift").read_text()
        source += "\nlet reasons: [String] = " + swift_strings(reasons) + "\n"
        source += "\nlet envelopes: [String] = " + swift_strings(envelopes) + "\n"
        source += r'''
let sentinels = ["sk_" + "live_" + "secretSentinel0123456789abcdef",
                 "ghp_" + "secretSentinel0123456789abcdef",
                 "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefgh"]
for (reason, envelope) in zip(reasons, envelopes) {
    // Match the reported Rust error envelope, including redactable source names.
    let raw = envelope + "\n/private/build/install_signing_snapshot.rs:284\n"
        + reason + "\nsrc/sideload.rs:505"
    for arabic in [false, true] {
        var safe = MirsaDiagnosticPrivacy.line(InstallErrorText.sanitize(raw, arabic: arabic))
        precondition(safe.contains(reason), "Reason lost: " + safe)
        for _ in 0..<5 {
            safe = MirsaDiagnosticPrivacy.line(safe)
            precondition(safe.contains(reason))
        }
        for secret in sentinels {
            let scrubbed = MirsaDiagnosticPrivacy.line(
                InstallErrorText.sanitize(raw + "\ntoken=" + secret, arabic: arabic))
            precondition(scrubbed.contains(reason), "Reason lost beside secret")
            precondition(!scrubbed.contains(secret), "Secret escaped")
        }
    }
}
print("PASS: all five Rust reasons survive real Swift boundaries, both languages, repeated scrub and secret sentinels")
'''
        # Raw Python strings above intentionally contain Swift escapes.
        source = source.replace(r"\\n", r"\n")
        (tmp / "main.swift").write_text(source)
        subprocess.run(["swiftc", str(tmp / "main.swift"), "-o", str(tmp / "privacy")],
                       check=True, timeout=180)
        subprocess.run([str(tmp / "privacy")], check=True, timeout=60)
