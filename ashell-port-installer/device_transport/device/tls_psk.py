"""TLS 1.2 with a pre-shared key (RFC 4279), the two suites iOS offers on the
RemotePairing tunnel: TLS_PSK_WITH_AES_256_CBC_SHA384 (0x00AF, preferred)
and TLS_PSK_WITH_AES_128_CBC_SHA (0x008C). Empty PSK identity; the PSK is the
X25519 secret from pair-verify. Client side only. The halves can be used
from two threads at once (the tunnel reads and writes side by side)."""

import hashlib
import hmac
import os
import struct
import select
import time
import math

from .. import crypto

VERSION = b"\x03\x03"
CT_CCS, CT_ALERT, CT_HANDSHAKE, CT_DATA = 20, 21, 22, 23
MAX_PLAINTEXT = 16384
MAX_RECORD = MAX_PLAINTEXT + 2048
MAX_HANDSHAKE = 128 * 1024


class Deadline:
    def __init__(self, timeout=60):
        if not isinstance(timeout, (int, float)) or not math.isfinite(timeout) or timeout <= 0:
            raise ValueError("timeout must be finite and positive")
        self.end = time.monotonic() + timeout

    def remaining(self):
        left = self.end - time.monotonic()
        if left <= 0:
            raise TimeoutError("transport operation deadline exceeded")
        return left


def _recv_exact(sock, n, deadline, cancel=None):
    out = bytearray()
    while len(out) < n:
        if cancel is not None and cancel.is_set():
            raise TlsError("TLS read cancelled")
        remaining = deadline.remaining()
        if not select.select([sock], [], [], min(remaining, 0.25) if cancel is not None else remaining)[0]:
            if cancel is not None:
                continue
            raise TimeoutError("TLS read deadline exceeded")
        try:
            block = sock.recv(n - len(out))
        except (BlockingIOError, InterruptedError):
            continue
        if not block:
            raise TlsError("TLS connection closed")
        out += block
    return bytes(out)


def _send_all(sock, data, deadline):
    view = memoryview(data)
    while view:
        if not select.select([], [sock], [], deadline.remaining())[1]:
            raise TimeoutError("TLS write deadline exceeded")
        try:
            n = sock.send(view)
        except (BlockingIOError, InterruptedError):
            continue
        if not n:
            raise TlsError("TLS connection closed")
        view = view[n:]

# id: (AES key bytes, MAC hash, PRF hash)
SUITES = {0x00AF: (32, "sha384", "sha384"), 0x008C: (16, "sha1", "sha256")}

ALERTS = {0: "close_notify", 10: "unexpected_message", 20: "bad_record_mac", 40: "handshake_failure",
          47: "illegal_parameter", 51: "decrypt_error", 70: "protocol_version", 80: "internal_error",
          115: "unknown_psk_identity"}


class TlsError(Exception):
    pass


def _p_hash(hash_name, secret, seed, n):
    out, a = b"", hmac.new(secret, seed, hash_name).digest()
    while len(out) < n:
        out += hmac.new(secret, a + seed, hash_name).digest()
        a = hmac.new(secret, a, hash_name).digest()
    return out[:n]


def psk_premaster(psk):
    n = struct.pack(">H", len(psk))
    return n + b"\0" * len(psk) + n + psk


def record(kind, body):
    return bytes((kind,)) + VERSION + struct.pack(">H", len(body)) + body


def handshake_msg(kind, body):
    return bytes((kind,)) + struct.pack(">I", len(body))[1:] + body


def alert_text(payload):
    return "TLS %s (%s)" % (ALERTS.get(payload[1] if len(payload) > 1 else -1, "alert"), list(payload))


