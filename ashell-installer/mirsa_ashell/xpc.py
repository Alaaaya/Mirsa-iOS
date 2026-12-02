"""RemoteXPC wire format (XPC object codec + 24-byte message wrapper).

Original pure-Python implementation of the wire format used by iOS 17+
RemoteXPC (remoted / RSD). Grounded in the public `idevice` 0.1.63 crate
(`src/xpc/format.rs`, MIT/Apache-2.0) — read to learn the format, written
from scratch here. No code copied.

Message wrapper (24-byte header, little-endian):
  [0:4]  magic 0x29b00b92 | [4:8] flags | [8:16] body length (u64)
  [16:24] message id (u64) | body = XPC object encoding.

XPC object encoding:
  [0:4] magic 0x42133742 | [4:8] version 0x00000005 | object.
  Types (u32 tag, little-endian): Null 0x1000, Bool 0x2000,
  Dictionary 0xf000, Array 0xe000, Int64 0x3000, UInt64 0x4000,
  Double 0x5000, Date 0x7000, String 0x9000, Data 0x8000,
  Uuid 0xa000, FileTransfer 0x1a000.
  Strings/data are length-prefixed and padded to a multiple of 4 bytes.
  Dictionaries/arrays carry a content length then an entry count.
"""
import struct
import uuid
from datetime import datetime, timezone

from .errors import BoundaryError

XPC_MAGIC = 0x42133742
XPC_VERSION = 0x00000005
MSG_MAGIC = 0x29B00B92
WRAPPER_LEN = 24

FLAG_ALWAYS = 0x00000001
FLAG_DATA = 0x00000100
FLAG_REPLY = 0x00020000
FLAG_WANTING_REPLY = 0x00010000
FLAG_INIT_HANDSHAKE = 0x00400000
FLAG_FILE_TX_REQUEST = 0x00100000
FLAG_FILE_TX_RESPONSE = 0x00200000

TYPE_NULL = 0x00001000
TYPE_BOOL = 0x00002000
TYPE_DICTIONARY = 0x0000F000
TYPE_ARRAY = 0x0000E000
TYPE_INT64 = 0x00003000
TYPE_UINT64 = 0x00004000
TYPE_DOUBLE = 0x00005000
TYPE_DATE = 0x00007000
TYPE_STRING = 0x00009000
TYPE_DATA = 0x00008000
TYPE_UUID = 0x0000A000
TYPE_FILE_TRANSFER = 0x0001A000

_MAX_OBJECT_BYTES = 64 * 1024 * 1024
_MAX_ENTRIES = 100000


def _pad_len(length):
    return (-length) % 4


def _u32(value):
    return struct.pack("<I", value)


def _u64(value):
    return struct.pack("<Q", value)


def _i64(value):
    return struct.pack("<q", value)


def _f64(value):
    return struct.pack("<d", value)


