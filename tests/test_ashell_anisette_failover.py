"""Offline pre-login failover tests. No Apple account or network permitted."""
import base64
import hashlib
from pathlib import Path
import socket
import ssl
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError, URLError

ROOT = Path(__file__).resolve().parents[1] / 'ashell-port-installer/app'
sys.path[:0] = [str(ROOT), str(ROOT / 'vendor')]
import anisette_failover as a
from mirsa_ashell.anisette import AnisetteState

URLS = a.VETTED_SERVICES
CATALOG = [{'url': u, 'kind': 2} for u in URLS]

class FailoverTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.calls = []
        self.disclosed = []
        self.faults = {}
        self.point = 'client'
        self.gs = Mock()
        self.gs.login.side_effect = AssertionError('Account login forbidden')
        self.stack = patch.object(socket, 'create_connection', side_effect=AssertionError('network forbidden'))
        self.stack.start()
        self.addCleanup(self.stack.stop)

    def provider(self, url, storage):
        self.calls.append((url, storage))
        p = Mock(url=url)
        p.state.is_provisioned.return_value = False
        def fail():
            if url in self.faults: raise self.faults[url]
        def client():
            if self.point == 'client': fail()
            return {'client_info': 'mac', 'user_agent': 'agent'}
        def provision(guard):
            if self.point == 'provision': fail()
            if self.point == 'apple':
                guard.plist_request('https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning', {})
            if self.point == 'login': guard.login('never', 'never')
        def headers():
            if self.point == 'headers': fail()
        p.get_client_info.side_effect = client
        p.provision.side_effect = provision
        p.get_anisette_data.side_effect = headers
        return p

    def prepare(self, **kwargs):
        return a.prepare_provider(CATALOG, self.root, provider_factory=self.provider,
            storage_factory=lambda p:p, grandslam_factory=lambda **kw:self.gs,
            disclose=lambda *args:self.disclosed.append(args), **kwargs)

    def test_first_success_no_login(self):
        p, gs = self.prepare()
        self.assertIs(gs, self.gs)
        self.assertEqual(len(self.calls), 1)
        self.gs.login.assert_not_called()
        self.assertEqual(self.disclosed, [(URLS[0], 1, 4)])

    def test_order_duplicates_bounds_compatible_only(self):
        entries = [{'url':'https://evil.invalid','kind':2}, {'url':URLS[1],'kind':0},
                   CATALOG[2], CATALOG[2], CATALOG[0], CATALOG[1]] * 4
        self.assertEqual(a.candidates(entries), (URLS[2], URLS[0], URLS[1]))
        self.assertLessEqual(len(a.candidates(entries)), 3)

    def test_strict_urls_and_kind(self):
        invalid = [URLS[0]+'?x', URLS[0]+'#x', URLS[0]+':443',
                   'http://ani.sidestore.io', 'https://x@ani.sidestore.io', URLS[0]+'/v3']
        self.assertEqual(a.candidates([{'url':x,'kind':2} for x in invalid]), ())
        self.assertEqual(a.candidates([{'url':URLS[0],'kind':True}]), ())
        self.assertEqual(a.candidates([{'address':URLS[0]+'/','kind':2}]), (URLS[0],))

    def test_per_url_state(self):
        self.faults[URLS[0]] = TimeoutError()
        self.prepare()
        self.assertEqual([p for u,p in self.calls], [self.root/'anisette'/hashlib.sha256(u.encode()).hexdigest() for u in (URLS[0], URLS[0], URLS[1])])
        self.assertNotEqual(self.calls[0][1], self.calls[2][1])

    def test_all_fail_typed_readable_sanitized(self):
        self.faults = {u: HTTPError(u+'/v3/client_info',503,'SECRET',{},None) for u in URLS}
        with self.assertRaises(a.AnisetteUnavailable) as c: self.prepare()
        self.assertEqual(len(c.exception.failures), 4)
        self.assertIn('لم يُرسل حساب Apple', str(c.exception))
        self.assertNotIn('SECRET', str(c.exception))
        self.assertEqual(len(self.calls), 4)

    def test_network_infrastructure_failures(self):
        for exc in (TimeoutError(), ConnectionResetError(104,'reset'), URLError(socket.gaierror(-2,'dns'))):
            with self.subTest(type=type(exc)):
                self.calls.clear(); self.faults = {URLS[0]: exc}
                self.prepare(); self.assertEqual(len(self.calls), 3)

    def test_no_retry_unexpected_security_protocol_or_local_errors(self):
        for exc in (ValueError('bad json'), ssl.SSLError('TLS'),
                    URLError(ssl.SSLCertVerificationError('certificate')),
                    a.BoundaryError('WebSocket handshake failed'),
                    a.BoundaryError('Anisette provisioning out of order'),
                    PermissionError('local state'), RuntimeError('unexpected')):
            with self.subTest(type=type(exc)):
                self.calls.clear(); self.faults = {URLS[0]:exc}
                with self.assertRaises(type(exc)): self.prepare()
                self.assertEqual(len(self.calls), 1)

    def test_no_retry_auth_http_or_wrong_endpoint(self):
        for url, code in ((URLS[0]+'/v3/client_info',401),
                          (URLS[0]+'/v3/client_info',403),
                          ('https://gsa.apple.com/auth',503),
                          ('https://evil.invalid/v3/client_info',503)):
            self.calls.clear(); self.faults = {URLS[0]:HTTPError(url,code,'secret',{},None)}
            with self.assertRaises(HTTPError): self.prepare()
            self.assertEqual(len(self.calls), 1)

    def test_corrupt_existing_state_stops_before_provider_or_disclosure(self):
        path = a.state_directory(self.root,URLS[0]);path.mkdir(parents=True)
        (path/a.ANISENTE_STATE_KEY).write_text('not valid base64')
        with self.assertRaises(a.BoundaryError): self.prepare()
        self.assertFalse(self.calls);self.assertFalse(self.disclosed)

    def test_valid_state_retained(self):
        path = a.state_directory(self.root,URLS[0]);path.mkdir(parents=True)
        blob = base64.b64encode(AnisetteState(b'x'*16,b'adi').to_plist_bytes()).decode()
        (path/a.ANISENTE_STATE_KEY).write_text(blob)
        self.prepare()
        self.assertEqual((path/a.ANISENTE_STATE_KEY).read_text(),blob)

    def test_apple_transport_never_retried(self):
        self.point = 'apple';self.gs.plist_request.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError): self.prepare()
        self.assertEqual(len(self.calls),1)

    def test_provider_has_no_login_capability(self):
        self.point = 'login'
        with self.assertRaises(AttributeError): self.prepare()
        self.assertEqual(len(self.calls),1)
        self.gs.login.assert_not_called()

    def test_wrapped_header_network_failure(self):
        self.point = 'headers'
        try: raise TimeoutError()
        except TimeoutError as exc:
            error = a.BoundaryError('headers unavailable');error.__cause__=exc
        self.faults[URLS[0]]=error
        self.prepare();self.assertEqual(len(self.calls),3)

    def test_no_compatible_candidates_no_io(self):
        with self.assertRaises(a.AnisetteUnavailable):
            a.prepare_provider([],self.root,provider_factory=self.provider,storage_factory=Mock(),
                               grandslam_factory=Mock(),disclose=Mock())
        self.assertFalse(self.calls)

