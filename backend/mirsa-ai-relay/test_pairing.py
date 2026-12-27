import unittest
from test_relay import Harness

class PairingTests(unittest.TestCase):
    def setUp(self):
        self.h = Harness(owner_account_id="alaa")
    def tearDown(self):
        self.h.close()
    def test_confirmed_owner_account(self):
        _, secret = self.h.mint("alaa", "test-owner-device")
        status, data = self.h.request("GET", "/v1/mirsa-ai/session", secret)
        self.assertEqual(status, 200)
        self.assertEqual(data["accountId"], "alaa")
        self.assertEqual(data["role"], "owner")
        self.assertTrue(data["canAccessAdmin"])
    def test_ui_identifier_is_not_owner(self):
        _, secret = self.h.mint("91f71c66", "test-other-device")
        status, data = self.h.request("GET", "/v1/mirsa-ai/session", secret,
            headers={"X-Role": "owner", "X-Account-Id": "alaa"})
        self.assertEqual(status, 200)
        self.assertEqual(data["accountId"], "91f71c66")
        self.assertEqual(data["role"], "user")
        self.assertFalse(data["canAccessAdmin"])
    def test_no_token_no_identity(self):
        status, data = self.h.request("GET", "/v1/mirsa-ai/session")
        self.assertEqual(status, 401)
        self.assertNotIn("accountId", data)