class XPCObject:
    """A RemoteXPC value. Mirrors the idevice XPCObject variants."""

    __slots__ = ("kind", "value")

    def __init__(self, kind, value=None):
        self.kind = kind
        self.value = value

    def __repr__(self):
        if self.kind in ("string", "data", "uuid"):
            return "XPCObject(%s, <%d>)" % (self.kind, len(self.value) if self.value is not None else 0)
        return "XPCObject(%s, %r)" % (self.kind, self.value)

    @staticmethod
    def null():
        return XPCObject("null")

    @staticmethod
    def boolean(value):
        return XPCObject("bool", bool(value))

    @staticmethod
    def dictionary(mapping):
        if not isinstance(mapping, dict):
            raise BoundaryError("XPC dictionary needs a mapping")
        return XPCObject("dictionary", dict(mapping))

    @staticmethod
    def array(items):
        return XPCObject("array", list(items))

    @staticmethod
    def int64(value):
        if not isinstance(value, int) or isinstance(value, bool):
            raise BoundaryError("XPC int64 needs an integer")
        if not -(2**63) <= value < 2**63:
            raise BoundaryError("XPC int64 out of range")
        return XPCObject("int64", value)

    @staticmethod
    def uint64(value):
        if not isinstance(value, int) or isinstance(value, bool) or value < 0 or value >= 2**64:
            raise BoundaryError("XPC uint64 out of range")
        return XPCObject("uint64", value)

    @staticmethod
    def double(value):
        return XPCObject("double", float(value))

    @staticmethod
    def date(value):
        if not isinstance(value, datetime):
            raise BoundaryError("XPC date needs a datetime")
        return XPCObject("date", value)

    @staticmethod
    def string(value):
        if not isinstance(value, str):
            raise BoundaryError("XPC string needs text")
        return XPCObject("string", value)

    @staticmethod
    def data(value):
        if not isinstance(value, (bytes, bytearray)):
            raise BoundaryError("XPC data needs bytes")
        return XPCObject("data", bytes(value))

    @staticmethod
    def uuid_value(value):
        if not isinstance(value, uuid.UUID):
            raise BoundaryError("XPC uuid needs a UUID")
        return XPCObject("uuid", value)

    @staticmethod
    def file_transfer(msg_id, inner):
        if not isinstance(inner, XPCObject):
            raise BoundaryError("XPC file transfer needs an inner object")
        return XPCObject("file_transfer", (msg_id, inner))

    def as_dict(self):
        if self.kind != "dictionary":
            raise BoundaryError("XPC value is not a dictionary")
        return self.value

    def as_string(self):
        if self.kind != "string":
            raise BoundaryError("XPC value is not a string")
        return self.value

    def as_bool(self):
        if self.kind != "bool":
            raise BoundaryError("XPC value is not a bool")
        return self.value

    def as_int(self):
        if self.kind not in ("int64", "uint64"):
            raise BoundaryError("XPC value is not an integer")
        return self.value

    def as_data(self):
        if self.kind != "data":
            raise BoundaryError("XPC value is not data")
        return self.value


def _encode_object(obj, out):
    kind = obj.kind
    if kind == "null":
        out += _u32(TYPE_NULL)
    elif kind == "bool":
        out += _u32(TYPE_BOOL) + bytes([1 if obj.value else 0]) + b"\x00" * 3
    elif kind == "dictionary":
        content = bytearray()
        content += _u32(len(obj.value))
        for key, val in obj.value.items():
            if not isinstance(key, str):
                raise BoundaryError("XPC dictionary keys must be text")
            raw = key.encode("utf-8") + b"\x00"
            content += raw + b"\x00" * _pad_len(len(raw))
            _encode_object(val, content)
        out += _u32(TYPE_DICTIONARY) + _u32(len(content)) + bytes(content)
    elif kind == "array":
        content = bytearray()
        content += _u32(len(obj.value))
        for item in obj.value:
            _encode_object(item, content)
        out += _u32(TYPE_ARRAY) + _u32(len(content)) + bytes(content)
    elif kind == "double":
        out += _u32(TYPE_DOUBLE) + _f64(obj.value)
    elif kind == "int64":
        out += _u32(TYPE_INT64) + _i64(obj.value)
    elif kind == "uint64":
        out += _u32(TYPE_UINT64) + _u64(obj.value)
    elif kind == "date":
        nanos = int(obj.value.timestamp() * 1_000_000_000)
        out += _u32(TYPE_DATE) + _u64(nanos)
    elif kind == "string":
        raw = obj.value.encode("utf-8") + b"\x00"
        out += _u32(TYPE_STRING) + _u32(len(raw)) + raw + b"\x00" * _pad_len(len(raw))
    elif kind == "data":
        out += _u32(TYPE_DATA) + _u32(len(obj.value)) + obj.value + b"\x00" * _pad_len(len(obj.value))
    elif kind == "uuid":
        out += _u32(TYPE_UUID) + obj.value.bytes
    elif kind == "file_transfer":
        msg_id, inner = obj.value
        out += _u32(TYPE_FILE_TRANSFER) + _u64(msg_id)
        _encode_object(inner, out)
    else:
        raise BoundaryError("Unknown XPC object kind")


