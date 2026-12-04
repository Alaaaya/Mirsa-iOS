"""Offline fixture assertion, standard library only, no IO outside synthetic files."""
import json
import pathlib
import re
import sys

here = pathlib.Path(__file__).resolve().parent
expected = json.loads((here / "python-expected.json").read_text())
actual = json.loads(pathlib.Path(sys.argv[1]).read_text())
fields = ("recipient_public", "sender_public", "plaintext", "aad", "shared_secret",
          "info", "key", "ciphertext", "tag", "digest", "display")
for name in fields:
    if name not in actual or actual[name] != expected[name]:
        raise SystemExit("independent Swift mismatch: " + name)
if not re.fullmatch(r"[0-9a-f]{4}( [0-9a-f]{4}){15}", actual["display"]):
    raise SystemExit("noncanonical display")
if not isinstance(actual.get("aead_rejected_mutations"), int) or actual["aead_rejected_mutations"] < 12:
    raise SystemExit("Swift negative-vector evidence missing")
print("PASS independent Swift outputs match frozen Python outputs, fields checked =", len(fields))
print("Scope is synthetic CRYPTO FRAMING ONLY, no typed credential/Apple trust/activation clearance")
