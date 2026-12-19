#!/usr/bin/env python3
"""Negative controls for exact reviewed source inverses, not timing evidence."""
import hashlib
import unittest
from pathlib import Path
from signing_diagnostics_review62 import (
    BRIDGE_PIN, LOCK_PIN, bridge_baseline, lock_baseline,
)

ROOT = Path(__file__).resolve().parents[1]
BRIDGE = (ROOT / "ios-app/Apps/IPAEditorService.swift").read_text()
LOCK = (ROOT / "rust-core/Cargo.lock").read_text()


class ReviewTests(unittest.TestCase):
    def test_production_deltas_reproduce_original_audit_pins(self):
        self.assertEqual(hashlib.sha256(bridge_baseline(BRIDGE).encode()).hexdigest(), BRIDGE_PIN)
        self.assertEqual(hashlib.sha256(lock_baseline(LOCK).encode()).hexdigest(), LOCK_PIN)

    def test_target_cancellation_threading_is_exact(self):
        lines = [
            '    static func targets(app: URL, scratch: URL, cancellation: URL? = nil) throws -> [(id: String, kind: String, label: String)] {\n',
            '        try run("targets", input: app, output: out, cancellation: cancellation)\n',
            '    static func injectionCapabilities(app: URL, scratch: URL, entries: [InjectionPlanEntry], cancellation: URL? = nil) throws -> InjectionCapabilities {\n',
            '        try run("injection_capabilities", input: app, output: out, injections: entries, cancellation: cancellation)\n',
        ]
        for line in lines:
            self.assertEqual(BRIDGE.count(line), 1)
            for replacement in ("", line + line, line.replace("cancellation", "unexpectedCancellation")):
                with self.subTest(line=line, replacement=replacement), self.assertRaises(AssertionError):
                    bridge_baseline(BRIDGE.replace(line, replacement, 1))

    def test_snapshot_pin_and_clone_policy_cannot_change(self):
        for old, new in [
            ("RuntimeOriginalIPA.pin(input)", '"untrusted"'),
            ('reuseCompressedEntries: true,', 'reuseCompressedEntries: false,'),
            ('sourcePin: pin, snapshotRoot: cache', 'sourcePin: nil, snapshotRoot: cache'),
            ('sourcePin: String? = nil', 'sourcePin: String? = "guest"'),
            ('request["source_pin"] = sourcePin', 'request["source_pin"] = "guest"'),
            ('request["snapshot_root"] = snapshotRoot.path', 'request["snapshot_root"] = "/tmp"'),
            ('MirsaSigningSnapshots62', 'OtherCache'),
        ]:
            with self.subTest(old=old), self.assertRaises(AssertionError):
                bridge_baseline(BRIDGE.replace(old, new, 1))

    def test_unreviewed_bridge_change_outside_delta_is_rejected(self):
        with self.assertRaises(AssertionError):
            bridge_baseline(BRIDGE.replace('if replaceCollisions {', 'if true {', 1))

    def test_missing_or_duplicate_reviewed_bridge_delta_rejected(self):
        line = '        if let sourcePin { request["source_pin"] = sourcePin }\n'
        for replacement in ("", line + line):
            with self.subTest(replacement=replacement), self.assertRaises(AssertionError):
                bridge_baseline(BRIDGE.replace(line, replacement, 1))

    def test_only_signer_tempfile_addition_is_allowed(self):
        for old, new in [
            (' "tempfile",\n', ''),
            (' "tempfile",\n', ' "tempfile",\n "tempfile",\n'),
            ('name = "tempfile"\nversion = ', 'name = "tempfile"\nversion = "changed" #'),
            (' "crc32fast",\n', ''),
            (' "memmap2",\n', ''),
        ]:
            # Restrict dependency mutations to the signer, not arbitrary first matches.
            start = LOCK.index('name = "apple-codesign-quick"')
            with self.subTest(old=old), self.assertRaises((AssertionError, ValueError)):
                lock_baseline(LOCK[:start] + LOCK[start:].replace(old, new, 1))

    def test_unrelated_dependency_mutation_is_rejected(self):
        with self.assertRaises(AssertionError):
            lock_baseline(LOCK.replace('name = "anyhow"', 'name = "unexpected"', 1))


if __name__ == "__main__":
    unittest.main()
