"""RemoteXPC client over the minimal HTTP/2 transport.

Original pure-Python implementation of the RemoteXPC handshake and
message flow used by iOS 17+ (remoted / RSD). Grounded in the public
`idevice` 0.1.63 crate (`src/xpc/mod.rs`, MIT/Apache-2.0) — read to
learn the flow, written from scratch here. No code copied.

Channels: root = HTTP/2 stream 1, reply = stream 3.
Handshake: SETTINGS, connection WINDOW_UPDATE, open stream 1, send an
empty dictionary on root, open stream 3, send InitHandshake on the reply
channel, then send flags 0x201 on root. After that, requests go on root
(DataFlag|AlwaysSet, +WantingReply) and replies arrive on stream 3.
Empty-dictionary keepalives and bodyless frames are skipped on receive.
"""
import uuid

from .errors import BoundaryError
from .http2 import Http2Client
from .xpc import (
    FLAG_ALWAYS,
    FLAG_DATA,
    FLAG_FILE_TX_RESPONSE,
    FLAG_INIT_HANDSHAKE,
    FLAG_WANTING_REPLY,
    WRAPPER_LEN,
    XPCObject,
    decode_message,
    encode_message,
    from_python,
    message_body_len,
    to_python,
)

ROOT_CHANNEL = 1
REPLY_CHANNEL = 3
REMOTE_XPC_VERSION_FLAGS = 0x0100000000000006


class RemoteXpcClient:
    """Blocking RemoteXPC client over a connected socket-like object."""

    def __init__(self, sock):
        self.h2 = Http2Client(sock)
        self.root_id = 1
        self._partial = {}  # channel -> bytearray of unparsed bytes

    # -- handshake -----------------------------------------------------
    def do_handshake(self):
        self.h2.set_settings([(0x03, 100), (0x04, 1048576)], 0)
        self.h2.window_update(983041, 0)
        self.h2.open_stream(ROOT_CHANNEL)
        self._send_root(encode_message(XPCObject.dictionary({}), FLAG_ALWAYS, self.root_id))
        self.h2.open_stream(REPLY_CHANNEL)
        self._send_reply(encode_message(None, FLAG_INIT_HANDSHAKE | FLAG_ALWAYS, self.root_id))
        self._send_root(encode_message(None, 0x201, self.root_id))

    def send_device_handshake(self):
        """Announce as a modern RemoteXPC peer (RSD/remoted control only)."""
        msg = from_python({
            "MessageType": "Handshake",
            "MessagingProtocolVersion": 7,
            "UUID": uuid.uuid4(),
            "Properties": {
                "RemoteXPCVersionFlags": REMOTE_XPC_VERSION_FLAGS,
                "SensitivePropertiesVisible": True,
            },
            "Services": {},
        })
        self.send_object(msg, expect_reply=False)

    # -- send / receive -------------------------------------------------
    def send_object(self, obj, expect_reply=False):
        if not isinstance(obj, XPCObject):
            raise BoundaryError("RemoteXPC send needs an XPCObject")
        flags = FLAG_DATA | FLAG_ALWAYS
        if expect_reply:
            flags |= FLAG_WANTING_REPLY
        self._send_root(encode_message(obj, flags, self.root_id))

    def recv(self):
        return self._recv_from_channel(REPLY_CHANNEL)

    def recv_root(self):
        return self._recv_from_channel(ROOT_CHANNEL)

    def _recv_from_channel(self, channel):
        while True:
            buf = self._partial.setdefault(channel, bytearray())
            decoded = None
            if len(buf) >= WRAPPER_LEN:
                body_len = message_body_len(bytes(buf))
                if body_len is not None and len(buf) >= WRAPPER_LEN + body_len:
                    total = WRAPPER_LEN + body_len
                    flags, _mid, obj = decode_message(bytes(buf[:total]))
                    del buf[:total]
                    decoded = obj
            if decoded is not None:
                if decoded.kind == "dictionary" and not decoded.value:
                    continue  # empty-dictionary keepalive
                return to_python(decoded)
            chunk = self.h2.read(channel)
            buf += chunk

    # -- raw channel sends ----------------------------------------------
    def _send_root(self, data):
        self.h2.send(data, ROOT_CHANNEL)

    def _send_reply(self, data):
        self.h2.send(data, REPLY_CHANNEL)

    # -- file transfer ---------------------------------------------------
    def open_file_stream_for_response(self, stream_id):
        self.h2.open_stream(stream_id)
        msg = encode_message(None, FLAG_ALWAYS | FLAG_FILE_TX_RESPONSE, 0)
        self.h2.send(msg, stream_id)

    def iter_file_chunks(self, total_size, file_idx):
        """Yield raw file bytes for one file-transfer stream.

        stream_id = (file_idx + 1) * 2. Strips a leading XPC wrapper
        prefix when a chunk starts with one (control frames carry no data).
        """
        stream_id = (file_idx + 1) * 2
        self.open_file_stream_for_response(stream_id)
        got = 0
        while got < total_size:
            data = self.h2.read(stream_id)
            if len(data) >= WRAPPER_LEN and data[:4] == bytes([0x92, 0x0B, 0xB0, 0x29]):
                body_len = message_body_len(data)
                if body_len is not None and len(data) >= WRAPPER_LEN + body_len:
                    data = data[WRAPPER_LEN + body_len:]
                    if not data:
                        continue
            if not data:
                continue
            got += len(data)
            yield data
