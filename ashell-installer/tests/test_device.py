"""Tests for the Part 1 device layer (pairing / tunnel / AFC / install).

Runs offline against in-memory sockets and fixture bytes — no device,
no network. The OPACK vector is the reference test from the public
`idevice` 0.1.63 crate (src/remote_pairing/opack.rs, test t1), used
here to pin the encoder byte-for-byte.
"""
import base64
import hashlib
import io
import json
import os
import plistlib
import socket
import struct
import sys
import uuid
from datetime import datetime, timezone

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from mirsa_ashell import afc, device, http2, install, lockdown, pairing, pliststream, remotexpc, rsd, xpc


# ---------------------------------------------------------------- helpers
class FakeSocket:
    """A socket-like object fed by a byte buffer; records what was sent."""

    def __init__(self, inbound=b""):
        self.inbound = bytearray(inbound)
        self.outbound = bytearray()
        self.timeout = None

    def recv(self, n):
        if not self.inbound:
            raise TimeoutError("no more inbound bytes")
        chunk = bytes(self.inbound[:n])
        del self.inbound[:n]
        return chunk

    def sendall(self, data):
        self.outbound += data

    def settimeout(self, value):
        self.timeout = value

    def close(self):
        pass


def _xpc_roundtrip(obj):
    raw = xpc.encode_object(obj)
    back = xpc.decode_object(raw)
    assert xpc.to_python(back) == xpc.to_python(obj)
    return raw


# ---------------------------------------------------------------- xpc
def test_xpc_roundtrip_all_types():
    obj = xpc.from_python({
        "null": None,
        "bool": True,
        "int": -42,
        "uint": 2**63 + 5,
        "double": 3.25,
        "string": "hello",
        "data": b"\x00\x01\x02",
        "uuid": uuid.UUID("12345678-1234-5678-1234-567812345678"),
        "date": datetime(2026, 12, 2, 12, 0, 0, tzinfo=timezone.utc),
        "array": [1, "two", False],
        "nested": {"a": [1, 2]},
    })
    raw = _xpc_roundtrip(obj)
    assert raw[:4] == struct.pack("<I", 0x42133742)
    assert raw[4:8] == struct.pack("<I", 5)


def test_xpc_message_roundtrip():
    obj = xpc.from_python({"Request": "GetValue", "Key": "UniqueDeviceID"})
    raw = xpc.encode_message(obj, xpc.FLAG_DATA | xpc.FLAG_ALWAYS | xpc.FLAG_WANTING_REPLY, 7)
    flags, mid, back = xpc.decode_message(raw)
    assert flags == xpc.FLAG_DATA | xpc.FLAG_ALWAYS | xpc.FLAG_WANTING_REPLY
    assert mid == 7
    assert xpc.to_python(back) == {"Request": "GetValue", "Key": "UniqueDeviceID"}
    # bodyless message
    raw = xpc.encode_message(None, xpc.FLAG_ALWAYS, 1)
    flags, mid, back = xpc.decode_message(raw)
    assert back is None
    # bad magic
    try:
        xpc.decode_message(b"\x00" * 24)
    except Exception:
        pass
    else:
        raise AssertionError("bad magic accepted")


def test_xpc_string_padding():
    # "a" -> len 2 (with NUL) -> padded to 4; "abc" -> len 4 -> no padding.
    for text in ("", "a", "ab", "abc", "abcd", "abcde"):
        obj = xpc.XPCObject.string(text)
        back = xpc.decode_object(xpc.encode_object(obj))
        assert back.value == text


