"""Future receipt contract simulation only. Never reads or transfers handoff files."""
from dataclasses import dataclass
import hashlib
import hmac

SCHEMA = 1


@dataclass(frozen=True)
class MockReceipt:
    recipient: str
    schema: int
    nonce: str
    digest: str
    keychain_write_readback_ok: bool
    pairing_persist_readback_ok: bool


def mock_receiver(*, expected_recipient, addressed_recipient, schema, nonce,
                  synthetic_payload, keychain_write_readback_ok,
                  pairing_persist_readback_ok):
    if addressed_recipient != expected_recipient or schema != SCHEMA:
        raise ValueError('Recipient or schema mismatch')
    if len(nonce) < 32:
        raise ValueError('Receipt requires a fresh unpredictable transfer nonce')
    return MockReceipt(addressed_recipient, schema, nonce,
                       hashlib.sha256(synthetic_payload).hexdigest(),
                       keychain_write_readback_ok, pairing_persist_readback_ok)


def mock_may_delete(*, expected_recipient, nonce, synthetic_payload, receipt):
    return (isinstance(receipt, MockReceipt)
            and receipt.recipient == expected_recipient
            and receipt.schema == SCHEMA
            and hmac.compare_digest(receipt.nonce, nonce)
            and hmac.compare_digest(receipt.digest, hashlib.sha256(synthetic_payload).hexdigest())
            and receipt.keychain_write_readback_ok is True
            and receipt.pairing_persist_readback_ok is True)
