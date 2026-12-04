"""Pinned BariStore CDTunnel stack adapted for explicit one-shot sessions.

No route discovery, filesystem state, shell commands or automatic reconnect.
"""
import json
import queue
import socket
import threading
import uuid

from . import rppairing, tls_psk, xpc
from .tcp import Reassembler, Stack
from .tls_psk import Deadline


class OpenError(Exception):
    pass


class NotPaired(OpenError):
    pass


class Tunnel:
    def __init__(self, record, where, timeout=60):
        deadline = Deadline(timeout)
        self.closed = False
        self.control = self.sock = self.stack = None
        self.workers = []
        self.stop = threading.Event()
        self.outgoing = queue.Queue(maxsize=256)
        host, port = where
        try:
            self.control = rppairing.Control.open(host, port, record, timeout=deadline.remaining())
            listener = self.control.create_tcp_listener(timeout=deadline.remaining())
            self.sock = socket.create_connection((host, listener), timeout=deadline.remaining())
            self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            reader, writer = tls_psk.connect(self.sock, self.control.psk, timeout=deadline.remaining())
            request = json.dumps({'mtu': 16000, 'type': 'clientHandshakeRequest'}, separators=(',', ':')).encode()
            writer.write(b'CDTunnel' + len(request).to_bytes(2, 'big') + request, deadline=deadline)
            got = bytearray()
            while True:
                got += reader.read(deadline=deadline)
                if len(got) > 128 * 1024:
                    raise OpenError('CDTunnel handshake exceeds bound')
                if len(got) >= 10:
                    if got[:8] != b'CDTunnel':
                        raise OpenError('invalid CDTunnel magic')
                    n = int.from_bytes(got[8:10], 'big')
                    if not 0 < n <= 32768:
                        raise OpenError('invalid CDTunnel length')
                    if len(got) >= n + 10:
                        info = json.loads(got[10:10+n])
                        rest = bytes(got[10+n:])
                        break
            if not isinstance(info, dict):
                raise OpenError('invalid CDTunnel response')
            params = info.get('clientParameters')
            if not isinstance(params, dict):
                raise OpenError('missing CDTunnel parameters')
            local = socket.inet_pton(socket.AF_INET6, params['address'].split('/')[0])
            remote = socket.inet_pton(socket.AF_INET6, info['serverAddress'].split('/')[0])
            self.rsd_port = int(info['serverRSDPort'])
            mtu = int(params.get('mtu', 1280))
            if not 0 < self.rsd_port < 65536 or not 1280 <= mtu <= 65535:
                raise OpenError('invalid CDTunnel parameters')
            self.stack = Stack(local, remote, mtu, self._enqueue)
            self.workers = [threading.Thread(target=self._read, args=(reader, rest), daemon=True, name='mirsa-tunnel-in'),
                            threading.Thread(target=self._write, args=(writer,), daemon=True, name='mirsa-tunnel-out')]
            for worker in self.workers:
                worker.start()
        except rppairing.NotPaired:
            self.close()
            raise NotPaired("device no longer accepts pairing; re-pair required") from None
        except BaseException:
            self.close()
            raise

    def _enqueue(self, packet):
        if self.stop.is_set():
            raise OpenError('tunnel closed')
        try:
            self.outgoing.put_nowait(packet)
        except queue.Full:
            self.stop.set()
            raise OpenError('tunnel send queue exceeded')

    def _read(self, reader, rest):
        assembler = Reassembler()
        try:
            for packet in assembler.push(rest):
                self.stack.deliver(packet)
            while not self.stop.is_set():
                for packet in assembler.push(reader.read_idle(self.stop, record_timeout=120)):
                    self.stack.deliver(packet)
        except Exception:
            self._abort()

    def _write(self, writer):
        try:
            while not self.stop.is_set():
                try:
                    first = self.outgoing.get(timeout=0.25)
                except queue.Empty:
                    continue
                batch, size = [first], len(first)
                while size < 128 * 1024:
                    try:
                        packet = self.outgoing.get_nowait()
                    except queue.Empty:
                        break
                    batch.append(packet)
                    size += len(packet)
                writer.write(b''.join(batch), timeout=120)
        except Exception:
            self._abort()

    def _abort(self):
        self.stop.set()
        if self.sock is not None:
            try:
                self.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        if self.stack is not None:
            self.stack.link_down('tunnel closed')

    def close(self):
        if self.closed:
            return
        self.closed = True
        self._abort()
        for resource in (self.sock, self.control):
            if resource is not None:
                resource.close()
        if self.stack is not None:
            self.stack.close()
        for worker in self.workers:
            if worker.ident is not None and worker is not threading.current_thread():
                worker.join(timeout=1)
        while True:
            try:
                self.outgoing.get_nowait()
            except queue.Empty:
                break


class Session:
    def __init__(self, record, where=None, timeout=60, operation_timeout=120, host_uuid=None, *, host=None, port=None):
        deadline = Deadline(timeout)
        Deadline(operation_timeout)
        self.operation_timeout = operation_timeout
        self.tunnel = None
        peer_udid = getattr(getattr(record, 'peer', None), 'udid', None)
        if not isinstance(peer_udid, str) or not peer_udid:
            raise OpenError('pairing record requires authenticated device identity')
        if where is None:
            where = (host, port)
        if (not isinstance(where, (tuple, list)) or len(where) != 2
                or not isinstance(where[0], str) or not where[0]
                or not isinstance(where[1], int) or not 0 < where[1] < 65536):
            raise OpenError('explicit endpoint host and port required')
        identity = host_uuid if host_uuid is not None else uuid.uuid4().bytes
        if isinstance(identity, uuid.UUID):
            identity = identity.bytes
        if not isinstance(identity, bytes) or len(identity) != 16:
            raise OpenError('host UUID must be 16 bytes')
        self.host_uuid = identity
        try:
            self.tunnel = Tunnel(record, where, timeout=deadline.remaining())
            rsd = self.tunnel.stack.connect(self.tunnel.rsd_port, timeout=deadline.remaining())
            try:
                self.services, self.properties = xpc.rsd_handshake(rsd, identity, timeout=deadline.remaining())
            finally:
                rsd.close()
            claimed = self.properties.get('UniqueDeviceID')
            if claimed is not None and claimed != peer_udid:
                raise OpenError('RSD device identity differs from authenticated pairing')
            self.udid = peer_udid
        except BaseException:
            self.close()
            raise

    @classmethod
    def open(cls, record, where=None, **kwargs):
        return cls(record, where, **kwargs)

    def close(self):
        if self.tunnel is not None:
            self.tunnel.close()

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()

    def port(self, names):
        for name in names:
            if name in self.services:
                return self.services[name]
        raise OpenError('requested service unavailable')

    def connect(self, names, timeout=None):
        return self.tunnel.stack.connect(self.port(names), timeout=timeout or self.operation_timeout)
