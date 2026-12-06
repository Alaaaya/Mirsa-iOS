from pathlib import Path
import unittest
root=Path(__file__).resolve().parents[1]
class BootstrapSource(unittest.TestCase):
    def test_pending_injected_before_issue_fallback(self):
        s=(root/'ios-app/Apps/RuntimeArabicTranslation.swift').read_text()
        start=s.index('static func applyRequired(');s=s[start:]
        self.assertLess(s.index('RuntimeTranslationBootstrap.create'),s.index('Task.detached'))
        self.assertIn('dictionary["bootstrap"] = bootstrap',s)
        self.assertIn('dictionaryErrors: ["bootstrap_pending"]',s)
        self.assertIn('if !finished { task.cancel() }',s)
        self.assertIn('RuntimeTranslationBootstrap.pendingNotice',s)
    def test_pending_runtime_activates_without_existing_capability(self):
        s=(root/'runtime-translation/Online.h').read_text()
        part=s[s.index('static void OnlineForeground(void) {'):s.index('static void LoadOnlineCache')]
        self.assertNotIn('if(!onlineConfig',part)
        self.assertLess(part.index('BootstrapTry();'),part.index('if(!OnlineUsable())return'))
        self.assertIn('!bootstrapConfig',(root/'runtime-translation/RuntimeTranslate.m').read_text())
    def test_no_account_material_in_artifact_configuration(self):
        s=(root/'ios-app/Apps/RuntimeTranslationBootstrap.swift').read_text()
        part=s[s.index('static func configuration('):s.index('static func validConfiguration(')]
        self.assertNotIn('job.account',part)
        self.assertNotIn('accessToken',part)
        self.assertNotIn('job.items',part)
        self.assertIn('kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly',s)
        self.assertIn('try save(job)',s)
    def test_bootstrap_capability_never_becomes_account_dictionary_auth(self):
        s=(root/'ios-app/Apps/RuntimeTranslationBootstrap.swift').read_text()
        self.assertIn('object: ["action": "issue"',s)
        self.assertIn('token: token, activation: activation, object: ["action": "dictionary"',s)
        self.assertNotIn('bootstrap_redeem',s)
        activation=(root/'runtime-translation/Activation.h').read_text()
        self.assertIn('![claims[@"sub"] length]',activation)
        self.assertNotIn('claims[@"sub"] isEqual:',activation)
    def test_native_scope_signature_cache_and_backoff(self):
        s=(root/'runtime-translation/Bootstrap.h').read_text()
        for t in ['mirsa-runtime-bootstrap-v1','kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256','BootstrapScope(capability) && ConfigureOnlineCapability(capability)',
                  'bootstrapNextAttempt','SecItemUpdate','kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly','bootstrap_nonce','bootstrap_redeem','expiry>now+90']:
            self.assertIn(t,s)
        self.assertNotIn('Authorization',s)
        self.assertIn('[message isEqual:challenge[@"message"]]',s)
unittest.main()
