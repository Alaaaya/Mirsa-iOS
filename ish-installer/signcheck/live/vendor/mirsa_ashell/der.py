"""Minimal DER reader/writer for the exact ASN.1 shapes Apple CMS needs.

No general schema engine: only TLV walking, length forms, OID packing and
the primitive encoders CMS signing requires. Every encoder produces strict
DER (definite lengths, minimal integer encodings, SET OF sorted bytewise).
"""
from .errors import BoundaryError

MAX_DER_LEN = 16 * 1024 * 1024


def read_tlv(data, offset=0):
    """Read one TLV at offset. Returns (tag, header_len, length, value_off, total_len).

    Strict: definite lengths only (short and long form), no indefinite
    lengths, no trailing garbage inside the caller's slice, bounds checked.
    Multi-byte tags are not supported (CMS shapes here never need them).
    """
    if offset < 0 or offset >= len(data):
        raise BoundaryError("DER offset out of bounds")
    tag = data[offset]
    if tag & 0x1F == 0x1F:
        raise BoundaryError("DER multi-byte tag not supported")
    pos = offset + 1
    if pos >= len(data):
        raise BoundaryError("DER truncated length")
    first = data[pos]
    pos += 1
    if first & 0x80 == 0:
        length = first
    else:
        nbytes = first & 0x7F
        if nbytes == 0:
            raise BoundaryError("DER indefinite length not supported")
        if nbytes > 4 or pos + nbytes > len(data):
            raise BoundaryError("DER length out of bounds")
        length = int.from_bytes(data[pos:pos + nbytes], "big")
        pos += nbytes
    header_len = pos - offset
    if length > MAX_DER_LEN or pos + length > len(data):
        raise BoundaryError("DER value out of bounds")
    return tag, header_len, length, pos, header_len + length


def read_children(data):
    """Yield (tag, value_bytes, total_tlv_bytes) for each child TLV in data."""
    offset = 0
    while offset < len(data):
        tag, header_len, length, value_off, total = read_tlv(data, offset)
        yield tag, data[value_off:value_off + length], data[offset:offset + total]
        offset += total


def der_len(n):
    if n < 0:
        raise BoundaryError("DER negative length")
    if n < 128:
        return bytes([n])
    body = n.to_bytes((n.bit_length() + 7) // 8, "big")
    if len(body) > 4:
        raise BoundaryError("DER length too large")
    return bytes([0x80 | len(body)]) + body


def der_tlv(tag, body):
    return bytes([tag]) + der_len(len(body)) + body


def der_oid(dotted):
    parts = [int(p) for p in dotted.split(".")]
    if len(parts) < 2 or parts[0] > 2 or parts[1] > 39:
        raise BoundaryError("Invalid OID %r" % dotted)
    out = bytearray([40 * parts[0] + parts[1]])
    for arc in parts[2:]:
        if arc < 0:
            raise BoundaryError("Invalid OID arc")
        # base-128, big-endian, minimal
        groups = [arc & 0x7F]
        arc >>= 7
        while arc:
            groups.append(arc & 0x7F)
            arc >>= 7
        for g in reversed(groups[1:]):
            out.append(0x80 | g)
        out.append(groups[0])
    return der_tlv(0x06, bytes(out))


def der_integer(value):
    if value < 0:
        raise BoundaryError("DER negative integer not supported")
    body = value.to_bytes(max(1, (value.bit_length() + 7) // 8), "big")
    if body[0] & 0x80:
        body = b"\x00" + body
    return der_tlv(0x02, body)


def der_integer_bytes(body):
    """INTEGER from already-minimal unsigned big-endian bytes."""
    if not body:
        raise BoundaryError("DER empty integer")
    if body[0] & 0x80:
        body = b"\x00" + body
    return der_tlv(0x02, body)


def der_octet_string(body):
    return der_tlv(0x04, body)


def der_utf8string(text):
    return der_tlv(0x0C, text.encode("utf-8"))


def der_null():
    return b"\x05\x00"


def der_utctime(dt):
    """UTCTime YYMMDDHHMMSSZ (UTC). Year must be 1950-2049."""
    if not 1950 <= dt.year <= 2049:
        raise BoundaryError("UTCTime year out of range")
    text = dt.strftime("%y%m%d%H%M%SZ")
    return der_tlv(0x17, text.encode("ascii"))


def der_generalized_time(dt):
    text = dt.strftime("%Y%m%d%H%M%SZ")
    return der_tlv(0x18, text.encode("ascii"))


def der_time(dt):
    """UTCTime for 1950-2049, GeneralizedTime otherwise (mirrors Rust)."""
    if 1950 <= dt.year <= 2049:
        return der_utctime(dt)
    return der_generalized_time(dt)


def der_sequence(*parts):
    return der_tlv(0x30, b"".join(parts))


def der_set_of_sorted(*encoded_values):
    body = b"".join(sorted(encoded_values))
    return der_tlv(0x31, body)


def der_context(n, body, constructed=True):
    return der_tlv(0xA0 | n if constructed else 0x80 | n, body)
