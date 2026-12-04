"""Offline auth tests, mock Device derived from pinned MIT BariStore tests."""
import base64,json,os,socket,sys,tempfile,threading,time,unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'ashell-port-installer'))
from device_transport import crypto,srp,PairingRecord
from device_transport.pairing import opack,tlv8,identity,host
from device_transport.device.rppairing import Control,VerifyError
from device_transport.bounded import Deadline,DeadlineSocket

def ed25519_verify(public, signature, message):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    try:
        Ed25519PublicKey.from_public_bytes(public).verify(signature, message)
        return True
    except Exception:
        return False


class Device:
    def __init__(self, host, port, timeout=20):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.seq = 0

    def send(self, value):
        body = json.dumps({"message": {"plain": {"_0": value}}, "originatedBy": "host", "sequenceNumber": self.seq},
                          separators=(",", ":")).encode()
        self.seq += 1
        self.sock.sendall(b"RPPairing" + len(body).to_bytes(2, "big") + body)

    def recv(self):
        def exact(n):
            buf = b""
            while len(buf) < n:
                chunk = self.sock.recv(n - len(buf))
                if not chunk:
                    raise EOFError("host closed")
                buf += chunk
            return buf
        assert exact(9) == b"RPPairing"
        return json.loads(exact(int.from_bytes(exact(2), "big")))["message"]["plain"]["_0"]

    def send_tlv(self, entries):
        self.send({"event": {"_0": {"pairingData": {"_0": {
            "data": base64.b64encode(tlv8.encode(entries)).decode(), "startNewSession": True,
            "kind": "setupManualPairing"}}}}})

    def recv_tlv(self):
        return tlv8.decode(base64.b64decode(self.recv()["event"]["_0"]["pairingData"]["_0"]["data"]))

    def handshake(self):
        self.send({"request": {"_0": {"handshake": {"_0": {
            "wireProtocolVersion": 26, "hostOptions": {"attemptPairVerify": False}}}}}})
        return self.recv()["response"]["_1"]["handshake"]["_0"]

    def start(self):
        info = self.handshake()
        self.send_tlv([(tlv8.STATE, b"\x01"), (0, b"\x00")])
        return info

    def finish(self, code):
        """From M2 on. Returns the host's M6 as a dict, or raises."""
        m2 = self.recv_tlv()
        salt, big_b = m2[tlv8.SALT], m2[tlv8.PUBLIC_KEY]
        x = srp.x_with_user(srp.PAIR_SETUP, salt, b"Pair-Setup", code.encode())
        client = srp.Client(srp.PAIR_SETUP)
        session = client.process(b"Pair-Setup", salt, big_b, x)
        self.send_tlv([(tlv8.STATE, b"\x03"), (tlv8.PUBLIC_KEY, client.public()), (tlv8.PROOF, session.client_proof)])
        m4 = self.recv_tlv()
        if tlv8.ERROR in m4:
            return {"error": m4[tlv8.ERROR]}
        assert srp.same(m4[tlv8.PROOF], session.server_proof), "host's proof does not verify"
        key = crypto.hkdf_sha512(session.key, b"Pair-Setup-Encrypt-Salt", b"Pair-Setup-Encrypt-Info")
        seed = os.urandom(32)
        device_x = crypto.hkdf_sha512(session.key, b"Pair-Setup-Controller-Sign-Salt",
                                      b"Pair-Setup-Controller-Sign-Info")
        ident = b"11111111-2222-3333-4444-555555555555"
        public = crypto.ed25519_public(seed)
        info = opack.encode({"altIRK": bytes(range(16)), "name": "Test device", "model": "iPhone17,1",
                             "accountID": ident.decode(), "remotepairing_udid": "00008140-TEST"})
        plain = tlv8.encode([(tlv8.IDENTIFIER, ident), (tlv8.PUBLIC_KEY, public),
                             (tlv8.SIGNATURE, crypto.ed25519_sign(seed, device_x + ident + public)),
                             (tlv8.INFO, info)])
        self.send_tlv([(tlv8.STATE, b"\x05"),
                       (tlv8.ENCRYPTED_DATA, crypto.chacha_seal(key, b"\0\0\0\0PS-Msg05", plain))])
        m6 = self.recv_tlv()
        opened = tlv8.decode(crypto.chacha_open(key, b"\0\0\0\0PS-Msg06", m6[tlv8.ENCRYPTED_DATA]))
        accessory_x = crypto.hkdf_sha512(session.key, b"Pair-Setup-Accessory-Sign-Salt",
                                         b"Pair-Setup-Accessory-Sign-Info")
        signed = accessory_x + opened[tlv8.IDENTIFIER] + opened[tlv8.PUBLIC_KEY]
        assert ed25519_verify(opened[tlv8.PUBLIC_KEY], opened[tlv8.SIGNATURE], signed), "host's M6 signature"
        return {"identifier": opened[tlv8.IDENTIFIER].decode(), "public_key": opened[tlv8.PUBLIC_KEY],
                "info": opack.decode(opened[tlv8.INFO])}

    def close(self):
        self.sock.close()



