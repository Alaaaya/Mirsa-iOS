"""Minimal RFC 6455 WebSocket client, stdlib only (ssl + socket).

Used for the anisette v3 provisioning dialogue. No third-party package:
requests/httpx/websocket-client are not installed and cannot be installed
on the device. Handles the HTTP Upgrade, masked client text frames,
ping/pong, fragmented-message reassembly and the close handshake.
"""
import base64
import hashlib
import os
import socket
import ssl
import struct
from urllib.parse import urlsplit
from urllib.error import HTTPError

from .errors import BoundaryError
from .net import require_https, request_timeout, transport_remaining

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def encode_frame(payload, mask=True, opcode=0x1, fin=True):
    """Encode one frame. Client frames are masked (RFC 6455 §5.3)."""
    if isinstance(payload, str):
        payload = payload.encode("utf-8")
    header = bytes([(0x80 if fin else 0x00) | (opcode & 0x0F)])
    length = len(payload)
    if length < 126:
        header += bytes([(0x80 | length) if mask else length])
    elif length < 65536:
        header += bytes([(0x80 | 126) if mask else 126]) + struct.pack(">H", length)
    else:
        header += bytes([(0x80 | 127) if mask else 127]) + struct.pack(">Q", length)
    if mask:
        key = os.urandom(4)
        header += key
        masked = bytes(b ^ key[i % 4] for i, b in enumerate(payload))
        return header + masked
    return header + payload


def decode_frame(buf):
    """Decode one frame from the head of buf.

    Returns (opcode, fin, payload, consumed_bytes). Raises BoundaryError
    on a truncated frame (caller feeds more bytes) or a bad frame.
    """
    if len(buf) < 2:
        raise BoundaryError("Truncated WebSocket frame")
    b0, b1 = buf[0], buf[1]
    fin = bool(b0 & 0x80)
    opcode = b0 & 0x0F
    masked = bool(b1 & 0x80)
    length = b1 & 0x7F
    pos = 2
    if length == 126:
        if len(buf) < 4:
            raise BoundaryError("Truncated WebSocket frame")
        length = struct.unpack(">H", buf[2:4])[0]
        pos = 4
    elif length == 127:
        if len(buf) < 10:
            raise BoundaryError("Truncated WebSocket frame")
        length = struct.unpack(">Q", buf[2:10])[0]
        pos = 10
    if masked:
        if len(buf) < pos + 4:
            raise BoundaryError("Truncated WebSocket frame")
        key = buf[pos:pos + 4]
        pos += 4
    if len(buf) < pos + length:
        raise BoundaryError("Truncated WebSocket frame")
    payload = buf[pos:pos + length]
    if masked:
        payload = bytes(b ^ key[i % 4] for i, b in enumerate(payload))
    return opcode, fin, payload, pos + length


class _BudgetSocket:
    """Refresh the scope deadline on every WebSocket I/O, including pings."""
    def __init__(self, sock, timeout):
        self.sock, self.timeout = sock, timeout
    def __getattr__(self, name):
        return getattr(self.sock, name)
    def recv(self, *args):
        self.sock.settimeout(min(self.timeout, transport_remaining()))
        return self.sock.recv(*args)
    def sendall(self, *args):
        self.sock.settimeout(min(self.timeout, transport_remaining()))
        return self.sock.sendall(*args)


