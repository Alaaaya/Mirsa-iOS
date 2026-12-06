from pathlib import Path
import unittest
root = Path(__file__).resolve().parents[1]
class Nonfatal(unittest.TestCase):
    def test_signer_catches_translation_without_skipping_integrity(self):
        s = (root/'ios-app/Apps/PersonalCertificateView.swift').read_text()
        self.assertIn('ArabicLocalizationPipeline.lastNotice = RuntimeTranslationRetry.notice', s)
        self.assertIn('if runtimeConfiguration != nil {', s)
        self.assertIn('try PersonalInjectionProof.componentHashes(options) == sourceComponents', s)
        self.assertIn('expectedConfiguration: runtimeConfiguration', s)
    def test_outbox_precedes_issue_and_retains_until_receipted(self):
        s=(root/'ios-app/Apps/RuntimeArabicTranslation.swift').read_text()
        body=s[s.index('var stage = RuntimeTranslationStage.endpoint'):]
        self.assertLess(body.index('RuntimeTranslationRetry.persist'),body.index('stage = .issue'))
        s=(root/'ios-app/Apps/RuntimeTranslationRetry.swift').read_text()
        self.assertIn('job.account == account',s)
        self.assertLess(s.index('RuntimeArabicBackendTranslator.queueReceipt(reply'),s.index('try acknowledge(job'))
        self.assertIn('.completeFileProtection',s)
        self.assertIn('current.items.removeAll',s)
    def test_notice_all_languages_and_no_fake_remote_receipt(self):
        s=(root/'ios-app/Apps/RuntimeTranslationRetry.swift').read_text()
        for lang in ['arabic','english','german','kurmanji','sorani']: self.assertIn('case .'+lang+': return',s)
        self.assertNotIn('queued to Muse',s)
unittest.main()
