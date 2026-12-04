"""Offline wire regression tests. No device, auth, discovery or subprocess."""
import io
import pathlib
import plistlib
import socket
import struct
import sys
import threading
import time
import types
import unittest
from unittest.mock import patch

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / 'ashell-port-installer'))
from device_transport.device import tcp, tls_psk as tls, xpc, services, session


class FakeConn:
    def __init__(self, data=b''):
        self.data = bytearray(data)
        self.writes = []
        self.closed = False
    def read_exact(self, n, timeout=60):
        if n > len(self.data):
            raise EOFError('truncated mock')
        out = bytes(self.data[:n]); del self.data[:n]
        return out
    def write_all(self, data, timeout=60):
        self.writes.append(bytes(data))
    def close(self):
        self.closed = True


def h2(kind, stream, data, flags=0):
    return len(data).to_bytes(3, 'big') + bytes((kind, flags)) + stream.to_bytes(4, 'big') + data


def plist_frame(value):
    body = plistlib.dumps(value)
    return len(body).to_bytes(4, 'big') + body


class Wire(unittest.TestCase):
    def test_tls_cbc_roundtrip_both_suites_and_tamper(self):
        for suite in tls.SUITES:
            n, mac, _ = tls.SUITES[suite]
            m = __import__('hashlib').new(mac).digest_size
            sender = tls.Keys(suite, b'm' * m, b'k' * n)
            receiver = tls.Keys(suite, b'm' * m, b'k' * n)
            record = sender.seal(tls.CT_DATA, b'hello')
            self.assertEqual(receiver.open(tls.CT_DATA, record[5:]), b'hello')
            with self.assertRaises(tls.TlsError):
                receiver.open(tls.CT_DATA, record[5:-1] + bytes([record[-1] ^ 1]))

    def test_tls_record_header_limit_and_version(self):
        for header in (b'\x16\x03\x03\xff\xff', b'\x16\x03\x01\x00\x00'):
            left, right = socket.socketpair()
            try:
                left.setblocking(False); right.sendall(header)
                with self.assertRaises(tls.TlsError):
                    tls._Records(left).read(tls.Deadline(.2))
            finally:
                left.close(); right.close()

    def test_tls_slow_trickle_total_deadline(self):
        left, right = socket.socketpair(); stop = threading.Event()
        def trickle():
            for byte in b'\x16\x03\x03\x00\x05abcde':
                if stop.wait(.025): break
                try: right.send(bytes([byte]))
                except OSError: break
        worker = threading.Thread(target=trickle); worker.start()
        try:
            left.setblocking(False)
            with self.assertRaises((TimeoutError, tls.TlsError)):
                tls._Records(left).read(tls.Deadline(.08))
        finally:
            stop.set(); left.close(); right.close(); worker.join(1)
        self.assertFalse(worker.is_alive())

    def test_tls_handshake_timeout_no_automatic_second_connection(self):
        left, right = socket.socketpair()
        try:
            with self.assertRaises((TimeoutError, tls.TlsError)):
                tls.connect(left, b'p' * 32, timeout=.03)
        finally:
            left.close(); right.close()

    def test_tcp_read_deadline_not_reset_by_trickle(self):
        stack = tcp.Stack(bytes(16), bytes(16), 1500, lambda p: None)
        c = tcp._Conn(stack, 40000, 5000, 1); c.established = True
        conn = tcp.TcpConn(stack, c)
        stop = threading.Event()
        def trickle():
            while not stop.wait(.01):
                with stack.lock:
                    c.incoming += b'x'; c.changed.notify_all()
        t = threading.Thread(target=trickle); t.start()
        try:
            with self.assertRaises(TimeoutError): conn.read_exact(100, timeout=.04)
        finally:
            stop.set(); t.join(1); stack.close()
        self.assertFalse(stack.worker.is_alive())

    def test_tcp_backpressure_allocation_bound(self):
        stack = tcp.Stack(bytes(16), bytes(16), 1500, lambda p: None)
        c = tcp._Conn(stack, 40000, 5000, 1); c.established = True; c.peer_window = 0
        try:
            with self.assertRaises(TimeoutError):
                tcp.TcpConn(stack, c).write_all(b'x' * (tcp.SEND_BUFFER + 1), timeout=.02)
            self.assertLessEqual(len(c.out), tcp.SEND_BUFFER)
        finally: stack.close()

    def test_reassembly_fragmented_multiple_and_bounds(self):
        packet = b'\x60\0\0\0\0\x02\x06\x40' + bytes(32) + b'ab'
        r = tcp.Reassembler()
        self.assertEqual(r.push(packet[:12]), [])
        self.assertEqual(r.push(packet[12:] + packet), [packet, packet])
        with self.assertRaises(tcp.TcpError): r.push(bytes(40))
        with self.assertRaises(tcp.TcpError): tcp.Reassembler().push(bytes(300000))

    def test_xpc_roundtrip_and_collection_bound(self):
        value = {'list': [1, -3, True, None, b'x'], 'nested': {'a': 'b'}}
        self.assertEqual(xpc.decode_payload(xpc.encode_payload(value)), value)
        data = struct.pack('<IIIII', xpc.PAYLOAD_MAGIC, 5, 0xe000, 4, 0xffffffff)
        with self.assertRaises(xpc.XpcError): xpc.decode_payload(data)

    def test_xpc_frame_limit_before_body(self):
        conn = FakeConn((20000).to_bytes(3, 'big') + bytes(6))
        with self.assertRaises(xpc.XpcError): xpc.RemoteXpc(conn)._read_frame()

    def test_xpc_wrapper_limit(self):
        huge = struct.pack('<IIQQ', xpc.WRAPPER_MAGIC, 1, xpc.MAX_MESSAGE + 1, 1)
        with self.assertRaises(xpc.XpcError):
            xpc.RemoteXpc(FakeConn(h2(xpc.DATA, 1, huge))).recv()

    def test_rsd_handshake_real_frames(self):
        value = {'Services': {'com.apple.afc.shim.remote': {'Port': '12345'}}, 'Properties': {'UniqueDeviceID': 'bound'}}
        conn = FakeConn(h2(xpc.SETTINGS, 0, b'') + h2(xpc.DATA, 1, xpc.wrapper(1, value)))
        ports, props = xpc.rsd_handshake(conn, bytes(16))
        self.assertEqual(ports, {'com.apple.afc.shim.remote': 12345})
        self.assertEqual(props['UniqueDeviceID'], 'bound')
        self.assertEqual(conn.writes[0], xpc.PREFACE)

    def test_service_checkin_and_size_limit(self):
        conn = FakeConn(plist_frame({'Request': 'RSDCheckin'}) + plist_frame({'Request': 'StartService'}))
        owner = types.SimpleNamespace(operation_timeout=1, connect=lambda names, timeout: conn)
        service = services.ServiceConn.open(owner, services.AFC)
        self.assertIn(b'RSDCheckin', conn.writes[0])
        conn.data = bytearray((65537).to_bytes(4, 'big'))
        with self.assertRaises(services.ServiceError): service.recv(max_size=65536)

    def test_afc_typed_error_and_packet_binding(self):
        for packet, exc in ((0, services.AfcError), (5, services.ServiceError)):
            body = (16).to_bytes(8, 'little')
            conn = FakeConn(services.AFC_MAGIC + struct.pack('<QQQQ',48,48,packet,services.OP_STATUS) + body)
            afc = services.Afc(services.ServiceConn(conn))
            with self.assertRaises(exc) as got: afc.mkdir('/PublicStaging')
            if packet == 0: self.assertEqual(got.exception.code,16)

    def test_afc_malformed_empty_status_not_success(self):
        conn = FakeConn(services.AFC_MAGIC + struct.pack('<QQQQ',40,40,0,services.OP_STATUS))
        with self.assertRaises(services.ServiceError): services.Afc(services.ServiceConn(conn)).mkdir('/x')

    def test_afc_upload_acknowledged_progress(self):
        afc = services.Afc(services.ServiceConn(FakeConn()))
        operations=[]; progress=[]
        def op(kind, payload, data=b''):
            operations.append((kind, len(data)))
            return (1).to_bytes(8,'little') if kind == services.OP_OPEN else b''
        afc._op = op
        afc.write_file('/PublicStaging/x', io.BytesIO(b'a'*1100000),1100000,lambda a,b:progress.append(a))
        self.assertEqual(progress,[1048576,1100000])
        self.assertEqual(operations[-1][0],services.OP_CLOSE)

    def test_session_binds_authenticated_identity_not_rsd_claim(self):
        conn = FakeConn()
        tunnel = types.SimpleNamespace(rsd_port=1,stack=types.SimpleNamespace(connect=lambda *a,**k:conn),close=lambda:None)
        record = types.SimpleNamespace(peer=types.SimpleNamespace(udid='bound'))
        with patch.object(session,'Tunnel',return_value=tunnel), patch.object(xpc,'rsd_handshake',return_value=({}, {'UniqueDeviceID':'other'})):
            with self.assertRaises(session.OpenError): session.Session(record,('localhost',12345))
        self.assertTrue(conn.closed)

    def test_no_uninstall_api(self):
        self.assertFalse(hasattr(services,'uninstall'))



