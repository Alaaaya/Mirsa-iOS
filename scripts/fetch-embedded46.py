#!/usr/bin/env python3
from pathlib import Path
import json
import urllib.request
from embedded46 import URL, RESOURCE, verify_payload

target = Path("build") / RESOURCE
target.parent.mkdir(exist_ok=True)
if target.exists():
    data = target.read_bytes()
else:
    with urllib.request.urlopen(URL, timeout=180) as response:
        data = response.read(128 * 1024 * 1024 + 1)
proof = verify_payload(data)
if not target.exists():
    with target.open("xb") as out:
        out.write(data)
Path("build/embedded46-proof.json").write_text(json.dumps(proof, indent=2) + "\n")
print(json.dumps(proof, indent=2))
