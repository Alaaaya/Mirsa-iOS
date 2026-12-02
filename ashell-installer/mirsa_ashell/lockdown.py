"""Lockdown client over a length-prefixed plist stream.

Original pure-Python implementation of the iOS lockdown service
(GetValue / SetValue / StartService / RSDCheckin). Grounded in the
public `idevice` 0.1.63 crate (`src/services/lockdown.rs` and
`src/lib.rs` rsd_checkin, MIT/Apache-2.0) — read to learn the message
shapes, written from scratch here. No code copied.

Transport is a PlistStream (4-byte big-endian length + XML plist).
The RSD checkin runs first on the lockdown-remote-trusted stream:
send RSDCheckin, expect an RSDCheckin ack, then a StartService ack.
"""
from .errors import BoundaryError

LOCKDOWN_SERVICE = "com.apple.mobile.lockdown.remote.trusted"
LOCKDOWN_PORT = 62078


class LockdownClient:
    """Lockdown over a PlistStream. `label` identifies this host."""

    def __init__(self, stream, label="Mirsa"):
        self.stream = stream
        self.label = label

    def rsd_checkin(self):
        self.stream.send({
            "Label": self.label,
            "ProtocolVersion": "2",
            "Request": "RSDCheckin",
        })
        first = self.stream.recv()
        if first.get("Request") != "RSDCheckin":
            raise BoundaryError("RSDCheckin ack missing")
        second = self.stream.recv()
        if second.get("Request") != "StartService":
            raise BoundaryError("RSD StartService ack missing")

    def get_value(self, key=None, domain=None):
        request = {"Label": self.label, "Request": "GetValue"}
        if key is not None:
            request["Key"] = key
        if domain is not None:
            request["Domain"] = domain
        response = self.stream.request(request)
        if "Value" not in response:
            raise BoundaryError("GetValue response has no Value")
        return response["Value"]

    def set_value(self, key, value, domain=None):
        request = {"Label": self.label, "Request": "SetValue", "Key": key, "Value": value}
        if domain is not None:
            request["Domain"] = domain
        self.stream.request(request)

    def start_service(self, identifier):
        response = self.stream.request({"Request": "StartService", "Service": identifier})
        port = response.get("Port")
        if not isinstance(port, int) or not 0 < port < 65536:
            raise BoundaryError("StartService response has no Port")
        ssl = response.get("EnableServiceSSL")
        return port, bool(ssl)

    def enter_recovery(self):
        response = self.stream.request({"Request": "EnterRecovery"})
        if response.get("Request") != "EnterRecovery":
            raise BoundaryError("EnterRecovery not acknowledged")
