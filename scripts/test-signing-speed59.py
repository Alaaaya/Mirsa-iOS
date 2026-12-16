#!/usr/bin/env python3
"""Regression gates for the consolidated production final archive proof."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]
class SigningSpeed(unittest.TestCase):
    def test_final_archive_consumers_share_one_full_extraction(self):
        s = (ROOT / "ios-app/Apps/PersonalCertificateView.swift").read_text()
        body = s[s.index('        // One post-sign verification stage'):s.index('        try RuntimeOriginalIPA.diagnosticSpan("output-hash-and-proof-record")')]
        self.assertEqual(body.count('IPAEditorService.run("extract", input: output'), 1)
        for validator in ['PersonalInjectionProof.verifyPackedApp(finalApp', 'RuntimeArabicPipeline.verifyInstalled(app: finalApp', 'BackgroundNotifications.verifyInstalled(app: finalApp', 'SigningAddons.verify(app: finalApp']:
            self.assertIn(validator, body)
        self.assertNotIn('SigningAddons.verifyPacked', body)
        self.assertEqual(body.count('try LiveEditSigning.verifyPacked(output)'), 1)
        self.assertIn('PersonalInjectionProof.verifyPacked(output', body)
    def test_no_duplicate_post_sign_workspace_proofs(self):
        s = (ROOT / "ios-app/Apps/PersonalCertificateView.swift").read_text()
        body = s[s.index('        logPhase("sign")'):s.index('        // One post-sign verification stage')]
        self.assertEqual(body.count('.verify(app: app'), 1)
        self.assertIn('try LiveEditSigning.verify(app: app)', body)
        self.assertNotIn('verifyInstalled(app: app', body)
        self.assertNotIn('PersonalInjectionProof.verify(injectionProof', body)
    def test_signer_hint_can_only_force_rewrite(self):
        s = (ROOT / "rust-core/src/ipa_editor.rs").read_text()
        body = s[s.index('                let signed_crc ='):s.index('                let bin = outcome')]
        self.assertIn('Some(archive_reuse::CopyOutcome::ContentChanged)', body)
        self.assertNotIn('CopyOutcome::Copied', body)
        self.assertIn('entry.crc32() != *crc', s)
        self.assertIn('Signed archive entry changed after signing', s)
if __name__ == "__main__": unittest.main()
