"""Exact inverse of reviewed .62 deltas, retaining the original audit digests.

This is not a general source canonicalizer. Every changed byte outside these
literal additions must still fail the .41 baseline SHA guards.
"""
import hashlib

BRIDGE_PIN = "edfb4fb1094add4acbc8a5a5e3586956ddaeebd65fac17172dac6924bbaa1bd0"
LOCK_PIN = "5e413172e01ad6d053252e53bfbe09eb6090d1ad2dc2e7dc772f43a1387bb244"


def replace_once(text, new, old):
    if text.count(new) != 1:
        raise AssertionError("reviewed .62 delta missing or duplicated")
    return text.replace(new, old, 1)


def bridge_baseline(text):
    text = replace_once(text,
        "replaceCollisions: Bool = false,\n                    sourcePin: String? = nil, snapshotRoot: URL? = nil) throws {",
        "replaceCollisions: Bool = false) throws {")
    text = replace_once(text,
        '        if let sourcePin { request["source_pin"] = sourcePin }\n'
        '        if let snapshotRoot { request["snapshot_root"] = snapshotRoot.path }\n', "")
    text = replace_once(text, '''    /// A pristine, source-pin keyed import snapshot, never the editable clone.
    /// Pin and extraction are synchronous worker work, not a SwiftUI body operation.
    @discardableResult static func extractWorkspace(input: URL, output: URL) throws -> String {
        let pin = try RuntimeOriginalIPA.pin(input)
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaSigningSnapshots62", isDirectory: true)
        try run("extract", input: input, output: output, reuseCompressedEntries: true,
                sourcePin: pin, snapshotRoot: cache)
        return pin
    }

''', "")
    if hashlib.sha256(text.encode()).hexdigest() != BRIDGE_PIN:
        raise AssertionError("unreviewed archive bridge .62 delta")
    return text


def lock_baseline(text):
    # Only the local signer now uses the ALREADY pinned tempfile package for
    # atomic sibling writes. Do not remove tempfile from any other package.
    start = text.index('[[package]]\nname = "apple-codesign-quick"\n')
    end = text.index('[[package]]\n', start + 1)
    package = text[start:end]
    baseline = replace_once(package, ' "tempfile",\n', "")
    text = text[:start] + baseline + text[end:]
    if hashlib.sha256(text.encode()).hexdigest() != LOCK_PIN:
        raise AssertionError("unreviewed signing dependency .62 delta")
    return text
