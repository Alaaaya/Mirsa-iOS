import contextlib
import io
import signal
import time
import unittest
from unittest.mock import patch, MagicMock
from mirsa_ashell import net, installer_report

class DeadlineTests(unittest.TestCase):
    def exercise(self, mode):
        calls=[]
        class Response:
            status=200
            headers={}
            def __enter__(self): return self
            def __exit__(self,*args): return False
            def read(self,n):
                calls.append('read')
                if mode=='read': time.sleep(1)
                if mode=='trickle':
                    while True: time.sleep(.005)
                return b'ok'
        class Opener:
            def open(self,*args,**kwargs):
                calls.append('open')
                if mode=='connect': time.sleep(1)
                return Response()
        output=io.StringIO();start=time.monotonic()
        with patch.object(net,'build_opener',return_value=Opener()),patch.object(net,'tls_context'),patch.object(net,'REQUEST_BUDGET',.04),contextlib.redirect_stdout(output):
            with self.assertRaises(TimeoutError) as caught:
                with net.diagnostic_stage('developer-provisioning'),net.diagnostic_substage('developer-download-profile'):
                    net.request('https://developerservices2.apple.com/services/QH65B2/ios/downloadTeamProvisioningProfile.action?secret=PASSWORD',hosts=net.DEV_HOSTS)
        self.assertLess(time.monotonic()-start,.6)
        self.assertEqual(calls.count('open'),1)
        summary=net.error_summary(caught.exception)
        self.assertIn('substage=developer-download-profile',summary)
        self.assertIn('transport=timeout',summary)
        payload=installer_report.build_payload(summary,'a'*40)
        self.assertEqual(payload['local_class'],'TimeoutError')
        self.assertNotIn('PASSWORD',str(payload)+summary+output.getvalue())
        self.assertIn('developer-download-profile',output.getvalue())
        self.assertEqual(signal.getitimer(signal.ITIMER_REAL)[0],0)
    def test_stalled_connect(self): self.exercise('connect')
    def test_stalled_read(self): self.exercise('read')
    def test_slow_trickle_total_deadline(self): self.exercise('trickle')
    def test_http_error_body_stall_bounded(self):
        from urllib.error import HTTPError
        class SlowBody:
            def read(self, *args): time.sleep(1)
            def close(self): pass
        error=HTTPError('https://secret.invalid',403,'secret',{},SlowBody())
        op=MagicMock()
        op.open.side_effect=error
        start=time.monotonic()
        with patch.object(net,'build_opener',return_value=op),patch.object(net,'tls_context'),patch.object(net,'REQUEST_BUDGET',.04):
            with self.assertRaises(TimeoutError):
                net.request('https://developerservices2.apple.com/services/QH65B2/ios/listDevices.action',hosts=net.DEV_HOSTS)
        self.assertLess(time.monotonic()-start,.6)
        self.assertEqual(op.open.call_count,1)
    def test_http_error_body_remains_available_offline(self):
        from urllib.error import HTTPError
        error=HTTPError('https://example.invalid',403,'synthetic',{},io.BytesIO(b'synthetic-error-body'))
        op=MagicMock()
        op.open.side_effect=error
        with patch.object(net,'build_opener',return_value=op),patch.object(net,'tls_context'):
            with self.assertRaises(HTTPError) as caught:
                net.request('https://developerservices2.apple.com/services/QH65B2/ios/listDevices.action',hosts=net.DEV_HOSTS)
        self.assertEqual(caught.exception.read(),b'synthetic-error-body')
        self.assertEqual(op.open.call_count,1)
    def test_restores_signal_handler(self):
        previous=signal.getsignal(signal.SIGALRM)
        with net.request_deadline(.1): pass
        self.assertEqual(signal.getsignal(signal.SIGALRM),previous)
    def test_timeout_report_is_one_shot(self):
        old=installer_report._attempted
        installer_report._attempted=False
        try:
            with patch.object(installer_report,'_post',return_value=True) as post:
                summary='stage=developer-provisioning substage=developer-download-profile local_class=TimeoutError'
                installer_report.report_once(summary,'a'*40,emit=lambda x:None)
                installer_report.report_once(summary,'a'*40,emit=lambda x:None)
                self.assertEqual(post.call_count,1)
        finally: installer_report._attempted=old

if __name__=='__main__':unittest.main()