# ---------------------------------------------------------------- http2
def test_http2_frame_serialization():
    sock = FakeSocket()
    client = http2.Http2Client(sock)
    # preface
    assert sock.outbound == http2.PREFACE
    sock.outbound.clear()
    client.set_settings([(0x03, 100), (0x04, 1048576)], 0)
    payload = sock.outbound
    assert payload[3] == 0x04  # SETTINGS
    assert payload[4] == 0x00
    assert struct.unpack(">I", payload[5:9])[0] == 0
    assert len(payload) == 9 + 12
    sock.outbound.clear()
    client.window_update(983041, 0)
    assert sock.outbound[3] == 0x08
    assert struct.unpack(">I", sock.outbound[9:13])[0] == 983041
    sock.outbound.clear()
    client.open_stream(1)
    # empty HEADERS, END_HEADERS
    assert sock.outbound == bytes([0, 0, 0, 0x01, 0x04, 0, 0, 0, 1])


def test_http2_data_and_window():
    # Server: SETTINGS (empty, flags 0) then a DATA frame on stream 3.
    settings = bytes([0, 0, 0, 0x04, 0x00, 0, 0, 0, 0])
    data_payload = b"hello"
    data = bytes([0, 0, 5, 0x00, 0x00, 0, 0, 0, 3]) + data_payload
    sock = FakeSocket(settings + data)
    client = http2.Http2Client(sock)
    sock.outbound.clear()
    got = client.read(3)
    assert got == b"hello"
    # client ACKed the SETTINGS and replenished the window (2 WINDOW_UPDATEs)
    assert sock.outbound[3] == 0x04 and sock.outbound[4] == 0x01  # SETTINGS ACK
    assert sock.outbound.count(bytes([0, 0, 4, 0x08, 0x00])) == 2


def test_http2_ping_ack():
    ping = bytes([0, 0, 8, 0x06, 0x00, 0, 0, 0, 0]) + b"12345678"
    data = bytes([0, 0, 1, 0x00, 0x00, 0, 0, 0, 3]) + b"x"
    sock = FakeSocket(ping + data)
    client = http2.Http2Client(sock)
    sock.outbound.clear()
    assert client.read(3) == b"x"
    assert bytes([0, 0, 8, 0x06, 0x01, 0, 0, 0, 0]) + b"12345678" in bytes(sock.outbound)


# ---------------------------------------------------------------- remotexpc
def test_remotexpc_handshake_frames():
    sock = FakeSocket()
    client = remotexpc.RemoteXpcClient(sock)
    client.do_handshake()
    out = bytes(sock.outbound)
    # preface + SETTINGS + WINDOW_UPDATE + HEADERS(1) + DATA(empty dict)
    # + HEADERS(3) + DATA(no body) + DATA(no body, flags 0x201)
    assert out.startswith(http2.PREFACE)
    # last DATA frame carries flags 0x201 (AlwaysSet|DataFlag) with no body
    assert out[-24:-20] == struct.pack("<I", 0x29B00B92)
    flags = struct.unpack("<I", out[-20:-16])[0]
    assert flags == 0x201
    assert struct.unpack("<Q", out[-16:-8])[0] == 0  # empty body


def test_remotexpc_recv_skips_keepalive():
    # Build two XPC messages on the reply channel: an empty dict (keepalive)
    # then a real reply. Wrap each in a DATA frame on stream 3.
    keep = xpc.encode_message(xpc.XPCObject.dictionary({}), xpc.FLAG_DATA | xpc.FLAG_ALWAYS, 1)
    real = xpc.encode_message(xpc.from_python({"Status": "Complete"}), xpc.FLAG_DATA | xpc.FLAG_ALWAYS, 1)

    def data_frame(stream, payload):
        return struct.pack(">I", len(payload))[1:] + bytes([0x00, 0x00, 0, 0, 0, stream]) + payload

    sock = FakeSocket(data_frame(3, keep) + data_frame(3, real))
    client = remotexpc.RemoteXpcClient(sock)
    # Skip the HTTP/2 preface handling: the client already wrote it on init.
    got = client.recv()
    assert got == {"Status": "Complete"}


