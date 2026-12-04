"""Compare independent frozen V4 typed outputs, stdlib only, no production authority."""
import hashlib
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent
EXPECTED_SHA = "b47adc2192e3f5e6d104329858e9d353a3b22ccad301e0cf02b86e3d17891439"
FIELDS = (
    "target_manifest_hex", "target_digest_hex", "authority_manifest_hex",
    "producer_authority_hex", "sender_public_hex", "recipient_public_hex",
    "request_hex", "aad_hex", "shared_hex", "key_hex", "plaintext_hex",
    "plaintext_sha256", "ciphertext_hex", "tag_hex", "envelope_hex",
)

def compare(actual):
    frozen = (ROOT / "python-frozen.json").read_bytes()
    if hashlib.sha256(frozen).hexdigest() != EXPECTED_SHA:
        raise ValueError("frozen Python outputs changed")
    expected = json.loads(frozen)
    if set(actual) != set(FIELDS) | {"scope", "aead_mutations_rejected"}:
        raise ValueError("unexpected or missing Swift output fields")
    if actual["scope"] != "SYNTHETIC TYPED V4 ONLY, NEVER PRODUCTION AUTHORITY":
        raise ValueError("wrong Swift fixture scope")
    # Independent suites intentionally test different mutation sets. Do not
    # rewrite either implementation to equalize narrative/count fields.
    if actual["aead_mutations_rejected"] != "8":
        raise ValueError("Swift mutation coverage did not complete")
    if expected["aead_mutations_rejected"] != 3:
        raise ValueError("frozen producer mutation count changed")
    for name in FIELDS:
        if not isinstance(actual[name], str) or actual[name] != expected[name]:
            raise ValueError("independent vector mismatch at " + name)
    return len(FIELDS)

if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("provide PRESERVED raw Swift output")
    raw = pathlib.Path(sys.argv[1]).read_bytes()
    if len(raw) > 1048576:
        raise SystemExit("output bound")
    result = json.loads(raw)
    print("PASS independent synthetic typed V4 fields =", compare(result))
    print("Swift 8 AEAD mutations, Python 3 AEAD mutations. Counts intentionally distinct.")
    print("NO production Apple authority, channel, filesystem or runtime clearance.")
