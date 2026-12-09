#!/usr/bin/env python3
"""Execute production Rust reasons through the real Swift presentation/privacy code."""
from pathlib import Path
import argparse
import json
import re
import subprocess
import tempfile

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
    if args.rust_only:
        print("Swift privacy boundary NOT executed (--rust-only)", flush=True)
    else:
        source = (root / "ios-app/MirsaDiagnosticPrivacy.swift").read_text()
        source += "\n" + (root / "ios-app/Apps/InstallErrorText.swift").read_text()
        source += "\nlet reasons: [String] = " + json.dumps(reasons) + "\n"
        source += r'''
let sentinels = ["sk_" + "live_" + "secretSentinel0123456789abcdef",
                 "ghp_" + "secretSentinel0123456789abcdef",
                 "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefgh"]
for reason in reasons {
    // Match the reported Rust error envelope, including redactable source names.
    let raw = "Failed sign app\n/private/build/install_signing_snapshot.rs:284\n"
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
