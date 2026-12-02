"""RPPairing: TLV8 + OPACK + pairing file + pair-verify / fresh pair.

Original pure-Python implementation of the iOS 17+ Remote Pairing
(RPPairing) protocol used to pair a host with an iPhone over a TCP
connection (LocalDevVPN). Grounded in the public `idevice` 0.1.63 crate
(`src/remote_pairing/`: tlv.rs, opack.rs, rp_pairing_file.rs, socket.rs,
mod.rs, MIT/Apache-2.0) — read to learn the protocol, written from
scratch here. No code copied.

Layers:
- TLV8: one byte type + one byte length + data (max 255 bytes/entry;
  longer values are split across repeated entries by the caller).
- OPACK: compact binary plist. Dict 0xE0+count (<15) or 0xEF + 0x03
  terminator; array 0xD0+count or 0xDF + 0x03; bool true 0x01 / false
  0x02; small ints inline (value+8); strings 0x40+len (<=0x20) or
  0x61/0x62/0x63/0x64 length-prefixed; data 0x70+len or 0x91..0x94;
  floats big-endian (0x35 f32, 0x36 f64).
- Pairing socket (raw TCP): `RPPairing` magic + 2-byte big-endian
  length + JSON. Plain messages carry base64 bytes; the RemoteXPC
  variant carries raw bytes instead.
- Pair-verify (existing record): ephemeral X25519, HKDF-SHA512
  ("Pair-Verify-Encrypt-Salt"/"Pair-Verify-Encrypt-Info"),
  ChaCha20Poly1305, Ed25519 signature over host key + identifier +
  device key. Main tunnel ciphers derive with HKDF-SHA512
  ("ClientEncrypt-main"/"ServerEncrypt-main").
- Fresh pair: SRP-6a, SHA-512, 3072-bit group, identity "Pair-Setup",
  6-byte PIN, then a Pair-Setup encrypted record (nonces PS-Msg05/06).
- Post-pairing RPCs (e.g. createListener) are JSON over the
  ChaCha20Poly1305 tunnel ciphers, nonce = 8-byte LE sequence + 4 zeros.

Crypto uses `cryptography` (X25519, Ed25519, ChaCha20Poly1305, HKDF)
and the pinned `srp` backend for the SRP exchange — both are in
requirements-pure.txt and present on the a-Shell device (3.4.8).
"""
import base64
import hashlib
import json
import plistlib
import struct
import uuid

from .errors import BoundaryError

RPPAIRING_MAGIC = b"RPPairing"
WIRE_PROTOCOL_VERSION = 19

# TLV8 component types.
TLV_METHOD = 0x00
TLV_IDENTIFIER = 0x01
TLV_SALT = 0x02
TLV_PUBLIC_KEY = 0x03
TLV_PROOF = 0x04
TLV_ENCRYPTED_DATA = 0x05
TLV_STATE = 0x06
TLV_ERROR = 0x07
TLV_RETRY_DELAY = 0x08
TLV_CERTIFICATE = 0x09
TLV_SIGNATURE = 0x0A
TLV_PERMISSIONS = 0x0B
TLV_FRAGMENT_DATA = 0x0C
TLV_FRAGMENT_LAST = 0x0D
TLV_SESSION_ID = 0x0E
TLV_TTL = 0x0F
TLV_EXTRA_DATA = 0x10
TLV_INFO = 0x11
TLV_ACL = 0x12
TLV_FLAGS = 0x13
TLV_VALIDATION_DATA = 0x14
TLV_MFI_AUTH_TOKEN = 0x15
TLV_MFI_PRODUCT_TYPE = 0x16
TLV_SERIAL_NUMBER = 0x17
TLV_MFI_AUTH_TOKEN_UUID = 0x18
TLV_APP_FLAGS = 0x19
TLV_OWNERSHIP_PROOF = 0x1A
TLV_SETUP_CODE_TYPE = 0x1B
TLV_PRODUCTION_DATA = 0x1C
TLV_APP_INFO = 0x1D
TLV_SEPARATOR = 0xFF

_MAX_TLV_VALUE = 255
_MAX_OPACK_BYTES = 64 * 1024 * 1024

