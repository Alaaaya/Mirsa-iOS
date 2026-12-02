"""Length-prefixed plist stream (lockdown / RSD checkin / install proxy).

Original pure-Python implementation of the classic iOS service framing
used by lockdown, RSD checkin and installation_proxy. Grounded in the
public `idevice` 0.1.63 crate (`src/lib.rs`: send_plist / read_plist,
MIT/Apache-2.0) — read to learn the framing, written from scratch here.
No code copied.

Wire format: 4-byte big-endian length, then a plist document.
Sends use XML plists (like the reference `send_plist`); reads accept
XML or binary (plistlib auto-detects). A response dictionary carrying
an `Error` key raises BoundaryError (the reference maps device error
types; here the message is preserved verbatim).
"""
import plistlib
import struct

from .errors import BoundaryError

_MAX_PLIST_BYTES = 64 * 1024 * 1024


class PlistStream:
    """Blocking length-prefixed plist stream over a socket-like object."""

    def __init__(self, sock):
        self.sock = sock
        self.buf = bytearray()

    def _read_exact(self, count):
        while len(self.buf) < count:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise BoundaryError("Service connection closed by peer")
            self.buf += chunk
        out = bytes(self.buf[:count])
        del self.buf[:count]
        return out

    def send(self, mapping):
        if not isinstance(mapping, dict):
            raise BoundaryError("Plist request must be a dictionary")
        payload = plistlib.dumps(mapping, fmt=plistlib.FMT_XML)
        if len(payload) > _MAX_PLIST_BYTES:
            raise BoundaryError("Plist request too large")
        self.sock.sendall(struct.pack(">I", len(payload)) + payload)

    def recv(self):
        length = struct.unpack(">I", self._read_exact(4))[0]
        if length > _MAX_PLIST_BYTES:
            raise BoundaryError("Plist response too large")
        payload = self._read_exact(length)
        try:
            value = plistlib.loads(payload)
        except Exception as exc:
            raise BoundaryError("Invalid plist response") from exc
        if not isinstance(value, dict):
            raise BoundaryError("Plist response is not a dictionary")
        if "Error" in value:
            error = value.get("Error")
            detail = value.get("ErrorString") or value.get("ErrorDescription") or ""
            message = ("Device error: %s %s" % (error, detail)).strip()
            raise BoundaryError(message)
        return value

    def request(self, mapping):
        self.send(mapping)
        return self.recv()