class WebSocketClient:
    """A single text-message WebSocket connection."""

    def __init__(self, timeout=None):
        self.timeout = request_timeout() if timeout is None else timeout
        self._sock = None
        self._buf = b""
        self._fragments = []

    def connect(self, url):
        u = urlsplit(url)
        if u.scheme != "wss" or not u.hostname or u.fragment:
            raise BoundaryError("Untrusted WebSocket endpoint")
        # Same https-only rule as net.require_https, for the wss scheme.
        if u.username is not None or u.password is not None or u.port not in (None, 443):
            raise BoundaryError("Untrusted WebSocket endpoint")
        host = u.hostname
        port = u.port or 443
        path = u.path or "/"
        if u.query:
            path += "?" + u.query
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        raw = socket.create_connection((host, port), timeout=min(self.timeout, transport_remaining()))
        ctx = ssl.create_default_context()
        try:
            raw.settimeout(min(self.timeout, transport_remaining()))
            sock = _BudgetSocket(ctx.wrap_socket(raw, server_hostname=host), self.timeout)
        except BaseException:
            raw.close()
            raise
        try:
            request = ("GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\n"
                       "Connection: Upgrade\r\nSec-WebSocket-Key: %s\r\n"
                       "Sec-WebSocket-Version: 13\r\n\r\n" % (path, host, key))
            sock.sendall(request.encode("ascii"))
            response = b""
            while b"\r\n\r\n" not in response:
                chunk = sock.recv(4096)
                if not chunk:
                    sock.close()
                    raise BoundaryError("WebSocket handshake failed")
                response += chunk
                if len(response) > 65536:
                    sock.close()
                    raise BoundaryError("WebSocket handshake failed")
            head, _, rest = response.partition(b"\r\n\r\n")
            lines = head.decode("latin-1").split("\r\n")
            status = lines[0].split() if lines else []
            if (len(status) < 2 or status[0] not in ("HTTP/1.0", "HTTP/1.1")
                    or len(status[1]) != 3 or not status[1].isdigit()):
                sock.close()
                raise BoundaryError("WebSocket handshake failed")
            if status[1] != "101":
                sock.close()
                # Preserve only a typed status and fixed endpoint, never the body.
                raise HTTPError("https://" + host + path, int(status[1]),
                                "WebSocket upgrade refused", {}, None)
            headers = {}
            for line in lines[1:]:
                if ":" in line:
                    k, v = line.split(":", 1)
                    headers[k.strip().lower()] = v.strip()
            accept = base64.b64encode(
                hashlib.sha1((key + GUID).encode("ascii")).digest()).decode("ascii")
            if headers.get("sec-websocket-accept") != accept:
                sock.close()
                raise BoundaryError("WebSocket handshake failed")
            self._sock = sock
            self._buf = rest
            return self
        except BaseException:
            sock.close()
            raise

    def _read_exact(self, count):
        while len(self._buf) < count:
            chunk = self._sock.recv(65536)
            if not chunk:
                raise BoundaryError("WebSocket connection closed")
            self._buf += chunk
        out, self._buf = self._buf[:count], self._buf[count:]
        return out

    def _read_frame(self):
        # Read the header first, then the rest, so decode_frame never
        # raises "truncated" on a live socket.
        while True:
            try:
                opcode, fin, payload, consumed = decode_frame(self._buf)
                self._buf = self._buf[consumed:]
                return opcode, fin, payload
            except BoundaryError:
                chunk = self._sock.recv(65536)
                if not chunk:
                    raise BoundaryError("WebSocket connection closed") from None
                self._buf += chunk

    def send_text(self, text):
        if self._sock is None:
            raise BoundaryError("WebSocket not connected")
        self._sock.sendall(encode_frame(text))

    def recv_text(self):
        """Return the next complete text message, or None on close."""
        if self._sock is None:
            raise BoundaryError("WebSocket not connected")
        while True:
            opcode, fin, payload = self._read_frame()
            if opcode == 0x9:  # ping -> pong
                self._sock.sendall(encode_frame(payload, opcode=0xA))
                continue
            if opcode == 0x8:  # close
                try:
                    self._sock.sendall(encode_frame(payload, opcode=0x8))
                except Exception:
                    pass
                return None
            if opcode == 0x1 or opcode == 0x0:  # text / continuation
                self._fragments.append(payload)
                if fin:
                    message = b"".join(self._fragments)
                    self._fragments = []
                    return message.decode("utf-8")
                continue
            # Binary / reserved opcodes are not part of the dialogue.
            raise BoundaryError("Unexpected WebSocket opcode")

    def close(self):
        if self._sock is not None:
            try:
                self._sock.sendall(encode_frame(b"", opcode=0x8))
            except Exception:
                pass
            try:
                self._sock.close()
            except Exception:
                pass
            self._sock = None
