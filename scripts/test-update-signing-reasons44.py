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
assert "e.update_signing_message()" in snapshot
assert "{e:?}" not in snapshot
# Compile the actual production enum + exhaustive mapping, not a duplicate.
start = planner.index("#[derive", planner.index("pub(super) enum Intent"))
end = planner.index("/// This is intentionally NOT Deserialize.")
production = planner[start:end].replace("pub(super)", "pub")
cases = re.findall(r"^    ([A-Z][A-Za-z]+),$", production, re.M)
assert len(cases) == 5
def function(text, name):
    start = re.search(r"fn " + name + r"(?:<[^>]*>)?\(", text).start()
    opening = text.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        if text[end] == "{": depth += 1
        elif text[end] == "}": depth -= 1
        end += 1
    return text[start:end]

# Execute the exact production map_err body, not a copy of its reason branches.
opening = snapshot.index("{", snapshot.index(".map_err(|e| {", snapshot.index("pub(crate) fn apply(")))
depth, end = 1, opening + 1
while depth:
    if snapshot[end] == "{": depth += 1
    elif snapshot[end] == "}": depth -= 1
    end += 1
mapping = snapshot[opening:end]
identity = (root / "rust-core/src/install_identity.rs").read_text()
nested = (root / "rust-core/src/personal_nested.rs").read_text()
core = identity[identity.index("const APP:"):identity.index("fn group_status(")]
helpers = "mod nested { use plist::Value;\n" + function(
    (root / "rust-core/src/personal_sign.rs").read_text(), "matches_id") + "\n" + function(nested, "valid_id") + "\n" + function(nested, "authorized") + "\n}"
helpers = helpers.replace("fn valid_id(", "pub(super) fn valid_id(").replace("fn authorized(", "pub(super) fn authorized(")
rust = "use plist::{Dictionary,Value}; use std::collections::BTreeSet;\n" + helpers + core + production
rust += "\nstruct Observed<'a> { installed: Option<&'a Value> }\nmod mapping { use super::*; pub(super) fn reason(e: PlanError, observed: &Observed<'_>, selected: &Dictionary, team: &str) -> String " + mapping + "\n}\n"
rust += r'''
fn main() {
'''
for case in cases:
    rust += f'println!("{{}}", PlanError::{case}.update_signing_message());\n'
rust += r'''
 let mut old=Dictionary::new();
 old.insert(APP.into(),"LEGACY.com.example.private".into()); old.insert(TEAM.into(),"ACTUALTEAM".into());
 old.insert(KEYCHAIN.into(),Value::Array(vec!["LEGACY.private.keychain".into()]));
 old.insert(GROUPS.into(),Value::Array(vec!["group.private.container".into()]));
 let mut d=Dictionary::new();d.insert("Entitlements".into(),old.clone().into());let installed=Value::Dictionary(d);
 let observed=Observed{installed:Some(&installed)};
 for (key,expected) in [(TEAM,"profile_team"),(APP,"profile_app_identifier"),(KEYCHAIN,"profile_keychain_groups"),(GROUPS,"profile_app_groups"),("unchanged","profile_other")] {
  let mut selected=old.clone();selected.remove(key);
  let reason=mapping::reason(PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity,&observed,&selected,"ACTUALTEAM");
  assert!(reason.ends_with(&format!("[{expected}]"))); println!("{reason}");
 }
 let absent=Observed{installed:None};
 let reason=mapping::reason(PlanError::SelectedProfileDoesNotAuthorizeInstalledIdentity,&absent,&old,"ACTUALTEAM");
 assert!(reason.ends_with("[profile_candidate]"));println!("{reason}");
}
'''
with tempfile.TemporaryDirectory(prefix="update-reasons44-") as tmp:
    tmp = Path(tmp)
    (tmp / "src").mkdir()
    (tmp / "src/main.rs").write_text(rust)
    (tmp / "Cargo.toml").write_text('[package]\nname="update-reasons44"\nversion="0.1.0"\nedition="2021"\n[dependencies]\nplist="=1.10.1"\n')
    subprocess.run(["cargo", "build", "--offline", "--manifest-path", str(tmp / "Cargo.toml")], check=True)
    reasons = subprocess.check_output([str(tmp / "target/debug/update-reasons44")], text=True).splitlines()
    assert len(set(reasons)) == 11
    assert len(set(reasons[:5])) == 5
    for reason in reasons:
        # Match the global Swift opaque-token threshold, including underscores.
        assert not re.search(r"\b[A-Za-z0-9_+/=\-]{24,}\b", reason), "Reason code would be scrubbed"
        for private in ["LEGACY", "com.example.private", "ACTUALTEAM", "private.keychain", "group.private.container"]:
            assert private not in reason, "Installed secret entered reason"
    for case, reason in zip(cases, reasons):
        assert "Nothing was uninstalled." in reason
        assert case not in reason
        assert not re.search(r"[A-Za-z0-9_+/=-]{24,}", reason)
    print("PASS: five production Rust reasons and six exact production reason-code branches executed, no installed identifiers leaked", flush=True)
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
print("PASS: all eleven Rust reasons and underscore codes survive real Swift boundaries, both languages, repeated scrub and secret sentinels")
'''
        # Raw Python strings above intentionally contain Swift escapes.
        source = source.replace(r"\\n", r"\n")
        (tmp / "main.swift").write_text(source)
        subprocess.run(["swiftc", str(tmp / "main.swift"), "-o", str(tmp / "privacy")],
                       check=True, timeout=180)
        subprocess.run([str(tmp / "privacy")], check=True, timeout=60)
