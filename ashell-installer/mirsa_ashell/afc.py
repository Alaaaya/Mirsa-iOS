"""Apple File Conduit (AFC) client — upload a file to the device.

Original pure-Python implementation of the AFC packet protocol used
to write an .ipa into the device's installation jail. Grounded in the
public `idevice` 0.1.63 crate (`src/services/afc/`: packet.rs,
opcode.rs, mod.rs, inner_file.rs, MIT/Apache-2.0) — read to learn the
packet shapes, written from scratch here. No code copied.

Packet: 40-byte header, five little-endian u64s — magic 0x4141504c36414643
("CFA6LPAA"), entire length, header-payload length, packet number,
opcode — then the header payload, then the data payload.
Upload: FileOpen (mode WrOnly=3) -> fd; Write (fd + chunk) per chunk,
each answered by a Status packet (code 0 = ok); FileClose (fd).
"""
import struct

from .errors import BoundaryError

AFC_MAGIC = 0x4141504C36414643
HEADER_LEN = 40

OP_STATUS = 0x01
OP_DATA = 0x02
OP_READ_DIR = 0x03
OP_READ_FILE = 0x04
OP_WRITE_FILE = 0x05
OP_WRITE_PART = 0x06
OP_TRUNCATE = 0x07
OP_REMOVE_PATH = 0x08
OP_MAKE_DIR = 0x09
OP_GET_FILE_INFO = 0x0A
OP_GET_DEV_INFO = 0x0B
OP_WRITE_FILE_ATOM = 0x0C
OP_FILE_OPEN = 0x0D
OP_FILE_OPEN_RES = 0x0E
OP_READ = 0x0F
OP_WRITE = 0x10
OP_FILE_SEEK = 0x11
OP_FILE_TELL = 0x12
OP_FILE_TELL_RES = 0x13
OP_FILE_CLOSE = 0x14
OP_FILE_SET_SIZE = 0x15
OP_GET_CON_INFO = 0x16
OP_SET_CON_OPTIONS = 0x17
OP_RENAME_PATH = 0x18
OP_SET_FS_BS = 0x19
OP_SET_SOCKET_BS = 0x1A
OP_FILE_LOCK = 0x1B
OP_MAKE_LINK = 0x1C
OP_SET_FILE_TIME = 0x1E
OP_REMOVE_PATH_AND_CONTENTS = 0x22

MODE_RD_ONLY = 0x01
MODE_RW = 0x02
MODE_WR_ONLY = 0x03
MODE_WR = 0x04
MODE_APPEND = 0x05
MODE_RD_APPEND = 0x06

_WRITE_CHUNK = 1024 * 1024
_MAX_PACKET = 256 * 1024 * 1024


class AfcPacket:
    def __init__(self, operation, header_payload, payload, packet_num):
        self.operation = operation
        self.header_payload = bytes(header_payload)
        self.payload = bytes(payload)
        self.packet_num = packet_num

    def serialize(self):
        header_payload_len = HEADER_LEN + len(self.header_payload)
        entire_len = header_payload_len + len(self.payload)
        return (
            struct.pack("<QQQQQ", AFC_MAGIC, entire_len, header_payload_len,
                        self.packet_num, self.operation)
            + self.header_payload + self.payload
        )


