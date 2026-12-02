"""Minimal synchronous HTTP/2 client for RemoteXPC transport.

Original pure-Python implementation of the subset of RFC 7540 that iOS
RemoteXPC (remoted / RSD) actually uses. Grounded in the public `idevice`
0.1.63 crate (`src/xpc/http2/frame.rs`, `src/xpc/http2/mod.rs`,
MIT/Apache-2.0) — read to learn the framing, written from scratch here.
No HPACK is needed: RemoteXPC opens streams with an *empty* HEADERS frame
and the peer's HEADERS payload is ignored, exactly like the reference.

Frames (9-byte header): 3-byte length (big-endian), 1-byte type,
1-byte flags, 4-byte stream id (big-endian, top bit reserved).
Types: DATA 0x00, HEADERS 0x01, RST_STREAM 0x03, SETTINGS 0x04,
PING 0x06, GOAWAY 0x07, WINDOW_UPDATE 0x08.
SETTINGS payload: 6-byte entries (u16 id BE + u32 value BE);
0x03 MaxConcurrentStreams, 0x04 InitialWindowSize.
Flow control: connection + per-stream windows, both start at 65535.
Sending DATA subtracts; WINDOW_UPDATE replenishes. Receiving DATA
replenishes the peer's window the same way.
"""
import socket
import struct

from .errors import BoundaryError

PREFACE = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
FRAME_HEADER_LEN = 9
DEFAULT_WINDOW = 65535
MAX_FRAME = 16384

FT_DATA = 0x00
FT_HEADERS = 0x01
FT_RST_STREAM = 0x03
FT_SETTINGS = 0x04
FT_PING = 0x06
FT_GOAWAY = 0x07
FT_WINDOW_UPDATE = 0x08

FLAG_END_HEADERS = 0x04
FLAG_ACK = 0x01

SET_MAX_CONCURRENT_STREAMS = 0x03
SET_INITIAL_WINDOW_SIZE = 0x04

_READ_TIMEOUT = 30.0


def _frame_header(length, ftype, flags, stream_id):
    if not 0 <= length < 2**24 or not 0 <= stream_id < 2**31:
        raise BoundaryError("HTTP/2 frame header out of range")
    return struct.pack(">I", length)[1:] + bytes([ftype, flags]) + struct.pack(">I", stream_id)


def _settings_payload(settings):
    out = bytearray()
    for kind, value in settings:
        if kind not in (SET_MAX_CONCURRENT_STREAMS, SET_INITIAL_WINDOW_SIZE):
            raise BoundaryError("Unsupported HTTP/2 setting")
        if not 0 <= value <= 0xFFFFFFFF:
            raise BoundaryError("HTTP/2 setting value out of range")
        out += struct.pack(">HI", kind, value)
    return bytes(out)