# ---------------------------------------------------------------- tlv
def test_tlv_roundtrip():
    entries = [
        (pairing.TLV_STATE, b"\x01"),
        (pairing.TLV_PUBLIC_KEY, bytes(range(32))),
        (pairing.TLV_SIGNATURE, b"sig"),
    ]
    raw = pairing.tlv_encode(entries)
    back = pairing.tlv_decode(raw)
    assert back == entries
    assert pairing.tlv_find(back, pairing.TLV_PUBLIC_KEY) == bytes(range(32))
    assert pairing.tlv_collect(back, pairing.TLV_PUBLIC_KEY) == bytes(range(32))
    try:
        pairing.tlv_encode([(pairing.TLV_PUBLIC_KEY, b"x" * 256)])
    except Exception:
        pass
    else:
        raise AssertionError("oversize TLV accepted")


# ---------------------------------------------------------------- opack
def test_opack_reference_vector():
    # The t1 vector from idevice opack.rs (MIT/Apache-2.0).
    value = {
        "altIRK": bytes([0xE9, 0xE8, 0x2D, 0xC0, 0x6A, 0x49, 0x79, 0x6B, 0x56, 0x6F, 0x54, 0x00, 0x19, 0xB1, 0xC7, 0x7B]),
        "btAddr": "11:22:33:44:55:66",
        "mac": bytes([0x11, 0x22, 0x33, 0x44, 0x55, 0x66]),
        "remotepairing_serial_number": "AAAAAAAAAAAA",
        "accountID": "lolsssss",
        "model": "computer-model",
        "name": "reeeee",
    }
    expected = bytes([
        0xE7, 0x46, 0x61, 0x6C, 0x74, 0x49, 0x52, 0x4B, 0x80, 0xE9, 0xE8, 0x2D, 0xC0, 0x6A,
        0x49, 0x79, 0x6B, 0x56, 0x6F, 0x54, 0x00, 0x19, 0xB1, 0xC7, 0x7B, 0x46, 0x62, 0x74,
        0x41, 0x64, 0x64, 0x72, 0x51, 0x31, 0x31, 0x3A, 0x32, 0x32, 0x3A, 0x33, 0x33, 0x3A,
        0x34, 0x34, 0x3A, 0x35, 0x35, 0x3A, 0x36, 0x36, 0x43, 0x6D, 0x61, 0x63, 0x76, 0x11,
        0x22, 0x33, 0x44, 0x55, 0x66, 0x5B, 0x72, 0x65, 0x6D, 0x6F, 0x74, 0x65, 0x70, 0x61,
        0x69, 0x72, 0x69, 0x6E, 0x67, 0x5F, 0x73, 0x65, 0x72, 0x69, 0x61, 0x6C, 0x5F, 0x6E,
        0x75, 0x6D, 0x62, 0x65, 0x72, 0x4C, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41, 0x41,
        0x41, 0x41, 0x41, 0x41, 0x49, 0x61, 0x63, 0x63, 0x6F, 0x75, 0x6E, 0x74, 0x49, 0x44,
        0x48, 0x6C, 0x6F, 0x6C, 0x73, 0x73, 0x73, 0x73, 0x73, 0x45, 0x6D, 0x6F, 0x64, 0x65,
        0x6C, 0x4E, 0x63, 0x6F, 0x6D, 0x70, 0x75, 0x74, 0x65, 0x72, 0x2D, 0x6D, 0x6F, 0x64,
        0x65, 0x6C, 0x44, 0x6E, 0x61, 0x6D, 0x65, 0x46, 0x72, 0x65, 0x65, 0x65, 0x65, 0x65,
    ])
    encoded = pairing.opack_encode(value)
    assert encoded == expected, "OPACK encoder mismatch"
    decoded = pairing.opack_decode(expected)
    assert decoded == value


def test_opack_roundtrip():
    for value in ({}, [], [1, "two", True, 3.5, b"\x00\xff"], {"n": 0x123456789}, {"big": 2**40}, [True, False], 0, 39, 40, 300):
        assert pairing.opack_decode(pairing.opack_encode(value)) == value


