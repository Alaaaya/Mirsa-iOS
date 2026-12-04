"""Lockdown-style services reached through RSD ("*.shim.remote"): u32 BE
length + XML plist, opened with the RSDCheckin exchange. On top: AFC,
AFC streaming and installation_proxy only. No uninstall capability."""

import os
import plistlib
import struct
import uuid

from .tls_psk import Deadline

AFC = ("com.apple.afc.shim.remote",)
INSTALL = ("com.apple.mobile.installation_proxy.shim.remote",)


class ServiceError(Exception):
    pass


class AfcError(ServiceError):
    def __init__(self, code, operation):
        self.code, self.operation = code, operation
        super().__init__("AFC error %d (operation 0x%X)" % (code, operation))


class ServiceConn:
    def __init__(self, conn, timeout=120):
        self.conn = conn
        self.timeout = timeout

    @classmethod
    def open(cls, session, names, timeout=None):
        deadline = Deadline(timeout if timeout is not None else getattr(session, "operation_timeout", 120))
        s = cls(session.connect(names, timeout=deadline.remaining()), timeout=getattr(session, "operation_timeout", 120))
        try:
            s.send({"Label": "Mirsa", "ProtocolVersion": "2", "Request": "RSDCheckin"}, timeout=deadline.remaining())
            first = s.recv(timeout=deadline.remaining(), max_size=65536)
            if first.get("Request") != "RSDCheckin":
                raise ServiceError("unexpected RSDCheckin answer: %r" % first)
            second = s.recv(timeout=deadline.remaining(), max_size=65536)
            if "Error" in second:
                raise ServiceError("the device refused %s: %r" % (names[0], second["Error"]))
            if second.get("Request") != "StartService":
                raise ServiceError("unexpected StartService answer: %r" % second)
        except BaseException:
            s.close()
            raise
        return s

    def close(self):
        self.conn.close()

    def send(self, value, timeout=None):
        body = plistlib.dumps(value, fmt=plistlib.FMT_XML)
        if len(body) > 16 << 20:
            raise ServiceError("outbound plist exceeds bound")
        self.conn.write_all(struct.pack(">I", len(body)) + body, timeout=timeout or self.timeout)

    def recv(self, timeout=60, max_size=16 << 20):
        if not isinstance(max_size, int) or not 0 < max_size <= 16 << 20:
            raise ValueError("invalid plist size limit")
        deadline = Deadline(timeout)
        n = struct.unpack(">I", self.conn.read_exact(4, deadline.remaining()))[0]
        if n == 0 or n > max_size:
            raise ServiceError("bad plist length %d" % n)
        try:
            d = plistlib.loads(self.conn.read_exact(n, deadline.remaining()))
        except plistlib.InvalidFileException as e:
            raise ServiceError(str(e)) from e
        if not isinstance(d, dict):
            raise ServiceError("service answered with a non-dictionary")
        return d

    def request(self, value, timeout=None, max_size=16 << 20):
        deadline = Deadline(timeout or self.timeout)
        self.send(value, timeout=deadline.remaining())
        return self.recv(timeout=deadline.remaining(), max_size=max_size)


# --- AFC -----------------------------------------------------------------------

AFC_MAGIC = b"CFA6LPAA"
OP_STATUS, OP_DATA, OP_REMOVE, OP_MKDIR = 0x01, 0x02, 0x08, 0x09
OP_OPEN, OP_OPEN_RESULT, OP_READ, OP_WRITE, OP_CLOSE = 0x0D, 0x0E, 0x0F, 0x10, 0x14
READ, WRITE_TRUNCATE = 1, 3