def encode_object(obj):
    """Encode one XPC object (magic + version + object)."""
    if not isinstance(obj, XPCObject):
        raise BoundaryError("Expected an XPCObject")
    out = bytearray()
    out += _u32(XPC_MAGIC) + _u32(XPC_VERSION)
    _encode_object(obj, out)
    if len(out) > _MAX_OBJECT_BYTES:
        raise BoundaryError("XPC object too large")
    return bytes(out)


class _Reader:
    def __init__(self, data):
        self.data = data
        self.pos = 0

    def take(self, count):
        if count < 0 or self.pos + count > len(self.data):
            raise BoundaryError("Truncated XPC object")
        chunk = self.data[self.pos:self.pos + count]
        self.pos += count
        return chunk

    def u32(self):
        return struct.unpack("<I", self.take(4))[0]

    def u64(self):
        return struct.unpack("<Q", self.take(8))[0]

    def i64(self):
        return struct.unpack("<q", self.take(8))[0]

    def f64(self):
        return struct.unpack("<d", self.take(8))[0]

    def skip(self, count):
        self.take(count)


def _decode_object(reader):
    tag = reader.u32()
    if tag == TYPE_NULL:
        return XPCObject.null()
    if tag == TYPE_BOOL:
        raw = reader.take(4)
        return XPCObject.boolean(raw[0] != 0)
    if tag == TYPE_DICTIONARY:
        reader.u32()  # content length
        count = reader.u32()
        if count > _MAX_ENTRIES:
            raise BoundaryError("XPC dictionary too large")
        mapping = {}
        for _ in range(count):
            key = bytearray()
            while True:
                byte = reader.take(1)
                if byte == b"\x00":
                    break
                key += byte
            text = bytes(key).decode("utf-8")
            reader.skip(_pad_len(len(key) + 1))
            if text in mapping:
                raise BoundaryError("Duplicate XPC dictionary key")
            mapping[text] = _decode_object(reader)
        return XPCObject.dictionary(mapping)
    if tag == TYPE_ARRAY:
        reader.u32()  # content length
        count = reader.u32()
        if count > _MAX_ENTRIES:
            raise BoundaryError("XPC array too large")
        return XPCObject.array([_decode_object(reader) for _ in range(count)])
    if tag == TYPE_DOUBLE:
        return XPCObject.double(reader.f64())
    if tag == TYPE_INT64:
        return XPCObject.int64(reader.i64())
    if tag == TYPE_UINT64:
        return XPCObject.uint64(reader.u64())
    if tag == TYPE_DATE:
        nanos = reader.u64()
        return XPCObject.date(datetime.fromtimestamp(nanos / 1_000_000_000, tz=timezone.utc))
    if tag == TYPE_STRING:
        length = reader.u32()
        if length == 0 or length > _MAX_OBJECT_BYTES:
            raise BoundaryError("Invalid XPC string length")
        raw = reader.take(length)
        if raw[-1:] != b"\x00":
            raise BoundaryError("XPC string is not NUL terminated")
        reader.skip(_pad_len(length))
        return XPCObject.string(raw[:-1].decode("utf-8"))
    if tag == TYPE_DATA:
        length = reader.u32()
        if length > _MAX_OBJECT_BYTES:
            raise BoundaryError("Invalid XPC data length")
        raw = reader.take(length)
        reader.skip(_pad_len(length))
        return XPCObject.data(raw)
    if tag == TYPE_UUID:
        return XPCObject.uuid_value(uuid.UUID(bytes=reader.take(16)))
    if tag == TYPE_FILE_TRANSFER:
        msg_id = reader.u64()
        return XPCObject.file_transfer(msg_id, _decode_object(reader))
    raise BoundaryError("Unknown XPC object type")