# ---------------------------------------------------------------- pairing file
def test_pairing_file_roundtrip():
    pf = pairing.generate_pairing_file("Mirsa")
    assert len(pf.public_key_bytes) == 32
    assert len(pf.private_key_bytes) == 32
    assert pf.identifier
    raw = pf.to_bytes()
    back = pairing.RpPairingFile.from_bytes(raw)
    assert back.public_key_bytes == pf.public_key_bytes
    assert back.private_key_bytes == pf.private_key_bytes
    assert back.identifier == pf.identifier
    # deterministic identifier for a host
    assert pairing.generate_pairing_file("Mirsa").identifier == pf.identifier
    # sign/verify
    sig = pf.private_key.sign(b"hello")
    pf.public_key.verify(sig, b"hello")
    # bad file
    try:
        pairing.RpPairingFile.from_bytes(b"not a plist")
    except Exception:
        pass
    else:
        raise AssertionError("bad pairing file accepted")


def test_pair_verify_crypto_primitives():
    # HKDF-SHA512 + ChaCha20Poly1305 + Ed25519 round-trip, the exact
    # primitives validate_pairing relies on.
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

    a = X25519PrivateKey.generate()
    b = X25519PrivateKey.generate()
    shared_ab = a.exchange(b.public_key())
    shared_ba = b.exchange(a.public_key())
    assert shared_ab == shared_ba
    okm = pairing._hkdf_sha512(b"Pair-Verify-Encrypt-Salt", shared_ab, b"Pair-Verify-Encrypt-Info")
    assert len(okm) == 32
    cipher = pairing._chacha(okm)
    nonce = b"\x00\x00\x00\x00PV-Msg03"
    ct = cipher.encrypt(nonce, b"secret", None)
    assert cipher.decrypt(nonce, ct, None) == b"secret"
    cc, sc = pairing._derive_main_ciphers(shared_ab)
    assert cc is not None and sc is not None
    signing = Ed25519PrivateKey.generate()
    sig = signing.sign(b"signbuf")
    signing.public_key().verify(sig, b"signbuf")


# ---------------------------------------------------------------- pairing socket
def test_pairing_socket_frame():
    sock = FakeSocket()
    provider = pairing.RpPairingSocket(sock)
    provider.send_plain({"request": {"_0": {"handshake": {"_0": {"attemptPairVerify": True}}}}}, 0)
    out = bytes(sock.outbound)
    assert out.startswith(pairing.RPPAIRING_MAGIC)
    length = struct.unpack(">H", out[9:11])[0]
    payload = json.loads(out[11:11 + length])
    assert payload["message"]["plain"]["_0"]["request"]["_0"]["handshake"]["_0"]["attemptPairVerify"] is True
    assert payload["sequenceNumber"] == 0
    # now feed the same frame back as a reply
    reply = json.dumps({
        "message": {"plain": {"_0": {"response": {"_1": {"handshake": {"_0": {"ok": True}}}}}}},
        "originatedBy": "device",
        "sequenceNumber": 0,
    })
    sock.inbound += pairing.RPPAIRING_MAGIC + struct.pack(">H", len(reply)) + reply.encode()
    got = provider.recv_plain()
    assert got == {"response": {"_1": {"handshake": {"_0": {"ok": True}}}}}
    assert pairing.RpPairingSocket.serialize_bytes(b"\x01\x02") == base64.b64encode(b"\x01\x02").decode()
    assert pairing.RpPairingSocket.deserialize_bytes(base64.b64encode(b"\x01\x02").decode()) == b"\x01\x02"