# Loopback TLS/CDTunnel/IPv6/TCP/HTTP2/RemoteXPC integration. Pair verification
# is mocked here and tested separately by the support-module owner.
class Loopback(unittest.TestCase):
    def test_complete_stack_session_and_worker_teardown(self):
        import hashlib
        listener = socket.socket(); listener.bind(('127.0.0.1',0)); listener.listen(1)
        port = listener.getsockname()[1]
        psk = b'p' * 32
        stopped = threading.Event(); errors=[]
        def peer():
            sock = None
            try:
                sock,_ = listener.accept(); sock.setblocking(False)
                records = tls._Records(sock); budget = tls.Deadline(3)
                kind, hello = records.read(budget)
                self.assertEqual(kind,tls.CT_HANDSHAKE)
                cr = hello[6:38]; sr = b's' * 32
                suite = 0x00af; keylen=32; m=48
                sh = tls.handshake_msg(2,tls.VERSION+sr+b'\0'+suite.to_bytes(2,'big')+b'\0')
                done=tls.handshake_msg(14,b'')
                tls._send_all(sock,tls.record(tls.CT_HANDSHAKE,sh+done),budget)
                kind, exchange=records.read(budget)
                self.assertEqual(kind,tls.CT_HANDSHAKE)
                self.assertEqual(records.read(budget),(tls.CT_CCS,b'\x01'))
                prf=lambda secret,label,seed,n:tls._p_hash('sha384',secret,label+seed,n)
                master=prf(tls.psk_premaster(psk),b'master secret',cr+sr,48)
                block=prf(master,b'key expansion',sr+cr,2*m+2*keylen)
                client=tls.Keys(suite,block[:m],block[2*m:2*m+keylen])
                server=tls.Keys(suite,block[m:2*m],block[2*m+keylen:])
                kind, sealed=records.read(budget); finished=client.open(kind,sealed)
                transcript=hello+sh+done+exchange
                self.assertEqual(finished,tls.handshake_msg(20,prf(master,b'client finished',hashlib.sha384(transcript).digest(),12)))
                reply=tls.handshake_msg(20,prf(master,b'server finished',hashlib.sha384(transcript+finished).digest(),12))
                tls._send_all(sock,tls.record(tls.CT_CCS,b'\x01')+server.seal(tls.CT_HANDSHAKE,reply),budget)
                reader=tls.TlsReader(records,client); writer=tls.TlsWriter(sock,server)
                request=reader.read(timeout=2); self.assertEqual(request[:8],b'CDTunnel')
                import json
                response=json.dumps({'clientParameters':{'address':'fd00::2','mtu':1500},'serverAddress':'fd00::1','serverRSDPort':5000}).encode()
                writer.write(b'CDTunnel'+len(response).to_bytes(2,'big')+response,timeout=2)
                assembler=tcp.Reassembler(); seq=100; answered=False
                def packet(original,flags,ack,payload=b''):
                    nonlocal seq
                    src,dst=struct.unpack_from('>HH',original,40)
                    segment=bytearray(struct.pack('>HHIIBBHHH',dst,src,seq,ack,5<<4,flags,65535,0,0)+payload)
                    local,remote=original[24:40],original[8:24]
                    pseudo=local+remote+struct.pack('>II',len(segment),6)
                    struct.pack_into('>H',segment,16,tcp.checksum(pseudo+segment))
                    writer.write(struct.pack('>IHBB',0x60000000,len(segment),6,64)+local+remote+segment,timeout=2)
                    seq=(seq+len(payload)+(1 if flags & tcp.SYN else 0)) & 0xffffffff
                while not stopped.is_set():
                    for incoming in assembler.push(reader.read(timeout=2)):
                        flags=incoming[53]; client_seq=struct.unpack_from('>I',incoming,44)[0]
                        offset=(incoming[52]>>4)*4; body=incoming[40+offset:]
                        if flags & tcp.SYN:
                            packet(incoming,tcp.SYN|tcp.ACK,client_seq+1)
                        elif body:
                            if not answered and b'Handshake' in body:
                                answer={'Services':{'com.apple.afc.shim.remote':{'Port':'12345'}},'Properties':{'UniqueDeviceID':'bound'}}
                                packet(incoming,tcp.ACK|tcp.PSH,client_seq+len(body),h2(xpc.DATA,1,xpc.wrapper(1,answer)))
                                answered=True
                            else:
                                packet(incoming,tcp.ACK,client_seq+len(body))
            except (tls.TlsError, OSError, TimeoutError):
                if not stopped.is_set(): errors.append(sys.exc_info()[1])
            except BaseException as error: errors.append(error)
            finally:
                if sock: sock.close()
        worker=threading.Thread(target=peer); worker.start()
        control=types.SimpleNamespace(psk=psk,create_tcp_listener=lambda timeout:port,close=lambda:None)
        record=types.SimpleNamespace(peer=types.SimpleNamespace(udid='bound'))
        owned=[]
        try:
            with patch.object(session.rppairing.Control,'open',return_value=control) as opened:
                with session.Session(record,('127.0.0.1',12345),timeout=2) as live:
                    self.assertEqual(live.udid,'bound')
                    self.assertEqual(live.port(services.AFC),12345)
                    owned=[live.tunnel.stack.worker]+live.tunnel.workers
                    stopped.set()
                self.assertEqual(opened.call_count,1)
        finally:
            stopped.set(); listener.close(); worker.join(3)
        self.assertFalse(worker.is_alive())
        self.assertTrue(all(not t.is_alive() for t in owned))
        self.assertEqual(errors,[])

