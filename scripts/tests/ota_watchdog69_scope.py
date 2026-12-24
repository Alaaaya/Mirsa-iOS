"""Owner-approved exact-byte exception, not a general Certificate* allowlist."""
from hashlib import sha256

PATH = "ios-app/Apps/CertificateOTA.swift"
BASELINE = "477c8ab502efd447916bb563ac04ee11075cbf4e"
BEFORE_SHA256 = "6b2bd0768a2773169f1179936d2fde440dc83d517dd6a96dc2dce2c97565978f"
AFTER_SHA256 = "50d8382e06fa23b79675fc5812c6cde529182f2b5d888da0cfb51d21669231b9"
BEFORE_RUN_SHA256 = "55ffd26b91de617bb4a2356b8c37d70e19f1c50fba583a024cbd0d282c958d90"
AFTER_RUN_SHA256 = "52904c33ee131d34de661cc17c208f0005a200b5533ed042d3943e64afbc4f40"
PREFIX_SHA256 = "762a464cd71753287e712aa220dc44432f812d54b6f07813e1d4dad702319e3f"
SUFFIX_SHA256 = "d16839556da84a10f7d93bb2d6a2af17834f355abd70a2a463a8ca3d5fe4cd36"
START = b"    static func run(phase: String,"
END = b"\n}\n\nfinal class OTANoRedirect:"


def parts(raw):
    if not isinstance(raw, bytes) or raw.count(START) != 1 or raw.count(END) != 1:
        raise ValueError("Expected unique reviewed run-function boundaries")
    start = raw.index(START)
    end = raw.index(END, start)
    return raw[:start], raw[start:end], raw[end:]


def accepts_exact_certificate_ota_decomposition(path, baseline, candidate):
    if path != PATH or not isinstance(baseline, bytes) or not isinstance(candidate, bytes):
        return False
    digest = lambda raw: sha256(raw).hexdigest()
    if digest(baseline) != BEFORE_SHA256 or digest(candidate) != AFTER_SHA256:
        return False
    try:
        before_prefix, before_run, before_suffix = parts(baseline)
        after_prefix, after_run, after_suffix = parts(candidate)
    except ValueError:
        return False
    # Direct byte equality outside run is required in addition to the pinned hashes.
    return (before_prefix == after_prefix and before_suffix == after_suffix
            and digest(before_prefix) == PREFIX_SHA256
            and digest(before_suffix) == SUFFIX_SHA256
            and digest(before_run) == BEFORE_RUN_SHA256
            and digest(after_run) == AFTER_RUN_SHA256)