# ---------------------------------------------------------------- plist stream
def test_plist_stream_roundtrip():
    a, b = socket.socketpair()
    try:
        sa = pliststream.PlistStream(a)
        sb = pliststream.PlistStream(b)
        sa.send({"Request": "GetValue", "Key": "UniqueDeviceID"})
        got = sb.recv()
        assert got == {"Request": "GetValue", "Key": "UniqueDeviceID"}
        sb.send({"Value": "ABC123", "Request": "GetValue"})
        assert sa.recv() == {"Value": "ABC123", "Request": "GetValue"}
        # binary plist is accepted on read
        sb.sock.sendall(struct.pack(">I", len(plistlib.dumps({"Value": 1}, fmt=plistlib.FMT_BINARY))) + plistlib.dumps({"Value": 1}, fmt=plistlib.FMT_BINARY))
        assert sa.recv() == {"Value": 1}
        # Error key raises
        sb.send({"Error": "PairingDialogResponsePending"})
        try:
            sa.recv()
        except Exception:
            pass
        else:
            raise AssertionError("device error accepted")
    finally:
        a.close()
        b.close()


# ---------------------------------------------------------------- lockdown
def test_lockdown_get_value_and_start_service():
    a, b = socket.socketpair()
    try:
        client = lockdown.LockdownClient(pliststream.PlistStream(a), "Mirsa")
        server = pliststream.PlistStream(b)
        # GetValue
        import threading
        def answer():
            req = server.recv()
            assert req["Request"] == "GetValue" and req["Key"] == "UniqueDeviceID"
            server.send({"Request": "GetValue", "Value": "UDID-123"})
        t = threading.Thread(target=answer)
        t.start()
        assert client.get_value("UniqueDeviceID") == "UDID-123"
        t.join()
        # StartService
        def answer2():
            req = server.recv()
            assert req["Request"] == "StartService" and req["Service"] == "com.apple.afc"
            server.send({"Port": 12345, "EnableServiceSSL": False, "Request": "StartService"})
        t = threading.Thread(target=answer2)
        t.start()
        assert client.start_service("com.apple.afc") == (12345, False)
        t.join()
    finally:
        a.close()
        b.close()


# ---------------------------------------------------------------- afc
def test_afc_packet_roundtrip():
    packet = afc.AfcPacket(afc.OP_FILE_OPEN, struct.pack("<Q", 3) + b"/foo", b"", 7)
    raw = packet.serialize()
    assert len(raw) == 40 + 8 + 4
    magic, entire, hplen, num, op = struct.unpack("<QQQQQ", raw[:40])
    assert magic == afc.AFC_MAGIC and num == 7 and op == afc.OP_FILE_OPEN
    assert entire == 40 + 8 + 4 and hplen == 40 + 8 + 4
    # parse it back through a client
    sock = FakeSocket(raw)
    client = afc.AfcClient(sock)
    got = client._recv()
    assert got.operation == afc.OP_FILE_OPEN and got.header_payload == struct.pack("<Q", 3) + b"/foo"


def test_afc_upload_flow():
    # Server side: answer FileOpen (fd=9), then a Status per Write, then Status for Close.
    def status_packet(num):
        return afc.AfcPacket(afc.OP_STATUS, struct.pack("<Q", 0), b"", num).serialize()

    def open_res(num):
        return afc.AfcPacket(afc.OP_FILE_OPEN_RES, struct.pack("<Q", 9), b"", num).serialize()

    inbound = open_res(0) + status_packet(1) + status_packet(2)
    sock = FakeSocket(inbound)
    client = afc.AfcClient(sock)
    # write a tiny file through the real upload path
    import tempfile
    with tempfile.NamedTemporaryFile(delete=False, suffix=".ipa") as tmp:
        tmp.write(b"X" * 100)
        path = tmp.name
    try:
        written = client.upload(path, "/PublicStaging/test.ipa")
        assert written == 100
    finally:
        os.unlink(path)
    out = bytes(sock.outbound)
    # first packet is FileOpen for /PublicStaging/test.ipa, mode WrOnly
    op = struct.unpack("<Q", out[32:40])[0]
    assert op == afc.OP_FILE_OPEN
    assert b"/PublicStaging/test.ipa" in out
    assert struct.unpack("<Q", out[40:48])[0] == afc.MODE_WR_ONLY