_ALT_IRK = bytes([0xE9, 0xE8, 0x2D, 0xC0, 0x6A, 0x49, 0x79, 0x6B, 0x56, 0x6F, 0x54, 0x00, 0x19, 0xB1, 0xC7, 0x7B])
_BT_ADDR = b"\x11\x22\x33\x44\x55\x66"


# ---------------------------------------------------------------- TLV8
def tlv_encode(entries):
    """entries: list of (type_byte, bytes). Raises on values over 255 bytes."""
    out = bytearray()
    for tlv_type, data in entries:
        if not isinstance(data, (bytes, bytearray)):
            raise BoundaryError("TLV value must be bytes")
        if len(data) > _MAX_TLV_VALUE:
            raise BoundaryError("TLV value over 255 bytes — split it first")
        out.append(tlv_type)
        out.append(len(data))
        out += data
    return bytes(out)


def tlv_decode(data):
    """Returns a list of (type_byte, bytes)."""
    if not isinstance(data, (bytes, bytearray)):
        raise BoundaryError("TLV input must be bytes")
    out = []
    pos = 0
    while pos + 2 <= len(data):
        tlv_type = data[pos]
        length = data[pos + 1]
        pos += 2
        if pos + length > len(data):
            raise BoundaryError("Malformed TLV")
        out.append((tlv_type, bytes(data[pos:pos + length])))
        pos += length
    if pos != len(data):
        raise BoundaryError("Malformed TLV")
    return out


def tlv_find(entries, tlv_type):
    for kind, data in entries:
        if kind == tlv_type:
            return data
    return None


def tlv_collect(entries, tlv_type):
    out = bytearray()
    for kind, data in entries:
        if kind == tlv_type:
            out += data
    return bytes(out)


# ---------------------------------------------------------------- OPACK
def _opack_encode(value, out):
    if isinstance(value, dict):
        count = len(value)
        if count < 15:
            out.append(0xE0 + count)
        else:
            out.append(0xEF)
        for key, val in value.items():
            if not isinstance(key, str):
                raise BoundaryError("OPACK dictionary keys must be text")
            _opack_encode(key, out)
            _opack_encode(val, out)
        if count >= 15:
            out.append(0x03)
    elif isinstance(value, (list, tuple)):
        count = len(value)
        if count < 15:
            out.append(0xD0 + count)
        else:
            out.append(0xDF)
        for item in value:
            _opack_encode(item, out)
        if count >= 15:
            out.append(0x03)
    elif isinstance(value, bool):
        out.append(0x01 if value else 0x02)
    elif isinstance(value, int):
        if value < 0:
            raise BoundaryError("OPACK integers must be unsigned")
        if value <= 0xFF:
            if value > 0x27:
                out.append(0x30)
                out.append(value)
            else:
                out.append(value + 8)
        elif value <= 0xFFFFFFFF:
            out.append(0x32)
            out += struct.pack("<I", value)
        else:
            out.append(0x33)
            out += struct.pack("<Q", value)
    elif isinstance(value, float):
        f32 = struct.unpack("<f", struct.pack("<f", value))[0]
        if f32 == value:
            out.append(0x35)
            out += struct.pack(">f", value)
        else:
            out.append(0x36)
            out += struct.pack(">d", value)
    elif isinstance(value, str):
        raw = value.encode("utf-8")
        _opack_sized(out, raw, 0x40, (0x61, 0x62, 0x63, 0x64))
    elif isinstance(value, (bytes, bytearray)):
        _opack_sized(out, bytes(value), 0x70, (0x91, 0x92, 0x93, 0x94))
    else:
        raise BoundaryError("Unsupported value for OPACK")


def _opack_sized(out, raw, inline_base, tags):
    length = len(raw)
    if length <= 0x20:
        out.append(inline_base + length)
    elif length <= 0xFF:
        out.append(tags[0])
        out.append(length)
    elif length <= 0xFFFF:
        out.append(tags[1])
        out += struct.pack("<H", length)
    elif length <= 0xFFFFFFFF:
        out.append(tags[2])
        out += struct.pack("<I", length)
    else:
        out.append(tags[3])
        out += struct.pack("<Q", length)
    out += raw


