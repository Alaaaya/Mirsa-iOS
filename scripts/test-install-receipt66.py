#!/usr/bin/env python3
""".66 production wiring contract. Rust unit tests execute the actual policy.
This script does not claim device, iOS signature verification or renewal success.
"""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
s=(root/"rust-core/src/sideload.rs").read_text()
body=s.split("async fn install(",1)[1].split("async fn uninstall(",1)[0]
assert body.index('if install_intent == "selfRenew54" {',body.index("let info =")) < body.index("let receipt_key")
assert 'matches!(install_intent.as_str(), "install" | "freshInstall") && !return_when_accepted' in body
assert body.index("store.delete(&receipt_key)") < body.index("receipts::prepare(") < body.index("install_app_rsd_mode(")
assert body.index("res.map_err(") < body.index("let historical_receipt:")
post=body.split("let historical_receipt:",1)[1]
assert post.index("tunnel.connect_installation_proxy(logger).await") < post.index("client.get_apps(") < post.index("receipts::finish(") < post.index("store.store(")
assert "Some(candidate.ids())" in post
assert "&apps, !return_when_accepted" in post
assert "store.retrieve(&receipt_key)" in post
assert "receipts::eligibility(historical_receipt.as_deref())" in post
policy=(root/"rust-core/src/install_receipt66.rs").read_text()
assert "recover_self_extensions" not in policy
assert '"profile_only_eligible":false' in policy
assert '"current_installed_signature_verified":false' in policy
assert '"cryptographically_validated":false' in policy
assert 'pub(crate) fn eligibility(receipt: Option<&str>)' in policy
gate=policy.split("pub(crate) fn eligibility(",1)[1].split("#[cfg(test)]",1)[0]
assert '"eligible":false' in gate
assert "verified: bool" not in gate and "BLOCKER" in gate
assert '"post_install_lookup_exact"' in policy
workflow=(root/".github/workflows/final-bundle25.yml").read_text()
assert "python3 scripts/test-install-receipt66.py" in workflow
assert "cargo test --manifest-path rust-core/Cargo.toml --lib" in workflow
print("PASS .66 historical-only receipt wiring, daemon-completion ordering, fresh Lookup, Keychain readback, fail-closed generic eligibility")