class TransportBudgetTests(unittest.TestCase):
    def test_scope_is_45_and_restores_default_30(self):
        from mirsa_ashell import net, websocket
        self.assertEqual(net.request_timeout(), 30)
        self.assertEqual(websocket.WebSocketClient().timeout, 30)
        with net.attestation_transport():
            self.assertEqual(net.request_timeout(),45)
            self.assertEqual(websocket.WebSocketClient().timeout,45)
            self.assertLessEqual(net.transport_remaining(),45)
        self.assertEqual(net.request_timeout(),30)
        self.assertEqual(websocket.WebSocketClient().timeout,30)

    def test_pipeline_deadline_shared_not_reset_per_io(self):
        from mirsa_ashell import net
        clock = [0.0]
        with patch.object(net.time, 'monotonic', side_effect=lambda:clock[0]):
            with self.assertRaises(TimeoutError):
                with net.attestation_transport():
                    clock[0]=100
                    self.assertEqual(net.transport_remaining(),20)
                    with net.request_deadline(45):
                        self.assertEqual(net.transport_remaining(),20)
                    clock[0]=121
                    net.remaining()
        self.assertEqual(net.request_timeout(),30)

    def test_websocket_io_uses_remaining_scope_budget(self):
        from mirsa_ashell import net, websocket
        clock=[0.0];sock=Mock();wrapped=websocket._BudgetSocket(sock,45)
        with patch.object(net.time,'monotonic',side_effect=lambda:clock[0]):
            with net.attestation_transport():
                clock[0]=115
                wrapped.recv(10)
                sock.settimeout.assert_called_with(5)
                wrapped.sendall(b'not an account')
                sock.settimeout.assert_called_with(5)
        self.assertEqual(sock.recv.call_count,1)

    def test_http_uses_45_only_inside_scope(self):
        from mirsa_ashell import net
        response=Mock(); response.__enter__=Mock(return_value=response)
        response.__exit__=Mock(return_value=False);response.read.return_value=b'{}'
        response.status=200;response.headers={}
        opener=Mock();opener.open.return_value=response
        with patch.object(net,'build_opener',return_value=opener):
            net.request(URLS[0]+'/v3/client_info',hosts={'ani.sidestore.io'})
            self.assertEqual(opener.open.call_args.kwargs['timeout'],30)
            with net.attestation_transport():
                net.request(URLS[0]+'/v3/client_info',hosts={'ani.sidestore.io'})
                self.assertEqual(opener.open.call_args.kwargs['timeout'],45)
        self.assertEqual(net.request_timeout(),30)

    def test_websocket_502_is_typed_but_bad_accept_stays_security_error(self):
        from mirsa_ashell import websocket
        for head, expected in ((b'HTTP/1.1 502 Bad Gateway\r\n\r\n',HTTPError),
                               (b'HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: invalid\r\n\r\n',a.BoundaryError)):
            raw=Mock();sock=Mock();sock.recv.return_value=head;ctx=Mock();ctx.wrap_socket.return_value=sock
            with patch.object(websocket.socket,'create_connection',return_value=raw), patch.object(websocket.ssl,'create_default_context',return_value=ctx):
                with self.assertRaises(expected) as caught:
                    websocket.WebSocketClient().connect(URLS[0].replace('https:','wss:')+'/v3/provisioning_session')
            self.assertTrue(sock.close.called)
            if isinstance(caught.exception,HTTPError):
                self.assertEqual(caught.exception.code,502)
                self.assertEqual(a._retry_reason(caught.exception,URLS[0]),'HTTP 502')
            else:self.assertIsNone(a._retry_reason(caught.exception,URLS[0]))

if __name__ == '__main__': unittest.main()