# ---------------------------------------------------------------- install
def test_install_proxy_complete():
    def frame(mapping):
        payload = plistlib.dumps(mapping, fmt=plistlib.FMT_XML)
        return struct.pack(">I", len(payload)) + payload

    inbound = (
        frame({"Status": "PreflightingInstall", "PercentComplete": 10})
        + frame({"Status": "Installing", "PercentComplete": 55})
        + frame({"Status": "Complete", "PercentComplete": 100})
    )
    sock = FakeSocket(inbound)
    client = install.InstallationProxyClient(pliststream.PlistStream(sock))
    seen = []
    result = client.install("/PublicStaging/test.ipa", progress=seen.append)
    assert result["Status"] == "Complete"
    assert seen == [10, 55, 100]
    sent = plistlib.loads(bytes(sock.outbound)[4:])
    assert sent["Command"] == "Install" and sent["PackagePath"] == "/PublicStaging/test.ipa"


def test_install_proxy_error():
    def frame(mapping):
        payload = plistlib.dumps(mapping, fmt=plistlib.FMT_XML)
        return struct.pack(">I", len(payload)) + payload

    sock = FakeSocket(frame({"Error": "ApplicationVerificationFailed", "ErrorDescription": "bad signature"}))
    client = install.InstallationProxyClient(pliststream.PlistStream(sock))
    try:
        client.install("/PublicStaging/test.ipa")
    except Exception as exc:
        assert "ApplicationVerificationFailed" in str(exc)
    else:
        raise AssertionError("install error accepted")


# ---------------------------------------------------------------- rsd
def test_rsd_handshake_parses_services():
    # Build an RSD handshake reply as XPC on the root channel.
    reply = {
        "MessageType": "Handshake",
        "MessagingProtocolVersion": 7,
        "UUID": "00000000-0000-0000-0000-000000000000",
        "Properties": {},
        "Services": {
            "com.apple.mobile.lockdown.remote.trusted": {
                "Entitlement": "com.apple.lockdown.remote.trusted",
                "Port": "62078",
                "Properties": {"UsesRemoteXPC": False, "Features": [], "ServiceVersion": 1},
            },
            "com.apple.afc": {
                "Entitlement": "com.apple.afc",
                "Port": "50001",
                "Properties": {"UsesRemoteXPC": False},
            },
        },
    }
    body = xpc.encode_message(xpc.from_python(reply), xpc.FLAG_DATA | xpc.FLAG_ALWAYS, 1)

    def data_frame(stream, payload):
        return struct.pack(">I", len(payload))[1:] + bytes([0x00, 0x00, 0, 0, 0, stream]) + payload

    # The RsdHandshake does do_handshake (writes SETTINGS etc.) then reads
    # from stream 1. Feed only the reply DATA frame; the client's reads
    # will consume it after sending its own frames.
    sock = FakeSocket(data_frame(1, body))
    hs = rsd.RsdHandshake(sock)
    assert hs.protocol_version == 7
    assert hs.port("com.apple.mobile.lockdown.remote.trusted") == 62078
    assert hs.port("com.apple.afc") == 50001
    assert hs.service("com.apple.afc").uses_remote_xpc is False


# ---------------------------------------------------------------- runner
# ---------------------------------------------------------------- mDNS discovery
def _mdns_response(port):
    """A minimal mDNS response: one SRV record for _remotepairing._tcp."""
    import struct as _st
    name = b"\x0e_remotepairing\x04_tcp\x05local\x00"  # "_remotepairing" is 14 chars
    header = _st.pack(">HHHHHH", 0, 0x8400, 0, 1, 0, 0)
    target = b"\x0cAlaas-iPhone\x05local\x00"
    rdata = _st.pack(">HHH", 0, 0, port) + target
    answer = name + _st.pack(">HHIH", 33, 1, 120, len(rdata)) + rdata
    return header + answer