class Keys:
    def __init__(self, suite, mac_key, key):
        self.key_len, self.mac_hash, self.prf_hash = SUITES[suite]
        self.mac_len = hashlib.new(self.mac_hash).digest_size
        self.mac_key, self.key, self.seq = mac_key, key, 0

    def _mac(self, kind, plain):
        h = hmac.new(self.mac_key, struct.pack(">QB", self.seq, kind) + VERSION + struct.pack(">H", len(plain)),
                     self.mac_hash)
        h.update(plain)
        return h.digest()

    def seal(self, kind, data):
        """`data` as records of `kind` (MAC-then-encrypt, a random IV each)."""
        out = []
        view = memoryview(data)
        for at in range(0, len(data), MAX_PLAINTEXT):
            plain = bytes(view[at:at + MAX_PLAINTEXT])
            mac = self._mac(kind, plain)
            self.seq += 1
            padded = (len(plain) + len(mac)) // 16 * 16 + 16
            pad = padded - len(plain) - len(mac)
            iv = os.urandom(16)
            sealed = crypto.aes_cbc(self.key, iv, plain + mac + bytes((pad - 1,)) * pad, True)
            out.append(bytes((kind,)) + VERSION + struct.pack(">H", 16 + padded) + iv + sealed)
        return b"".join(out)

    def open(self, kind, body):
        if len(body) < 32 or len(body) % 16:
            raise TlsError("malformed TLS record")
        data = crypto.aes_cbc(self.key, body[:16], body[16:], False)
        pad = data[-1] + 1
        if pad + self.mac_len > len(data) or data[-pad:] != bytes((pad - 1,)) * pad:
            raise TlsError("TLS record authentication failed")
        n = len(data) - pad - self.mac_len
        if n > MAX_PLAINTEXT:
            raise TlsError("TLS plaintext too large")
        plain = data[:n]
        if not hmac.compare_digest(data[n:n + self.mac_len], self._mac(kind, plain)):
            raise TlsError("TLS record authentication failed")
        self.seq += 1
        return plain


class _Records:
    """Unbuffered bounded records, safe for independent read/write workers."""
    def __init__(self, sock):
        self.sock = sock

    def read(self, deadline=None):
        deadline = deadline or Deadline()
        try:
            head = _recv_exact(self.sock, 5, deadline)
            n = int.from_bytes(head[3:], 'big')
            if head[1:3] != VERSION or n > MAX_RECORD:
                raise TlsError("invalid TLS record header")
            return head[0], _recv_exact(self.sock, n, deadline)
        except OSError as e:
            raise TlsError("TLS record read failed") from e


    def read_idle(self, cancel, record_timeout=120):
        """Wait cancellably at a record boundary; bound a started record.

        A healthy, idle tunnel has no wall-clock expiry. The finite record
        budget begins only after the first byte arrives, and covers the rest
        of its header and body without reset. No reads or reconnects repeat
        after malformed, partial, cancelled or closed records.
        """
        if not isinstance(record_timeout, (int, float)) or not math.isfinite(record_timeout) or record_timeout <= 0:
            raise ValueError("record timeout must be finite and positive")
        try:
            while True:
                if cancel.is_set():
                    raise TlsError("TLS read cancelled")
                if not select.select([self.sock], [], [], 0.25)[0]:
                    continue
                try:
                    first = self.sock.recv(1)
                except (BlockingIOError, InterruptedError):
                    continue
                if not first:
                    raise TlsError("TLS connection closed")
                deadline = Deadline(record_timeout)
                head = first + _recv_exact(self.sock, 4, deadline, cancel=cancel)
                n = int.from_bytes(head[3:], 'big')
                if head[1:3] != VERSION or n > MAX_RECORD:
                    raise TlsError("invalid TLS record header")
                return head[0], _recv_exact(self.sock, n, deadline, cancel=cancel)
        except OSError as error:
            raise TlsError("TLS record read failed") from error


class TlsReader:
    """The read half: application data in, as it arrives."""

    def __init__(self, records, keys):
        self.records, self.keys = records, keys

    def read(self, timeout=60, deadline=None):
        """The next non-empty application-data payload. Raises TlsError."""
        deadline = deadline or Deadline(timeout)
        while True:
            kind, body = self.records.read(deadline)
            if kind == CT_ALERT:
                self.keys.open(kind, body)
                raise TlsError("TLS peer closed the stream")
            if kind != CT_DATA:
                raise TlsError("unexpected TLS application record")
            if kind in (CT_DATA, CT_HANDSHAKE):
                plain = self.keys.open(kind, body)
                if kind == CT_DATA and plain:
                    return plain


    def read_idle(self, cancel, record_timeout=120):
        """Background-only read, with cancellable idle and bounded records."""
        while True:
            kind, body = self.records.read_idle(cancel, record_timeout=record_timeout)
            if kind == CT_ALERT:
                self.keys.open(kind, body)
                raise TlsError("TLS peer closed the stream")
            if kind != CT_DATA:
                raise TlsError("unexpected TLS application record")
            plain = self.keys.open(kind, body)
            if plain:
                return plain


class TlsWriter:
    """The write half: application data out."""

    def __init__(self, sock, keys):
        self.sock, self.keys = sock, keys

    def write(self, data, timeout=60, deadline=None):
        try:
            deadline = deadline or Deadline(timeout)
            for at in range(0, len(data), MAX_PLAINTEXT):
                _send_all(self.sock, self.keys.seal(CT_DATA, data[at:at + MAX_PLAINTEXT]), deadline)
        except OSError as e:
            raise TlsError(str(e)) from e


