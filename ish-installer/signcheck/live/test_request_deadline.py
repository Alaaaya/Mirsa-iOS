import ast
import contextlib
import io
import time
import unittest
from pathlib import Path
from unittest.mock import patch, MagicMock
from mirsa_ashell import net, installer_report

class DeadlineTests(unittest.TestCase):
    def test_forbidden_runtime_apis(self):
        forbidden={'signal','setitimer','getitimer','alarm','timer_create','timer_settime','signalfd','pidfd_open','prlimit','Timer','Thread','ThreadPoolExecutor','ProcessPoolExecutor'}
        for name in ('net.py','installer_report.py'):
            source=Path(net.__file__).with_name(name).read_text()
            for node in ast.walk(ast.parse(source)):
                if isinstance(node,ast.Import):
                    self.assertFalse({a.name for a in node.names}&{'signal','ctypes','multiprocessing','concurrent.futures'})
                if isinstance(node,ast.Call):
                    name=node.func.attr if isinstance(node.func,ast.Attribute) else node.func.id if isinstance(node.func,ast.Name) else ''
                    self.assertNotIn(name,forbidden)
    def test_socket_read_uses_remaining_budget(self):
        sock=MagicMock();sock.makefile.return_value.readinto.return_value=2
        with net.request_deadline(.5):
            reader=net._DeadlineReader(sock)
            self.assertEqual(reader.readinto(bytearray(4)),2)
        self.assertGreater(sock.settimeout.call_args[0][0],0)
        self.assertLessEqual(sock.settimeout.call_args[0][0],.5)
    def test_stalled_read(self):
        sock=MagicMock();sock.makefile.return_value.readinto.side_effect=TimeoutError('SECRET')
        with net.request_deadline(.04):
            with self.assertRaises(TimeoutError): net._DeadlineReader(sock).readinto(bytearray(4))
        self.assertEqual(sock.makefile.return_value.readinto.call_count,1)
    def test_slow_trickle_total_deadline(self):
        sock=MagicMock();clock=[10.0]
        def trickle(buf):clock[0]+=.02;return 1
        sock.makefile.return_value.readinto.side_effect=trickle
        with patch.object(net.time,'monotonic',side_effect=lambda:clock[0]):
            with self.assertRaises(TimeoutError):
                with net.request_deadline(.05):
                    reader=net._DeadlineReader(sock)
                    for _ in range(100):reader.readinto(bytearray(1))
        self.assertEqual(sock.makefile.return_value.readinto.call_count,3)
    def test_dns_over_budget_sends_nothing(self):
        clock=[10.0]
        def dns(*a):clock[0]=20.0;return [(2,1,6,'',('127.0.0.1',443))]
        with patch.object(net.time,'monotonic',side_effect=lambda:clock[0]),patch.object(net.socket,'getaddrinfo',side_effect=dns),patch.object(net.socket,'socket') as sock:
            with self.assertRaises(TimeoutError):
                with patch.object(net.http.client.HTTPConnection, 'connect', autospec=True, side_effect=lambda conn: conn._create_connection((conn.host,conn.port))):
                    with net.request_deadline(.05):net._DeadlineHTTPSConnection('example.invalid').connect()
        sock.assert_not_called()
    def test_stalled_connect_no_retry(self):
        sock=MagicMock();sock.connect.side_effect=TimeoutError('SECRET')
        with patch.object(net.socket,'getaddrinfo',return_value=[(2,1,6,'',('127.0.0.1',443))]*2) as dns,patch.object(net.socket,'socket',return_value=sock):
            with self.assertRaises(TimeoutError):
                with patch.object(net.http.client.HTTPConnection, 'connect', autospec=True, side_effect=lambda conn: conn._create_connection((conn.host,conn.port))):
                    with net.request_deadline(.05):net._DeadlineHTTPSConnection('example.invalid').connect()
        self.assertEqual(sock.connect.call_count,1);sock.close.assert_called()
    def test_expired_socket_cannot_send(self):
        sock=MagicMock()
        with self.assertRaises(TimeoutError):
            with net.request_deadline(-1): net._DeadlineSocket(sock).sendall(b'SECRET')
        sock.sendall.assert_not_called()
    def test_http_headers_trickle_deadline(self):
        clock=[10.0]
        class Stream(io.BytesIO):
            def readinto(self, buf):
                clock[0]+=.02
                chunk=self.read(1)
                buf[:len(chunk)]=chunk
                return len(chunk)
        sock=MagicMock();sock.makefile.return_value=Stream(b'HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok')
        with patch.object(net.time,'monotonic',side_effect=lambda:clock[0]):
            with self.assertRaises(TimeoutError):
                with net.request_deadline(.05):
                    response=net.http.client.HTTPResponse(net._DeadlineSocket(sock))
                    response.begin()
    def test_real_http_parser_uses_deadline_body_and_headers(self):
        sock=MagicMock();sock.makefile.return_value=io.BytesIO(b'HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok')
        with net.request_deadline(.5):
            response=net.http.client.HTTPResponse(net._DeadlineSocket(sock));response.begin()
            self.assertEqual(response.read(),b'ok')
        self.assertGreater(sock.settimeout.call_count,0)
    def test_context_restored(self):
        with net.request_deadline(.5):self.assertIsNotNone(net._DEADLINE.get())
        self.assertIsNone(net._DEADLINE.get())
    def test_http_error_body_remains_available_offline(self):
        from urllib.error import HTTPError
        error=HTTPError('https://example.invalid',403,'synthetic',{},io.BytesIO(b'synthetic-error-body'))
        op=MagicMock();op.open.side_effect=error
        with patch.object(net,'build_opener',return_value=op),patch.object(net,'tls_context'):
            with self.assertRaises(HTTPError) as caught:net.request('https://developerservices2.apple.com/services/QH65B2/ios/listDevices.action',hosts=net.DEV_HOSTS)
        self.assertEqual(caught.exception.read(),b'synthetic-error-body');self.assertEqual(op.open.call_count,1)
    def test_timeout_report_is_one_shot_redacted(self):
        old=installer_report._attempted;installer_report._attempted=False
        output=io.StringIO();op=MagicMock();op.open.side_effect=TimeoutError('PASSWORD')
        try:
            with patch.object(net,'build_opener',return_value=op),patch.object(net,'tls_context'),contextlib.redirect_stdout(output):
                with self.assertRaises(TimeoutError) as caught:
                    with net.diagnostic_stage('developer-provisioning'),net.diagnostic_substage('developer-download-profile'):
                        net.request('https://developerservices2.apple.com/services/QH65B2/ios/downloadTeamProvisioningProfile.action?secret=PASSWORD',hosts=net.DEV_HOSTS)
            summary=net.error_summary(caught.exception)
            with patch.object(installer_report,'_post',return_value=True) as post:
                installer_report.report_once(summary,'a'*40,emit=lambda x:None);installer_report.report_once(summary,'a'*40,emit=lambda x:None)
                self.assertEqual(post.call_count,1);self.assertNotIn('PASSWORD',str(post.call_args)+summary+output.getvalue())
            self.assertIn('developer-download-profile',output.getvalue());self.assertEqual(op.open.call_count,1)
        finally:installer_report._attempted=old

if __name__=='__main__':unittest.main()