class Http2Client:
    """Blocking HTTP/2 client over a connected socket-like object.

    `sock` must provide `sendall(bytes)` and `recv(n) -> bytes`.
    The client owns flow control and SETTINGS ACKs; callers only
    send/recv whole DATA payloads per stream.
    """

    def __init__(self, sock):
        self.sock = sock
        self.buf = bytearray()
        self.cache = {}  # stream_id -> list[bytes] (DATA payloads, in order)
        self.conn_send_window = DEFAULT_WINDOW
        self.stream_send_windows = {}
        self.peer_initial_window = DEFAULT_WINDOW
        self.sock.sendall(PREFACE)

    # -- low level -----------------------------------------------------
    def _send_raw(self, data):
        try:
            self.sock.sendall(data)
        except (OSError, socket.timeout) as exc:
            raise BoundaryError("HTTP/2 transport closed") from exc

    def _read_exact(self, count):
        while len(self.buf) < count:
            try:
                chunk = self.sock.recv(65536)
            except (OSError, socket.timeout) as exc:
                raise BoundaryError("HTTP/2 transport closed") from exc
            if not chunk:
                raise BoundaryError("HTTP/2 connection closed by peer")
            self.buf += chunk
        out = bytes(self.buf[:count])
        del self.buf[:count]
        return out

    def _read_frame(self):
        header = self._read_exact(FRAME_HEADER_LEN)
        length = int.from_bytes(header[0:3], "big")
        ftype = header[3]
        flags = header[4]
        stream_id = struct.unpack(">I", header[5:9])[0] & 0x7FFFFFFF
        body = self._read_exact(length) if length else b""
        return ftype, flags, stream_id, body

    # -- frames --------------------------------------------------------
    def set_settings(self, settings, stream_id=0):
        payload = _settings_payload(settings)
        self._send_raw(_frame_header(len(payload), FT_SETTINGS, 0, stream_id) + payload)

    def window_update(self, increment, stream_id=0):
        if not 0 < increment <= 0x7FFFFFFF:
            raise BoundaryError("Invalid HTTP/2 window increment")
        self._send_raw(_frame_header(4, FT_WINDOW_UPDATE, 0, stream_id) + struct.pack(">I", increment))

    def open_stream(self, stream_id):
        self.cache.setdefault(stream_id, [])
        # Empty HEADERS frame (END_HEADERS) — RemoteXPC needs no HPACK.
        self._send_raw(_frame_header(0, FT_HEADERS, FLAG_END_HEADERS, stream_id))

    def send(self, payload, stream_id):
        if not isinstance(payload, (bytes, bytearray)):
            raise BoundaryError("HTTP/2 payload must be bytes")
        payload = bytes(payload)
        chunks = [payload[i:i + MAX_FRAME] for i in range(0, len(payload), MAX_FRAME)] or [b""]
        for chunk in chunks:
            need = len(chunk)
            while self.conn_send_window < need or self._stream_window(stream_id) < need:
                self._pump()
            self._send_raw(_frame_header(need, FT_DATA, 0, stream_id) + chunk)
            self.conn_send_window -= need
            self.stream_send_windows[stream_id] -= need

    def _stream_window(self, stream_id):
        return self.stream_send_windows.setdefault(stream_id, self.peer_initial_window)

    # -- receive -------------------------------------------------------
    def read(self, stream_id):
        """Return the next DATA payload for `stream_id` (blocks)."""
        self.cache.setdefault(stream_id, [])
        while not self.cache[stream_id]:
            self._pump()
        return self.cache[stream_id].pop(0)

    def _pump(self):
        ftype, flags, stream_id, body = self._read_frame()
        if ftype == FT_SETTINGS:
            if flags != FLAG_ACK:
                i = 0
                while i + 6 <= len(body):
                    kind, value = struct.unpack(">HI", body[i:i + 6])
                    if kind == SET_INITIAL_WINDOW_SIZE:
                        delta = value - self.peer_initial_window
                        self.peer_initial_window = value
                        for key in self.stream_send_windows:
                            self.stream_send_windows[key] += delta
                    elif kind != SET_MAX_CONCURRENT_STREAMS:
                        raise BoundaryError("Unknown HTTP/2 setting")
                    i += 6
                # ACK the peer's SETTINGS.
                self._send_raw(_frame_header(0, FT_SETTINGS, FLAG_ACK, stream_id))
        elif ftype == FT_WINDOW_UPDATE:
            if len(body) != 4:
                raise BoundaryError("Malformed HTTP/2 WINDOW_UPDATE")
            increment = struct.unpack(">I", body)[0] & 0x7FFFFFFF
            if stream_id == 0:
                self.conn_send_window += increment
            else:
                self.stream_send_windows[stream_id] = (
                    self.stream_send_windows.get(stream_id, self.peer_initial_window) + increment
                )
        elif ftype == FT_DATA:
            self.cache.setdefault(stream_id, []).append(body)
            if body:
                # Replenish the peer's receive window (connection + stream).
                self.window_update(len(body), 0)
                self.window_update(len(body), stream_id)
        elif ftype == FT_PING:
            if len(body) != 8:
                raise BoundaryError("Malformed HTTP/2 PING")
            if flags != FLAG_ACK:
                self._send_raw(_frame_header(8, FT_PING, FLAG_ACK, 0) + body)
        elif ftype == FT_RST_STREAM:
            raise BoundaryError("HTTP/2 stream reset by peer")
        elif ftype == FT_GOAWAY:
            raise BoundaryError("HTTP/2 connection closed by peer (GOAWAY)")
        elif ftype == FT_HEADERS:
            pass  # Payload is not needed for RemoteXPC streams.
        else:
            raise BoundaryError("Unknown HTTP/2 frame type")
