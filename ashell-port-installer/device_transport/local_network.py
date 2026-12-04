"""Foreground Local Network request, never a claim to read iOS permission state.

Adapted from BariStore's foreground mDNS permission trigger. UDP send success
only means the OS accepted a datagram, not that Settings granted permission.
"""
import errno
import ipaddress
import os
import socket
import struct

from .pairing import mdns, netinfo

PERMISSION_HINT = (
    "إذا طلب a-Shell الوصول للشبكة المحلية اضغط «سماح». "
    "إذا ما ظهر الطلب، افتح الإعدادات ثم الخصوصية والأمان ثم الشبكة المحلية "
    "وفعّل a-Shell. لازم تكون متصل بالـWi-Fi وLocalDevVPN."
)
UNVERIFIED_HINT = (
    "تم إرسال طلب الشبكة. ما فينا نقرأ إذن iOS مباشرة، "
    "نجاح الإرسال وحده مو تأكيد إن الإذن مفعّل."
)


class LocalNetworkError(RuntimeError):
    reason = "local-network-preflight"
    def __init__(self, message):
        super().__init__(message)
        self.user_message = message


def prepare_local_network(on_line=print, *, info=None, socket_factory=None):
    """One foreground mDNS query to the device's actual Wi-Fi address.

    No multicast entitlement, background task, peer connection or retry. The
    caller must call while a-Shell is foreground, before opening the PiP page.
    Returns interface metadata for the caller's single pairing attempt.
    """
    if os.environ.get("TERM_PROGRAM") != "a-Shell":
        raise LocalNetworkError("افتح المثبّت من a-Shell.")
    on_line(PERMISSION_HINT)
    network = netinfo.discover() if info is None else info
    wifi = network.get("wifi") if isinstance(network, dict) else None
    try:
        address = ipaddress.IPv4Address(wifi["addr"])
        if address.is_loopback or address.is_unspecified or address.is_multicast or address.is_link_local:
            raise ValueError("not Wi-Fi")
        if str(wifi.get("iface", "")).startswith(("utun", "ipsec", "pdp_ip", "lo")):
            raise ValueError("not Wi-Fi")
    except (KeyError, TypeError, ValueError, ipaddress.AddressValueError):
        raise LocalNetworkError("اتصل بشبكة Wi-Fi، بيانات الهاتف لحالها ما بتكفي للاقتران.") from None
    factory = socket_factory or socket.socket
    sock = None
    try:
        sock = factory(socket.AF_INET, socket.SOCK_DGRAM)
        sock.settimeout(3)
        query = struct.pack(">HHHHHH", 0, 0, 1, 0, 0, 0)
        query += mdns.name("_remotepairing-pairable-host._tcp.local")
        query += struct.pack(">HH", mdns.PTR, 1)
        count = sock.sendto(query, (str(address), mdns.PORT))
        if count != len(query):
            raise OSError(errno.EIO, "incomplete local datagram")
    except OSError as exc:
        if exc.errno in (errno.EACCES, errno.EPERM):
            raise LocalNetworkError("الوصول للشبكة المحلية مرفوض. " + PERMISSION_HINT) from None
        raise LocalNetworkError("ما قدرنا نرسل طلب الشبكة المحلية. " + PERMISSION_HINT) from None
    finally:
        if sock is not None:
            sock.close()
    on_line(UNVERIFIED_HINT)
    return network
