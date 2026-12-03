"""Offline same-challenge navigation after a failed push request."""
import io
import ssl
import unittest
from unittest.mock import patch
from urllib.error import HTTPError, URLError
from mirsa_ashell.errors import AppleStatusError, BoundaryError, protocol_error
from mirsa_ashell import net
from test_sms import SMSFake, NUMBERS, SECRET
import test_sms
import run

class Navigation(unittest.TestCase):
    def failure(self,status):
        return HTTPError(test_sms.DEVICE,status,SECRET,{},io.BytesIO(b''))

    def test_transport_failure_keeps_code_and_explicit_sms_without_resend(self):
        for path in ('code','sms'):
            for error in (self.failure(500),self.failure(302),URLError('SECRET'),TimeoutError('SECRET'),ConnectionError('SECRET'),protocol_error('twofactor-request-status')):
                f=SMSFake(['needs_device_2fa','logged_in']);f.numbers=[NUMBERS[0]]
                seen=[];out=io.StringIO()
                answers=iter(['','123456'] if path=='code' else ['','2','123456'])
                def prompt(p):seen.append(p);return next(answers)
                with patch.object(run,'DELIVERY_COOLDOWN',0),patch.object(f,'send_trusted_device_2fa',side_effect=error) as push,patch.object(run,'password_prompt',side_effect=prompt),patch.object(run,'choice_prompt',side_effect=['send','']),patch('sys.stdout',out):
                    run.login_once(f,'synthetic')
                push.assert_called_once();self.assertEqual(f.calls,2)
                self.assertTrue(seen[1].sms_fallback);self.assertNotIn('تم الطلب',seen[1].message)
                self.assertIn('Push not confirmed',seen[1].message);self.assertNotIn('SECRET',out.getvalue())
                self.assertEqual(f.fetches,1 if path=='sms' else 0)
                self.assertEqual(f.verifies,1 if path=='code' else 0)
                self.assertEqual(f.sms,[37] if path=='sms' else [])

    def test_actual_opaque_200_alert_reaches_code_screen_and_verifies_once(self):
        f=SMSFake(['needs_device_2fa','logged_in']);a=test_sms.Tests().account();seen=[]
        def prompt(p):seen.append(p);return '' if p.kind=='choice' else '123456'
        body=net.ResponseBytes(b'<ui><alert><message>SECRET</message></alert></ui>');body.http_status=200
        with patch.object(f,'send_trusted_device_2fa',side_effect=a.send_trusted_device_2fa) as push,patch.object(net,'request',return_value=body) as wire,patch.object(run,'password_prompt',side_effect=prompt):
            run.login_once(f,'synthetic')
        self.assertEqual((f.calls,f.verifies),(2,1));wire.assert_called_once();push.assert_called_once()
        self.assertIn('Push requested',seen[1].message);self.assertTrue(seen[1].sms_fallback)

    def test_explicit_account_session_and_trust_errors_do_not_show_code_screen(self):
        rejected=[self.failure(429),self.failure(401),self.failure(403),AppleStatusError(-22406,True),
                  BoundaryError('SECRET'),protocol_error('twofactor-request-size'),
                  URLError(ssl.SSLCertVerificationError('SECRET'))]
        coded=self.failure(500);coded.apple_ec=-22406;rejected.append(coded)
        for error in rejected:
            f=SMSFake(['needs_device_2fa']);seen=[]
            def prompt(p):seen.append(p);return ''
            with patch.object(f,'send_trusted_device_2fa',side_effect=error) as push,patch.object(run,'password_prompt',side_effect=prompt),self.assertRaises(type(error)):
                run.login_once(f,'synthetic')
            push.assert_called_once();self.assertEqual((f.calls,f.verifies,f.fetches),(1,0,0));self.assertEqual(len(seen),1)

    def test_failed_push_cancel_invalid_code_and_wrong_code_never_restart(self):
        for answer in (KeyboardInterrupt(),'bad','123456'):
            f=SMSFake(['needs_device_2fa'])
            with patch.object(f,'send_trusted_device_2fa',side_effect=self.failure(500)) as push,patch.object(f,'verify_trusted_device_2fa',side_effect=AppleStatusError(-21669)) as verify,patch.object(run,'password_prompt',side_effect=['',answer]),self.assertRaises((KeyboardInterrupt,BoundaryError)):
                run.login_once(f,'synthetic')
            push.assert_called_once();self.assertEqual(f.calls,1);self.assertEqual(f.fetches,0)
            self.assertEqual(verify.call_count,int(answer=='123456'))

if __name__=='__main__':unittest.main()