def connect(sock, psk, timeout=60):
    """Runs the handshake on `sock`: (TlsReader, TlsWriter). Raises TlsError."""
    deadline = Deadline(timeout)
    if not isinstance(psk, bytes) or not 1 <= len(psk) <= 65535:
        raise TlsError("invalid PSK")
    sock.setblocking(False)
    records = _Records(sock)
    client_random = os.urandom(32)
    hello = handshake_msg(1, VERSION + client_random + b"\0" + b"\x00\x04\x00\xaf\x00\x8c" + b"\x01\x00")
    transcript = bytearray(hello)
    try:
        _send_all(sock, record(CT_HANDSHAKE, hello), deadline)
    except OSError as e:
        raise TlsError(str(e)) from e
    server_random = suite = None
    pending = bytearray()
    done = False
    while not done:
        kind, body = records.read(deadline)
        if kind == CT_ALERT:
            raise TlsError(alert_text(body))
        if kind != CT_HANDSHAKE:
            raise TlsError("unexpected TLS record %d during handshake" % kind)
        if len(transcript) + len(body) > MAX_HANDSHAKE:
            raise TlsError("TLS handshake too large")
        transcript += body
        pending += body
        while len(pending) >= 4:
            n = int.from_bytes(pending[1:4], "big")
            if n > MAX_HANDSHAKE:
                raise TlsError("TLS handshake message too large")
            if len(pending) < 4 + n:
                break
            msg = bytes(pending[:4 + n])
            del pending[:4 + n]
            if msg[0] == 2:
                if len(msg) < 39:
                    raise TlsError("short ServerHello")
                if server_random is not None or msg[4:6] != VERSION:
                    raise TlsError("invalid ServerHello")
                server_random = msg[6:38]
                at = 39 + msg[38]
                if len(msg) < at + 3 or msg[at + 2] != 0:
                    raise TlsError("short ServerHello")
                suite = int.from_bytes(msg[at:at + 2], "big")
                if suite not in SUITES:
                    raise TlsError("server chose suite 0x%04X" % suite)
            elif msg[0] == 14:
                if n or pending:
                    raise TlsError("invalid ServerHelloDone")
                done = True
            elif msg[0] != 12:
                raise TlsError("unexpected TLS handshake message")
    if server_random is None or suite is None:
        raise TlsError("no ServerHello")
    key_len, mac_hash, prf_hash = SUITES[suite]
    prf = lambda secret, label, seed, n: _p_hash(prf_hash, secret, label + seed, n)
    master = prf(psk_premaster(psk), b"master secret", client_random + server_random, 48)
    m = hashlib.new(mac_hash).digest_size
    block = prf(master, b"key expansion", server_random + client_random, 2 * m + 2 * key_len)
    client = Keys(suite, block[:m], block[2 * m:2 * m + key_len])
    server = Keys(suite, block[m:2 * m], block[2 * m + key_len:2 * m + 2 * key_len])
    key_exchange = handshake_msg(16, b"\0\0")
    transcript += key_exchange
    out = record(CT_HANDSHAKE, key_exchange) + record(CT_CCS, b"\x01")
    finished = handshake_msg(20, prf(master, b"client finished", hashlib.new(prf_hash, transcript).digest(), 12))
    out += client.seal(CT_HANDSHAKE, finished)
    transcript += finished
    try:
        _send_all(sock, out, deadline)
    except OSError as e:
        raise TlsError(str(e)) from e
    saw_ccs = False
    while True:
        kind, body = records.read(deadline)
        if kind == CT_ALERT:
            raise TlsError(alert_text(body))
        if kind == CT_CCS:
            if saw_ccs or body != b"\x01":
                raise TlsError("invalid TLS change cipher spec")
            saw_ccs = True
            continue
        if kind != CT_HANDSHAKE:
            raise TlsError("unexpected TLS record %d before Finished" % kind)
        if not saw_ccs:
            raise TlsError("missing TLS change cipher spec")
        plain = server.open(kind, body)
        if plain[:4] != b"\x14\x00\x00\x0c":
            raise TlsError("invalid TLS Finished")
        expected = prf(master, b"server finished", hashlib.new(prf_hash, transcript).digest(), 12)
        if len(plain) != 16 or not hmac.compare_digest(plain[4:16], expected):
            raise TlsError("server Finished does not verify (wrong key?)")
        break
    return TlsReader(records, server), TlsWriter(sock, client)
