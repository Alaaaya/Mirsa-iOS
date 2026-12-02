import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import offline_guard
import unittest
from dataclasses import replace
from handoff_contract import mock_receiver, mock_may_delete


class MockFutureHandoffTests(unittest.TestCase):
    def setUp(self):
        self.args = dict(expected_recipient='com.alaa.mirsa.S72V3W2Y49',
                         nonce='0' * 32, synthetic_payload=b'MOCK ONLY, NO ACCOUNT OR PAIRING MATERIAL')
        self.receipt = mock_receiver(**self.args, addressed_recipient=self.args['expected_recipient'],
                                     schema=1, keychain_write_readback_ok=True,
                                     pairing_persist_readback_ok=True)

    def test_mock_recipient_can_ack_persisted_payload(self):
        self.assertTrue(mock_may_delete(**self.args, receipt=self.receipt))

    def test_no_delete_without_keychain_readback(self):
        self.assertFalse(mock_may_delete(**self.args, receipt=replace(self.receipt, keychain_write_readback_ok=False)))

    def test_no_delete_without_pairing_readback(self):
        self.assertFalse(mock_may_delete(**self.args, receipt=replace(self.receipt, pairing_persist_readback_ok=False)))

    def test_no_delete_for_other_bundle(self):
        self.assertFalse(mock_may_delete(**self.args, receipt=replace(self.receipt, recipient='com.alaa.mirsa.signcheck')))

    def test_no_delete_for_wrong_schema(self):
        self.assertFalse(mock_may_delete(**self.args, receipt=replace(self.receipt, schema=2)))

    def test_no_delete_for_stale_nonce(self):
        self.assertFalse(mock_may_delete(**self.args, receipt=replace(self.receipt, nonce='1' * 32)))

    def test_no_delete_for_mutated_payload(self):
        self.assertFalse(mock_may_delete(**self.args, receipt=replace(self.receipt, digest='f' * 64)))

    def test_no_delete_for_no_receipt(self):
        self.assertFalse(mock_may_delete(**self.args, receipt=None))

    def test_receiver_rejects_other_recipient(self):
        with self.assertRaises(ValueError):
            mock_receiver(**self.args, addressed_recipient='test.other', schema=1,
                          keychain_write_readback_ok=True, pairing_persist_readback_ok=True)

    def test_receiver_rejects_schema(self):
        with self.assertRaises(ValueError):
            mock_receiver(**self.args, addressed_recipient=self.args['expected_recipient'], schema=2,
                          keychain_write_readback_ok=True, pairing_persist_readback_ok=True)