def opack_encode(value):
    out = bytearray()
    _opack_encode(value, out)
    if len(out) > _MAX_OPACK_BYTES:
        raise BoundaryError("OPACK payload too large")
    return bytes(out)


class _OPackReader:
    def __init__(self, data):
        self.data = data
        self.pos = 0

    def take(self, count):
        if self.pos + count > len(self.data):
            raise BoundaryError("Truncated OPACK payload")
        chunk = self.data[self.pos:self.pos + count]
        self.pos += count
        return chunk

    def byte(self):
        return self.take(1)[0]

    def peek(self):
        if self.pos >= len(self.data):
            raise BoundaryError("Truncated OPACK payload")
        return self.data[self.pos]


def _opack_sized_len(reader, tag, inline_base, tags, kind):
    if inline_base <= tag < tags[0]:
        return tag - inline_base
    if tag == tags[0]:
        return reader.byte()
    if tag == tags[1]:
        return struct.unpack("<H", reader.take(2))[0]
    if tag == tags[2]:
        return struct.unpack("<I", reader.take(4))[0]
    if tag == tags[3]:
        length = struct.unpack("<Q", reader.take(8))[0]
        if length > _MAX_OPACK_BYTES:
            raise BoundaryError("OPACK %s too large" % kind)
        return length
    raise BoundaryError("Unsupported OPACK %s tag" % kind)


def _opack_decode(reader):
    tag = reader.byte()
    if tag == 0x01:
        return True
    if tag == 0x02:
        return False
    if 0x08 <= tag <= 0x2F:
        return tag - 8
    if tag == 0x30:
        return reader.byte()
    if tag == 0x32:
        return struct.unpack("<I", reader.take(4))[0]
    if tag == 0x33:
        return struct.unpack("<Q", reader.take(8))[0]
    if tag == 0x35:
        return struct.unpack(">f", reader.take(4))[0]
    if tag == 0x36:
        return struct.unpack(">d", reader.take(8))[0]
    if 0x40 <= tag <= 0x64:
        length = _opack_sized_len(reader, tag, 0x40, (0x61, 0x62, 0x63, 0x64), "string")
        return reader.take(length).decode("utf-8")
    if 0x70 <= tag <= 0x94:
        length = _opack_sized_len(reader, tag, 0x70, (0x91, 0x92, 0x93, 0x94), "data")
        return reader.take(length)
    if 0xD0 <= tag <= 0xDE or tag == 0xDF:
        items = []
        if tag == 0xDF:
            while reader.peek() != 0x03:
                items.append(_opack_decode(reader))
            reader.byte()
        else:
            for _ in range(tag - 0xD0):
                items.append(_opack_decode(reader))
        return items
    if 0xE0 <= tag <= 0xEE or tag == 0xEF:
        mapping = {}
        if tag == 0xEF:
            while reader.peek() != 0x03:
                key = _opack_decode(reader)
                if not isinstance(key, str):
                    raise BoundaryError("OPACK dictionary key is not text")
                mapping[key] = _opack_decode(reader)
            reader.byte()
        else:
            for _ in range(tag - 0xE0):
                key = _opack_decode(reader)
                if not isinstance(key, str):
                    raise BoundaryError("OPACK dictionary key is not text")
                mapping[key] = _opack_decode(reader)
        return mapping
    raise BoundaryError("Unsupported OPACK tag")


def opack_decode(data):
    if not isinstance(data, (bytes, bytearray)) or len(data) > _MAX_OPACK_BYTES:
        raise BoundaryError("Invalid OPACK payload")
    reader = _OPackReader(bytes(data))
    value = _opack_decode(reader)
    if reader.pos != len(data):
        raise BoundaryError("Trailing bytes after OPACK payload")
    return value


# ------------------------------------------------------- pairing file
def _crypto():
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    return Ed25519PrivateKey