class IdleRecords(unittest.TestCase):
    def test_idle_over_120_seconds_then_success_fake_clock(self):
        clock = [0.0]
        suite = 0x00af
        sender = tls.Keys(suite, b'm' * 48, b'k' * 32)
        receiver = tls.Keys(suite, b'm' * 48, b'k' * 32)
        packet = b'\x60\0\0\0\0\x02\x06\x40' + bytes(32) + b'ab'
        encrypted = bytearray(sender.seal(tls.CT_DATA, packet))
        cancel = threading.Event()
        class Sock:
            def recv(self, n):
                out = bytes(encrypted[:n]); del encrypted[:n]
                return out
        sock = Sock()
        def ready(read, write, error, timeout):
            clock[0] += timeout
            return (read if clock[0] > 300 else [], [], [])
        delivered = []
        def deliver(packet):
            delivered.append(packet)
            cancel.set()
        tunnel = object.__new__(session.Tunnel)
        tunnel.stop = cancel
        tunnel.stack = types.SimpleNamespace(deliver=deliver)
        with patch.object(tls.time, 'monotonic', side_effect=lambda: clock[0]), patch.object(tls.select, 'select', side_effect=ready):
            tunnel._read(tls.TlsReader(tls._Records(sock), receiver), b'')
        self.assertEqual(delivered, [packet])
        self.assertGreater(clock[0], 300)
        self.assertEqual(encrypted, bytearray())

    def test_partial_record_total_budget_starts_first_byte_fake_clock(self):
        # Header trickles for 60s, body never arrives. It must still expire
        # 120s after first byte, not 120s after completion of the header.
        clock = [0.0]; encrypted = bytearray(tls.record(tls.CT_DATA, b'not delivered'))
        calls = [0]
        class Sock:
            def recv(self, n):
                calls[0] += 1
                out = bytes(encrypted[:1]); del encrypted[:1]
                return out
        def ready(read, write, error, timeout):
            if calls[0] == 0:
                clock[0] = 500.0
                return read, [], []
            clock[0] += timeout
            if calls[0] < 5 and clock[0] >= 500 + 15 * calls[0]:
                return read, [], []
            return [], [], []
        with patch.object(tls.time, 'monotonic', side_effect=lambda: clock[0]), patch.object(tls.select, 'select', side_effect=ready):
            with self.assertRaises(tls.TlsError) as stopped:
                tls._Records(Sock()).read_idle(threading.Event(), record_timeout=120)
        self.assertIsInstance(stopped.exception.__cause__, TimeoutError)
        self.assertEqual(calls[0], 5)
        self.assertAlmostEqual(clock[0], 620, places=5)

    def test_cancel_idle_and_partial_record_socketpair(self):
        for partial in (b'', b'\x17'):
            with self.subTest(partial=partial):
                left, right = socket.socketpair()
                left.setblocking(False)
                cancel = threading.Event(); entered = threading.Event(); consumed = threading.Event(); errors = []
                class ObservedSocket:
                    def fileno(self): return left.fileno()
                    def recv(self, n):
                        block = left.recv(n)
                        consumed.set()
                        return block
                def read():
                    entered.set()
                    try:
                        tls._Records(ObservedSocket()).read_idle(cancel, record_timeout=120)
                    except BaseException as error:
                        errors.append(error)
                if partial: right.sendall(partial)
                worker = threading.Thread(target=read)
                try:
                    worker.start(); self.assertTrue(entered.wait(1))
                    if partial: self.assertTrue(consumed.wait(1))
                    cancel.set(); worker.join(1)
                    self.assertFalse(worker.is_alive())
                    self.assertEqual(len(errors), 1)
                    self.assertIsInstance(errors[0], tls.TlsError)
                    self.assertIn('cancel', str(errors[0]))
                    self.assertEqual(left.gettimeout(), 0)
                finally:
                    cancel.set(); left.close(); right.close(); worker.join(1)

    def test_explicit_reader_remains_finite_even_at_record_boundary(self):
        left, right = socket.socketpair()
        left.setblocking(False)
        try:
            reader = tls.TlsReader(tls._Records(left), None)
            with self.assertRaises(tls.TlsError) as stopped:
                reader.read(timeout=.02)
            self.assertIsInstance(stopped.exception.__cause__, TimeoutError)
        finally:
            left.close(); right.close()

    def test_tunnel_background_uses_idle_mode_only(self):
        stop = threading.Event(); calls = []
        packet = b'\x60\0\0\0\0\x02\x06\x40' + bytes(32) + b'ab'
        class Reader:
            def read_idle(self, cancel, record_timeout):
                calls.append((cancel, record_timeout))
                stop.set()
                return packet
            def read(self, *args, **kwargs):
                raise AssertionError('finite operation reader used for idle tunnel')
        delivered = []
        tunnel = object.__new__(session.Tunnel)
        tunnel.stop = stop
        tunnel.stack = types.SimpleNamespace(deliver=delivered.append)
        tunnel._read(Reader(), b'')
        self.assertEqual(calls, [(stop,120)])
        self.assertEqual(delivered, [packet])


if __name__ == '__main__': unittest.main()
