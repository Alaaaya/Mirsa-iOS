"""Minimal mDNS discovery of the device's remotepairing service (pure stdlib).

The pairing port is not fixed: the device advertises _remotepairing._tcp
over mDNS. This module sends one PTR query to the mDNS multicast group
(224.0.0.251:5353) and reads the SRV records in the answers, returning
the advertised ports. The caller pairs each port with the loopback host
(LocalDevVPN): mDNS supplies the port, the tunnel supplies the host.

Best-effort by design: any socket error, missing multicast support or
timeout yields an empty list — the caller falls back to the saved port
or reports the tunnel as down. Nothing is sent outside the local
multicast group, and a timeout of 0 sends nothing at all.
"""
import socket
import struct

MDNS_GROUP = "224.0.0.251"
MDNS_PORT = 5353
SERVICE_NAME = "_remotepairing._tcp.local"
_QUERY_TYPE_PTR = 12
_TYPE_SRV = 33
_CLASS_IN = 1


def build_query(service=SERVICE_NAME, txid=0):
    """One mDNS PTR query packet for `service` (transaction id 0)."""
    header = struct.pack(">HHHHHH", txid & 0xFFFF, 0, 1, 0, 0, 0)
    question = b""
    for label in service.split("."):
        encoded = label.encode("utf-8")
        question += bytes([len(encoded)]) + encoded
    question += b"\x00" + struct.pack(">HH", _QUERY_TYPE_PTR, _CLASS_IN)
    return header + question


def _decode_name(msg, off):
    """Decode a DNS name at `off`, following compression pointers.

    Returns (name, next_off). Raises ValueError on a truncated message,
    a bad label or a pointer loop.
    """
    labels = []
    next_off = None
    jumps = 0
    while True:
        if off >= len(msg):
            raise ValueError("name runs past the message")
        length = msg[off]
        if length == 0:
            off += 1
            break
        if length & 0xC0 == 0xC0:
            if off + 1 >= len(msg):
                raise ValueError("truncated compression pointer")
            if next_off is None:
                next_off = off + 2
            off = ((length & 0x3F) << 8) | msg[off + 1]
            jumps += 1
            if jumps > 10:
                raise ValueError("compression pointer loop")
            continue
        if length & 0xC0:
            raise ValueError("bad label length")
        off += 1
        if off + length > len(msg):
            raise ValueError("label runs past the message")
        labels.append(msg[off:off + length].decode("utf-8", "replace"))
        off += length
    return ".".join(labels), (next_off if next_off is not None else off)


def _skip_name(msg, off):
    """Offset just past the name at `off` (same rules as _decode_name)."""
    _, next_off = _decode_name(msg, off)
    return next_off


def parse_response(msg):
    """Ports from the SRV records in one mDNS response packet.

    Scans every section (answer, authority, additional); a truncated or
    malformed packet yields the ports found so far (possibly none).
    """
    ports = []
    if len(msg) < 12:
        return ports
    try:
        _txid, _flags, qdcount, ancount, nscount, arcount = struct.unpack(">HHHHHH", msg[:12])
    except struct.error:
        return ports
    off = 12
    try:
        for _ in range(qdcount):
            off = _skip_name(msg, off)
            off += 4
        for _ in range(ancount + nscount + arcount):
            off = _skip_name(msg, off)
            if off + 10 > len(msg):
                return ports
            rtype, _rclass, _ttl, rdlength = struct.unpack(">HHIH", msg[off:off + 10])
            off += 10
            if off + rdlength > len(msg):
                return ports
            rdata = msg[off:off + rdlength]
            if rtype == _TYPE_SRV and rdlength >= 6:
                port = struct.unpack(">H", rdata[4:6])[0]
                if 0 < port < 65536 and port not in ports:
                    ports.append(port)
            off += rdlength
    except (ValueError, struct.error, IndexError):
        pass
    return ports


def discover_pairing_ports(timeout=5.0):
    """Advertised remotepairing ports, highest confidence first.

    Sends one PTR query and listens until `timeout` seconds pass.
    Returns a list of ports (possibly empty). Never raises.
    """
    if timeout is None or timeout <= 0:
        return []
    query = build_query()
    ports = []
    sock = None
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
        except (AttributeError, OSError):
            pass
        try:
            sock.bind(("0.0.0.0", MDNS_PORT))
        except OSError:
            try:
                sock.bind(("0.0.0.0", 0))
            except OSError:
                return []
        try:
            mreq = socket.inet_aton(MDNS_GROUP) + socket.inet_aton("0.0.0.0")
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, mreq)
        except OSError:
            pass
        sock.settimeout(timeout)
        sock.sendto(query, (MDNS_GROUP, MDNS_PORT))
        import time
        deadline = time.monotonic() + timeout
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            sock.settimeout(remaining)
            try:
                data, _addr = sock.recvfrom(4096)
            except socket.timeout:
                break
            except OSError:
                break
            for port in parse_response(data):
                if port not in ports:
                    ports.append(port)
    except Exception:
        return ports
    finally:
        if sock is not None:
            try:
                sock.close()
            except OSError:
                pass
    return ports