def generate_pairing_file(sending_host):
    """Create a fresh RpPairingFile (Ed25519 keypair + UUIDv3 identifier)."""
    Ed25519PrivateKey = _crypto()
    private = Ed25519PrivateKey.generate()
    public = private.public_key()
    identifier = str(uuid.uuid3(uuid.NAMESPACE_DNS, sending_host.encode("utf-8")))
    return RpPairingFile(private, public, identifier, None)


class RpPairingFile:
    """The RPPairing record: Ed25519 keys + identifier (+ optional alt_irk).

    Serialized as a plist (XML or binary) with keys public_key (32 bytes),
    private_key (32-byte seed), identifier (string), alt_irk (optional).
    This is the same file Mirsa's PairingController writes and the
    handoff hands over as MirsaHandoff-pairing.plist.
    """

    def __init__(self, private_key, public_key, identifier, alt_irk=None):
        self.private_key = private_key
        self.public_key = public_key
        self.identifier = identifier
        self.alt_irk = alt_irk

    @property
    def public_key_bytes(self):
        return self.public_key.public_bytes_raw()

    @property
    def private_key_bytes(self):
        return self.private_key.private_bytes_raw()

    def regenerate_keys(self):
        Ed25519PrivateKey = _crypto()
        private = Ed25519PrivateKey.generate()
        self.private_key = private
        self.public_key = private.public_key()
        self.alt_irk = None

    def to_bytes(self):
        mapping = {
            "public_key": self.public_key_bytes,
            "private_key": self.private_key_bytes,
            "identifier": self.identifier,
        }
        if self.alt_irk is not None:
            mapping["alt_irk"] = bytes(self.alt_irk)
        return plistlib.dumps(mapping, fmt=plistlib.FMT_XML)

    @classmethod
    def from_bytes(cls, data):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import (
            Ed25519PrivateKey,
            Ed25519PublicKey,
        )
        try:
            mapping = plistlib.loads(data)
        except Exception as exc:
            raise BoundaryError("Invalid pairing file") from exc
        if not isinstance(mapping, dict):
            raise BoundaryError("Invalid pairing file")
        public_raw = mapping.get("public_key")
        private_raw = mapping.get("private_key")
        identifier = mapping.get("identifier")
        if not isinstance(public_raw, (bytes, bytearray)) or len(public_raw) != 32:
            raise BoundaryError("Pairing file has no valid public key")
        if not isinstance(private_raw, (bytes, bytearray)) or len(private_raw) != 32:
            raise BoundaryError("Pairing file has no valid private key")
        if not isinstance(identifier, str) or not identifier:
            raise BoundaryError("Pairing file has no identifier")
        alt_irk = mapping.get("alt_irk")
        if alt_irk is not None and not isinstance(alt_irk, (bytes, bytearray)):
            raise BoundaryError("Pairing file has an invalid alt_irk")
        return cls(
            Ed25519PrivateKey.from_private_bytes(bytes(private_raw)),
            Ed25519PublicKey.from_public_bytes(bytes(public_raw)),
            identifier,
            bytes(alt_irk) if alt_irk is not None else None,
        )

    def save(self, path):
        with open(path, "wb") as handle:
            handle.write(self.to_bytes())

    @classmethod
    def load(cls, path):
        with open(path, "rb") as handle:
            return cls.from_bytes(handle.read())


# ------------------------------------------------------------- crypto
def _hkdf_sha512(salt, ikm, info, length=32):
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF

    return HKDF(algorithm=hashes.SHA512(), length=length, salt=salt, info=info).derive(ikm)


def _chacha(key):
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305

    return ChaCha20Poly1305(key)


def _derive_main_ciphers(key):
    client_key = _hkdf_sha512(None, key, b"ClientEncrypt-main")
    server_key = _hkdf_sha512(None, key, b"ServerEncrypt-main")
    return _chacha(client_key), _chacha(server_key)


def _x25519_private():
    from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

    return X25519PrivateKey.generate()


def _x25519_public(raw):
    from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PublicKey

    return X25519PublicKey.from_public_bytes(raw)