class Auth(unittest.TestCase):
    def record(self):
        self.seed=os.urandom(32)
        return PairingRecord(identity.HostIdentity.generate(),identity.Peer(udid='synthetic',identifier='paired-peer',public_key=crypto.ed25519_public(self.seed)))
    def verify(self,mutation=None):
        record=self.record()
        class Mock(Control):
            def __init__(slf): super().__init__(None);slf.step=0
            def _pairing_data(slf,data,new):
                tl=tlv8.decode(data)
                if new: slf.hostpub=tl[tlv8.PUBLIC_KEY]
            def _recv_pairing_data(slf):
                slf.step+=1
                if slf.step==2:return {tlv8.STATE:b'\x03' if mutation=='m4' else b'\x04'}
                private,device=crypto.x25519_pair()
                shared=crypto.x25519_shared(private,slf.hostpub)
                key=crypto.hkdf_sha512(shared,b'Pair-Verify-Encrypt-Salt',b'Pair-Verify-Encrypt-Info')
                ident=b'wrong-peer' if mutation=='id' else record.peer.identifier.encode()
                sig=crypto.ed25519_sign(self.seed,device+ident+slf.hostpub)
                if mutation=='sig':sig=bytes(64)
                plain=tlv8.encode([(tlv8.IDENTIFIER,ident),(tlv8.SIGNATURE,sig)])
                sealed=crypto.chacha_seal(key,b'\0\0\0\0PV-Msg02',plain)
                if mutation=='tag':sealed=sealed[:-1]+bytes([sealed[-1]^1])
                value={tlv8.STATE:b'\x01' if mutation=='m2' else b'\x02',tlv8.PUBLIC_KEY:device,tlv8.ENCRYPTED_DATA:sealed}
                if mutation=='missing':value.pop(tlv8.ENCRYPTED_DATA)
                return value
        c=Mock();c._verify(record);return c
    def test_valid_peer(self):self.assertEqual(len(self.verify().client),32)
    def test_m2_m4_identity_signature_tag_missing(self):
        for mutation in ['m2','m4','id','sig','tag','missing']:
            with self.subTest(mutation=mutation),self.assertRaises(VerifyError):self.verify(mutation)
    def test_missing_peer_fails_before_network(self):
        record=self.record();record.peer.public_key=b''
        with patch('socket.create_connection') as connect,self.assertRaisesRegex(ValueError,'re-pair'):
            Control.open('127.0.0.1',1,record)
        connect.assert_not_called()
    def test_record_private_and_no_symlink(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'pair';p.write_bytes(self.record().to_xml());p.chmod(0o600)
            self.assertTrue(PairingRecord.load(p).peer.identifier)
            p.chmod(0o644)
            with self.assertRaises(ValueError):PairingRecord.load(p)
            p.chmod(0o600);q=Path(d)/'link';q.symlink_to(p)
            with self.assertRaises(ValueError):PairingRecord.load(q)
    def test_deadline_total_not_renewed(self):
        a,b=socket.socketpair()
        try:
            bounded=DeadlineSocket(a,Deadline(.02));time.sleep(.03)
            with self.assertRaises(TimeoutError):bounded.recv(1)
        finally:a.close();b.close()
    def test_srp_setup_authenticates_peer(self):
        a,b=socket.socketpair();a.settimeout(3);b.settimeout(3)
        device=Device.__new__(Device);device.sock=b;device.seq=0
        result=[]
        def server():
            try:result.append(host.PairableHost(a,identity.HostIdentity.generate(),'Mirsa').accept(lambda:'123456'))
            except Exception as exc:result.append(exc)
        worker=threading.Thread(target=server);worker.start()
        try:
            device.start();device.finish('123456');worker.join(3)
            self.assertFalse(worker.is_alive());self.assertIsInstance(result[0],identity.Peer)
            self.assertEqual(len(result[0].public_key),32)
            self.assertEqual(result[0].identifier,'11111111-2222-3333-4444-555555555555')
        finally:a.close();b.close();worker.join(3)
    def test_srp_setup_rejects_invalid_device_signature(self):
        a,b=socket.socketpair();a.settimeout(3);b.settimeout(3)
        device=Device.__new__(Device);device.sock=b;device.seq=0
        result=[]
        def server():
            try:result.append(host.PairableHost(a,identity.HostIdentity.generate(),'Mirsa').accept(lambda:'123456'))
            except Exception as exc:result.append(exc)
            finally:a.close()
        worker=threading.Thread(target=server);worker.start()
        try:
            device.start()
            with patch.object(crypto,'ed25519_sign',return_value=bytes(64)):
                with self.assertRaises(EOFError):device.finish('123456')
            worker.join(3);self.assertIsInstance(result[0],host.Protocol)
        finally:a.close();b.close();worker.join(3)
class EntryPoints(unittest.TestCase):
    def test_pair_entrypoint_atomic_private_storage(self):
        import importlib
        pairing=importlib.import_module('device_transport.pair')
        code=threading.Event();pin=[];workers=[];failures=[]
        class Way:
            def __init__(self,*args):pass
            def open(self):pass
            def send(self,*args):pass
            def drain(self):pass
            def close(self):pass
        class Announcement:
            def __init__(self,*args):
                port=args[4]
                def run():
                    device=Device('127.0.0.1',port)
                    try:
                        device.start();code.wait(2);device.finish(pin[0])
                    except Exception as exc:failures.append(exc)
                    finally:device.close()
                t=threading.Thread(target=run);workers.append(t);t.start()
            def packet(self,*args):return b''
        with tempfile.TemporaryDirectory() as d:
            os.chmod(d,0o700)
            with patch.object(pairing.ways,'Way',Way),patch.object(pairing.mdns,'Announcement',Announcement):
                def emit(value):pin.append(value);code.set()
                record=pairing.pair(d,emit,net_info={'wifi':{'addr':'127.0.0.1'}},timeout=3)
            for w in workers:w.join(3)
            self.assertFalse(failures);self.assertEqual(record.peer.udid,'00008140-TEST')
            self.assertEqual((Path(d)/'pairing.plist').stat().st_mode & 0o777,0o600)
            self.assertEqual(PairingRecord.load(Path(d)/'pairing.plist').peer.public_key,record.peer.public_key)
    def test_discovery_one_connection(self):
        from device_transport.discovery import discover
        from device_transport.device.rppairing import frame
        listener=socket.socket();listener.bind(('127.0.0.1',0));listener.listen(1);listener.settimeout(2)
        port=listener.getsockname()[1];count=[]
        def serve():
            conn,_=listener.accept();count.append(1)
            try:
                conn.settimeout(2);conn.recv(4096)
                reply={'message':{'plain':{'_0':{'response':{}}}}}
                for byte in frame(reply):conn.sendall(bytes([byte]))
            finally:conn.close()
        t=threading.Thread(target=serve);t.start()
        try:self.assertEqual(discover('127.0.0.1',port,2,ports=[]),('127.0.0.1',port))
        finally:t.join(3);listener.close()
        self.assertEqual(len(count),1)
    def test_missing_pairing_never_discovers_or_pairs(self):
        from device_transport import open_transport
        with tempfile.TemporaryDirectory() as d:
            os.chmod(d,0o700)
            with patch('device_transport.discovery.discover') as search,patch('device_transport.pair') as pair:
                with self.assertRaisesRegex(ValueError,'re-pair required'):
                    with open_transport(d):pass
                search.assert_not_called();pair.assert_not_called()
    def test_pair_does_not_follow_state_symlink(self):
        import importlib
        pairing=importlib.import_module('device_transport.pair')
        with tempfile.TemporaryDirectory() as d:
            target=Path(d)/'state';target.mkdir(mode=0o700)
            link=Path(d)/'link';link.symlink_to(target,target_is_directory=True)
            with self.assertRaises(ValueError):pairing.private_dir(link)
    def test_reference_ifconfig_parser_and_narrow_builtin(self):
        from device_transport.pairing import netinfo
        fixture=("en0: flags=8863<UP,BROADCAST,SMART,RUNNING> mtu 1500\n"
            "\tinet 192.168.1.5 netmask 0xffffff00 broadcast 192.168.1.255\n"
            "\tinet6 fe80::123%en0 prefixlen 64\n"
            "\tinet6 2001:db8::123 prefixlen 64\n"
            "utun3: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1500\n"
            "\tinet 10.7.0.2 --> 10.7.0.1 netmask 0xffffff00\n")
        with patch.dict(os.environ,{'TERM_PROGRAM':'not-ashell'}),patch.object(netinfo.subprocess,'run') as run:
            with self.assertRaises(RuntimeError):netinfo.run_ifconfig()
            run.assert_not_called()
        from types import SimpleNamespace
        with patch.dict(os.environ,{'TERM_PROGRAM':'a-Shell'}),patch.object(netinfo.subprocess,'run',return_value=SimpleNamespace(stdout=fixture)) as run,patch.object(netinfo,'route_address',return_value='192.168.1.5'),patch.object(netinfo.socket,'if_nametoindex',return_value=4):
            info=netinfo.discover()
            run.assert_called_once_with(['ifconfig'],capture_output=True,text=True,timeout=8)
        self.assertEqual(info['wifi']['mask'],'255.255.255.0')
        self.assertEqual(info['v6'],'fe80::123')
        self.assertIn(('en0','2001:db8::123'),info['inet6s'])
        self.assertEqual(info['vpn']['peer'],'10.7.0.1')
    def test_codec_bounds(self):
        with self.assertRaises(ValueError):opack.decode(bytes([0xd1])*40+b'\x01')
        with self.assertRaises(ValueError):opack.decode(bytes(65536))
        with self.assertRaises(ValueError):tlv8.decode(b'\x01\x03a')
if __name__=='__main__':unittest.main()
