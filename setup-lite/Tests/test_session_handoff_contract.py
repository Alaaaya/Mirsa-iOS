#!/usr/bin/env python3
"""Offline source contracts: legacy Documents handoff cannot restore Apple secrets."""
import re
import unittest
from pathlib import Path

SOURCES = Path(__file__).resolve().parents[1] / "Sources"

class LegacyHandoffContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = (SOURCES / "SessionStore.swift").read_text()
        cls.reader = cls.source.split("private static func read(_ url: URL)", 1)[1]

    def test_plaintext_reader_never_restores_session(self):
        self.assertNotIn("restoreSession", self.reader)
        self.assertNotIn("PropertyListSerialization.data", self.reader)
        self.assertNotIn("JSONSerialization", self.reader)
        self.assertNotIn("sessionRestored: true", self.reader)
        self.assertIn("HandoffResult(email: email, sessionRestored: false)", self.reader)

    def test_email_only_schema_requires_empty_spd(self):
        self.assertIn('let spd = o["spd"] as? [String: Any], spd.isEmpty else { throw bad }', self.reader)
        self.assertIn('Set(o.keys) == allowed', self.reader)
        self.assertIn('CFGetTypeID(schema) != CFBooleanGetTypeID()', self.reader)
        self.assertIn('schema.doubleValue == 1', self.reader)
        allowed = re.search(r'let allowed: Set<String> = \[([^\]]+)\]', self.reader).group(1)
        self.assertEqual(set(re.findall(r'"([^"]+)"', allowed)),
                         {"schema", "email", "spd", "team", "bundle", "created_at"})

    def test_certificate_key_presence_rejected_even_null(self):
        self.assertIn('!o.keys.contains("certificate")', self.reader)
        # Presence check precedes any successful return, not a nullable value comparison.
        self.assertLess(self.reader.index('!o.keys.contains("certificate")'),
                        self.reader.index('return HandoffResult'))

    def test_transfer_keychain_requires_exact_private_not_shared_group(self):
        transfer = (SOURCES / "SecureTransfer.swift").read_text()
        query = transfer.split('private static func query(_ account: String)', 1)[1].split('private static func load(', 1)[0]
        self.assertIn('let prefix = SessionStore.prefix', query)
        self.assertIn('let bundle = Bundle.main.bundleIdentifier, bundle == "com.alaa.mirsa.setup"', query)
        self.assertIn('group == prefix + "." + bundle', query)
        self.assertIn('group != SessionStore.group else { throw failure }', query)
        self.assertIn('kSecAttrAccessGroup as String:group', query)
        self.assertLess(query.index('group != SessionStore.group'), query.index('return ['))

    def test_secure_saved_session_and_normal_login_remain(self):
        model = (SOURCES / "SetupModel.swift").read_text()
        self.assertIn("SessionStore.get(SessionStore.sessionKey)", model)
        self.assertIn("SideloadLite.restoreSession(json: saved)", model)
        self.assertIn("SideloadLite.login(email: email, password: password)", model)
        self.assertIn('ch.send("code:" + c)', model)

if __name__ == "__main__":
    unittest.main()