# --------------------------------------------------- pairing socket
class RpPairingSocket:
    """Raw-TCP pairing socket: `RPPairing` magic + 2-byte BE length + JSON.

    Plain messages base64-encode byte payloads; the RemoteXPC variant
    (see remotexpc.py) carries raw bytes instead. One socket serves the
    whole pairing handshake, then the encrypted RPCs.
    """

    def __init__(self, sock):
        self.sock = sock
        self.buf = bytearray()

    def _read_exact(self, count):
        while len(self.buf) < count:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise BoundaryError("Pairing connection closed by peer")
            self.buf += chunk
        out = bytes(self.buf[:count])
        del self.buf[:count]
        return out

    def _send_frame(self, payload):
        if isinstance(payload, str):
            payload = payload.encode("utf-8")
        if len(payload) > 0xFFFF:
            raise BoundaryError("Pairing frame too large")
        self.sock.sendall(RPPAIRING_MAGIC + struct.pack(">H", len(payload)) + payload)

    @staticmethod
    def serialize_bytes(data):
        return base64.b64encode(data).decode("ascii")

    @staticmethod
    def deserialize_bytes(value):
        if isinstance(value, str):
            try:
                return base64.b64decode(value, validate=True)
            except Exception:
                return None
        return None

    def send_plain(self, value, seq):
        envelope = {
            "message": {"plain": {"_0": value}},
            "originatedBy": "host",
            "sequenceNumber": seq,
        }
        self._send_frame(json.dumps(envelope, separators=(",", ":")))

    def send_encrypted(self, ciphertext, seq):
        envelope = {
            "message": {"streamEncrypted": {"_0": base64.b64encode(ciphertext).decode("ascii")}},
            "originatedBy": "host",
            "sequenceNumber": seq,
        }
        self._send_frame(json.dumps(envelope, separators=(",", ":")))

    def recv_plain(self):
        magic = self._read_exact(len(RPPAIRING_MAGIC))
        if magic != RPPAIRING_MAGIC:
            raise BoundaryError("Invalid pairing magic")
        length = struct.unpack(">H", self._read_exact(2))[0]
        payload = json.loads(self._read_exact(length).decode("utf-8"))
        if not isinstance(payload, dict):
            raise BoundaryError("Invalid pairing message")
        message = payload.get("message") or {}
        plain = message.get("plain") or {}
        if "_0" in plain:
            return plain["_0"]
        return payload