class Afc:
    def __init__(self, service):
        self.s, self.packet = service, 0
        self.deadline = None

    @classmethod
    def open(cls, session, timeout=None):
        return cls(ServiceConn.open(session, AFC, timeout=timeout))

    def close(self):
        self.s.close()

    def _op(self, op, header_payload, data=b"", timeout=None):
        deadline = self.deadline or Deadline(timeout if timeout is not None else getattr(self.s, "timeout", 120))
        this = 40 + len(header_payload)
        if this + len(data) > 2 << 20:
            raise ServiceError("outbound AFC frame exceeds bound")
        self.s.conn.write_all(AFC_MAGIC + struct.pack("<QQQQ", this + len(data), this, self.packet, op)
                              + header_payload + data, timeout=deadline.remaining())
        self.packet += 1
        head = self.s.conn.read_exact(40, timeout=deadline.remaining())
        if head[:8] != AFC_MAGIC:
            raise ServiceError("bad AFC reply")
        entire, this_len, packet, rop = struct.unpack_from("<QQQQ", head, 8)
        if packet != self.packet - 1 or not 40 <= this_len <= entire or not 40 <= entire <= 2 << 20:
            raise ServiceError("bad AFC length %d" % entire)
        body = self.s.conn.read_exact(entire - 40, timeout=deadline.remaining()) if entire > 40 else b""
        if rop == OP_STATUS:
            if len(body) != 8:
                raise ServiceError("malformed AFC status")
            code = struct.unpack_from("<Q", body)[0]
            if code:
                raise AfcError(code, op)
            return b""
        if rop in (OP_DATA, OP_OPEN_RESULT):
            return body
        raise ServiceError("unexpected AFC reply 0x%X" % rop)

    @staticmethod
    def _path(p):
        if not isinstance(p, str) or "\0" in p or len(p.encode()) > 4096:
            raise ServiceError("invalid AFC path")
        return p.encode() + b"\0"

    def mkdir(self, path, timeout=None):
        self._op(OP_MKDIR, self._path(path), timeout=timeout)

    def remove(self, path, timeout=None):
        self._op(OP_REMOVE, self._path(path), timeout=timeout)

    def _fopen(self, path, mode):
        body = self._op(OP_OPEN, struct.pack("<Q", mode) + self._path(path))
        if len(body) < 8:
            raise ServiceError("AFC open without handle")
        return struct.unpack_from("<Q", body)[0]

    def _fclose(self, handle):
        self._op(OP_CLOSE, struct.pack("<Q", handle))

    def write_file(self, path, f, total, progress=lambda done, total: None, timeout=600):
        """Writes `total` bytes from the file object `f` to `path`, 1 MiB per
        write, as libimobiledevice's afcclient and idevice use (each write is
        a round trip to the device)."""
        self.deadline = Deadline(timeout)
        if not isinstance(total, int) or not 0 <= total <= 8 << 30:
            raise ServiceError("invalid upload size")
        handle = self._fopen(path, WRITE_TRUNCATE)
        sent = 0
        try:
            while sent < total:
                chunk = f.read(min(1 << 20, total - sent))
                if not chunk:
                    raise ServiceError("IPA file truncated during upload")
                self._op(OP_WRITE, struct.pack("<Q", handle), chunk)
                sent += len(chunk)
                progress(sent, total)
        except BaseException:
            try:
                self._fclose(handle)
            except Exception:
                pass
            raise
        self._fclose(handle)
        self.deadline = None

    def read_file(self, path, limit, timeout=120):
        self.deadline = Deadline(timeout)
        if not isinstance(limit, int) or not 0 <= limit <= 16 << 20:
            raise ServiceError("invalid AFC read limit")
        handle = self._fopen(path, READ)
        out = bytearray()
        try:
            while len(out) < limit:
                block = self._op(OP_READ, struct.pack("<QQ", handle, min(256 * 1024, limit - len(out))))
                if not block:
                    break
                if len(out) + len(block) > limit:
                    raise ServiceError("AFC file exceeds read bound")
                out += block
        finally:
            try:
                self._fclose(handle)
            except Exception:
                pass
        self.deadline = None
        return bytes(out)


# --- installation_proxy -----------------------------------------------------------

def install(session, ipa, progress, timeout=900):
    """Uploads the IPA at `ipa` (read from the file a piece at a time) to
    /PublicStaging and installs it as a developer package."""
    deadline = Deadline(timeout)
    remote = "/PublicStaging/mirsa-%s.ipa" % uuid.uuid4().hex[:12]
    size = os.path.getsize(ipa)
    afc = Afc.open(session, timeout=deadline.remaining())
    try:
        try:
            afc.mkdir("/PublicStaging", timeout=deadline.remaining())
        except AfcError as e:
            if e.code != 16:
                raise
        with open(ipa, "rb") as f:
            afc.write_file(remote, f, size, lambda done, total: progress("Uploading", done * 100 // max(total, 1)), timeout=deadline.remaining())
    finally:
        afc.close()
    try:
        s = ServiceConn.open(session, INSTALL, timeout=deadline.remaining())
        try:
            s.send({"Command": "Install", "ClientOptions": {"PackageType": "Developer"}, "PackagePath": remote}, timeout=deadline.remaining())
            while True:
                reply = s.recv(timeout=deadline.remaining(), max_size=65536)
                if "Error" in reply:
                    raise ServiceError("install failed: %s %s" % (reply.get("Error") or "error",
                                                                   reply.get("ErrorDescription") or ""))
                status = reply.get("Status") or ""
                if status == "Complete":
                    return
                pct = reply.get("PercentComplete")
                progress(status, pct if isinstance(pct, int) else 0)
        finally:
            s.close()
    finally:
        try:
            afc = Afc.open(session, timeout=deadline.remaining())
            try:
                afc.remove(remote, timeout=deadline.remaining())
            finally:
                afc.close()
        except Exception:
            pass