def test_mdns_query_is_wellformed_ptr():
    from mirsa_ashell import mdns
    q = mdns.build_query()
    assert q[:2] == b"\x00\x00"  # mDNS transaction id is 0
    assert q[4:6] == b"\x00\x01"  # one question
    assert b"_remotepairing" in q and b"_tcp" in q
    # The question is a PTR (12) / IN (1) for the service name.
    assert q[-4:] == struct.pack(">HH", 12, 1)


def test_mdns_parse_srv_port():
    from mirsa_ashell import mdns
    assert mdns.parse_response(_mdns_response(52345)) == [52345]
    assert mdns.parse_response(_mdns_response(1)) == [1]
    assert mdns.parse_response(b"") == []
    assert mdns.parse_response(b"\x00\x01\x02") == []
    assert mdns.parse_response(_mdns_response(0)) == []  # port 0 is not usable


def test_mdns_discover_never_raises_and_zero_timeout_sends_nothing():
    from mirsa_ashell import mdns
    assert mdns.discover_pairing_ports(timeout=0) == []
    assert mdns.discover_pairing_ports(timeout=-1) == []


def test_device_json_roundtrip_and_fallback():
    import tempfile
    from pathlib import Path
    from unittest.mock import patch
    with tempfile.TemporaryDirectory() as tmp:
        private = Path(tmp) / "private"
        private.mkdir()
        paths = [private / "device.json"]
        with patch("mirsa_ashell.device._device_json_paths", return_value=paths):
            device.save_device(str(private), "127.0.0.1", 52345, "U" * 40)
            saved = device.load_saved_device(str(private))
            assert saved == {"host": "127.0.0.1", "pairing_port": 52345, "udid": "U" * 40}
            # Corrupt file is ignored, not fatal.
            (private / "device.json").write_text("{not json")
            assert device.load_saved_device(str(private)) is None
            # A port outside 1..65535 is ignored too.
            (private / "device.json").write_text('{"host": "127.0.0.1", "pairing_port": 70000}')
            assert device.load_saved_device(str(private)) is None


def test_find_pairing_file_prefers_private_dir():
    import tempfile
    from pathlib import Path
    from unittest.mock import patch
    with tempfile.TemporaryDirectory() as tmp:
        private = Path(tmp) / "private"
        private.mkdir()
        (private / "pairing.plist").write_bytes(b"primary")
        with patch("pathlib.Path.home", return_value=Path(tmp) / "home"):
            assert device.find_pairing_file(str(private)) == private / "pairing.plist"
            # Without a private-dir file, the session-dir fallback is used.
            (private / "pairing.plist").unlink()
            fallback = Path(tmp) / "home" / ".mirsa-installer"
            fallback.mkdir(parents=True)
            (fallback / "pairing.plist").write_bytes(b"fallback")
            assert device.find_pairing_file(str(private)) == fallback / "pairing.plist"


def test_discover_pairing_ports_saved_first_then_mdns():
    from unittest.mock import patch
    from mirsa_ashell import mdns
    with patch("mirsa_ashell.device._mdns_ports", return_value=[52345, 52346]):
        assert device.discover_pairing_ports(saved=51000) == [51000, 52345, 52346]
        assert device.discover_pairing_ports(saved=None) == [52345, 52346]
        assert device.discover_pairing_ports(saved=52345) == [52345, 52346]
    with patch("mirsa_ashell.device._mdns_ports", side_effect=OSError("no multicast")):
        assert device.discover_pairing_ports(saved=51000) == [51000]
        assert device.discover_pairing_ports(saved=None) == []


TESTS = [v for k, v in sorted(globals().items()) if k.startswith("test_") and callable(v)]

if __name__ == "__main__":
    failures = []
    for fn in TESTS:
        try:
            fn()
        except Exception as exc:
            failures.append((fn.__name__, exc))
            print("FAIL %s: %r" % (fn.__name__, exc))
        else:
            print("ok %s" % fn.__name__)
    print("%d passed, %d failed" % (len(TESTS) - len(failures), len(failures)))
    raise SystemExit(1 if failures else 0)