# ------------------------------------------------- pairing client
class RemotePairingClient:
    """RPPairing over one RpPairingSocket (raw TCP) or a RemoteXPC client.

    `provider` must offer send_plain / send_encrypted / recv_plain and
    serialize_bytes / deserialize_bytes (RpPairingSocket, or a
    RemoteXPC-backed provider). The client keeps the sequence numbers
    and the ChaCha20Poly1305 tunnel ciphers derived during pairing.
    """

    def __init__(self, provider, sending_host):
        self.inner = provider
        self.sending_host = sending_host
        self.sequence_number = 0
        self.encrypted_sequence_number = 0
        self.encryption_key = b""
        self.client_cipher = None
        self.server_cipher = None
        self.paired_peer_device = None

    # -- handshake plumbing -------------------------------------------
    def _send_pairing_data(self, pairing_data):
        self.inner.send_plain(
            {"event": {"_0": {"pairingData": {"_0": pairing_data}}}}, self.sequence_number
        )
        self.sequence_number += 1

    def _receive_pairing_data(self):
        response = self.inner.recv_plain()
        event = (response.get("event") or {}).get("_0") if isinstance(response, dict) else None
        if not isinstance(event, dict):
            raise BoundaryError("Missing event in pairing response")
        pairing = event.get("pairingData") or {}
        data = (pairing.get("_0") or {}).get("data")
        if data is not None:
            return data
        rejected = event.get("pairingRejectedWithError")
        if rejected is not None:
            detail = ""
            try:
                detail = (
                    rejected["wrappedError"]["userInfo"]["NSLocalizedDescription"]
                )
            except (KeyError, TypeError):
                detail = ""
            raise BoundaryError("Pairing rejected by device: %s" % detail)
        raise BoundaryError("Pairing response has neither data nor rejection")

    def _send_pair_verified_failed(self):
        self.inner.send_plain(
            {"event": {"_0": {"pairVerifyFailed": {}}}}, self.sequence_number
        )
        self.sequence_number += 1

    # -- connect --------------------------------------------------------
    def connect(self, pairing_file, pin_callback):
        """Verify an existing record, or pair fresh (PIN) when it fails."""
        self.attempt_pair_verify()
        try:
            self.validate_pairing(pairing_file)
        except BoundaryError:
            self.pair(pairing_file, pin_callback)

    def attempt_pair_verify(self):
        self.inner.send_plain(
            {
                "request": {
                    "_0": {
                        "handshake": {
                            "_0": {
                                "hostOptions": {"attemptPairVerify": True},
                                "wireProtocolVersion": WIRE_PROTOCOL_VERSION,
                            }
                        }
                    }
                }
            },
            self.sequence_number,
        )
        self.sequence_number += 1
        response = self.inner.recv_plain()
        try:
            value = response["response"]["_1"]["handshake"]["_0"]
        except (KeyError, TypeError) as exc:
            raise BoundaryError("Missing handshake response") from exc
        return value

    # -- pair-verify (existing record) ----------------------------------
    def validate_pairing(self, pairing_file):
        from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

        x_private = X25519PrivateKey.generate()
        x_public = x_private.public_key().public_bytes_raw()
        tlv = tlv_encode([
            (TLV_STATE, b"\x01"),
            (TLV_PUBLIC_KEY, x_public),
        ])
        self._send_pairing_data({
            "data": self.inner.serialize_bytes(tlv),
            "kind": "verifyManualPairing",
            "startNewSession": True,
        })
        response = self._receive_pairing_data()
        raw = self.inner.deserialize_bytes(response)
        if raw is None:
            raise BoundaryError("Pair-verify response is not bytes")
        entries = tlv_decode(raw)
        if tlv_find(entries, TLV_ERROR) is not None:
            self._send_pair_verified_failed()
            raise BoundaryError("Pair-verify failed")
        device_pub_raw = tlv_find(entries, TLV_PUBLIC_KEY)
        if device_pub_raw is None or len(device_pub_raw) != 32:
            raise BoundaryError("Pair-verify response has no device key")
        shared = x_private.exchange(_x25519_public(device_pub_raw))
        self.encryption_key = shared
        okm = _hkdf_sha512(b"Pair-Verify-Encrypt-Salt", shared, b"Pair-Verify-Encrypt-Info")
        cipher = _chacha(okm)
        signbuf = x_public + pairing_file.identifier.encode("utf-8") + device_pub_raw
        signature = pairing_file.private_key.sign(signbuf)
        plaintext = tlv_encode([
            (TLV_IDENTIFIER, pairing_file.identifier.encode("utf-8")),
            (TLV_SIGNATURE, signature),
        ])
        ciphertext = cipher.encrypt(b"\x00\x00\x00\x00PV-Msg03", plaintext, None)
        self._send_pairing_data({
            "data": self.inner.serialize_bytes(
                tlv_encode([
                    (TLV_STATE, b"\x03"),
                    (TLV_ENCRYPTED_DATA, ciphertext),
                ])
            ),
            "kind": "verifyManualPairing",
            "startNewSession": False,
        })
        response = self._receive_pairing_data()
        raw = self.inner.deserialize_bytes(response)
        if raw is None:
            raise BoundaryError("Pair-verify signature response is not bytes")
        entries = tlv_decode(raw)
        if tlv_find(entries, TLV_ERROR) is not None:
            self._send_pair_verified_failed()
            raise BoundaryError("Pair-verify failed")
        self.client_cipher, self.server_cipher = _derive_main_ciphers(shared)

    # -- fresh pair (SRP + PIN) ------------------------------------------
    def pair(self, pairing_file, pin_callback):
        salt, server_public, pin = self._request_pair_consent(pin_callback)
        key = self._init_srp_context(salt, server_public, pin)
        entries = self._save_pair_record_on_peer(pairing_file, key)
        alt_irk = tlv_find(entries, 0x0B)  # Permissions carries the peer record
        # The peer record arrives as OPACK inside the decrypted TLV; the
        # alt_irk lives in the peer-device info — see _save_pair_record_on_peer.
        if alt_irk is not None:
            pairing_file.alt_irk = bytes(alt_irk)
        self.paired_peer_device = entries

    def _request_pair_consent(self, pin_callback):
        tlv = tlv_encode([(TLV_METHOD, b"\x00"), (TLV_STATE, b"\x01")])
        self._send_pairing_data({
            "data": self.inner.serialize_bytes(tlv),
            "kind": "setupManualPairing",
            "sendingHost": self.sending_host,
            "startNewSession": True,
        })
        response = self.inner.recv_plain()
        event = (response.get("event") or {}).get("_0") if isinstance(response, dict) else None
        if not isinstance(event, dict):
            raise BoundaryError("Missing event in pair consent response")
        if "pairingRejectedWithError" in event:
            raise BoundaryError("Pairing rejected by device")
        pin = None
        if "awaitingUserConsent" in event:
            pin = "000000"
            data = self._receive_pairing_data()
        else:
            pairing = event.get("pairingData") or {}
            data = (pairing.get("_0") or {}).get("data")
            if data is None:
                raise BoundaryError("Missing pairing data in consent response")
        raw = self.inner.deserialize_bytes(data)
        if raw is None:
            raise BoundaryError("Pair consent data is not bytes")
        entries = tlv_decode(raw)
        if tlv_find(entries, TLV_ERROR) is not None:
            raise BoundaryError("Pairing data contained an error")
        salt = tlv_find(entries, TLV_SALT) or b""
        public_key = tlv_collect(entries, TLV_PUBLIC_KEY)
        if pin is None:
            pin = pin_callback()
        if not salt or not public_key:
            raise BoundaryError("Pairing data has no salt or public key")
        return salt, public_key, pin

    def _init_srp_context(self, salt, server_public, pin):
        import hashlib as _hashlib
        import srp as _srp

        # SRP-6a, SHA-512, 3072-bit group (RFC 5054), identity "Pair-Setup".
        user = _srp.User(
            "Pair-Setup",
            pin[:6],
            hash_alg=_hashlib.sha512,
            ng=_srp.SRP_3072,
        )
        _username, a_public = user.start_authentication()
        a_public_bytes = a_public.to_bytes((a_public.bit_length() + 7) // 8 or 1, "big")
        proof = user.process_challenge(salt, server_public)
        if proof is None:
            raise BoundaryError("SRP challenge failed")
        proof_bytes = proof.to_bytes((proof.bit_length() + 7) // 8 or 1, "big") if isinstance(proof, int) else bytes(proof)
        tlv = tlv_encode([
            (TLV_STATE, b"\x03"),
            (TLV_PUBLIC_KEY, a_public_bytes[:254]),
            (TLV_PUBLIC_KEY, a_public_bytes[254:]),
            (TLV_PROOF, proof_bytes),
        ])
        self._send_pairing_data({
            "data": self.inner.serialize_bytes(tlv),
            "kind": "setupManualPairing",
            "sendingHost": self.sending_host,
            "startNewSession": False,
        })
        response = self._receive_pairing_data()
        raw = self.inner.deserialize_bytes(response)
        if raw is None:
            raise BoundaryError("SRP proof response is not bytes")
        entries = tlv_decode(raw)
        server_proof = tlv_find(entries, TLV_PROOF)
        if server_proof is None:
            raise BoundaryError("Missing server proof in SRP response")
        try:
            user.verify_session(server_proof)
        except Exception as exc:
            raise BoundaryError("SRP server proof failed") from exc
        session_key = user.get_session_key()
        if isinstance(session_key, int):
            return session_key.to_bytes((session_key.bit_length() + 7) // 8 or 1, "big")
        return bytes(session_key)

    def _save_pair_record_on_peer(self, pairing_file, encryption_key):
        setup_key = _hkdf_sha512(b"Pair-Setup-Encrypt-Salt", encryption_key, b"Pair-Setup-Encrypt-Info")
        self.encryption_key = bytes(encryption_key)
        pairing_file.regenerate_keys()
        self.client_cipher, self.server_cipher = _derive_main_ciphers(encryption_key)
        sign_key = _hkdf_sha512(
            b"Pair-Setup-Controller-Sign-Salt", encryption_key, b"Pair-Setup-Controller-Sign-Info"
        )
        signbuf = sign_key + pairing_file.identifier.encode("utf-8") + pairing_file.public_key_bytes
        signature = pairing_file.private_key.sign(signbuf)
        device_info = opack_encode({
            "altIRK": _ALT_IRK,
            "btAddr": "11:22:33:44:55:66",
            "mac": _BT_ADDR,
            "remotepairing_serial_number": "AAAAAAAAAAAA",
            "accountID": pairing_file.identifier,
            "model": "computer-model",
            "name": self.sending_host,
        })
        plaintext = tlv_encode([
            (TLV_IDENTIFIER, pairing_file.identifier.encode("utf-8")),
            (TLV_PUBLIC_KEY, pairing_file.public_key_bytes),
            (TLV_SIGNATURE, signature),
            (TLV_INFO, device_info),
        ])
        cipher = _chacha(setup_key)
        ciphertext = cipher.encrypt(b"\x00\x00\x00\x00PS-Msg05", plaintext, None)
        self._send_pairing_data({
            "data": self.inner.serialize_bytes(
                tlv_encode([
                    (TLV_ENCRYPTED_DATA, ciphertext[:254]),
                    (TLV_ENCRYPTED_DATA, ciphertext[254:]),
                    (TLV_STATE, b"\x05"),
                ])
            ),
            "kind": "setupManualPairing",
            "sendingHost": self.sending_host,
            "startNewSession": False,
        })
        response = self._receive_pairing_data()
        raw = self.inner.deserialize_bytes(response)
        if raw is None:
            raise BoundaryError("Pair record response is not bytes")
        entries = tlv_decode(raw)
        encrypted = tlv_collect(entries, TLV_ENCRYPTED_DATA)
        if tlv_find(entries, TLV_ERROR) is not None:
            raise BoundaryError("Pair record save was rejected")
        plaintext = cipher.decrypt(b"\x00\x00\x00\x00PS-Msg06", encrypted, None)
        return tlv_decode(plaintext)

    # -- encrypted RPCs (post-pairing) ------------------------------------
    def send_receive_encrypted_request(self, request):
        if self.client_cipher is None or self.server_cipher is None:
            raise BoundaryError("No pairing session — pair first")
        plaintext = json.dumps(request, separators=(",", ":")).encode("utf-8")
        nonce = struct.pack("<Q", self.encrypted_sequence_number) + b"\x00" * 4
        ciphertext = self.client_cipher.encrypt(nonce, plaintext, None)
        self.inner.send_encrypted(ciphertext, self.sequence_number)
        self.sequence_number += 1
        response = self.inner.recv_plain()
        message = response.get("message") if isinstance(response, dict) else None
        encrypted = (message or {}).get("streamEncrypted") or {}
        raw = self.inner.deserialize_bytes(encrypted.get("_0"))
        if raw is None:
            raise BoundaryError("Missing encrypted data in response")
        decrypted = self.server_cipher.decrypt(nonce, raw, None)
        self.encrypted_sequence_number += 1
        try:
            value = json.loads(decrypted.decode("utf-8"))
        except Exception as exc:
            raise BoundaryError("Invalid encrypted response") from exc
        try:
            return value["response"]["_1"]
        except (KeyError, TypeError) as exc:
            raise BoundaryError("Missing response in encrypted reply") from exc

    def create_tcp_listener(self):
        """Ask the device to listen for a TCP tunnel. Returns the port."""
        key = base64.b64encode(self.encryption_key).decode("ascii")
        response = self.send_receive_encrypted_request({
            "request": {
                "_0": {
                    "createListener": {
                        "key": key,
                        "transportProtocolType": "tcp",
                    }
                }
            }
        })
        try:
            return int(response["createListener"]["port"])
        except (KeyError, TypeError) as exc:
            raise BoundaryError("Missing port in createListener response") from exc
