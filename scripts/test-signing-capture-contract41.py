#!/usr/bin/env python3
"""Ensure the production signing source contract rejects broken capture authorization."""
import contextlib
import io
import pathlib
import runpy
import sys
import unittest
from unittest.mock import patch

ROOT = pathlib.Path(__file__).resolve().parents[1]
CONTRACT = ROOT / 'scripts/test-signing-store-runtime.py'
READ = pathlib.Path.read_text


def check(relative=None, old=None, new=''):
    def read(path, *args, **kwargs):
        text = READ(path, *args, **kwargs)
        if relative is not None and path == ROOT / relative:
            assert old in text, old
            text = text.replace(old, new)
        return text
    with patch.object(pathlib.Path, 'read_text', read), patch.object(sys, 'argv', [str(CONTRACT), '--source-only']), contextlib.redirect_stdout(io.StringIO()):
        runpy.run_path(str(CONTRACT), run_name='__main__')


class CaptureContract(unittest.TestCase):
    def test_current_production_contract(self):
        check()

    def test_security_regressions_are_rejected(self):
        mutations = [
            ('ios-app/Apps/PersonalCertificateView.swift', 'try RuntimeOriginalIPA.acceptCapturedDigest(capture.digest, for: ipa)', ''),
            ('ios-app/Apps/PersonalCertificateView.swift', 'expectedSHA256: originalSHA, captureID: capture.id', 'expectedSHA256: originalSHA'),
            ('ios-app/Apps/PersonalCertificateView.swift', 'guard originalSHA == cached.originalSHA', 'guard true'),
            ('ios-app/Apps/RuntimeArabicTranslation.swift', 'O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC', 'O_WRONLY | O_CREAT'),
            ('ios-app/Apps/RuntimeArabicTranslation.swift', 'guard errno == EEXIST, try readPin(sidecar) == actual', 'guard errno == EEXIST'),
            ('ios-app/Apps/RuntimeArabicTranslation.swift', 'data.count <= 128', 'true'),
            ('ios-app/Apps/IPAEditorService.swift', 'request["capture_id"] = captureID', 'request["capture_id"] = "caller"'),
            ('rust-core/src/ipa_editor.rs', '!capture.digest.eq_ignore_ascii_case(expected_sha256)', 'false'),
            ('rust-core/src/ipa_editor.rs', 'extract_archive(&mut zip, dest, false, true)?', 'extract_archive(&mut zip, dest, false, false)?'),
            ('rust-core/src/ipa_editor.rs', '"extract_captured" => extract_captured(consume_capture(&r.capture_id)?', '"extract_captured" => extract_captured(capture_original(Path::new(&r.input))?'),
            ('rust-core/src/ipa_editor.rs', 'validate_central_records(&mut central_reader, &mut zip)?;', ''),
        ]
        for relative, old, new in mutations:
            with self.subTest(gate=old), self.assertRaises((AssertionError, ValueError)):
                check(relative, old, new)


if __name__ == '__main__':
    unittest.main()