def decode_object(data):
    """Decode one XPC object (checks magic + version)."""
    if not isinstance(data, (bytes, bytearray)) or len(data) < 8:
        raise BoundaryError("Truncated XPC object")
    data = bytes(data)
    magic, version = struct.unpack("<II", data[:8])
    if magic != XPC_MAGIC:
        raise BoundaryError("Invalid XPC magic")
    if version != XPC_VERSION:
        raise BoundaryError("Unexpected XPC version")
    obj = _decode_object(_Reader(data[8:]))
    return obj


def encode_message(obj, flags, message_id):
    """Encode a full 24-byte-wrapper XPC message. `obj` may be None."""
    if obj is not None and not isinstance(obj, XPCObject):
        raise BoundaryError("Expected an XPCObject or None")
    if not 0 <= flags <= 0xFFFFFFFF or not 0 <= message_id <= 0xFFFFFFFFFFFFFFFF:
        raise BoundaryError("XPC message header out of range")
    body = encode_object(obj) if obj is not None else b""
    return _u32(MSG_MAGIC) + _u32(flags) + _u64(len(body)) + _u64(message_id) + body


def decode_message(data):
    """Decode a full XPC message. Returns (flags, message_id, XPCObject|None)."""
    if not isinstance(data, (bytes, bytearray)) or len(data) < WRAPPER_LEN:
        raise BoundaryError("Truncated XPC message")
    data = bytes(data)
    magic, flags, body_len, message_id = struct.unpack("<IIQQ", data[:WRAPPER_LEN])
    if magic != MSG_MAGIC:
        raise BoundaryError("Invalid XPC message magic")
    if body_len > _MAX_OBJECT_BYTES or WRAPPER_LEN + body_len > len(data):
        raise BoundaryError("XPC message body incomplete")
    body = data[WRAPPER_LEN:WRAPPER_LEN + body_len]
    return flags, message_id, decode_object(body) if body else None


def message_body_len(data):
    """Body length from a 24-byte XPC wrapper prefix (0 when incomplete)."""
    if len(data) < WRAPPER_LEN:
        return None
    return struct.unpack("<Q", data[8:16])[0]


def from_python(value):
    """Convert plain Python values (dict/list/str/int/bool/bytes/datetime/UUID/None)
    into an XPCObject. Integers become int64 unless they need uint64."""
    if value is None:
        return XPCObject.null()
    if isinstance(value, bool):
        return XPCObject.boolean(value)
    if isinstance(value, XPCObject):
        return value
    if isinstance(value, dict):
        return XPCObject.dictionary({k: from_python(v) for k, v in value.items()})
    if isinstance(value, (list, tuple)):
        return XPCObject.array([from_python(v) for v in value])
    if isinstance(value, str):
        return XPCObject.string(value)
    if isinstance(value, (bytes, bytearray)):
        return XPCObject.data(bytes(value))
    if isinstance(value, datetime):
        return XPCObject.date(value)
    if isinstance(value, uuid.UUID):
        return XPCObject.uuid_value(value)
    if isinstance(value, int):
        if -(2**63) <= value < 2**63:
            return XPCObject.int64(value)
        return XPCObject.uint64(value)
    if isinstance(value, float):
        return XPCObject.double(value)
    raise BoundaryError("Unsupported Python value for XPC")


def to_python(obj):
    """Convert an XPCObject back to plain Python values."""
    if not isinstance(obj, XPCObject):
        raise BoundaryError("Expected an XPCObject")
    kind = obj.kind
    if kind == "null":
        return None
    if kind == "bool":
        return obj.value
    if kind == "dictionary":
        return {k: to_python(v) for k, v in obj.value.items()}
    if kind == "array":
        return [to_python(v) for v in obj.value]
    if kind in ("int64", "uint64", "double", "string", "data", "date", "uuid"):
        return obj.value
    if kind == "file_transfer":
        msg_id, inner = obj.value
        return {"msg_id": msg_id, "data": to_python(inner)}
    raise BoundaryError("Unknown XPC object kind")