class AfcClient:
    """AFC over a connected socket. One client, one service connection."""

    def __init__(self, sock):
        self.sock = sock
        self.buf = bytearray()
        self.packet_num = 0

    def _read_exact(self, count):
        while len(self.buf) < count:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise BoundaryError("AFC connection closed by peer")
            self.buf += chunk
        out = bytes(self.buf[:count])
        del self.buf[:count]
        return out

    def _send(self, operation, header_payload=b"", payload=b""):
        packet = AfcPacket(operation, header_payload, payload, self.packet_num)
        self.packet_num += 1
        self.sock.sendall(packet.serialize())

    def _recv(self):
        header = self._read_exact(HEADER_LEN)
        magic, entire_len, header_payload_len, _num, operation = struct.unpack("<QQQQQ", header)
        if magic != AFC_MAGIC:
            raise BoundaryError("Invalid AFC magic")
        if entire_len < header_payload_len or header_payload_len < HEADER_LEN:
            raise BoundaryError("Invalid AFC packet length")
        if entire_len > _MAX_PACKET:
            raise BoundaryError("AFC packet too large")
        header_payload = self._read_exact(header_payload_len - HEADER_LEN)
        payload = self._read_exact(entire_len - header_payload_len)
        return AfcPacket(operation, header_payload, payload, _num)

    def _expect_status(self, packet):
        if packet.operation != OP_STATUS:
            raise BoundaryError("AFC reply is not a status packet")
        if len(packet.header_payload) < 8:
            raise BoundaryError("AFC status packet too short")
        code = struct.unpack("<Q", packet.header_payload[:8])[0]
        if code != 0:
            raise BoundaryError("AFC operation failed (status %d)" % code)

    # -- info ----------------------------------------------------------
    def get_device_info(self):
        self._send(OP_GET_DEV_INFO)
        packet = self._recv()
        if packet.operation != OP_DATA:
            raise BoundaryError("AFC device info reply is not data")
        parts = packet.payload.split(b"\x00")
        info = {}
        for i in range(0, len(parts) - 1, 2):
            key = parts[i].decode("utf-8", "replace")
            value = parts[i + 1].decode("utf-8", "replace")
            if key:
                info[key] = value
        return info

    def list_dir(self, path):
        self._send(OP_READ_DIR, path.encode("utf-8"))
        names = []
        while True:
            packet = self._recv()
            if packet.operation == OP_STATUS:
                self._expect_status(packet)
                return names
            if packet.operation != OP_DATA:
                raise BoundaryError("AFC list reply is not data")
            names.extend(
                name.decode("utf-8", "replace")
                for name in packet.payload.split(b"\x00") if name
            )

    def get_file_info(self, path):
        self._send(OP_GET_FILE_INFO, path.encode("utf-8"))
        packet = self._recv()
        if packet.operation != OP_DATA:
            raise BoundaryError("AFC file info reply is not data")
        parts = packet.payload.split(b"\x00")
        info = {}
        for i in range(0, len(parts) - 1, 2):
            key = parts[i].decode("utf-8", "replace")
            value = parts[i + 1].decode("utf-8", "replace")
            if key:
                info[key] = value
        return info

    # -- paths ---------------------------------------------------------
    def mkdir(self, path):
        self._send(OP_MAKE_DIR, path.encode("utf-8"))
        self._expect_status(self._recv())

    def remove(self, path):
        self._send(OP_REMOVE_PATH, path.encode("utf-8"))
        self._expect_status(self._recv())

    def rename(self, old_path, new_path):
        self._send(OP_RENAME_PATH, old_path.encode("utf-8") + b"\x00" + new_path.encode("utf-8"))
        self._expect_status(self._recv())

    # -- files ---------------------------------------------------------
    def open(self, path, mode=MODE_WR_ONLY):
        header_payload = struct.pack("<Q", mode) + path.encode("utf-8")
        self._send(OP_FILE_OPEN, header_payload)
        packet = self._recv()
        if packet.operation != OP_FILE_OPEN_RES or len(packet.header_payload) < 8:
            raise BoundaryError("AFC open reply has no file descriptor")
        return struct.unpack("<Q", packet.header_payload[:8])[0]

    def write(self, fd, data):
        for i in range(0, len(data), _WRITE_CHUNK):
            chunk = data[i:i + _WRITE_CHUNK]
            self._send(OP_WRITE, struct.pack("<Q", fd), chunk)
            self._expect_status(self._recv())

    def read(self, fd, size):
        self._send(OP_READ, struct.pack("<QQ", fd, size))
        packet = self._recv()
        if packet.operation != OP_DATA:
            raise BoundaryError("AFC read reply is not data")
        return packet.payload

    def close(self, fd):
        self._send(OP_FILE_CLOSE, struct.pack("<Q", fd))
        self._expect_status(self._recv())

    def upload(self, local_path, device_path, progress=None):
        """Write a local file to the device. Returns bytes written."""
        with open(local_path, "rb") as handle:
            data = handle.read()
        fd = self.open(device_path, MODE_WR_ONLY)
        try:
            written = 0
            for i in range(0, len(data), _WRITE_CHUNK):
                chunk = data[i:i + _WRITE_CHUNK]
                self._send(OP_WRITE, struct.pack("<Q", fd), chunk)
                self._expect_status(self._recv())
                written += len(chunk)
                if progress is not None:
                    progress(written, len(data))
        finally:
            self.close(fd)
        return len(data)
