#!/usr/bin/env python3
"""Extract the exact changed production generic for native precommit compilation.

Only personalText is a Foundation-only localization fixture. The watchdog,
typed server error, actor isolation, cancellation and continuations are real.
This is focused compile/runtime evidence, not a full application compile.
"""
import argparse
import base64
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def exact_between(text, start, end):
    if text.count(start) != 1 or text.count(end) != 1:
        raise ValueError("Production extraction markers must be unique")
    return start + text.split(start, 1)[1].split(end, 1)[0]


def prepare(out):
    source = (ROOT / "ios-app/Apps/CertificateOTA.swift").read_bytes()
    watchdog = exact_between(source.decode(), "@MainActor final class OTAUploadWatchdog<T> {",
                             "\nfinal class OTANoRedirect:")
    error_source = (ROOT / "ios-app/Apps/OTAChunkUploader.swift").read_text()
    error_enum = exact_between(error_source, "enum OTAChunkError: LocalizedError, Equatable {",
                               "\nstruct OTAChunkPlan:")
    fixture = (ROOT / "scripts/tests/ota_watchdog69_runtime.swift").read_text()
    payload = ("// MIRSA_OTA_WATCHDOG_PRECOMMIT_V1\nimport Foundation\n\n"
               + watchdog + "\n" + error_enum + "\n" + fixture).encode()
    digest = lambda raw: hashlib.sha256(raw).hexdigest()
    if len(payload) > 65536:
        raise ValueError("Native candidate exceeds existing input mechanism")
    inputs = {"mode": "precommit", "candidate_b64": base64.b64encode(payload).decode(),
              "candidate_sha256": digest(payload)}
    dispatch = {"ref": "mirsa69-hark-themes", "inputs": inputs}
    if len(json.dumps(dispatch).encode()) > 65000:
        raise ValueError("Dispatch exceeds GitHub input limit")
    proof = {"scope": "exact production generic and OTAChunkError, not full app",
             "sourcePath": "ios-app/Apps/CertificateOTA.swift", "sourceSHA256": digest(source),
             "watchdogSHA256": digest(watchdog.encode()), "errorEnumSHA256": digest(error_enum.encode()),
             "runtimeFixtureSHA256": digest(fixture.encode()), "payloadSHA256": digest(payload),
             "payloadBytes": len(payload), "localizationFixtureOnly": True}
    out.mkdir(parents=True, exist_ok=True)
    (out / "Watchdog69Candidate.swift").write_bytes(payload)
    (out / "dispatch.json").write_text(json.dumps(dispatch))
    (out / "candidate-provenance.json").write_text(json.dumps(proof, indent=2) + "\n")
    return proof


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    print(json.dumps(prepare(parser.parse_args().output), indent=2))
